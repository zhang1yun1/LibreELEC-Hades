# LibreELEC Hades x86_64 Dolby Vision & HDR10+ Docker 镜像

基于 [LibreELEC-Hades](https://github.com/hadesdevls/LibreELEC-Hades)（1.0 RC8 定制增强版）构建的容器化 LibreELEC 用户态与宿主机内核/驱动镜像，专为 **飞牛 FnOS**、**iStoreOS（x86_64）** 及 **Debian / Ubuntu** 等 x86_64 NAS 与 HTPC 宿主系统设计。无需重装宿主机，即可通过 Docker 容器实现 **GBM 无桌面独占显示直通 + 硬件解码 + ALSA 次世代源码直通 + 原生 HDMI 杜比视界（Dolby Vision）与 HDR10+ 输出**。

---

## 核心特性

- **原生 HDMI 杜比视界（TV-Led / Standard）**：完整支持 **Profile 5、Profile 7（FEL 双层完整增强层与 MEL）、Profile 8.1**，逐帧重构画面并注入动态 RPU 元数据；同时支持 **LLDV（低延迟杜比视界）** 与老款电视的 **HDMI 1.4b 杜比信令**。
- **原生 HDR10+ 与跨格式动态映射**：支持逐帧发送 HDR10+ 动态元数据，并支持 **Dolby Vision ↔ HDR10+ / HDR10** 互转映射（兼容投影仪与仅支持单一 HDR 格式的显示设备）。
- **蓝光原盘完整体验**：内置开箱即用的 **BD-J（Blu-ray Java）蓝光菜单服务**（无需额外配置 Java 环境）以及 **3D 蓝光（H.264 MVC）帧封装输出**。
- **广泛的硬件兼容性**：支持 Intel 核显（9 代酷睿 / UHD 6xx 及以上，包括 N100 / Core Ultra）、AMD 核显与独显（RX 400/500、Vega、RX 5000–9000 及 Ryzen 集显）。

---

## 镜像标签（Tags）说明

| 标签 | 说明 |
| :--- | :--- |
| `aguan/libreelec-hades-dv:latest` | LibreELEC 13 用户态镜像（Hades 1.0 RC8 定制增强版，内置 Intel / AMD 显卡驱动自动识别与 BD-J 蓝光菜单支持） |
| `aguan/libreelec-hades-dv:hades-1.0-rc8-8ed4131` | 同 `latest`（固定版本归档标签） |
| `aguan/libreelec-hades-dv:kernel` | **宿主机杜比视界驱动/内核一键切换工具**（支持 **飞牛 / iStoreOS 原生内核无损注入** / **`7.3.1-dv` 独立完整内核** / **纯净原厂内核** 一键切换） |
| `aguan/libreelec-hades-dv:kernel-7.3.1-dv` | 同 `kernel`（固定内核版本归档标签） |

---

## 第一步：宿主机杜比视界内核与驱动配置（支持三大模式自由切换）

由于 Docker 容器与宿主机共享内核及 DRM 显示驱动，开启 **HDMI 杜比视界隧道直通（DV Bridge）与次时代音频源码透传**前，请先在宿主机拉取内核管理工具：

```bash
docker pull aguan/libreelec-hades-dv:kernel
```

根据你的宿主系统与需求，在以下**三种模式**之间随时一键切换（切换后执行 `reboot` 重启宿主机生效）：

### 【模式 1】飞牛 FnOS 原生内核无损注入模式（飞牛系统默认推荐）

在飞牛 FnOS 宿主机上直接运行默认命令（或显式添加 `--fnos-dv`）：

```bash
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel
# 或显式指定（从 7.3.1-dv 切回飞牛原生内核时同样适用）：
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --fnos-dv
```

- **不替换飞牛官方内核**：自动识别宿主机当前运行的飞牛内核版本（`uname -r`），优先匹配镜像内置驱动包或宿主机本地缓存（`/var/cache/kodi-dv/`），若为其他已适配内核版本则自动从 GitHub Releases（`fnos-dv-modules`）按需下载并经 SHA256 与 `vermagic` 校验后，向 `/lib/modules/<当前内核>/updates/dv/` 无损注入打好杜比视界补丁的 `i915`（Intel）与 `amdgpu`（AMD）显卡驱动模块。
- **100% 保留飞牛全部原生特性**：飞牛专属 VFS 文件权限（`trim_acl`）、内核级回收站（`trim_trashbin`）、ZFS 存储池、KVM/VFIO 虚拟机直通、网卡与主板温控传感器均不受任何影响。
- **按需下载与加速 / 代理 / 离线支持**：
  ```bash
  # 内地网络默认自动使用 https://gh-proxy.com/ 加速前缀访问 GitHub（失败会自动回退直连 GitHub）：
  # 例如自动拼接为 https://gh-proxy.com/https://github.com/.../fnos-<kver>-dv-modules.tar.gz

  # 如需更换其他加速前缀、禁用加速直接直连，或显式使用 HTTP/SOCKS5 代理：
  docker run --rm --privileged -v /:/host -e FNOS_GH_MIRROR=https://你的GitHub加速前缀 aguan/libreelec-hades-dv:kernel
  docker run --rm --privileged -v /:/host -e FNOS_GH_MIRROR=direct aguan/libreelec-hades-dv:kernel
  docker run --rm --privileged -v /:/host -e HTTPS_PROXY=http://代理IP:端口 aguan/libreelec-hades-dv:kernel

  # 常见进阶参数：
  #   --kver <版本>     手动指定目标飞牛内核（默认自动按 uname -r 识别）
  #   --refresh         忽略 /var/cache/kodi-dv 本地缓存重新拉取
  #   --no-download     纯离线模式（仅使用镜像内置或 /var/cache/kodi-dv、/out 下离线包）
  #   --fallback-full   当前飞牛内核暂无无损包时，自动改用模式 2（7.3.1-dv 完整内核）
  ```
- *(注：若在 iStoreOS x86_64 上执行默认命令，工具会自动执行下方的 **iStoreOS 无损注入**；在普通 Debian / Ubuntu 上则会自动安装 `7.3.1-dv` 完整内核；飞牛系统若当前内核暂未发布预编译驱动包，会给出明确提示并引导使用 `--safe-boot` / `--full-kernel`。)*

### 【iStoreOS 模式】iStoreOS (x86_64) 原生内核无损注入模式（iStoreOS 默认）

在 x86_64 架构的 iStoreOS 宿主机上直接运行默认命令（或显式添加 `--istoreos-dv`）：

```bash
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel
# 或显式指定：
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --istoreos-dv
```

- **无损开机挂载覆盖，100% 保留 `/rom` 原厂固件**：不篡改飞牛/iStoreOS 只读固件与引导区，自动识别 `uname -r`（当前已内置 `6.6.144` / `6.12.112`），将定制 `i915.ko` / `amdgpu.ko` 存入 `/lib/modules/<内核>/kodi-dv/`，并安装 `/etc/init.d/z_kodi_dv`（`START=09` / `/etc/rc.d/S09z_kodi_dv`），在开机加载显卡驱动之前自动只读 bind-mount 替换目标模块，执行 `reboot` 重启即生效。
- **自动补全 HDMI 音频源码驱动**：检测若系统未安装 `kmod-sound-hda-intel` 与 `kmod-sound-hda-codec-hdmi`，尝试通过宿主机 `apk` / `opkg` 自动安装。
- **支持按需下载、加速前缀、缓存与一键卸载还原**：同样支持 `--kver`、`--refresh`、`--no-download`、`FNOS_GH_MIRROR`，随时可通过 `--restore` 移除启动项与 `kodi-dv` 模块恢复原厂。
- **磁盘空间提示**：若 iStoreOS 默认 `/overlay` 剩余空间较小（不足 3 GiB），建议先在系统设置中将 Docker 数据目录（`data_root`）挂载到大容量分区，再拉取 `aguan/libreelec-hades-dv:latest` 运行 Kodi。

### 【模式 2】独立 `7.3.1-dv` 完整内核模式（Hades 完整特性内核 / Debian & Ubuntu 默认）

如需体验基于 Linux `7.3.1` 的完整 Hades 内核特性（含完整 HDR10+ 动态包、3D MVC 帧封装及全系列新显卡支持），可使用 `--full-kernel`（或 `--7.3.1-dv`）：

```bash
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --full-kernel
# 或使用版本别名：
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --7.3.1-dv
```

- **安全保留原系统内核**：安装并默认引导 `linux-image-7.3.1-dv`（已集成 KVM/VFIO、Bcache、主板传感器 `nct6775`/`it87`、万兆网卡及 HBA 阵列卡驱动），原系统内核保留在 `/boot` 中不删除。
- **安全试引导模式（`--safe-boot`，推荐远程/无键盘 NAS 首次使用）**：仅将**下一次重启（单次）**设为 `7.3.1-dv`，若新内核不兼容，强制重启一次机器即自动回退原系统内核：
  ```bash
  docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --safe-boot
  ```

### 【模式 3】纯净原系统内核模式（一键卸载还原原厂状态）

无论当前处于模式 1 还是模式 2，随时执行以下命令即可移除所有杜比视界注入模块与独立定制内核，**100% 恢复原厂状态**：

```bash
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --restore
```

### 其他实用查询与辅助命令

```bash
# 查看宿主机当前所处模式、内核版本与驱动注入状态
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --status

# 保留定制内核不卸载，仅将 GRUB 默认启动项切回原系统内核
docker run --rm --privileged -v /:/host aguan/libreelec-hades-dv:kernel --switch-orig

# 仅提取 .deb 安装包与飞牛驱动模块压缩包到当前目录
docker run --rm -v $(pwd):/out aguan/libreelec-hades-dv:kernel --extract
```

---

## 第二步：启动 Kodi Hades-DV 容器（Docker Compose）

在宿主机新建目录（例如 `/opt/kodi-hades`），创建 `docker-compose.yml`：

```yaml
services:
  kodi-hades-dv:
    image: aguan/libreelec-hades-dv:latest
    container_name: kodi-hades-dv
    restart: unless-stopped
    privileged: true
    network_mode: host
    ipc: host
    environment:
      # 默认 auto 自动识别 Intel (iHD) 与 AMD (radeonsi) 显卡
      # 如为 Intel 7 代及更早核显，可手动改为 i965
      - LIBVA_DRIVER_NAME=auto
    volumes:
      # 硬件直通（显卡 DRM、声卡 ALSA、输入设备与热插拔监听）
      - /dev:/dev
      # 飞牛 / Debian / Ubuntu 保留下面 /run/udev 与只读 /sys；
      # 若在 iStoreOS 等无 udevd 宿主机使用 2.4G/USB 遥控器，请删去 /run/udev 行并将 /sys 改为可写 (- /sys:/sys)
      - /run/udev:/run/udev:ro
      - /sys:/sys:ro
      # 持久化保存 Kodi 配置、插件、字幕与海报墙数据库
      - ./kodi_storage:/storage
      # 按需挂载宿主机本地影视目录（只读保护，0 损耗原生读取）
      - /mnt:/var/media/mnt:ro
      - /media:/var/media/media:ro
```

启动容器：

```bash
docker compose up -d
```

> **提示**：若宿主机安装了图形桌面环境（GDM / LightDM / SDDM），需先关闭桌面管理器以释放 DRM 显卡独占锁：
> ```bash
> systemctl disable --now gdm3 lightdm sddm
> systemctl set-default multi-user.target
> ```

---

## Debian / Ubuntu 无 Docker 原生安装版（方案 A）

若不想在 Debian / Ubuntu（或飞牛 FnOS）上运行 Docker，可使用 GitHub Release [`native-hades-dv`](https://github.com/zhang1yun1/LibreELEC-Hades/releases/tag/native-hades-dv) 提供的无 Docker 原生安装包（基于内核原生 `squashfs + overlayfs + unshare` 零损耗运行 + `systemd` 服务管理）：

```bash
# 在线一键安装（默认通过 gh-proxy.com 加速，远程机器可加 -s -- --safe-boot）
curl -fsSL https://gh-proxy.com/https://github.com/zhang1yun1/LibreELEC-Hades/releases/download/native-hades-dv/install-hades-dv.sh | sudo bash

# 重启进入杜比视界内核后自动启动 Kodi
sudo reboot
```

- **离线安装**：下载 Release 中的 `libreelec-hades-dv-offline-*-x86_64.tar`，解压后执行 `sudo ./install.sh`。
- **常用管理**：`kodi-dv status`、`sudo kodi-dv mount-add <宿主机媒体目录>`、`sudo kodi-dv update`、`sudo kodi-dv uninstall`。详见仓库 [docker-hades/native/README.md](https://github.com/zhang1yun1/LibreELEC-Hades/blob/main/docker-hades/native/README.md)。

---

## 常用维护与验证命令

```bash
# 查看 Kodi 实时运行日志
tail -f ./kodi_storage/.kodi/temp/kodi.log

# 验证杜比视界内核通道识别状态
grep -iE "Dolby Vision|DVBridge|dv_property" ./kodi_storage/.kodi/temp/kodi.log

# 拉取新版镜像并重启容器（保留全部配置与媒体库）
docker compose pull && docker compose up -d

# 停止容器（立即释放电视 HDMI 与声卡独占）
docker compose down
```

---

## 致谢与声明

- 上游内核与媒体中心杜比视界 / HDR10+ 实现基于 [hadesdevls/LibreELEC-Hades](https://github.com/hadesdevls/LibreELEC-Hades)。
- 本镜像为非官方社区打包构建，与 Team LibreELEC、Team Kodi / XBMC Foundation、Dolby Laboratories 及 HDR10+ Technologies 无关联。
