# LibreELEC Hades 杜比视界 — Debian / Ubuntu 无 Docker 原生安装版（方案 A）

适用于不想运行 Docker、希望在 **Debian 11/12/13、Ubuntu 20.04/22.04/24.04+**（以及飞牛 FnOS）上直接运行 Kodi Hades 的场景。  
方案通过 Linux 内核原生的 `squashfs + overlayfs + unshare` 隔离运行上游 `SYSTEM` 用户态（避免与宿主机 glibc / FFmpeg / Python 冲突，且零性能损失），配合 `systemd` 管理开机自启与显示管理器冲突。

## 一、在线一键安装

使用 GitHub 国内加速前缀（默认 `https://gh-proxy.com`）：

```bash
curl -fsSL https://gh-proxy.com/https://github.com/zhang1yun1/LibreELEC-Hades/releases/download/native-hades-dv/install-hades-dv.sh | sudo bash
```

直连 GitHub 或指定安全试引导内核（仅下一次重启试引导 `-dv` 内核，异常断电重启自动回退原内核，远程主机推荐）：

```bash
curl -fsSL https://github.com/zhang1yun1/LibreELEC-Hades/releases/download/native-hades-dv/install-hades-dv.sh | sudo bash -s -- --mirror direct --safe-boot
```

常用安装参数：
- `--full-kernel`：安装独立 `-dv` 定制内核并设为默认（Debian / Ubuntu 默认）
- `--safe-boot`：仅下一次单次试引导 `-dv` 内核
- `--fnos-dv`：飞牛 FnOS 无损注入模式（检测到 `/usr/trim` 时默认）
- `--no-kernel`：仅安装 Kodi 用户态，不改动宿主机内核
- `--storage <目录>`：自定义持久化 `/storage` 目录（默认 `/var/lib/libreelec-hades`）
- `--media <宿主机:Kodi路径>`：额外挂载媒体目录（如 `--media /mnt/nas:/media/nas`）
- `--no-start`：安装并启用自启，暂不立即启动

安装完成后执行 `sudo reboot` 进入杜比视界内核，开机即可自动启动 Kodi。

## 二、离线安装

从 Release [`native-hades-dv`](https://github.com/zhang1yun1/LibreELEC-Hades/releases/tag/native-hades-dv) 下载完整离线包 `libreelec-hades-dv-offline-<版本>-x86_64.tar`：

```bash
tar -xf libreelec-hades-dv-offline-*-x86_64.tar
cd libreelec-hades-dv-offline-*-x86_64
sudo ./install.sh
sudo reboot
```

## 三、日常管理命令 (`kodi-dv`)

```bash
kodi-dv status                      # 查看服务、Hades 版本、内核与 DV 驱动状态
sudo kodi-dv start | stop | restart # 启动 / 停止 / 重启 Kodi（停止时自动恢复之前暂停的桌面管理器）
sudo kodi-dv enable | disable       # 开启 / 关闭开机自启
kodi-dv logs                        # 实时查看运行日志

# 媒体目录管理
kodi-dv mount-list
sudo kodi-dv mount-add /mnt/movies /media/movies
sudo kodi-dv restart

# 更新用户态 / 内核
sudo kodi-dv update                 # 在线更新用户态
sudo kodi-dv update --all           # 在线更新用户态 + 定制内核
sudo kodi-dv update --offline /path/to/libreelec-hades-dv-offline-*.tar

# 内核切换与彻底卸载
sudo kodi-dv kernel-switch-orig     # 保留 -dv 内核但切回原系统内核
sudo kodi-dv kernel-restore         # 卸载 -dv 内核/驱动并恢复纯净原系统内核
sudo kodi-dv uninstall              # 卸载原生版（保留 /var/lib/libreelec-hades 配置数据）
sudo kodi-dv uninstall --purge --restore-kernel  # 彻底删除数据并恢复原系统内核
```
