# LibreELEC 多分支统一安装与 Windows 共存方案（Hades / Hades-F / CB1 / LineageOS PC / Debian）

本目录提供一套**跨平台双脚本解决方案**，支持在一台 `x86_64` 设备上按需自由安装 **1~3 个** LibreELEC 杜比视界分支（任意单选、多选、后期追加或移除），各分支 `/storage` 配置与数据库完全隔离；**Windows UEFI 共存脚本还支持可选集成 LineageOS 24.0 PC（Android 17 桌面版）与 Debian 13/12（完整 Linux 桌面/服务器）** 并与 LibreELEC / Windows 自由组合：

| 简称 | 上游仓库 / 来源 | 参考版本 | 特性说明 |
| :--- | :--- | :--- | :--- |
| `hades` | `hadesdevls/LibreELEC-Hades` | `v1.2.3` | 原版 Hades（Standard DV、HDR10+、3D、Secure Boot/Lockdown） |
| `flhs` | `flhs0606/LibreELEC-Hades` | `Hades-F1.1.2` | Hades-F 分支（针对 Intel/AMD DV Tunnel、4:2:0 10-bit 与 DCN 4.2 修补） |
| `cb1` | `CroqueMr/libreelec-CB1` | `R1.3.0` | LibreELEC × CB1（FEL、LLDV / Player-LED DV、HDR10+、蓝光原盘菜单） |
| `lineage` *(仅 Windows 端)* | `mateusseiboth/android_device_pc_x86_64` | `LineageOS 24.0` | Android 17 PC 桌面版（方案 A：文件夹安装于未加密 NTFS 分区，交互可选 `gapps`/`microg`，稀疏 ext4 `data.img`） |
| `debian` *(仅 Windows 端)* | 官方 `debian-installer` (`netboot/gtk`) | `Debian 13 (trixie)` *(默认)* / `12` | 完整 Debian GNU/Linux（无损预留连续未分配空间 + 清华/中科大镜像 preseed + 保护 UEFI 启动顺序 + 内置 `sudo le-switch`） |

---

## 一键安装命令（在线快速开始）

### Windows 10 / 11（管理员 PowerShell 一键运行）

右键开始菜单打开 **终端(管理员) / Windows PowerShell(管理员)**，整行复制执行（自动尝试 `gh-proxy.org` → `gh-proxy.com` → GitHub 直连，下载后自动保留 UTF-8 BOM 并进入交互向导；脚本内置 `-Mirror auto` 会继续自动测速择优下载固件与系统包）：

```powershell
$p="$env:TEMP\install-libreelec-win.ps1"; $u="https://github.com/zhang1yun1/LibreELEC-Hades/releases/download/multiboot-tools/install-libreelec-win.ps1"; rm $p -EA 0; curl.exe -fsSL --connect-timeout 10 "https://gh-proxy.org/$u" -o $p; if($LASTEXITCODE -ne 0 -or !(Test-Path $p)){curl.exe -fsSL "https://gh-proxy.com/$u" -o $p}; if($LASTEXITCODE -ne 0 -or !(Test-Path $p)){curl.exe -fsSL $u -o $p}; powershell -NoProfile -ExecutionPolicy Bypass -File $p
```

> 海外或已挂全局代理直连 GitHub 可用极简版：
> ```powershell
> curl.exe -fsSL "https://github.com/zhang1yun1/LibreELEC-Hades/releases/download/multiboot-tools/install-libreelec-win.ps1" -o "$env:TEMP\install-libreelec-win.ps1"; powershell -NoProfile -ExecutionPolicy Bypass -File "$env:TEMP\install-libreelec-win.ps1"
> ```

### Linux（Debian / Ubuntu / 飞牛 fnOS / 通用 Linux 一键运行）

下载到 `/tmp/install-libreelec.sh` 后以 `sudo bash` 启动交互式 3 合 1 安装向导（支持传 `--mode native|disk|host` 等参数）：

```bash
u="https://github.com/zhang1yun1/LibreELEC-Hades/releases/download/multiboot-tools/install-libreelec.sh" && (curl -fsSL --connect-timeout 10 "https://gh-proxy.org/$u" -o /tmp/install-libreelec.sh || curl -fsSL --connect-timeout 10 "https://gh-proxy.com/$u" -o /tmp/install-libreelec.sh || curl -fsSL "$u" -o /tmp/install-libreelec.sh) && sudo bash /tmp/install-libreelec.sh
```

> 若在飞牛 / Debian 终端中遇到较旧本地文件可加 `bash /tmp/install-libreelec.sh --help` 查看全部子命令参数。

---

## 脚本总览与适用场景

| 脚本 | 运行平台 | 包含模式 / 能力 | 各自独立内核？ |
| :--- | :--- | :--- | :--- |
| **`install-libreelec.sh`** | Linux（Debian / Ubuntu / 飞牛 fnOS / 通用 Linux） | **三合一交互/命令行向导**：<br>① **模式 1 (`native`)**：无 Docker 原生 systemd 运行，支持直接用官方 `.tar` 并按分支切换 `.deb` 内核或飞牛无损驱动模块<br>② **模式 2 (`disk`)**：专用多启动 U 盘 / 移动固态 / `.img` 制作<br>③ **模式 3 (`host`)**：现有 Linux GRUB2 免分区多启动共存 | 模式 2/3 **100% 原生成对启动**；模式 1 支持按分支切换对应 `-dv` / `-hades-dv` / `-cb1-dv` 宿主机内核或飞牛模块 |
| **`install-libreelec-win.ps1`**<br>`le-switch.ps1` | Windows 10 / 11（UEFI + GPT） | 无损缩小指定 NTFS 分区，创建 `LE_BOOT`(FAT32) + `LE_STORAGE`(首启自动 ext4)，注册独立 UEFI GRUB 菜单与 Windows 共存 | **100% 原生成对启动** |

> 历史名称 [install-multiboot-disk.sh](file:///home/aguan/LibreELEC/LibreELEC-Hades/docker-hades/multiboot/install-multiboot-disk.sh) 与 [install-multiboot-host.sh](file:///home/aguan/LibreELEC/LibreELEC-Hades/docker-hades/multiboot/install-multiboot-host.sh) 已保留为转发包装脚本，分别调用 `install-libreelec.sh --mode disk` 与 `--mode host`。

---

## 一、Linux 统一安装脚本：`install-libreelec.sh`

直接运行将进入**交互式向导**（依次选择模式 1/2/3 与需要安装的 1~3 个版本）：

```bash
chmod +x ./docker-hades/multiboot/install-libreelec.sh
sudo ./docker-hades/multiboot/install-libreelec.sh
```

### 1. 模式 1（`--mode native`）：Debian / Ubuntu / 飞牛无 Docker 原生版

可直接提取任意官方 `.tar` 中的用户态并动态注入容器化/命名空间兼容层，配合 `kodi-dv switch` 联动切换对应分支的宿主机内核（`-dv` / `-hades-dv` / `-cb1-dv`）或飞牛无损核显模块：

```bash
# 只装 CB1 与 Hades-F，且把 CB1 设为默认
sudo ./install-libreelec.sh --mode native --variants flhs,cb1 --default cb1

# 飞牛 FnOS 上只装 1 个版本（无损核显注入）
sudo ./install-libreelec.sh --mode native --variants cb1 --fnos-dv

# 后期增量追加原版 hades
sudo ./install-libreelec.sh --mode native --update --variants hades

# 日常管理与按分支切换（自动识别是否需要切内核/飞牛模块）
kodi-dv list
sudo kodi-dv switch cb1
sudo kodi-dv switch flhs
```

> **关于原版 `hadesdevls` 宿主机内核**：可在 GitHub Actions 手动运行 workflow 并勾选 `build_upstream_hades_kernel` 自动编出 `linux-image-7.3.4-hades-dv_*.deb`，或用 `--offline <dir>` 提供；`cb1` 默认自动读取 [zhang1yun1/libreelec-x86-DV](https://github.com/zhang1yun1/libreelec-x86-DV) 的预编译内核与 `fnos-*-dv-modules.tar.gz`。

### 2. 模式 2（`--mode disk`）：专用多启动 U 盘 / 硬盘 / 镜像（内置深色影院风图形菜单）

```bash
# 全新制作（例如先只装 1 个 cb1，或装 hades,cb1，或全部 3 个）
sudo ./install-libreelec.sh --mode disk --device /dev/sdX --variants cb1
sudo ./install-libreelec.sh --mode disk --device /dev/sdX --variants hades,flhs,cb1 --default cb1

# 固定默认版本（关闭自动记住上次选择）
sudo ./install-libreelec.sh --mode disk --device /dev/sdX --variants hades,cb1 --default hades --fixed-default

# 直接修改已有启动盘的默认启动系统
sudo ./install-libreelec.sh --mode disk --set-default cb1 --device /dev/sdX

# 生成镜像文件再用 Rufus / Etcher 写盘
sudo ./install-libreelec.sh --mode disk --image ./le-multiboot.img --offline-dir ./tars

# 后期无损追加或单独更新某个分支（LE_STORAGE 数据不丢失）
sudo ./install-libreelec.sh --mode disk --update --device /dev/sdX --variants hades

# 从启动盘移除某个分支
sudo ./install-libreelec.sh --mode disk --remove-variant flhs --device /dev/sdX
```

进入 LibreELEC 后可 SSH 免键盘切换：
```sh
sh /flash/le-switch.sh <hades|flhs|cb1>             # 下次单次切换并重启
sh /flash/le-switch.sh <hades|flhs|cb1> --default   # 永久更改默认启动系统并重启
```

### 3. 模式 3（`--mode host`）：现有 Debian / Ubuntu / 飞牛 GRUB2 共存

```bash
# 免分区安装到宿主机 /var/lib/le-multiboot，并显示 GRUB 菜单
sudo ./install-libreelec.sh --mode host --variants hades,cb1 --show-menu

# 增量追加或单版本升级
sudo ./install-libreelec.sh --mode host --update --variants flhs

# 宿主机一键单次重启切入指定版本 / 恢复默认回宿主机
le-switch status
sudo le-switch cb1
sudo le-switch host

# LibreELEC 内 SSH 互切或回到宿主机
sh /flash/var/lib/le-multiboot/le-switch.sh host

# 卸载 GRUB 菜单与命令（默认保留 /storage；加 --purge 全清）
sudo ./install-libreelec.sh --mode host --uninstall
```

> **通用预演参数 `--dry-run`**：三种模式均可加 `--dry-run`（非 `root` 即可执行）提前校验离线包、分区兼容性与生成的 `grub.cfg`。

---

## 二、Windows UEFI 共存脚本：`install-libreelec-win.ps1`

**前提条件**：Windows 10/11 **UEFI + GPT** 启动；建议提前**暂停 BitLocker**，并在安装后关闭主板 **BIOS Secure Boot**（否则无法引导独立 `grubx64.efi` 及 `flhs`/`cb1`/`lineage` 内核）。脚本默认 `-Mirror auto` 与 `-Threads 8`，会在多个 `gh-proxy` 节点与 GitHub 直连之间自动测速择优，并自动拉取便携 `aria2c.exe` 对系统包启用 **8 线程分段并发加速与断点续传**（失败时自动回退单线程 `curl`，传 `-Threads 1` 可禁用多线程）；启动菜单内置深色影院风图形主题与图标。

若勾选 **`lineage`（LineageOS 24.0 PC）**：
- **可自由组合**：支持 `0~3 个 LibreELEC + 0~1 个 LineageOS PC + 0~1 个 Debian`（如纯安装 `lineage`/`debian`，不会创建多余的 `LE_STORAGE` 分区，仅需 1 GB `LE_BOOT`）。
- **文件夹直装在 NTFS 分区**：因 `system.img` 约 5 GB、`data.img` 可选 `8~128 GB`（采用预制稀疏 ext4 模板，在 NTFS 上按实际使用量动态占空间），不能放在 FAT32 上，脚本会自动校验目标 NTFS 分区未开启 **BitLocker**，并在安装至系统盘时提示关闭 **Windows 快速启动（Fast Startup）**，若检测到双显卡含 **NVIDIA** 独显还会自动默认附加 `nouveau.modeset=0`（同时启动页内含 `More Options` 安全图形 / ADB 调试子菜单）。
- **下载与本地包**：默认交互二选一（`gapps` 或 `microg`）并支持断点续传在线 OTA 更新包，亦可通过 `-LineagePackage <path.iso|path.tar>` 或 `-OfflineDir` 导入本地包；后期通过 `-Update -Variants lineage` 升级时会自动保留 `data.img` 中的全部 Android 应用与数据。

若勾选 **`debian`（Debian 13 `trixie` 默认 / Debian 12 `bookworm`）**：
- **纯在线官方图形安装器 + 自动无线网卡固件注入**：从选定镜像站（默认清华 `mirrors.tuna.tsinghua.edu.cn`，可选中科大 / 官方源）下载并校验 `netboot/gtk` `linux`、`initrd.gz`，同时根据本机 PnP 网卡硬件自动从 `non-free-firmware` 下载官方固件包（覆盖 MediaTek `mt7921e`/`mt7925e`、Intel `iwlwifi`、Realtek `rtw88`/`rtw89`、Qualcomm `ath11k`/`ath12k`、Broadcom）打包为 `LE_BOOT\debian-installer\firmware.cpio.gz`，装机过程免网线即可直接连接 WiFi（亦支持 `-DebianFirmware all|none|<包名>` 自定义）。
- **末尾连续未分配空间保护**：安装前从 NTFS 分区末尾额外腾出指定大小（默认 32 GB，最小 12 GB）的**未分配空闲空间**；重启进 Debian 安装界面后，在分区步骤选 **『向导 - 使用最大的连续空闲空间』** 即可自动落盘而不触碰 Windows 与 LibreELEC。
- **Preseed 自动护航**：内置 `preseed.cpio.gz` 预配置国内镜像源、`non-free-firmware` 软件源与硬件固件，并设置 `grub-installer/update-nvram=false` 保护 UEFI 启动顺序始终留在 MultiBoot 菜单；装机完成重启后选 `Debian` 即直接进系统，且系统内已预装 `/usr/local/bin/le-switch`（可用 `sudo le-switch <windows|cb1|lineage|status>` 切换回其他系统）。

以**管理员身份**打开 PowerShell 运行（首次安装支持交互选择系统组合、`LE_BOOT`/`LE_STORAGE`/Debian 预留大小、默认启动系统/记住上次选择；已安装时再次直接运行会自动弹出管理菜单）：

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
.\install-libreelec-win.ps1
```

命令行示例：

```powershell
# 预演查看计划与生成的 grub.cfg（不修改磁盘或启动项）
.\install-libreelec-win.ps1 -DryRun -Variants cb1,lineage,debian

# 安装 CB1 + LineageOS PC (microG) + Debian 13 (trixie, 预留 32 GB 未分配空间)
.\install-libreelec-win.ps1 -Variants cb1,lineage,debian -LineageFlavor microg -LineageDrive D -DebianSizeGB 32 -SourceDrive D

# 仅安装 Debian 13（不创建 LE_STORAGE，仅划 1 GB LE_BOOT + 32 GB 未分配空间）
.\install-libreelec-win.ps1 -Variants debian -DebianSuite trixie -DebianSizeGB 32 -SourceDrive D

# 随时修改默认启动系统（windows / hades / flhs / cb1 / lineage / debian），或升级刷新图形引导页
.\install-libreelec-win.ps1 -SetDefault debian
.\install-libreelec-win.ps1 -RefreshBootloader -RememberLast

# 为已安装的 Windows 共存环境后期追加或刷新 Debian 安装器 / LibreELEC / LineageOS
.\install-libreelec-win.ps1 -Update -Variants debian
.\install-libreelec-win.ps1 -Update -Variants lineage

# Windows 下快捷切换（单次重启生效 / -Default 永久设为默认）
C:\ProgramData\LibreELEC-MultiBoot\le-switch.ps1 status
C:\ProgramData\LibreELEC-MultiBoot\le-switch.ps1 cb1
C:\ProgramData\LibreELEC-MultiBoot\le-switch.ps1 lineage
C:\ProgramData\LibreELEC-MultiBoot\le-switch.ps1 debian
C:\ProgramData\LibreELEC-MultiBoot\le-switch.ps1 windows -Default -NoReboot
```

进入任意 LibreELEC 或 Debian 后同样可以免键盘切回 Windows / 其他系统或永久改默认启动项：

```sh
# LibreELEC 内:
sh /flash/le-switch.sh windows
sh /flash/le-switch.sh debian
sh /flash/le-switch.sh cb1 --default

# Debian 内:
sudo le-switch status
sudo le-switch windows
sudo le-switch cb1 --default
```

**干净卸载（恢复纯 Windows 引导）**：

```powershell
# 仅移除 UEFI 启动项与 ESP 中的 \EFI\libreelec\
.\install-libreelec-win.ps1 -Uninstall

# 同时删除 LE_BOOT 与 LE_STORAGE 分区（并交互询问是否清理 LineageOS 文件夹；Debian 独立 Linux 分区需在磁盘管理中按需手动删除）
.\install-libreelec-win.ps1 -Uninstall -PurgePartitions
```
