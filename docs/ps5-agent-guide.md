# LibreELEC-Hades PS5 版开发、构建与调试交接指南（AI Agent 手册）

> **用途**：供新电脑或后续接手的 AI Agent 快速掌握 PlayStation 5（`PROJECT=Generic DEVICE=PS5 ARCH=x86_64`）移植分支的仓库结构、硬件约束、构建流程、安全刷机与真机排障方法。
> **关联文档**：先遵守 [AGENTS.md](../AGENTS.md)、[STANDARDS.md](../STANDARDS.md) 与 [agent-upstream-sync.md](agent-upstream-sync.md)；历史已解决问题与补丁速查见 [ps5-port-log.md](ps5-port-log.md)。

---

## 一、仓库拓扑、分支策略与核心红线

### 1.1 远端与分支

| 名称 | 地址 / 当前基线 | 用途 |
| :--- | :--- | :--- |
| `upstream` | `https://github.com/flhs0606/LibreELEC-Hades.git`（基线 `Hades-F1.3.2.6` / `cc47576703`） | 上游主干（定期线性变基同步） |
| `origin` | `https://github.com/zhang1yun1/LibreELEC-Hades.git` | 个人维护仓库 |
| `feat/ps5` | `origin/feat/ps5`（当前挂在 `upstream/main` 之上的线性提交栈） | PS5 版日常开发与跨设备维护分支 |

- **同步上游一律使用线性变基**（建备份分支 → 基于新 `upstream/main` 逐个 cherry-pick PS5 提交 → 跳过重复的 `CUSTOM_VERSION` 改写），**禁止 `git merge upstream/main`**。
- 向上游提通用 bug 修复 PR 时（例如已提交的 AVTelemetry 对齐修复 PR），务必从纯净 `upstream/main` 单独切分支，**不要混入 PS5 提交**。

### 1.2 核心红线

1. **禁止以 `root` 构建**：`EUID -eq 0` 会被构建脚本直接终止。
2. **工作区路径不能含空格**，且必须放在**原生 Linux 文件系统**（WSL2 ext4 或原生 Ubuntu）；**禁止**直接在 `/mnt/d/`（NTFS/9P）上构建。
3. **禁止擅自执行 `make image`、`git push` 或创建 Issue/PR**：日常验证只用 `./scripts/build_mt <pkg>`；全量镜像构建与推送必须由用户明确要求。
4. **保持严格隔离**：PS5 专属配置、内核/Kodi/Mesa 补丁与包放在 `projects/Generic/devices/PS5/`；仅以下公共文件包含受 `DEVICE=PS5` 或 `/flash/kexec.sh` 保护的最小钩子：
   - `scripts/image`、`scripts/mkimage`
   - `projects/Generic/filesystem/usr/share/bootloader/update.sh`
5. **`build.*/build/` 只是临时工作区**：任何源码修改必须导出为 `projects/Generic/devices/PS5/patches/` 下的 `.patch` 文件，并经 `clean <pkg> && unpack <pkg>` 验证干净应用。
6. **设备端脚本必须是 BusyBox `sh`**：写完后用 `sh -n` 检查语法，禁止使用 bash 专属语法。
7. **Windows PowerShell 5.1 注意**：不支持 `&&` / `||` 或 POSIX `grep`/`head`；向 WSL 传复杂脚本优先用 `wsl -e python3 -` 或无 BOM/LF 的临时脚本文件。

---

## 二、PS5 硬件特性与移植架构速查

### 2.1 SoC、时钟与固件

- **SoC / GPU / 视频解码**：AMD Oberon RDNA2（Zen 2 16 线程 / `cyan_skillfish2` / VCN 2.0）。
- **定时器关键约束**：PS5 缺少传统 PC 的 PIT（8254）、HPET 与 ACPI PM-Timer，且定制 Zen 2 未上报 `X86_FEATURE_TSC_ADJUST`。`arch/x86/platform/ps5/ps5.c` 中 `ps5_calibrate_tsc()` **必须**保留 `X86_FEATURE_TSC_KNOWN_FREQ` 与 `X86_FEATURE_TSC_RELIABLE`，否则 `hrtimer` 会退化为 300 Hz（3.333 ms）低精度模式并重新引发 4K60 VAAPI 顿挫（卡在 ~37.5 fps）。
- **VCN 2.0 固件**：`packages/ps5-vcn-firmware` 在构建期通过纯文本 Python 脚本 `patch_vcn_navi10fw.py` 修补上游 `navi10_vcn.bin` rev 9（跳过启动/运行时 SMU 握手并重算 CRC32）。
- **Wi-Fi / BT（NXP IW620）**：树外驱动 `packages/ps5-mwifiex`（含 12 个适配/稳定补丁）；固件从 PS5 主机提取放在运行设备的 `/flash/lib/`，由 `cmdline.txt` 的 `firmware_class.path=/flash/lib` 加载（**禁止**把专有固件二进制提交到仓库）。

### 2.2 双代 HDMI 2.1 桥接芯片（FLAVA3 vs VERDE）

排查显示、HDR/HLG、杜比视界与音频问题时，**必须先确认 `dmesg | grep 'HDMI IC Type'`**，且修改需同时评估两代芯片与多类终端（TV、HDMI 2.0 显示器、HDMI 2.1 功放 + 投影仪）：

| 差异点 | FLAVA3（早期批次） | VERDE（新款批次） |
| :--- | :--- | :--- |
| 冷启动 4K60 黑屏 | 需要 `ps5-hdmi-kick`（TMDS 与 FRL 均覆盖） | 不触发（脚本按 `HDMI IC Type [FLAVA3]` 跳过） |
| Dolby Vision VSIF | 启用 VSIF 时须清 `0x7203` bit 0 与 bit 2，禁发并发 SDR DRM InfoFrame | 独立寄存器槽 `0x30e0`（同步关闭 DRM HDR InfoFrame 槽） |
| 4K60 默认传输 | FRL（支持 8-bit 4K60 DV） / HDMI 2.0 TMDS | 默认 `verde_frl_4k60=1`（HDMI 2.1 功放/投影走 FRL，HDMI 2.0 保持 TMDS） |
| 瞬态 HPD 切模式 | 常规热插拔处理 | `0x01 -> 0x02` 同 EDID 触发静默 2-pass CRTC off/on 重训 |
| 音频配置 | HDA pin `0x03` HBR + `FLAVA3 audio config` | `0x9800`/`0x33b3`/`0x9810..0x9816`/`0x9830`/`0x307a` 动态寄存器序列 |

### 2.3 DRM 连接器与显示默认行为

- **主 HDMI 输出是 `card0-DP-1`**（**不是** `card0-HDMI-A-1`）；前置 USB-C DP Alt-Mode 是 `card0-DP-2`（由 `hades-keep-outputs` 保留，支持并发 HBR 音频直通）。
- **默认首选桌面模式为 `1920x1080@60 (VIC 16)`**（补丁 `0008`），防止部分投影仪/显示器在开机 2160p60 时黑屏；所有 4K / HDR / 24p / 50p / 120p 模式完整保留供播放切换或手动选择。
- **HLG 12-bit 4:2:2 与 HDR DTM**：内核 `0009` 对 PQ 与 HLG 均允许 12-bit YCbCr 4:2:2（含 594 MHz TMDS 4K50）；Kodi `0005` 在 HDR DTM 适配 HLG 时显式输出 PQ (`EOTF=0x02`) / BT.2020 / 目标峰值元数据。
- **隔行 H.264**：Kodi `0004` 将隔行 H.264 自动路由至 FFmpeg 多线程软解 + `bwdif=1:-1:1`；逐行 H.264 与 HEVC/DV/VP9/AV1 保持 VAAPI 硬解。

### 2.4 引导、重启与内核模块签名不变量

1. **PS5 启动入口是 `/flash/bzImage`**（不是 `/flash/KERNEL`）：`kexec.sh` 执行 `kexec -l "$DIR/bzImage" --initrd="$DIR/initrd.img" --command-line="$(cat "$DIR/cmdline.txt")"`。
2. **内核体积上限 `15 MiB`**：initramfs 保持在外部 zstd 压缩的 `initrd.img`，每次编完必须核对 `.kernel` 小于 15 MiB（当前约 12.5–13 MiB）。
3. **重启会退回 PS5 OS（OrbisOS）**：`reboot` 调用 `icc_power_reboot()`；因此首启 `fs-resize` 扩容后不调用 `reboot -f`，而是直接启动 `kodi.target`。
4. **`.tar` 更新机制**：`projects/Generic/filesystem/usr/share/bootloader/update.sh` 中的 `ps5_update()` 会在 `/flash/kexec.sh` 与 `/flash/bzImage` 存在时把新 `KERNEL` 同步复制到 `bzImage`。如果目标机器运行的是不含 `ps5_update()` 的旧版（例如 2026-12-14 之前的 `F1.3.2.5`），**不要**直接靠 `.tar` 自动升级，应按第四节直接刷写 `/flash/`。
5. **模块签名不变量（极其重要）**：每次全新内核编译都会重新生成 `certs/signing_key.pem` 并签名全部 1043 个 `.ko` 模块。**`/flash/bzImage`（`KERNEL`）与 `/flash/SYSTEM` 必须严格来自同一次构建**，禁止混刷旧 `SYSTEM` 或旧 `bzImage`。

---

## 三、新电脑环境搭建与构建说明

### 3.1 拉取代码

```bash
mkdir -p ~/ps5-build && cd ~/ps5-build
git clone -b feat/ps5 https://github.com/zhang1yun1/LibreELEC-Hades.git hades-ps5-work
cd hades-ps5-work
git remote add upstream https://github.com/flhs0606/LibreELEC-Hades.git
git fetch upstream
```

如果已有旧构建机的 `sources/` 目录，可复用下载缓存避免重复拉取（通过环境变量或符号链接挂载）。

### 3.2 Docker 构建环境（Ubuntu 24.04）

保存为 `~/ps5-build/hades-builder/Dockerfile`（与已验证环境完全一致，按当前宿主机 UID/GID 构建非 root 用户）：

```dockerfile
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive

ARG USER_NAME=builder
ARG USER_UID=1000
ARG USER_GID=1000

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential git bc bison flex cpio gawk gperf \
    libncurses-dev libssl-dev libelf-dev lzop patchutils \
    perl libjson-perl libparse-yapp-perl libxml-parser-perl \
    python3 python3-setuptools rdfind unzip wget curl \
    xfonts-utils xsltproc zip zstd default-jre-headless \
    dosfstools mtools parted squashfs-tools e2fsprogs \
    pigz rsync file texinfo autoconf automake libtool \
    pkg-config ninja-build meson cmake qemu-utils xmlstarlet \
    kmod xz-utils bzip2 ca-certificates locales \
    openjdk-8-jdk-headless ant \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /usr/lib/jvm/java-26-openjdk-amd64 \
    && curl -fL "https://api.adoptium.net/v3/binary/latest/26/ga/linux/x64/jdk/hotspot/normal/eclipse" \
       | tar -xz --strip-components=1 -C /usr/lib/jvm/java-26-openjdk-amd64

RUN sed -i 's/# en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8

RUN if id -u ubuntu >/dev/null 2>&1; then \
      usermod -l "${USER_NAME}" -d "/home/${USER_NAME}" -m ubuntu && groupmod -n "${USER_NAME}" ubuntu; \
    else \
      groupadd -g "${USER_GID}" "${USER_NAME}" && useradd -m -u "${USER_UID}" -g "${USER_GID}" -s /bin/bash "${USER_NAME}"; \
    fi

USER ${USER_NAME}
```

构建镜像：

```bash
docker build \
  --build-arg USER_NAME="$(id -un)" \
  --build-arg USER_UID="$(id -u)" \
  --build-arg USER_GID="$(id -g)" \
  -t libreelec-hades-builder:ubuntu24 \
  ~/ps5-build/hades-builder
```

> **路径一致性关键规则**：容器内 bind mount 的**绝对路径必须与宿主机完全一致且以后保持不变**（例如 `-v "$HOME/ps5-build:$HOME/ps5-build" -w "$HOME/ps5-build/hades-ps5-work"`），因为 `CMakeCache.txt` 与 toolchain sysroot 会记录绝对路径。

### 3.3 常用构建与检查命令

所有构建都在容器内以非 root 用户运行：

```bash
docker run --rm -u "$(id -u):$(id -g)" \
  -v "$HOME/ps5-build:$HOME/ps5-build" \
  -w "$HOME/ps5-build/hades-ps5-work" \
  libreelec-hades-builder:ubuntu24 \
  bash -lc 'PROJECT=Generic DEVICE=PS5 ARCH=x86_64 ./scripts/build_mt kodi'
```

| 任务 | 命令（在容器内仓库根目录执行） |
| :--- | :--- |
| 清理并验证补丁干净应用 | `PROJECT=Generic DEVICE=PS5 ARCH=x86_64 ./scripts/clean <pkg> && PROJECT=Generic DEVICE=PS5 ARCH=x86_64 ./scripts/unpack <pkg>` |
| 单包并行构建（推荐） | `PROJECT=Generic DEVICE=PS5 ARCH=x86_64 ./scripts/build_mt <pkg>[:target\|host]` |
| 查看失败包构建日志 | 读取 `build.LibreELEC-PS5.x86_64-13.0-devel/.threads/logs/<pkg>.log`（不要串行盲跑） |
| 校验包元数据 | `./tools/pkgcheck ps5-mwifiex ps5-vcn-firmware` |
| 校验设备脚本语法 | `sh -n projects/Generic/devices/PS5/filesystem/usr/sbin/ps5-hdmi-kick projects/Generic/filesystem/usr/share/bootloader/update.sh` |
| 完整镜像构建（**仅用户明确要求时**） | `PROJECT=Generic DEVICE=PS5 ARCH=x86_64 make image` |

### 3.4 镜像构建后 4 项必检清单

每次 `make image` 完成后，依次检查（设 `BUILD=build.LibreELEC-PS5.x86_64-13.0-devel`、`VER=<CUSTOM_VERSION>`）：

1. **产物校验**：`cd target && sha256sum -c LibreELEC-PS5.x86_64-13.0-${VER}.img.gz.sha256 LibreELEC-PS5.x86_64-13.0-${VER}.tar.sha256`
2. **内核体积 `< 15 MiB`**：`stat -c%s target/LibreELEC-PS5.x86_64-13.0-${VER}.kernel`（须 `< 15728640`）
3. **`update.sh` 含 `ps5_update`**：`grep -c ps5_update ${BUILD}/image/system/usr/share/bootloader/update.sh`（须 `>= 2`）
4. **模块签名一致**：比对 `signing_key.x509` 的 **Serial Number** 与 `amdgpu.ko` / `moal.ko` 的 `sig_key` 与 `vermagic`（注意 `scripts/image` 日志打印的是 Subject Key Identifier，`modinfo` 的 `sig_key` 打印的是 **Serial Number**，两者数值格式不同但来自同一证书）：
   ```bash
   find ${BUILD}/build/linux-* -name signing_key.x509 -exec openssl x509 -inform DER -in {} -noout -text \; | grep -A1 "Serial Number"
   for m in amdgpu.ko moal.ko; do
     f=$(find ${BUILD}/image/system/usr/lib/kernel-overlays/base/lib/modules -name "$m" | head -n1)
     echo "--- $f ---"
     modinfo "$f" | grep -E 'vermagic|sig_key|signer'
   done
   ```

> **提示**：`.img.gz` 的文件 mtime 可能显示为当前 git commit 时间（由 `SOURCE_DATE_EPOCH` 决定），并非未更新，核对 `RELEASE` 与 `.sha256` 即可。

### 3.5 主机回归测试

```bash
bash tools/regress/fork/run-fork-tests.sh
```

- 上游 `run-fork-tests.sh` 对 `avtelemetry_test.cpp` 默认带 `-DAVTELEMETRY_NO_FFMPEG_TX`（不链接真实 `libavutil`）。若改动 `avtelemetry` FFT/音频代码，建议再取消该宏直接链接构建目录中的 `build/ffmpeg-9.1/libavutil/libavutil.so.61` 跑一遍真实 `av_tx` 验证。

---

## 四、安全刷机与远程更新指南

LibreELEC 默认 SSH 登录为 `root` / `libreelec`（若用户改过密码请向用户获取，**不要**将个人密码或公网 IP 写入仓库）。

### 4.1 原子直刷 `/flash/` 流程（仅需重启并启动 1 次 Linux）

适用场景：测试机快速部署、或从不含 `ps5_update()` 的旧版升级。前提是 `/flash` 可用空间充足（`/flash` 1024M，两份 `SYSTEM` 并存约需 `>= 420M` 可用空间）。

1. 将 `.tar` 与 `.initrd`（或独立 `.kernel`/`.initrd`/`.system` + `.md5`）上传至远端 `/storage/.update_direct/`。
2. **必须用 `nohup` 脱离 SSH 运行脚本并重定向到 `/tmp/flash.log`**（防止慢速 U 盘 `sync` 数分钟导致 SSH 超时后 `echo` 触发 `SIGPIPE` 中断流程）：
   ```sh
   #!/bin/sh
   set -eu
   # 1. 解包 target/{KERNEL,SYSTEM,KERNEL.md5,SYSTEM.md5} 并校验全部源 SHA256
   # 2. systemctl stop kodi || true && mount -o remount,rw /flash
   # 3. 复制为 /flash/{KERNEL,bzImage,initrd.img,SYSTEM,KERNEL.md5,SYSTEM.md5}.new
   # 4. sync 后逐一校验全部 /flash/*.new 的 SHA256；任一失败则删除 *.new 并中止
   # 5. 先原子替换 SYSTEM（若 FAT32 报错可保证旧内核完全未动）：
   #      mv -f /flash/SYSTEM.new /flash/SYSTEM
   #    再替换其余文件：
   #      mv -f /flash/KERNEL.new /flash/KERNEL
   #      mv -f /flash/bzImage.new /flash/bzImage
   #      mv -f /flash/initrd.img.new /flash/initrd.img
   #      mv -f /flash/KERNEL.md5.new /flash/KERNEL.md5
   #      mv -f /flash/SYSTEM.md5.new /flash/SYSTEM.md5
   # 6. 清理 /storage/.update_direct，sync，二次校验 /flash 正式文件 SHA256
   ```
3. 轮询日志确认输出 `ALL_VERIFIED_OK` 且 `grep -E 'Dirty|Writeback' /proc/meminfo` 为 `0 kB` 后，清理临时脚本与日志，再执行 `sync && nohup sh -c 'sleep 1 && reboot' >/dev/null 2>&1 </dev/null &`。
4. 提醒用户：PS5 重启会退回 PS5 系统，在 PS5 上启动 **1 次** Linux 即可进入新版。

### 4.2 弱网 / Tailscale 远程排查注意事项

- 若 Tailscale 直连路径出现大包丢包（可用 `ping -f -l 1200` / `500` / `100` 判断），TCP 吞吐可能降至数 KiB/s：
  - SSH 诊断命令尽量精简输出（使用 `tail -n 10~15`、`grep` 精确过滤，避免一次拉回几十 KB 日志超时）；
  - 不要尝试在丢包链路上硬推约 400 MiB 的镜像包，改让用户本地传到 `/storage/` 或提供高速 HTTP URL 在设备端 `curl`。
- 注意 WSL2 NAT 与 Windows Tailscale 网卡 MTU 差异（1500 vs 1280），排查时可同时对照 `tailscale status` 与原生 `ssh.exe`。

---

## 五、真机调试与常见故障排查手册

### 5.1 一键基础体检命令

```sh
uname -a
grep -E "^(VERSION|BUILD_ID)=" /etc/os-release
cat /proc/cmdline
grep -c ps5_update /usr/share/bootloader/update.sh || true
for c in /sys/class/drm/card*-*; do
  [ -f "$c/status" ] && echo "$(basename "$c"): $(cat "$c/status") $(cat "$c/enabled" 2>/dev/null) $(head -n1 "$c/modes" 2>/dev/null)"
done
dmesg | grep -iE "HDMI IC Type|hdmi:|HDR SB:|Dolby VSIF|ps5-hdmi-kick" | tail -n 25
```

### 5.2 关键内核参数速查

| 参数 | 默认值 | 说明 |
| :--- | :--- | :--- |
| `hdmi.verde_frl_4k60` | `1`（Y） | VERDE 4K60 默认优先走 FRL；设为 `0` 可强制回退 594 MHz TMDS |
| `hdmi.verde_frl` | `1`（Y） | VERDE FRL 总开关（4K100/120，以及 `verde_frl_4k60=1` 时的 4K60） |
| `hdmi.verde_extended_modes` | `1`（Y） | 解锁 VERDE 扩展 CTA 模式（23.976/24/25/30/50/100 Hz 及 1440p） |
| `hdmi.extended_modes` | `1` | 设为 `2` 可恢复 EDID 原生首选模式（取消默认首选 1080p60） |
| `hdmi.frl_4k60_8bit` | 随芯片 | 控制 4K60 8-bit FRL 计划 |
| `hdmi.audio_dynamic` | `1`（Y） | 动态音频寄存器配置（LPCM / AC-3 / E-AC-3 / DTS / HBR TrueHD / DTS-HD） |
| `hdmi.allm` / `hdmi.allm_avi` | `0` / `2` | 在默认 `cmdline.txt` 中设置 |
| `usbc_dp.enable` | `1` | 启用前置 USB-C DP Alt-Mode（`DP-2`） |
| `amdgpu.force_1080p=1` | 未设置 | **仅应急使用**：会把全部 4K 模式锁死，新版已默认首选 1080p60 通常不再需要 |

### 5.3 常见故障定位速查表

| 现象 | 首要检查点 | 常见根因与线索 |
| :--- | :--- | :--- |
| **开机黑屏** | `/flash/cmdline.txt`、`/storage/.kodi/userdata/hades-display-modes.txt`、`dmesg` `HDMI IC Type` | 1. 历史遗留 `hades-display-modes.txt` 锁死了 4K30/4K60（应重置为 `DESKTOP`）；<br>2. 旧版 `cmdline.txt` 残留 `hdmi.verde_frl_4k60=0`；<br>3. FLAVA3 冷启动检查 `ps5-hdmi-kick` 是否触发；<br>4. 检查 `card0-DP-1` 状态及当前模式。 |
| **杜比视界黑屏/偏色** | `dmesg` `Dolby VSIF` / `HDR SB:`、`kodi.log` `DVBridge:` | 1. FLAVA3 确认 `0x7203` 未并发发送 SDR DRM InfoFrame（`EOTF=0`）；<br>2. 检查是否被误判为被动 DP++ 压至 8-bit SDR；<br>3. 检查 `guisettings.xml` 中 native DV 开关。 |
| **HLG/HDR 暗淡或偏色** | `dmesg` `HDR SB:` 第 3 字节（EOTF）、`fmt=`、`bpc=`、`videoscreen.hadesdtmhdr` | `EOTF`：`00`=SDR，`02`=PQ (HDR10)，`03`=HLG；`fmt=0`=RGB，`fmt=2`=YCbCr 4:2:2。开启 HDR DTM 播 HLG 时 `HDR SB:` 必须为 `02` 并携带峰值亮度；4K50 应为 `fmt=2 bpc=12`。 |
| **4K60 播放明显顿挫** | `/sys/devices/system/clocksource/clocksource0/current_clocksource`、`grep hres /proc/timer_list`、`kodi.log` `DROP_BUFFER_LEVEL` / `DVBridge: last 10 s` | 检查 `hrtimer` 是否处于高精度模式（`hres_active: 1`），确认 Kodi 补丁 `0003` 与内核 `ps5_calibrate_tsc()` 未在重构中丢失。 |
| **1080i 画面色块/拉丝** | `kodi.log` 解码器创建与反交错日志 | 确认隔行 H.264 命中了 Kodi 补丁 `0004`（FFmpeg 软解 + `bwdif=1:-1:1`），而非 VCN 2.0 硬解。 |
| **音频无声 / TrueHD 不直通** | `dmesg` `audio config`、`kodi.log` `ActiveAE` / `m_streamTypes` | 正常 TrueHD/DTS-HD 直通应看到 `ch=8 rate=192000 non_pcm=1 hbr=1 ... ret=0`；检查 `card0-DP-2` 是否仍由 `hades-keep-outputs` 保留。 |
| **Kodi 闪退自动重启** | `journalctl -u kodi -n 30`、`/storage/.kodi/temp/kodi_crashlog_*.log` 底部 **`Thread 1`** | 记住 core dump 文件可能不会保留；用崩溃地址低 12 位（如 `0x...6c7`）在未 strip 的构建目录 `.so`（如 `build/ffmpeg-9.1/libavutil/libavutil.so.61`）里 `objdump -d` 匹配指令快速定位。 |
| **升级后仍是旧内核** | `uname -v`、`/etc/os-release` `BUILD_ID`、`/flash/KERNEL` vs `/flash/bzImage` 哈希 | 大概率从不含 `ps5_update()` 的旧版做了 `.tar` 升级，检查 `KERNEL` 与 `bzImage` 是否一致并同步刷新。 |

### 5.4 上游同步速查（`flhs0606/LibreELEC-Hades`）

1. 先打备份分支（如 `git branch backup/ps5-pre-fX.Y.Z feat/ps5`），`git fetch upstream`。
2. 审计 `OLD_BASE..upstream/main` 与 `OLD_BASE..feat/ps5` 的文件交集，并检查上游补丁内部是否触碰 PS5 补丁所改的同一函数（如 `amdgpu_dm_dvbridge_refused.c`、`WinSystemGbm.cpp`、`DVBridgeGLES.cpp`、`VAAPI.cpp`、`DVDVideoCodecFFmpeg.cpp`）。
3. 基于 `upstream/main` 新建同步分支，按顺序 cherry-pick PS5 提交栈；丢弃纯 `CUSTOM_VERSION` 变更，保持 `distributions/LibreELEC/options` 与上游一致。
4. 对照旧备份分支确认 `git diff <backup>..<new> -- projects/Generic/devices/PS5 scripts/ projects/Generic/filesystem/` 为空。
5. 若上游改动了 `ffmpeg` / `kodi` / `mesa` / `linux`，在 Docker 容器内逐包跑 `clean && unpack && build_mt`，确认 **0 reject** 并编译通过。
