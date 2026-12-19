# LibreELEC-Hades PlayStation 5 移植问题与修复记录

## 概述

本项目基于 **LibreELEC-Hades 13.0**（Linux **7.3.4**、Mesa **26**、Kodi **22**），以独立设备目标 **`PROJECT=Generic DEVICE=PS5 ARCH=x86_64`**（`LINUX=ps5`）完成对 PlayStation 5 的移植。所有 PS5 专属配置、内核与用户态补丁均位于 `projects/Generic/devices/PS5/` 下，严格通过 `DEVICE=PS5` 隔离，不影响标准 Generic x86_64 PC 构建。

### PS5 目标硬件特征

| 维度 | 特征说明 |
| :--- | :--- |
| SoC / GPU / 解码器 | AMD Oberon 定制 RDNA2 SoC（Zen 2 16 线程 / `cyan_skillfish2` / VCN 2.0） |
| HDMI 2.1 桥接芯片 | 存在两代硬件：**FLAVA3**（早期批次）与 **VERDE**（新款批次） |
| 系统时钟源 | 缺少传统 PC 的 PIT（8254）、HPET 与 ACPI PM-Timer；未上报 `X86_FEATURE_TSC_ADJUST` |
| 无线网络 / 蓝牙 | NXP IW620（Wi-Fi 6 PCIe + Bluetooth USB `1286:2059`），固件从主机提取存放于 `/flash/lib` |
| 外设接口 | 前置 USB-C 支持 DP Alt-Mode（`DP-2`） |
| 引导方式 | 外部 `kexec.sh` 加载 `/flash/bzImage` + `/flash/initrd.img` + `/flash/cmdline.txt`，内核窗口上限 **15 MiB** |
| 重启行为 | Linux `reboot` 调用 `icc_power_reboot()` 会退回 PS5 OS（OrbisOS），不会直接重启回 Linux |

### 里程碑提交记录

| 日期 | 提交 | 版本 / 摘要 |
| :--- | :--- | :--- |
| 2026-12-12 | `0ab81aca8b` | 新增独立设备目标 `PROJECT=Generic DEVICE=PS5`（内核 7.3.4、FLAVA3、音频、CEC、Wi-Fi/BT、VCN 固件、首启免重启扩容、`kexec` 打包） |
| 2026-12-13 | `32b86bb06b` | 新增 VERDE HDMI HDR、杜比视界 VSIF、动态音频直通、扩展刷新率与 24p 瞬态 HPD 恢复 |
| 2026-12-13 | `1546b39c2d` | `ps5-hdmi-kick` 扩展覆盖 FLAVA3 HDMI 2.1 FRL 冷启动黑屏 |
| 2026-12-14 | `2463e7fd53` | 启用 Dolby VSIF 时关闭 FLAVA3 的 DRM InfoFrame 槽，消除并发冲突 |
| 2026-12-14 | `bf88d6ddcf` | 修复 4K60 VAAPI 播放顿挫（启用 TSC 高精度定时器 + 跳过 Kodi `0ms` condvar 等待） |
| 2026-12-14 | `859c66003d` | 修复 Mesa 26 VCN 隔行解码偏移与 VAAPI 反交错逻辑 |
| 2026-12-14 | `76bf206141` | 将隔行 H.264 自动路由至 FFmpeg 多线程软解 + `bwdif=1:-1:1` 反交错 |
| 2026-12-14 | `106f43c35a` | 调整 `CUSTOM_VERSION` 至 `Hades-F1.3.2.5` |
| 2026-12-18 | `6e24ac6827` | 默认 HDMI 首选桌面模式设为 `1920x1080@60 (VIC 16)` 并完善 stock 模式校验（`Hades-F1.3.2.6`） |
| 2026-12-18 | `92a8848305` | VERDE 默认开启 `verde_frl_4k60`、放行 HLG/4K50 12-bit 4:2:2、修复 HDR DTM 映射 HLG 时的 PQ EOTF 与元数据；恢复 `CUSTOM_VERSION` 为 `Hades-F1.3.2.4` 与上游对齐 |
| 2026-12-19 | `37859e9abd` | 修复 `update.sh`，`.tar` 更新时同步将 `/flash/KERNEL` 镜像至 `/flash/bzImage` |

---

## 一、引导、镜像构建、首启与系统升级

### 1.1 PS5 `kexec` 引导架构与 15 MiB 内核体积窗口

- **现象 / 限制**：PS5 Linux 加载器对内核镜像存在 **15 MiB** 体积窗口限制，且不走传统 PC BIOS 的 syslinux / MBR / OVA 流程。
- **解决办法**：
  - 在 `scripts/mkimage` 与 `scripts/image` 中按 `DEVICE=PS5` 分支处理：跳过 MBR、syslinux 与 OVA 生成，使用 `mkfs.fat -F 32` 创建引导分区。
  - 将 initramfs 拆分为外部 zstd 压缩的 `initrd.img`，使 `bzImage` 稳定保持在 15 MiB 以下。
  - 自动在 `/flash` 生成 `bzImage`、`initrd.img`、`vram.txt`（`0x20000000`）、`kexec.sh` 与 `cmdline.txt`（含 `firmware_class.path=/flash/lib`、`hdmi.allm=0 hdmi.allm_avi=2`、`usbc_dp.enable=1` 及扩展 USB-C DP 设备 ID 列表）。

### 1.2 首次启动扩容 `/storage` 后 `reboot -f` 退回 PS5 系统

- **根因**：标准 LibreELEC 首次启动执行 `fs-resize` 扩容 `/storage` 后会调用 `reboot -f`；但在 PS5 上，`reboot` 经由 `icc_power_reboot()` 会直接退出 Linux 返回 PS5 OS（OrbisOS），导致用户必须再次手动启动 Linux。
- **解决办法**：定制 `projects/Generic/devices/PS5/filesystem/usr/lib/libreelec/fs-resize`，在完成分区扩容、格式化并重新挂载 `/storage` 后，移除 `.please_resize_me` 与 `/run/systemd/generator.early/default.target`，执行 `systemctl daemon-reload` 并直接 `systemctl --no-block start kodi.target`，实现**首次启动一次引导直达 Kodi**。

### 1.3 `.tar` 升级后内核未生效（`/flash/bzImage` 未同步更新）

- **根因**：LibreELEC 标准更新流程只更新 `/flash/KERNEL` 与 `/flash/SYSTEM`，而 PS5 的 `/flash/kexec.sh` 实际通过 `kexec -l "$DIR/bzImage"` 启动 `/flash/bzImage`。因此 `.tar` 原地升级后会继续加载旧内核，并与新 `SYSTEM` 内的内核模块签名不匹配。
- **解决办法**（`37859e9abd`）：在 `projects/Generic/filesystem/usr/share/bootloader/update.sh` 中新增 `ps5_update()`，在 `once_update` 前检测 `/flash/kexec.sh` 与 `/flash/bzImage` 是否同时存在；若存在，则将已更新的 `/flash/KERNEL` 原子复制到 `/flash/bzImage`。

---

## 二、固件、无线网络与外设适配

### 2.1 VCN 2.0 硬解固件在 PS5 SMU 上初始化失败

- **根因**：PS5 的 SMU 不响应标准 AMD Navi10 VCN 固件的启动与运行时 SMU 握手请求。
- **解决办法**：新增 `projects/Generic/devices/PS5/packages/ps5-vcn-firmware/`，在构建期使用纯文本 Python 脚本 `scripts/patch_vcn_navi10fw.py` 修补上游 `navi10_vcn.bin` rev 9：
  - 偏移 `0xFD2D`：跳过启动期 SMU 等待；
  - 偏移 `0x10977`：运行时 SMU 辅助函数直接返回；
  - 重算并回写 payload CRC32（头部偏移 28）。

### 2.2 NXP IW620 Wi-Fi 6 / 蓝牙驱动移植与稳定性问题

- **解决办法**：
  - 新增 `projects/Generic/devices/PS5/packages/ps5-mwifiex/`，包含 12 个补丁覆盖 IW620 适配与稳定性修复：
    - `0001-ps5-iw620.patch`：IW620 硬件支持；
    - `0002-ps5-iw620-cmd-timeout-recover.patch`：命令超时恢复；
    - `0003` / `0004` / `0005`：兼容 Linux 7.1 / 7.2 / 7.3 内核 API；
    - `0006-ps5-iw620-rtnl-bounded-wait.patch`：RTNL 有界等待；
    - `0007-ps5-iw620-he.patch`：802.11ax（HE）支持；
    - `0008-ps5-iw620-tx-min128.patch` / `0009-ps5-iw620-tx-priority.patch`：TX 队列最小阈值与优先级优化；
    - `0010-ps5-iw620-fresh-fw.patch`：固件初始化刷新；
    - `0011-ps5-iw620-no-tdls.patch`：禁用 TDLS 避免异常断流；
    - `0012-ps5-iw620-wext-strscpy.patch`：将已移除的 `strncpy` 替换为 `strscpy`。
  - 通过 `cmdline.txt` 的 `firmware_class.path=/flash/lib` 加载从主机提取的 NXP 固件。
  - 配置 `modprobe.d/moal.conf`（指定 `nxp/pcieuartiw620_combo_v1.bin`、`amsdu_disable=1`、`ps_mode=2`、`auto_ds=2` 等）与 `etc/iwd/main.conf`（`DefaultInterface=wlan_pcie`）。
  - 蓝牙侧通过 `modprobe.d/btusb.conf`（`enable_autosuspend=0`）与 `udev/rules.d/50-ps5-bluetooth-power.rules` 禁用 `1286:2059` USB 自动挂起。
  - 新增 `ps5-bt-quiet.service` 与 `/usr/sbin/ps5-bt-quiet`：关闭地址为 `00:00:00:00:00:00` 的无效 HCI 接口，并主动为有效蓝牙控制器上电。

### 2.3 HDMI-CEC 卡死与默认设备类型不匹配

- **根因**：向 FLAVA3 桥接发送 initiator 与桥接自身逻辑地址不匹配的非 poll CEC 帧，会令桥接芯片卡死直至下次热插拔；同时 Kodi 默认 `peripherals.xml` 的 CEC 设备类型不是 Playback Device。
- **解决办法**：
  - 内核 `0005-ps5-cec-guard-wrong-initiator.patch`：在 `drivers/ps5/ps5-cec.c` 中拦截非法的 initiator 帧。
  - Kodi `0001-ps5-cec-default-playback-device.patch`：将 `system/peripherals.xml` 默认 `device_type` 设为 Playback Device（`36052`）。

---

## 三、HDMI 2.1 显示与杜比视界（FLAVA3 桥接）

### 3.1 FLAVA3 4K60 FRL、TMDS 4:4:4 与 Hades 杜比视界双模式隧道对接

- **解决办法**：
  - `0002-ps5-hdmi-flava3-dv-audio-4k60-420.patch`：补齐 FLAVA3 FRL 4K60 8-bit 杜比视界与音频支持，并将默认 TMDS 格式设为 4:4:4。
  - `0006-hades-dv-ps5-amdgpu-glue.patch`：将 PS5 `amdgpu_dm` 接入 Hades 杜比视界双模式隧道（`amdgpu_dm_dvbridge`）。

### 3.2 误判主动 HDMI 2.1 桥接为被动 DP++ 转接头导致小米电视黑屏与 8-bit 抖动

- **根因**：Kodi 上游 `CWinSystemGbm::ReadLinkDepthOutput()` 将带 DV 属性的 `amdgpu` `DP` 端口误判为被动 DP++ 转接头，在启动时将 SDR GUI 色深从 12-bit FRL 压降至 8-bit FRL，导致小米电视黑屏并开启 8-bit 空间抖动。
- **解决办法**：Kodi `0002-ps5-no-passive-adaptor-8bit-sdr.patch` 移除该分支，保持 SDR 桌面使用驱动最大色深；DVBridge 在输出 TV-led 杜比视界时仍正常切换 8-bit RGB 隧道。

### 3.3 FLAVA3 冷启动直出 4K60 黑屏（TMDS 扰码与 FRL DCN OTG 欠载）

- **根因**：FLAVA3 从 PS5 OS 冷启动后直接进入首个 4K60 modeset 时，无论 HDMI 2.0 594 MHz TMDS 扰码握手还是 HDMI 2.1 FRL，都可能触发 `OTG[0] underflow=1` 导致无画面（音频与 CEC 仍正常）。
- **解决办法**（`0ab81aca8b` + `1546b39c2d`）：新增 `/usr/sbin/ps5-hdmi-kick` 与 `kodi.service.d/50-ps5-hdmi-kick.conf`。仅在检测到 `HDMI IC Type [FLAVA3]` 且当前为 4K59/60 时（同时覆盖 TMDS 与 FRL，不触碰 VERDE），等待 `DP-1` 与 `recovery_status` 就绪后，在 Kodi 启动前通过 `modetest` 执行一次 `1080p@60 -> 4K60` 切换以稳态建立链路。

### 3.4 FLAVA3 播放杜比视界（含 DV P5）黑屏/偏色（DRM InfoFrame 与 Dolby VSIF 并发）

- **根因**：FLAVA3 Native FRL 初始化设置 `0x7203=0x61`，启用了 bit 0（`0x7e40` DRM InfoFrame 槽，发送默认 SDR `EOTF=0`）。启用杜比视界 VSIF 时未清除 bit 0，导致 SDR DRM InfoFrame 与 Dolby VSIF 并发下发，电视端识别错误。
- **解决办法**（`2463e7fd53`）：启用 Dolby VSIF 时同时清除 `0x7203` 的 bit 0 与 bit 2，杜绝并发发送 SDR DRM InfoFrame。

---

## 四、HDMI 2.1 显示、HDR/HLG 与杜比视界（VERDE 桥接及功放/投影仪兼容）

### 4.1 VERDE 芯片缺少扩展模式、HDR、杜比视界与 24p 切换无信号

- **根因**：新款 PS5 使用的 VERDE 桥接芯片最初仅开放 1080p/2160p @ 59.94/60 Hz，缺少原生 Dolby VSIF 编程，且在切至 1080p24/23.976 等模式时产生瞬态 HPD 脉冲（`0x01 -> 0x02` 同一 EDID），导致 DP 链路未重新训练而无信号。
- **解决办法**（`32b86bb06b` / `0007-ps5-hdmi-verde-hdr-dv-24p.patch`）：
  - 默认开启 VERDE HDCP mode 3、InfoFrames、Deep Colour（支持 12-bit 4:2:2 HDR10）与 Hotplug Guard；
  - 解锁扩展 CTA TMDS 模式（23.976 / 24 / 25 / 30 / 50 / 100 Hz 及显示器 1440p）；
  - 在 VERDE 寄存器槽 `0x30e0` 实现原生 Dolby VSIF 编程（并同步关闭 DRM HDR InfoFrame 槽）；
  - 捕获瞬态 HPD 脉冲后，执行静默 2-pass CRTC off/on 周期强制完整 DP 链路重训，恢复输出且不触发 DRM 热插拔风暴。

### 4.2 投影仪 / 部分显示器开机黑屏（默认 4K60 且缺乏模式校验）

- **根因**：部分投影仪与 HDMI 1.4/2.0 显示器在 EDID 中声明了 4K60 或 `4:2:0-only` 模式，开机直接设为首选 2160p60 且缺少 TMDS/扰码校验，导致启动黑屏；用户被迫在 `cmdline.txt` 中加入 `amdgpu.force_1080p=1` 救急，但副作用是将所有 4K 模式锁死。
- **解决办法**（`6e24ac6827` / `0008-ps5-hdmi-prefer-1080p-and-validate-stock-modes.patch`）：
  - 在 `dm_ps5_set_preferred_mode()` 中默认将首选桌面模式设为 **CTA VIC 16（`1920x1080@60`）**，同时完整保留所有 4K / HDR / 24p / 50p / 120p 模式供播放自动切换或手动选择（`extended_modes=2` 可恢复原生 EDID 首选）；
  - 在 `isHdmiModeValid()` 中对非 1080p60 的 stock 模式执行 TMDS/扰码/有效 4K60 方案校验，并在 VERDE 上拒绝 `drm_mode_is_420_only` 模式。

### 4.3 VERDE 连接 HDMI 2.1 功放/投影仪在 4K60 下 594 MHz TMDS 掉 HPD 黑屏

- **根因**：此前 VERDE 默认将 4K60 限制在 594 MHz TMDS，部分安桥（ONKYO）功放 + 投影仪组合在 594 MHz TMDS 下会直接掉 HPD 黑屏，需要手动追加内核参数启用 FRL。
- **解决办法**（`92a8848305` / `0009-ps5-hdmi-verde-frl-4k60-and-hlg-422.patch`）：
  - 默认开启 `verde_frl_4k60 = true`，并允许 VERDE 使用 `prefer_frl_4k60_8bit`；HDMI 2.0 显示器仍自动维持 TMDS，并保留 `hdmi.verde_frl_4k60=0` 作为回退参数。
  - **实测验证**（VERDE + ONKYO 功放 + 投影仪，干净 `cmdline.txt` 免参数）：
    - `hdmi: verde FRL: link up (event 3) after 774 ms`
    - `hdmi: verde FRL: VIC 97, format 0, 12-bit, HDR`
    - `hdmi: VERDE audio config ch=8 rate=192000 non_pcm=1 hbr=1 fs=0x09 ret=0`（TrueHD 源码直通正常）。

### 4.4 HLG 视频 4K50 偏色（压成 8-bit RGB）与开启 HDR DTM 后画面暗淡

- **根因分析**：
  1. **内核侧**：`dm_ps5_set_hdr_timing()` 仅对 PQ（`HDMI_EOTF_SMPTE_ST2084`）放行 12-bit YCbCr 4:2:2，未放行 HLG（`HDMI_EOTF_BT_2100_HLG`），且未考虑 VERDE 在 594 MHz TMDS（如 4K50 `vic=96`）下通过 `ps5_hdmi_bpc_limit()` 将 RGB 限制为 8 bpc，导致 4K50 HLG 被压缩到 8-bit RGB 输出。
  2. **Kodi 侧**：开启 HDR DTM（`hadesdtmhdr`）映射 HLG 时，`dvbridge_display_mapping()` 实际以 **PQ / BT.2020** 渲染，但 `CDVBridgeGLES::ConversionOutputAdapted()` 未改写 `output.color_transfer`，仍向 HDMI 下发 **HLG EOTF（`0x03`）** 且未填入目标峰值元数据，造成显示端亮度映射暗淡。
- **解决办法**（`92a8848305`）：
  - 内核 `0009-ps5-hdmi-verde-frl-4k60-and-hlg-422.patch`：对 PQ 和 HLG 同时允许 12-bit YCbCr 4:2:2，并正确识别 VERDE `ps5_hdmi_bpc_limit()` 限制。
  - Kodi `0005-hades-dvbridge-hlg-adapted-pq-eotf.patch`：在 `ConversionOutputAdapted()` 中显式输出 `AVCOL_TRC_SMPTE2084`、`AVCOL_PRI_BT2020`、10-bit、`HDR_TYPE_HDR10`，并为 HLG 输入补全目标峰值 `max_luminance` / `MaxCLL`。
- **实测验证**（4K50 HLG，VERDE + ONKYO 功放 + 投影仪）：
  - 原生 HLG 直出：`hdmi: verde: TMDS 3840x2160@50 vic=96 fmt=2 bpc=12`（12-bit YCbCr 4:2:2 BT.2020）。
  - 开启 HDR DTM：`HDR SB: 01 1a 02 ... 90 01 00 00 90 01 00 00`（EOTF `0x02` PQ、BT.2020、400 nits 峰值元数据），502 帧/10s 零掉帧，用户确认亮度与色彩恢复鲜艳准确。

---

## 五、HDMI 音频与次世代源码直通

### 5.1 HDA pin `0x03` HBR 源码直通与 DCN 8 声道 SAD

- **解决办法**：
  - `0003-ps5-hda-atihdmi-flava3-hbr-pin03.patch`：在 `sound/hda/codecs/hdmi/atihdmi.c` 中启用 PS5 pin `0x03` HBR 源码直通，并将采样率、声道数与 `non_pcm` 状态回调 `sceHdmiSetAudioStream()`。
  - `0004-ps5-dcn10-audio-8ch-sads.patch`：在 `dcn10_stream_encoder.c` 中正确编程 8 声道 SAD。

### 5.2 VERDE 动态音频寄存器配置

- **根因**：VERDE 芯片初始缺少动态音频格式重编程逻辑，导致 AC-3 / E-AC-3 / DTS / TrueHD / DTS-HD 等源码直通无声。
- **解决办法**（`0007-ps5-hdmi-verde-hdr-dv-24p.patch`）：在 `sceHdmiSetAudioStream()` / `setAudioConfigForVerde()` 中按 PS5 OS 寄存器序列（`0x9800` / `0x33b3` / `0x9810..0x9816` / `0x9830` / `0x307a`）动态配置 2–8ch LPCM、AC-3/E-AC-3/DTS 及 HBR TrueHD/DTS-HD。

### 5.3 前置 USB-C DP-2 音频输出保留

- **解决办法**：通过 `filesystem/usr/share/ps5/hades-keep-outputs`（写入 `DP-2`）与 `tmpfiles.d/ps5-hades-keep-outputs.conf`，配合内核 `usbc_dp.enable=1`，保留前置 USB-C DP 输出以支持并发 HBR 音频直通。

---

## 六、视频解码、时钟精度与播放流畅度

### 6.1 4K60 DV / VAAPI 播放明显顿挫（吞吐卡死在 ~37.5 fps、持续掉 B 帧）

- **双重根因**：
  1. **内核低精度定时器**：PS5 SoC 没有传统 PC 的 PIT（8254）、HPET 或 ACPI PM-Timer 作为看门狗时钟源，且定制 Zen 2 CPU 未上报 `X86_FEATURE_TSC_ADJUST`。内核时钟源看门狗无法校验 TSC，未置位 `CLOCK_SOURCE_VALID_FOR_HRES`，导致 `hrtimer` 长期停留在 300 Hz（3.333 ms）低精度周期模式。
  2. **Kodi VAAPI `0ms` 伪等待放大了 tick 量化开销**：`VAAPI::COutput::Process()` 在每帧约 8 次状态切换中将 `m_extTimeout` 设为 `0ms` 后，仍调用 `m_outMsgEvent.Wait(0ms)` -> `condition_variable_any::wait_for(0ms)` -> 内核 `futex_wait`。在 3.333 ms tick 量化下，输出线程吞吐上限被卡死在 `300 Hz / 8 = 37.5 fps`，迫使 `CVideoPlayerVideo` 持续进入 `DROP_BUFFER_LEVEL` 丢弃 B 帧；此外 `VAAPI::CDecoder::Decode()` 处理 `STATS` 后未继续循环排空已入队的 `PICTURE`。
- **解决办法**（`bf88d6ddcf`）：
  - 内核 `arch/x86/platform/ps5/ps5.c`（`ps5_calibrate_tsc()`）：标记 `X86_FEATURE_TSC_KNOWN_FREQ` 与 `X86_FEATURE_TSC_RELIABLE`，正式启用高精度定时器。
  - Kodi `0003-vaapi-avoid-zero-timeout-wait-and-drain-ports.patch`：`m_extTimeout == 0ms` 时跳过 `m_outMsgEvent.Wait()`；消费 `STATS` 消息后继续循环排空 `m_dataPort`。

### 6.2 1080i 隔行 H.264 移动画面色块与拉丝条纹

- **阶段一（Mesa 26 修复，`859c66003d`）**：
  - 补丁 `projects/Generic/devices/PS5/patches/mesa/0001-vcn-va-fix-interlaced-decode-and-deinterlacing.patch` 修复了 Mesa 26 重构引入的问题：
    - 在 `ac_uvd_dec.c` 与 `ac_vcn_dec.c` 中初始化 `dt_luma_bottom_offset` 与 `dt_chroma_bottom_offset`（避免底场色度被误写到亮度偏移 0 且 `tile_swizzle` 清零）；
    - 将 Tier 0 DPB 高度对齐由 `32` 统一为 `64`（匹配 `db_aligned_height`）；
    - 将 `postproc.c` 中退化为空操作的 `VAProcDeinterlacingBob` 重新接入 `vlVaApplyDeint`；
    - 调整 `vl_deint_filter_cs.c` 使用同场相邻行纵向线性插值，减轻运动重影。
- **阶段二（Kodi 定向软解 + `bwdif`，`76bf206141`）**：
  - 由于 PS5 VCN 2.0（`cyan_skillfish2`）在混合 PAFF/MBAFF 隔行 H.264 广播流上仍会出现硬解宏块损坏，且 Mesa VAAPI 反交错在快速运动下仍残留拉丝，新增 Kodi `0004-ps5-software-decode-interlaced-h264.patch`。
  - 根据容器隔行标志、场节奏、H.264 SPS `frame_mbs_only_flag == 0` 及运行时帧检测，仅将**隔行 H.264** 路由至 FFmpeg 多线程软解 + Kodi `bwdif=1:-1:1` 运动自适应 50/60p 反交错（在 PS5 16 线程 Zen 2 上仅占用约 12% CPU，无色块、无拉丝）。逐行 H.264 以及 HEVC / DV / VP9 / AV1 全部保持 VAAPI 硬解。

---

## 七、附录：PS5 移植补丁与组件速查表

### 7.1 Linux 内核补丁（`projects/Generic/devices/PS5/patches/linux/`）

| 补丁文件 | 作用 |
| :--- | :--- |
| `0001-ps5-linux-base-7.3.4.patch` | PS5 Oberon 平台、HDMI 桥接、USB-C DP 等基础驱动（含后续 `ps5_calibrate_tsc()` 高精度定时器修复） |
| `0002-ps5-hdmi-flava3-dv-audio-4k60-420.patch` | FLAVA3 FRL 4K60 8-bit DV/音频与默认 TMDS 4:4:4（含后续 Dolby VSIF 关闭 DRM 槽修复） |
| `0003-ps5-hda-atihdmi-flava3-hbr-pin03.patch` | HDA `atihdmi` pin `0x03` HBR 源码直通与流状态回调 |
| `0004-ps5-dcn10-audio-8ch-sads.patch` | DCN10 8 声道音频 SAD 编程 |
| `0005-ps5-cec-guard-wrong-initiator.patch` | 拦截非本机 initiator 的 CEC 帧，防止 FLAVA3 桥接卡死 |
| `0006-hades-dv-ps5-amdgpu-glue.patch` | 将 PS5 `amdgpu_dm` 接入 Hades 杜比视界双模式隧道 |
| `0007-ps5-hdmi-verde-hdr-dv-24p.patch` | VERDE 默认稳定参数、扩展模式、Dolby VSIF、动态音频直通、瞬态 HPD 恢复 |
| `0008-ps5-hdmi-prefer-1080p-and-validate-stock-modes.patch` | 默认首选 `1080p@60 (VIC 16)`、校验 stock 模式、VERDE 过滤 `4:2:0-only` |
| `0009-ps5-hdmi-verde-frl-4k60-and-hlg-422.patch` | VERDE 默认开启 4K60 FRL、放行 HLG 与 594 MHz TMDS 的 12-bit YCbCr 4:2:2 |

### 7.2 Kodi 补丁（`projects/Generic/devices/PS5/patches/kodi/`）

| 补丁文件 | 作用 |
| :--- | :--- |
| `0001-ps5-cec-default-playback-device.patch` | 默认 CEC 设备类型设为 Playback Device（`36052`） |
| `0002-ps5-no-passive-adaptor-8bit-sdr.patch` | 不将主动 HDMI 2.1 桥接误判为被动 DP++，保持 SDR GUI 最高色深 |
| `0003-vaapi-avoid-zero-timeout-wait-and-drain-ports.patch` | 跳过 `0ms` condvar 等待并及时排空 `m_dataPort`，解决 4K60 顿挫 |
| `0004-ps5-software-decode-interlaced-h264.patch` | 隔行 H.264 自动走 FFmpeg 多线程软解 + `bwdif=1:-1:1` 反交错 |
| `0005-hades-dvbridge-hlg-adapted-pq-eotf.patch` | HDR DTM 映射 HLG 至 HDR10 时显式输出 PQ / BT.2020 EOTF 与目标峰值元数据 |

### 7.3 Mesa 补丁（`projects/Generic/devices/PS5/patches/mesa/`）

| 补丁文件 | 作用 |
| :--- | :--- |
| `0001-vcn-va-fix-interlaced-decode-and-deinterlacing.patch` | 初始化 VCN/UVD 底场偏移、统一 DPB 64 像素对齐、恢复 `VAProcDeinterlacingBob` 与线性插值反交错 |

### 7.4 核心脚本、专属包与系统服务

| 路径 | 作用 |
| :--- | :--- |
| `scripts/mkimage`、`scripts/image` | `DEVICE=PS5` FAT32 引导分区、外部 `initrd.img`、`cmdline.txt`、`vram.txt`、`kexec.sh` 生成 |
| `projects/Generic/filesystem/usr/share/bootloader/update.sh` | `ps5_update()` 在 `.tar` 升级时将 `/flash/KERNEL` 同步至 `/flash/bzImage` |
| `projects/Generic/devices/PS5/packages/ps5-vcn-firmware/` | 构建期修补 `navi10_vcn.bin` rev 9 跳过 SMU 握手并重算 CRC32 |
| `projects/Generic/devices/PS5/packages/ps5-mwifiex/` | NXP IW620 Wi-Fi 6 树外驱动（含 12 个适配与稳定补丁） |
| `.../filesystem/usr/lib/libreelec/fs-resize` | 首启扩容后不执行 `reboot -f`，直接进入 `kodi.target` |
| `.../filesystem/usr/sbin/ps5-hdmi-kick` | FLAVA3 冷启动 `1080p@60 -> 4K60` 切换，覆盖 TMDS 与 FRL |
| `.../filesystem/usr/sbin/ps5-bt-quiet` | 停用无效全零 MAC HCI 并为有效蓝牙控制器上电 |
| `.../filesystem/usr/share/ps5/hades-keep-outputs` | 保留前置 USB-C `DP-2` 输出以支持并发 HBR 音频直通 |
