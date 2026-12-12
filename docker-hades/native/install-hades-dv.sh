#!/usr/bin/env bash
set -euo pipefail

# LibreELEC Hades Dolby Vision - Debian / Ubuntu 无 Docker 原生一键安装器 (方案 A)
# 支持在线一键安装 (curl ... | sudo bash) 与离线包安装 (sudo ./install.sh)

DEFAULT_GH_MIRROR="https://gh-proxy.com"
DEFAULT_GITHUB_REPO="zhang1yun1/LibreELEC-Hades"

OFFLINE_REF=""
NO_KERNEL=0
KERNEL_MODE="auto"
STORAGE_DIR="/var/lib/libreelec-hades"
CUSTOM_STORAGE=0
EXTRA_MEDIA=()
GH_MIRROR="${FNOS_GH_MIRROR:-$DEFAULT_GH_MIRROR}"
CUSTOM_MIRROR=0
GITHUB_REPO="${HADES_GH_REPO:-$DEFAULT_GITHUB_REPO}"
NO_START=0
INSTALL_DIR="/opt/libreelec-hades"
CONFIG_FILE="/etc/libreelec-hades/config.env"
SERVICE_FILE="/etc/systemd/system/libreelec-hades.service"

usage() {
    cat << 'EOF'
LibreELEC Hades (无 Docker 原生版) 一键安装脚本

用法:
  curl -fsSL https://gh-proxy.com/https://github.com/zhang1yun1/LibreELEC-Hades/releases/download/native-hades-dv/install-hades-dv.sh | sudo bash
  或离线解压后运行:
  sudo ./install.sh [选项]

选项:
  --offline <目录或tar包>   从本地离线包/目录安装 (同目录下存在 SYSTEM.squashfs 时自动启用)
  --no-kernel               仅安装 Kodi 用户态，跳过宿主机杜比视界内核/模块安装
  --full-kernel             安装独立 -dv 定制内核并设为默认引导 (Debian/Ubuntu 默认)
  --safe-boot               安装 -dv 内核但仅配置下一次单次试引导 (远程 NAS 推荐)
  --fnos-dv                 使用飞牛 FnOS 原生内核无损驱动注入 (/usr/trim 环境默认)
  --storage <目录>          指定 Kodi 持久化 /storage 目录 (默认: /var/lib/libreelec-hades)
  --media <宿主机:容器路径> 额外映射宿主机媒体目录 (可多次传入，如 /mnt/nas:/media/nas)
  --mirror <前缀|direct>    指定 GitHub 加速前缀 (默认 https://gh-proxy.com，传 direct 直连)
  --no-start                仅安装并启用开机自启，暂不立即拉起 Kodi 服务
  -h, --help                显示此帮助信息
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --offline)      OFFLINE_REF="$2"; shift 2 ;;
        --no-kernel)    NO_KERNEL=1; shift ;;
        --full-kernel)  KERNEL_MODE="full"; shift ;;
        --safe-boot)    KERNEL_MODE="safe"; shift ;;
        --fnos-dv)      KERNEL_MODE="fnos"; shift ;;
        --storage)      STORAGE_DIR="$2"; CUSTOM_STORAGE=1; shift 2 ;;
        --media)        EXTRA_MEDIA+=("$2"); shift 2 ;;
        --mirror)       GH_MIRROR="$2"; CUSTOM_MIRROR=1; shift 2 ;;
        --repo)         GITHUB_REPO="$2"; shift 2 ;;
        --no-start)     NO_START=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *)              echo "[错误] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [[ "$(id -u)" -ne 0 ]]; then
    echo "[错误] 请使用 root 权限（例如 sudo）运行安装脚本。" >&2
    exit 1
fi

HOST_ARCH="$(uname -m)"
if [[ "$HOST_ARCH" != "x86_64" ]]; then
    echo "[错误] 当前架构为 ${HOST_ARCH}，仅支持 x86_64 架构。" >&2
    exit 1
fi

if [[ ! -f /etc/debian_version ]] || ! command -v dpkg >/dev/null 2>&1; then
    echo "[错误] 此脚本适用于 Debian / Ubuntu（及飞牛 FnOS 等 Debian 衍生系统）。" >&2
    echo "       iStoreOS / OpenWrt 请使用 Docker 无损驱动方案: aguan/libreelec-hades-dv:kernel" >&2
    exit 1
fi

for req in unshare mount chroot sha256sum tar systemctl; do
    if ! command -v "$req" >/dev/null 2>&1; then
        echo "[错误] 宿主机缺少必要系统工具: ${req}" >&2
        exit 1
    fi
done

if [[ "$KERNEL_MODE" == "auto" ]]; then
    if [[ -d /usr/trim ]]; then
        KERNEL_MODE="fnos"
    else
        KERNEL_MODE="full"
    fi
fi

apply_gh_mirror() {
    local raw_url="$1"
    local m="${GH_MIRROR}"
    case "$m" in
        ""|direct|DIRECT|none|NONE|off|OFF|false|FALSE) m="" ;;
    esac
    if [[ -n "$m" ]]; then
        m="${m%/}"
        case "$raw_url" in
            https://github.com/*|https://raw.githubusercontent.com/*)
                printf '%s/%s\n' "$m" "$raw_url"
                return 0
                ;;
        esac
    fi
    printf '%s\n' "$raw_url"
}

download_file() {
    local url="$1" dest="$2"
    mkdir -p "$(dirname "$dest")"
    rm -f "${dest}.part"
    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --retry 2 --connect-timeout 15 --max-time 600 -o "${dest}.part" "$url" && [[ -s "${dest}.part" ]]; then
            mv -f "${dest}.part" "$dest"
            return 0
        fi
    elif command -v wget >/dev/null 2>&1; then
        if wget -T 25 -q -O "${dest}.part" "$url" && [[ -s "${dest}.part" ]]; then
            mv -f "${dest}.part" "$dest"
            return 0
        fi
    else
        echo "[错误] 宿主机缺少 curl 或 wget，无法在线下载。" >&2
        exit 1
    fi
    rm -f "${dest}.part"
    return 1
}

download_with_fallback() {
    local raw_url="$1" dest="$2"
    local primary
    primary="$(apply_gh_mirror "$raw_url")"
    echo "    -> 下载: ${primary}"
    if download_file "$primary" "$dest"; then
        return 0
    fi
    if [[ "$primary" != "$raw_url" ]]; then
        echo "    -> 加速源失败，回退直连: ${raw_url}"
        if download_file "$raw_url" "$dest"; then
            return 0
        fi
    fi
    return 1
}

verify_sha256() {
    local file="$1" expected="${2,,}"
    [[ -f "$file" ]] || return 1
    [[ -n "$expected" ]] || return 0
    local actual
    actual="$(sha256sum "$file" | awk '{print tolower($1)}')"
    if [[ "$actual" != "$expected" ]]; then
        echo "[错误] SHA256 校验失败: $(basename "$file")" >&2
        echo "       期望: $expected" >&2
        echo "       实际: $actual" >&2
        exit 1
    fi
    echo "    [OK] SHA256 校验通过: $(basename "$file")"
}

# 检测同目录离线文件（兼容 curl | bash 场景下 BASH_SOURCE 为空的情况）
SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [[ -z "$OFFLINE_REF" && -n "$SCRIPT_DIR" && -f "${SCRIPT_DIR}/SYSTEM.squashfs" ]]; then
    OFFLINE_REF="$SCRIPT_DIR"
fi

WORK_TMP="$(mktemp -d /tmp/hades-native-inst.XXXXXX)"
trap 'rm -rf "$WORK_TMP"' EXIT

OFFLINE_DIR=""
SQUASHFS_SRC=""
KODIDV_SRC=""
VERSION_VAL="unknown"

echo "================================================================"
echo "  LibreELEC Hades 杜比视界 - Debian/Ubuntu 原生安装程序 (方案 A)"
echo "================================================================"

if [[ -n "$OFFLINE_REF" ]]; then
    if [[ -f "$OFFLINE_REF" && "$OFFLINE_REF" == *.tar ]]; then
        echo ">>> [1/4] 正在解包离线安装包: ${OFFLINE_REF}"
        tar -xf "$OFFLINE_REF" -C "$WORK_TMP"
        _sq_hit="$(find "$WORK_TMP" -maxdepth 2 -name 'SYSTEM.squashfs' | head -n 1 || true)"
        OFFLINE_DIR="${_sq_hit:+$(dirname "$_sq_hit")}"
    elif [[ -d "$OFFLINE_REF" ]]; then
        OFFLINE_DIR="$(cd "$OFFLINE_REF" && pwd)"
    else
        echo "[错误] 无效的 --offline 路径: ${OFFLINE_REF}" >&2
        exit 1
    fi

    [[ -n "$OFFLINE_DIR" && -f "${OFFLINE_DIR}/SYSTEM.squashfs" ]] || {
        echo "[错误] 离线目录中未找到 SYSTEM.squashfs: ${OFFLINE_REF}" >&2
        exit 1
    }
    echo ">>> [1/4] 使用离线资源目录: ${OFFLINE_DIR}"
    if [[ -f "${OFFLINE_DIR}/SHA256SUMS" ]]; then
        exp_sq="$(awk '$2=="SYSTEM.squashfs" || $2=="*SYSTEM.squashfs" {print tolower($1); exit}' "${OFFLINE_DIR}/SHA256SUMS" || true)"
        verify_sha256 "${OFFLINE_DIR}/SYSTEM.squashfs" "$exp_sq"
    fi
    SQUASHFS_SRC="${OFFLINE_DIR}/SYSTEM.squashfs"
    [[ -f "${OFFLINE_DIR}/kodi-dv" ]] && KODIDV_SRC="${OFFLINE_DIR}/kodi-dv"
    [[ -f "${OFFLINE_DIR}/VERSION" ]] && VERSION_VAL="$(tr -d ' \n\r\t' < "${OFFLINE_DIR}/VERSION")"
else
    echo ">>> [1/4] 正在获取最新原生发布清单 (native-hades-dv)..."
    MANIFEST_URL="https://github.com/${GITHUB_REPO}/releases/download/native-hades-dv/native-manifest.env"
    download_with_fallback "$MANIFEST_URL" "${WORK_TMP}/native-manifest.env" || {
        echo "[错误] 无法下载 native-manifest.env，请检查网络或使用 --mirror / --offline。" >&2
        exit 1
    }
    USERLAND_TAG="" SQUASHFS_FILE="" SQUASHFS_SHA256=""
    # shellcheck disable=SC1090
    source "${WORK_TMP}/native-manifest.env"
    [[ -n "$SQUASHFS_FILE" ]] || { echo "[错误] 清单中缺少 SQUASHFS_FILE" >&2; exit 1; }
    VERSION_VAL="${USERLAND_TAG:-unknown}"

    REL_BASE="https://github.com/${GITHUB_REPO}/releases/download/native-hades-dv"
    echo ">>> 正在下载用户态 SquashFS (${VERSION_VAL})..."
    download_with_fallback "${REL_BASE}/${SQUASHFS_FILE}" "${WORK_TMP}/SYSTEM.squashfs" || exit 1
    verify_sha256 "${WORK_TMP}/SYSTEM.squashfs" "${SQUASHFS_SHA256:-}"
    SQUASHFS_SRC="${WORK_TMP}/SYSTEM.squashfs"

    if [[ -n "$SCRIPT_DIR" && -f "${SCRIPT_DIR}/kodi-dv" ]]; then
        KODIDV_SRC="${SCRIPT_DIR}/kodi-dv"
    else
        download_with_fallback "${REL_BASE}/kodi-dv" "${WORK_TMP}/kodi-dv" || exit 1
        KODIDV_SRC="${WORK_TMP}/kodi-dv"
    fi
fi

[[ -n "$KODIDV_SRC" && -f "$KODIDV_SRC" ]] || {
    echo "[错误] 缺少 kodi-dv 管理脚本。" >&2
    exit 1
}

echo ">>> [2/4] 正在部署运行环境与系统服务 (${INSTALL_DIR})..."
if systemctl is-active --quiet libreelec-hades.service 2>/dev/null; then
    systemctl stop libreelec-hades.service || true
fi

mkdir -p "${INSTALL_DIR}" "$(dirname "$CONFIG_FILE")"
cp -f "${SQUASHFS_SRC}" "${INSTALL_DIR}/SYSTEM.squashfs.new"
mv -f "${INSTALL_DIR}/SYSTEM.squashfs.new" "${INSTALL_DIR}/SYSTEM.squashfs"
chmod 0644 "${INSTALL_DIR}/SYSTEM.squashfs"
echo "${VERSION_VAL}" > "${INSTALL_DIR}/VERSION"
install -m 0755 "${KODIDV_SRC}" /usr/local/bin/kodi-dv

# 合并 MEDIA_MOUNTS
build_media_mounts() {
    local base="${1:-/media:/var/media}"
    local item host guest
    local -a list=()
    for item in $base; do
        list+=("$item")
    done
    for item in "${EXTRA_MEDIA[@]+"${EXTRA_MEDIA[@]}"}"; do
        if [[ "$item" == *:* ]]; then
            host="${item%%:*}"
            guest="${item#*:}"
        else
            host="${item%/}"
            [[ "$host" == "/media" ]] && guest="/var/media" || guest="/var/media/$(basename "$host")"
        fi
        local -a next=()
        local cur
        for cur in "${list[@]+"${list[@]}"}"; do
            [[ "${cur%%:*}" == "$host" ]] && continue
            next+=("$cur")
        done
        next+=("${host}:${guest}")
        list=("${next[@]}")
    done
    printf '%s\n' "${list[*]}"
}

if [[ ! -f "$CONFIG_FILE" ]]; then
    INIT_MOUNTS="$(build_media_mounts "/media:/var/media")"
    cat > "$CONFIG_FILE" << EOF
INSTALL_DIR="${INSTALL_DIR}"
STORAGE_DIR="${STORAGE_DIR}"
MEDIA_MOUNTS="${INIT_MOUNTS}"
LIBVA_DRIVER_NAME="auto"
STOP_DISPLAY_MANAGER="auto"
GH_MIRROR="${GH_MIRROR}"
GITHUB_REPO="${GITHUB_REPO}"
KODI_EXTRA_ARGS=""
EOF
else
    # 升级/重装时保留现有 config.env，仅更新显式传入的参数
    if [[ "$CUSTOM_STORAGE" -eq 1 ]]; then
        python3 - "$CONFIG_FILE" "STORAGE_DIR" "$STORAGE_DIR" << 'PY'
import sys
p, k, v = sys.argv[1:4]
lines = [l for l in open(p, encoding="utf-8") if not l.startswith(f"{k}=")]
lines.append(f'{k}="{v}"\n')
open(p, "w", encoding="utf-8").writelines(lines)
PY
    fi
    if [[ "$CUSTOM_MIRROR" -eq 1 ]]; then
        python3 - "$CONFIG_FILE" "GH_MIRROR" "$GH_MIRROR" << 'PY'
import sys
p, k, v = sys.argv[1:4]
lines = [l for l in open(p, encoding="utf-8") if not l.startswith(f"{k}=")]
lines.append(f'{k}="{v}"\n')
open(p, "w", encoding="utf-8").writelines(lines)
PY
    fi
    for item in "${EXTRA_MEDIA[@]+"${EXTRA_MEDIA[@]}"}"; do
        if [[ "$item" == *:* ]]; then
            /usr/local/bin/kodi-dv mount-add "${item%%:*}" "${item#*:}"
        else
            /usr/local/bin/kodi-dv mount-add "$item"
        fi
    done
fi

# 读取最终生效的 STORAGE_DIR 并确保目录存在
# shellcheck disable=SC1090
source "$CONFIG_FILE"
mkdir -p "${STORAGE_DIR}"

mkdir -p "$(dirname "$SERVICE_FILE")"
cat > "$SERVICE_FILE" << 'EOF'
[Unit]
Description=LibreELEC Hades Dolby Vision (Native Unprivileged Namespace)
After=network-online.target sound.target systemd-udev-settle.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/kodi-dv _run
ExecStopPost=/usr/local/bin/kodi-dv _post-stop
Restart=always
RestartSec=3
KillMode=mixed
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable libreelec-hades.service

echo ">>> [3/4] 正在处理宿主机杜比视界内核..."
if [[ "$NO_KERNEL" -eq 1 ]]; then
    echo "    已指定 --no-kernel，跳过内核安装/更新。"
else
    KARGS=()
    case "$KERNEL_MODE" in
        full) KARGS+=(--full-kernel) ;;
        safe) KARGS+=(--safe-boot) ;;
        fnos) KARGS+=(--fnos-dv) ;;
    esac
    if [[ -n "$OFFLINE_DIR" ]]; then
        KARGS+=(--offline "$OFFLINE_DIR")
    fi
    /usr/local/bin/kodi-dv kernel-install "${KARGS[@]}"
fi

echo ">>> [4/4] 检查服务启动条件..."
DV_READY=0
if [[ -e /sys/module/i915/parameters/enable_dv_lab || -e /sys/module/amdgpu/parameters/dv_standard ]]; then
    DV_READY=1
elif uname -r | grep -qE '(-dv$|-dv[^a-zA-Z0-9])'; then
    DV_READY=1
fi

if [[ "$NO_START" -eq 0 && "$DV_READY" -eq 1 ]]; then
    echo ">>> 检测到当前内核已具备杜比视界驱动，正在启动 libreelec-hades.service..."
    systemctl start libreelec-hades.service
else
    if [[ "$NO_START" -eq 1 ]]; then
        echo ">>> 已指定 --no-start，暂不启动服务；稍后可执行: sudo kodi-dv start"
    else
        echo ">>> 当前运行内核 ($(uname -r)) 尚未加载杜比视界驱动，请先重启系统使新内核生效。"
    fi
fi

echo ""
echo "================================================================"
echo "  [安装完成] LibreELEC Hades 原生无 Docker 版 (${VERSION_VAL}) 已就绪！"
echo "================================================================"
echo "  - 管理命令   : kodi-dv status | start | stop | restart | logs"
echo "  - 媒体挂载   : kodi-dv mount-add /你的/电影目录"
echo "  - 持久化目录 : ${STORAGE_DIR} (对应 Kodi /storage)"
echo "  - 在线更新   : sudo kodi-dv update"
echo "  - 查看状态   : kodi-dv status"
if [[ "$DV_READY" -eq 0 && "$NO_KERNEL" -eq 0 ]]; then
    echo "  >>> 下一步：请执行 'sudo reboot' 重启进入定制内核，开机将自动拉起 Kodi！"
fi
echo "================================================================"
