#!/usr/bin/env bash
set -euo pipefail

RELEASE_TAG="${1:?Usage: build-native-release.sh <RELEASE_TAG> <SOURCE_URL_OR_SYSTEM_PATH> <GITHUB_REPO> <KERNEL_DEB_DIR> <OUT_DIR> [KERNEL_RELEASE_TAG]}"
SOURCE_REF="${2:?Missing SOURCE_URL_OR_SYSTEM_PATH}"
GITHUB_REPO="${3:?Missing GITHUB_REPO}"
KERNEL_DEB_DIR="${4:-}"
OUT_DIR="${5:?Missing OUT_DIR}"
KERNEL_RELEASE_TAG="${6:-}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="${SCRIPT_DIR}/native"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/le-hades-native.XXXXXX")"
trap 'sudo rm -rf "$WORK_DIR"' EXIT

[[ -f "${SCRIPT_DIR}/start-kodi.sh" ]] || { echo "Missing ${SCRIPT_DIR}/start-kodi.sh" >&2; exit 1; }
[[ -f "${NATIVE_DIR}/install-hades-dv.sh" ]] || { echo "Missing ${NATIVE_DIR}/install-hades-dv.sh" >&2; exit 1; }
[[ -f "${NATIVE_DIR}/kodi-dv" ]] || { echo "Missing ${NATIVE_DIR}/kodi-dv" >&2; exit 1; }

mkdir -p "${OUT_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd)"

echo "=== [1/4] 正在获取用户态 SYSTEM SquashFS: ${RELEASE_TAG} ==="
echo "Source: ${SOURCE_REF}"

SYSTEM_FILE=""
if [[ "${SOURCE_REF}" == http://* || "${SOURCE_REF}" == https://* ]]; then
    if [[ "${SOURCE_REF}" == *.tar ]]; then
        curl -fL --retry 5 -o "${WORK_DIR}/release.tar" "${SOURCE_REF}"
        mkdir -p "${WORK_DIR}/extracted"
        tar -xf "${WORK_DIR}/release.tar" -C "${WORK_DIR}/extracted" --wildcards '*/target/SYSTEM'
        rm -f "${WORK_DIR}/release.tar"
        SYSTEM_FILE=$(find "${WORK_DIR}/extracted" -name "SYSTEM" -type f | head -n 1)
    elif [[ "${SOURCE_REF}" == *.img.gz ]]; then
        curl -fL --retry 5 -o "${WORK_DIR}/release.img.gz" "${SOURCE_REF}"
        gunzip "${WORK_DIR}/release.img.gz"
        7z x "${WORK_DIR}/release.img" -o"${WORK_DIR}/img_parts" >/dev/null
        rm -f "${WORK_DIR}/release.img"
        PART_FILE=$(find "${WORK_DIR}/img_parts" -type f | sort | head -n 1)
        7z x "${PART_FILE}" -o"${WORK_DIR}/fat_parts" >/dev/null
        SYSTEM_FILE="${WORK_DIR}/fat_parts/SYSTEM"
    else
        echo "Unsupported remote asset format: ${SOURCE_REF}" >&2
        exit 1
    fi
elif [[ -f "${SOURCE_REF}" ]]; then
    if [[ "${SOURCE_REF}" == *.system || "${SOURCE_REF}" == *.squashfs || "$(basename "${SOURCE_REF}")" == "SYSTEM" ]]; then
        SYSTEM_FILE="${SOURCE_REF}"
    elif [[ "${SOURCE_REF}" == *.tar ]]; then
        mkdir -p "${WORK_DIR}/extracted"
        tar -xf "${SOURCE_REF}" -C "${WORK_DIR}/extracted" --wildcards '*/target/SYSTEM'
        SYSTEM_FILE=$(find "${WORK_DIR}/extracted" -name "SYSTEM" -type f | head -n 1)
    elif [[ "${SOURCE_REF}" == *.img.gz ]]; then
        gzip -dc "${SOURCE_REF}" > "${WORK_DIR}/release.img"
        7z x "${WORK_DIR}/release.img" -o"${WORK_DIR}/img_parts" >/dev/null
        rm -f "${WORK_DIR}/release.img"
        PART_FILE=$(find "${WORK_DIR}/img_parts" -type f | sort | head -n 1)
        7z x "${PART_FILE}" -o"${WORK_DIR}/fat_parts" >/dev/null
        SYSTEM_FILE="${WORK_DIR}/fat_parts/SYSTEM"
    elif [[ "${SOURCE_REF}" == *.img ]]; then
        7z x "${SOURCE_REF}" -o"${WORK_DIR}/img_parts" >/dev/null
        if [[ -f "${WORK_DIR}/img_parts/SYSTEM" ]]; then
            SYSTEM_FILE="${WORK_DIR}/img_parts/SYSTEM"
        else
            PART_FILE=$(find "${WORK_DIR}/img_parts" -type f | sort | head -n 1)
            7z x "${PART_FILE}" -o"${WORK_DIR}/fat_parts" >/dev/null
            SYSTEM_FILE="${WORK_DIR}/fat_parts/SYSTEM"
        fi
    else
        echo "Unsupported local file format: ${SOURCE_REF}" >&2
        exit 1
    fi
else
    echo "Source not found: ${SOURCE_REF}" >&2
    exit 1
fi

[[ -n "${SYSTEM_FILE}" && -f "${SYSTEM_FILE}" ]] || { echo "Failed to locate SYSTEM SquashFS!" >&2; exit 1; }

echo "=== [2/4] 正在解包并注入原生隔离启动适配 (${RELEASE_TAG}) ==="
sudo unsquashfs -d "${WORK_DIR}/rootfs" "${SYSTEM_FILE}"
rm -rf "${WORK_DIR}/extracted" "${WORK_DIR}/img_parts" "${WORK_DIR}/fat_parts"

sudo install -m 0755 "${SCRIPT_DIR}/start-kodi.sh" "${WORK_DIR}/rootfs/usr/bin/start-kodi.sh"

SETTINGS_DEFAULT="${WORK_DIR}/rootfs/usr/share/kodi/addons/service.libreelec.settings/default.py"
if [[ -f "${SETTINGS_DEFAULT}" ]]; then
    sudo python3 - "${SETTINGS_DEFAULT}" << 'PY'
import sys
p = sys.argv[1]
with open(p, "r", encoding="utf-8") as f:
    src = f.read()
old = 'icon.png"\')'
new = 'icon.png")\')'
if old in src:
    with open(p, "w", encoding="utf-8") as f:
        f.write(src.replace(old, new, 1))
PY
fi

if [[ -e "${WORK_DIR}/rootfs/usr/bin/systemctl" && ! -e "${WORK_DIR}/rootfs/usr/bin/systemctl.real" ]]; then
    sudo mv "${WORK_DIR}/rootfs/usr/bin/systemctl" "${WORK_DIR}/rootfs/usr/bin/systemctl.real"
fi
cat << 'EOF' | sudo tee "${WORK_DIR}/rootfs/usr/bin/systemctl" >/dev/null
#!/bin/sh
if [ -d /run/systemd/system ] && [ -x /usr/bin/systemctl.real ]; then
    exec /usr/bin/systemctl.real "$@"
fi
case " $* " in
    *" reboot"*|*" restart kodi"*|*" restart kodi.service"*)
        mkdir -p /run/libreelec
        touch /run/libreelec/.kodi-restart
        pkill -TERM -x kodi.bin 2>/dev/null || true
        exit 0
        ;;
    *" poweroff"*|*" halt"*)
        pkill -TERM -x kodi.bin 2>/dev/null || true
        exit 0
        ;;
    *" is-active "*)
        exit 3
        ;;
esac
exit 0
EOF
sudo chmod 0755 "${WORK_DIR}/rootfs/usr/bin/systemctl"

SQUASHFS_NAME="libreelec-hades-dv-${RELEASE_TAG}-x86_64.squashfs"
SQUASHFS_PATH="${OUT_DIR}/${SQUASHFS_NAME}"

echo "=== [3/4] 正在重新打包 SquashFS: ${SQUASHFS_NAME} ==="
sudo mksquashfs "${WORK_DIR}/rootfs" "${SQUASHFS_PATH}" -comp xz -Xbcj x86 -noappend
sudo chown "$(id -u):$(id -g)" "${SQUASHFS_PATH}"
chmod 0644 "${SQUASHFS_PATH}"
sudo rm -rf "${WORK_DIR}/rootfs"

NATIVE_REV="$(cat "${SCRIPT_DIR}/start-kodi.sh" "${NATIVE_DIR}/install-hades-dv.sh" "${NATIVE_DIR}/kodi-dv" "${BASH_SOURCE[0]}" | sha256sum | cut -c1-16)"
SQUASHFS_SHA256="$(sha256sum "${SQUASHFS_PATH}" | awk '{print $1}')"

echo "=== [4/4] 正在生成离线安装包与清单 (${OUT_DIR}) ==="
OFFLINE_DIR_NAME="libreelec-hades-dv-offline-${RELEASE_TAG}-x86_64"
STAGE_DIR="${WORK_DIR}/stage/${OFFLINE_DIR_NAME}"
mkdir -p "${STAGE_DIR}/debs"

install -m 0755 "${NATIVE_DIR}/install-hades-dv.sh" "${STAGE_DIR}/install.sh"
install -m 0755 "${NATIVE_DIR}/kodi-dv" "${STAGE_DIR}/kodi-dv"
printf '%s\n' "${RELEASE_TAG}" > "${STAGE_DIR}/VERSION"
ln "${SQUASHFS_PATH}" "${STAGE_DIR}/SYSTEM.squashfs" 2>/dev/null || cp -f "${SQUASHFS_PATH}" "${STAGE_DIR}/SYSTEM.squashfs"

KERNEL_VER=""
KERNEL_IMAGE_DEB=""
KERNEL_IMAGE_SHA256=""
KERNEL_HEADERS_DEB=""
KERNEL_HEADERS_SHA256=""

if [[ -n "${KERNEL_DEB_DIR}" && -d "${KERNEL_DEB_DIR}" ]]; then
    img_src="$(ls -1 "${KERNEL_DEB_DIR}"/linux-image-*-dv_*.deb 2>/dev/null | sort -V | tail -n 1 || true)"
    hdr_src="$(ls -1 "${KERNEL_DEB_DIR}"/linux-headers-*-dv_*.deb 2>/dev/null | sort -V | tail -n 1 || true)"
    if [[ -n "${img_src}" ]]; then
        KERNEL_IMAGE_DEB="$(basename "${img_src}")"
        cp -f "${img_src}" "${STAGE_DIR}/debs/${KERNEL_IMAGE_DEB}"
        KERNEL_IMAGE_SHA256="$(sha256sum "${STAGE_DIR}/debs/${KERNEL_IMAGE_DEB}" | awk '{print $1}')"
        KERNEL_VER="$(dpkg-deb -f "${STAGE_DIR}/debs/${KERNEL_IMAGE_DEB}" Package 2>/dev/null | sed 's/^linux-image-//' || true)"
    fi
    if [[ -n "${hdr_src}" ]]; then
        KERNEL_HEADERS_DEB="$(basename "${hdr_src}")"
        cp -f "${hdr_src}" "${STAGE_DIR}/debs/${KERNEL_HEADERS_DEB}"
        KERNEL_HEADERS_SHA256="$(sha256sum "${STAGE_DIR}/debs/${KERNEL_HEADERS_DEB}" | awk '{print $1}')"
    fi
fi

(
    cd "${STAGE_DIR}"
    sha256sum install.sh kodi-dv VERSION SYSTEM.squashfs > SHA256SUMS
    if ls debs/*.deb >/dev/null 2>&1; then
        sha256sum debs/*.deb >> SHA256SUMS
    fi
)

OFFLINE_TAR_NAME="${OFFLINE_DIR_NAME}.tar"
OFFLINE_TAR_PATH="${OUT_DIR}/${OFFLINE_TAR_NAME}"
tar --owner=0 --group=0 --numeric-owner -C "${WORK_DIR}/stage" -cf "${OFFLINE_TAR_PATH}" "${OFFLINE_DIR_NAME}"
chmod 0644 "${OFFLINE_TAR_PATH}"
OFFLINE_TAR_SHA256="$(sha256sum "${OFFLINE_TAR_PATH}" | awk '{print $1}')"

install -m 0755 "${NATIVE_DIR}/install-hades-dv.sh" "${OUT_DIR}/install-hades-dv.sh"
install -m 0755 "${NATIVE_DIR}/kodi-dv" "${OUT_DIR}/kodi-dv"

BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat > "${OUT_DIR}/native-manifest.env" << EOF
USERLAND_TAG="${RELEASE_TAG}"
NATIVE_REV="${NATIVE_REV}"
GITHUB_REPO="${GITHUB_REPO}"
SQUASHFS_FILE="${SQUASHFS_NAME}"
SQUASHFS_SHA256="${SQUASHFS_SHA256}"
OFFLINE_TAR_FILE="${OFFLINE_TAR_NAME}"
OFFLINE_TAR_SHA256="${OFFLINE_TAR_SHA256}"
KERNEL_RELEASE_TAG="${KERNEL_RELEASE_TAG}"
KERNEL_VER="${KERNEL_VER}"
KERNEL_IMAGE_DEB="${KERNEL_IMAGE_DEB}"
KERNEL_IMAGE_SHA256="${KERNEL_IMAGE_SHA256}"
KERNEL_HEADERS_DEB="${KERNEL_HEADERS_DEB}"
KERNEL_HEADERS_SHA256="${KERNEL_HEADERS_SHA256}"
BUILT_AT="${BUILT_AT}"
EOF

(
    cd "${OUT_DIR}"
    sha256sum install-hades-dv.sh kodi-dv "${SQUASHFS_NAME}" "${OFFLINE_TAR_NAME}" native-manifest.env > SHA256SUMS.txt
)

ls -lh "${OUT_DIR}"
cat "${OUT_DIR}/native-manifest.env"
