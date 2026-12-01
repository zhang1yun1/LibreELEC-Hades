# LibreELEC 多分支统一安装与 Windows 共存方案（Hades / Hades-F / CB1）

本目录提供一套**跨平台双脚本解决方案**，支持在一台 `x86_64` 设备上按需自由安装 **1~3 个** LibreELEC 杜比视界分支（任意单选、多选、后期追加或移除），各分支 `/storage` 配置与数据库完全隔离：

| 简称 | 上游仓库 | 参考版本 | 特性说明 |
| :--- | :--- | :--- | :--- |
| `hades` | `hadesdevls/LibreELEC-Hades` | `v1.2.3` | 原版 Hades（Standard DV、HDR10+、3D、Secure Boot/Lockdown） |
| `flhs` | `flhs0606/LibreELEC-Hades` | `Hades-F1.1.2` | Hades-F 分支（针对 Intel/AMD DV Tunnel、4:2:0 10-bit 与 DCN 4.2 修补） |
| `cb1` | `CroqueMr/libreelec-CB1` | `R1.3.0` | LibreELEC × CB1（FEL、LLDV / Player-LED DV、HDR10+、蓝光原盘菜单） |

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

### 2. 模式 2（`--mode disk`）：专用多启动 U 盘 / 硬盘 / 镜像

```bash
# 全新制作（例如先只装 1 个 cb1，或装 hades,cb1，或全部 3 个）
sudo ./install-libreelec.sh --mode disk --device /dev/sdX --variants cb1
sudo ./install-libreelec.sh --mode disk --device /dev/sdX --variants hades,flhs,cb1

# 生成镜像文件再用 Rufus / Etcher 写盘
sudo ./install-libreelec.sh --mode disk --image ./le-multiboot.img --offline-dir ./tars

# 后期无损追加或单独更新某个分支（LE_STORAGE 数据不丢失）
sudo ./install-libreelec.sh --mode disk --update --device /dev/sdX --variants hades

# 从启动盘移除某个分支
sudo ./install-libreelec.sh --mode disk --remove-variant flhs --device /dev/sdX
```

进入 LibreELEC 后可 SSH 免键盘切换：`sh /flash/le-switch.sh <hades|flhs|cb1>`。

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

**前提条件**：Windows 10/11 **UEFI + GPT** 启动；建议提前**暂停 BitLocker**，并在安装后关闭主板 **BIOS Secure Boot**（否则无法引导独立 `grubx64.efi` 及 `flhs`/`cb1` 内核）。

以**管理员身份**打开 PowerShell 运行（交互选择 1~3 个版本与要压缩的盘符）：

```powershell
Set-ExecutionPolicy -Scope Process Bypass -Force
.\install-libreelec-win.ps1
```

命令行示例：

```powershell
# 预演查看计划与生成的 grub.cfg（不修改磁盘或启动项）
.\install-libreelec-win.ps1 -DryRun -Variants cb1,hades -OfflineDir C:\tars

# 从 D 盘末尾无损缩小 20 GB (4 GB LE_BOOT + 16 GB LE_STORAGE)，仅安装 CB1 与 Hades
.\install-libreelec-win.ps1 -Variants cb1,hades -SourceDrive D -BootSizeGB 4 -StorageSizeGB 16

# 后期增量追加或单独升级某分支
.\install-libreelec-win.ps1 -Update -Variants flhs

# Windows 下快捷切换下次重启进入指定分支（无需键盘选菜单）
C:\ProgramData\LibreELEC-MultiBoot\le-switch.ps1 status
C:\ProgramData\LibreELEC-MultiBoot\le-switch.ps1 cb1
```

进入任意 LibreELEC 后同样可以 SSH 切回 Windows 或切到另一分支：

```sh
sh /flash/le-switch.sh windows
sh /flash/le-switch.sh hades
```

**干净卸载（恢复纯 Windows 引导）**：

```powershell
# 仅移除 UEFI 启动项与 ESP 中的 \EFI\libreelec\
.\install-libreelec-win.ps1 -Uninstall

# 同时删除 LE_BOOT 与 LE_STORAGE 分区（之后可在磁盘管理中右键扩展回原盘）
.\install-libreelec-win.ps1 -Uninstall -PurgePartitions
```
