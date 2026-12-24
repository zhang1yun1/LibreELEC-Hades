#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
KERNEL_HASH="${1:-manual}"
DOCKERHUB_REPO="${2:-aguan/libreelec-hades-dv}"
GITHUB_REPO="${3:-${GITHUB_REPOSITORY:-zhang1yun1/LibreELEC-Hades}}"
KERNEL_LOCALVERSION="${KERNEL_LOCALVERSION:--dv}"
SKIP_DOCKER_PUSH="${SKIP_DOCKER_PUSH:-0}"

# 1. 从 packages/linux/package.mk 按 LibreELEC Generic 规则提取内核版本、源码地址与校验值
PKG_NAME="linux"
LINUX="default"
PROJECT="Generic"
DEVICE="Generic"
PKG_VERSION=""
PKG_SHA256=""
PKG_URL=""
PKG_SOURCE_NAME=""
PKG_PATCH_DIRS="default"
eval "$(
  awk '
    /^case "\$\{LINUX\}" in/ { in_case=1 }
    in_case { print }
    in_case && /^esac$/ { exit }
  ' "${REPO_ROOT}/packages/linux/package.mk"
)"
if [[ -z "${PKG_VERSION}" ]]; then
    PKG_VERSION="7.3.4"
fi
if [[ -z "${PKG_URL}" ]]; then
    KMAJOR="${PKG_VERSION%%.*}"
    PKG_URL="https://cdn.kernel.org/pub/linux/kernel/v${KMAJOR}.x/linux-${PKG_VERSION}.tar.xz"
fi
TARBALL="${PKG_SOURCE_NAME:-$(basename "${PKG_URL}")}"
echo "=== 检测到上游 Linux PKG_VERSION: ${PKG_VERSION}, LOCALVERSION=${KERNEL_LOCALVERSION} ==="
echo "=== 源码地址: ${PKG_URL} ==="

BUILD_ROOT="${BUILD_ROOT:-/tmp/kernel-build}"
mkdir -p "${BUILD_ROOT}"
cd "${BUILD_ROOT}"

# 2. 下载、校验并解压内核源码 (兼容 kernel.org .tar.xz 与 GitHub tag/commit .tar.gz，抗 HTTP 429 限流)
SRC_DIR="linux-${PKG_VERSION}"
SOURCE_READY=""
if [[ -f "${TARBALL}" ]]; then
    if [[ -z "${PKG_SHA256}" ]] || echo "${PKG_SHA256}  ${TARBALL}" | sha256sum -c -; then
        SOURCE_READY="tarball"
    else
        echo "=== 已有源码包校验失败，删除后重新下载: ${TARBALL} ==="
        rm -f "${TARBALL}"
    fi
fi

if [[ -z "${SOURCE_READY}" ]]; then
    BACKOFF_DELAYS=(15 30 45 60 60)
    MAX_ATTEMPTS=6
    HDR_FILE="${BUILD_ROOT}/${TARBALL}.headers"
    for ((attempt=1; attempt<=MAX_ATTEMPTS; attempt++)); do
        rm -f "${TARBALL}.tmp" "${HDR_FILE}"
        http_code="000"
        curl_rc=0
        http_code="$(curl -fL --no-progress-meter --retry 0 --connect-timeout 30 --max-time 300 \
            -D "${HDR_FILE}" -o "${TARBALL}.tmp" -w '%{http_code}' "${PKG_URL}")" || curl_rc=$?
        retry_after=""
        if [[ -f "${HDR_FILE}" ]]; then
            retry_after="$(awk 'tolower($1)=="retry-after:"{val=$2} END{gsub(/\r/,"",val); print val}' "${HDR_FILE}" || true)"
            rm -f "${HDR_FILE}"
        fi
        if [[ "${curl_rc}" -eq 0 ]]; then
            if [[ -z "${PKG_SHA256}" ]] || echo "${PKG_SHA256}  ${TARBALL}.tmp" | sha256sum -c -; then
                mv "${TARBALL}.tmp" "${TARBALL}"
                SOURCE_READY="tarball"
                break
            else
                echo "=== 第 ${attempt}/${MAX_ATTEMPTS} 次下载校验失败，清理后重试 ==="
                rm -f "${TARBALL}.tmp"
            fi
        else
            rm -f "${TARBALL}.tmp"
            echo "=== 第 ${attempt}/${MAX_ATTEMPTS} 次下载失败 (curl exit=${curl_rc}, HTTP=${http_code}) ==="
            if [[ "${http_code}" == "404" || "${http_code}" == "410" ]]; then
                echo "=== 远端返回 HTTP ${http_code}，停止重试下载 ==="
                break
            fi
        fi
        if (( attempt < MAX_ATTEMPTS )); then
            delay="${BACKOFF_DELAYS[attempt-1]}"
            if [[ "${retry_after}" =~ ^[0-9]+$ ]] && (( retry_after > delay )); then
                delay="${retry_after}"
            fi
            if (( delay > 120 )); then
                delay=120
            fi
            echo "=== 等待 ${delay}s 后重试 (${attempt}/${MAX_ATTEMPTS}) ==="
            sleep "${delay}"
        fi
    done
fi

if [[ -z "${SOURCE_READY}" ]] && [[ "${PKG_URL}" =~ ^https://github\.com/([^/]+/[^/]+)/archive/([0-9a-f]{40})\.(tar\.gz|zip)$ ]]; then
    gh_repo="${BASH_REMATCH[1]}"
    gh_sha="${BASH_REMATCH[2]}"
    GIT_URLS=()
    if [[ "${gh_repo}" == "torvalds/linux" ]]; then
        GIT_URLS+=("https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git")
    fi
    GIT_URLS+=("https://github.com/${gh_repo}.git")
    for git_url in "${GIT_URLS[@]}"; do
        echo "=== 归档包下载失败，回退至 Git 浅克隆: ${git_url} @ ${gh_sha} ==="
        rm -rf "${SRC_DIR}"
        mkdir -p "${SRC_DIR}"
        if git -C "${SRC_DIR}" init -q \
            && git -C "${SRC_DIR}" fetch --depth 1 --no-tags "${git_url}" "${gh_sha}" \
            && git -C "${SRC_DIR}" checkout --detach -q FETCH_HEAD; then
            actual_sha="$(git -C "${SRC_DIR}" rev-parse HEAD)"
            if [[ "${actual_sha}" == "${gh_sha}" ]]; then
                # 移除 .git，避免打补丁后 scripts/setlocalversion 给 KERNELRELEASE 追加 -dirty/+
                rm -rf "${SRC_DIR}/.git"
                SOURCE_READY="git"
                echo "=== Git 浅克隆成功并已校验提交: ${actual_sha} ==="
                break
            fi
            echo "=== Git 提交校验不匹配: 期望 ${gh_sha}，实际 ${actual_sha} ==="
        fi
        rm -rf "${SRC_DIR}"
    done
fi

if [[ -z "${SOURCE_READY}" ]]; then
    echo "=== [错误] 无法获取内核源码: ${PKG_URL} ==="
    exit 1
fi

if [[ "${SOURCE_READY}" == "tarball" ]]; then
    rm -rf "${SRC_DIR}"
    mkdir -p "${SRC_DIR}"
    tar -xf "${TARBALL}" --strip-components=1 -C "${SRC_DIR}"
fi
cd "${SRC_DIR}"

KVER="$(make -s kernelversion)"
echo "=== 源码内核版本 (kernelversion): ${KVER} ==="

# 3. 按 LibreELEC scripts/unpack 顺序打入通用补丁与 Generic/x86 杜比视界/DRM/HDMI 专属补丁
echo "=== 正在打入 LibreELEC 杜比视界内核补丁 ==="
PATCH_DIRS=(
    "${REPO_ROOT}/packages/linux/patches"
    "${REPO_ROOT}/packages/linux/patches/x86"
)
for d in ${PKG_PATCH_DIRS}; do
    PATCH_DIRS+=("${REPO_ROOT}/packages/linux/patches/${d}")
done
PATCH_DIRS+=(
    "${REPO_ROOT}/packages/linux/patches/${PKG_VERSION}"
    "${REPO_ROOT}/packages/linux/patches/${PKG_VERSION}/x86"
    "${REPO_ROOT}/projects/Generic/patches/linux"
    "${REPO_ROOT}/projects/Generic/patches/linux/x86"
)
for d in ${PKG_PATCH_DIRS}; do
    PATCH_DIRS+=("${REPO_ROOT}/projects/Generic/patches/linux/${d}")
done
PATCH_DIRS+=(
    "${REPO_ROOT}/projects/Generic/patches/linux/${PKG_VERSION}"
    "${REPO_ROOT}/projects/Generic/devices/Generic/patches/linux"
)
for pdir in "${PATCH_DIRS[@]}"; do
    if [[ -d "${pdir}" ]]; then
        while IFS= read -r p; do
            echo "Applying patch: ${p#${REPO_ROOT}/}"
            if grep -qE '^GIT binary patch$|^rename from|^rename to' "$p"; then
                git apply -p1 --whitespace=nowarn < "$p"
            else
                patch -p1 --forward < "$p"
            fi
        done < <(find "${pdir}" -maxdepth 1 -name "*.patch" | LC_ALL=C sort)
    fi
done

# 4. 载入 LibreELEC x86_64 基准内核配置并融合 Debian/FnOS/Docker 与 Intel+AMD 完整驱动支持
if [[ -f "${REPO_ROOT}/projects/Generic/linux/${PKG_VERSION}/linux.x86_64.conf" ]]; then
    cp "${REPO_ROOT}/projects/Generic/linux/${PKG_VERSION}/linux.x86_64.conf" .config
elif [[ -f "${REPO_ROOT}/projects/Generic/linux/${KVER}/linux.x86_64.conf" ]]; then
    cp "${REPO_ROOT}/projects/Generic/linux/${KVER}/linux.x86_64.conf" .config
elif [[ -f "${REPO_ROOT}/projects/Generic/linux/linux.x86_64.conf" ]]; then
    cp "${REPO_ROOT}/projects/Generic/linux/linux.x86_64.conf" .config
else
    echo "Cannot find linux.x86_64.conf!"
    exit 1
fi

./scripts/config \
  --set-str EXTRA_FIRMWARE "" \
  --set-str INITRAMFS_SOURCE "" \
  --disable SYSTEM_TRUSTED_KEYS \
  --disable SYSTEM_REVOCATION_KEYS \
  --disable MODULE_SIG \
  --disable DEBUG_INFO \
  --disable DEBUG_INFO_BTF \
  --enable BLK_DEV_INITRD \
  --enable RD_GZIP \
  --enable RD_BZIP2 \
  --enable RD_LZMA \
  --enable RD_XZ \
  --enable RD_LZO \
  --enable RD_LZ4 \
  --enable RD_ZSTD \
  --enable DEVTMPFS \
  --enable CGROUPS \
  --enable CGROUP_FREEZER \
  --enable CGROUP_PIDS \
  --enable CGROUP_DEVICE \
  --enable CGROUP_CPUACCT \
  --enable CGROUP_PERF \
  --enable CGROUP_BPF \
  --enable MEMCG \
  --enable NAMESPACES \
  --enable UTS_NS \
  --enable IPC_NS \
  --enable USER_NS \
  --enable PID_NS \
  --enable NET_NS \
  --enable OVERLAY_FS \
  --module BRIDGE \
  --enable BRIDGE_NETFILTER \
  --module VETH \
  --module VXLAN \
  --module IPVLAN \
  --module MACVLAN \
  --module OPENVSWITCH \
  --enable NETFILTER \
  --enable NETFILTER_ADVANCED \
  --module NF_CONNTRACK \
  --module NF_NAT \
  --module NF_TABLES \
  --module NFT_NAT \
  --module NFT_MASQ \
  --module NFT_COMPAT \
  --module IP_NF_IPTABLES \
  --module IP_NF_FILTER \
  --module IP_NF_NAT \
  --module IP_NF_MANGLE \
  --module NETFILTER_XT_MATCH_ADDRTYPE \
  --module NETFILTER_XT_MATCH_CONNTRACK \
  --module NETFILTER_XT_MARK \
  --enable MD \
  --module BLK_DEV_MD \
  --module MD_LINEAR \
  --module MD_RAID0 \
  --module MD_RAID1 \
  --module MD_RAID10 \
  --module MD_RAID456 \
  --module BLK_DEV_DM \
  --module DM_CRYPT \
  --module DM_SNAPSHOT \
  --module DM_THIN_PROVISIONING \
  --module DM_MIRROR \
  --module DM_RAID \
  --enable DM_UEVENT \
  --module DM_CACHE \
  --module DM_WRITECACHE \
  --module DM_ZERO \
  --module DM_MULTIPATH \
  --enable BTRFS_FS \
  --enable BTRFS_FS_POSIX_ACL \
  --enable EXT4_FS \
  --enable XFS_FS \
  --enable F2FS_FS \
  --enable VMD \
  --module DRM_AMDGPU \
  --enable DRM_AMDGPU_SI \
  --enable DRM_AMDGPU_CIK \
  --enable DRM_AMDGPU_USERPTR \
  --enable DRM_AMD_DC \
  --enable DRM_AMD_DC_FP \
  --enable DRM_AMD_DC_SI \
  --enable HSA_AMD \
  --enable HSA_AMD_SVM \
  --module DRM_RADEON \
  --module DRM_I915 \
  --module DRM_XE \
  --enable SYSFB_SIMPLEFB \
  --enable DRM_SIMPLEDRM \
  --enable CPU_SUP_AMD \
  --enable X86_AMD_PLATFORM_DEVICE \
  --enable X86_MCE \
  --enable X86_MCE_AMD \
  --enable X86_MCE_INTEL \
  --enable X86_MCE_THRESHOLD \
  --enable NUMA \
  --enable AMD_NUMA \
  --enable X86_MEM_ENCRYPT \
  --enable AMD_MEM_ENCRYPT \
  --enable X86_AMD_PSTATE \
  --enable AMD_IOMMU \
  --enable IRQ_REMAP \
  --enable PINCTRL_AMD \
  --module GPIO_AMDPT \
  --module GPIO_AMD_FCH \
  --enable CRYPTO_HW \
  --enable CRYPTO_DEV_CCP \
  --module CRYPTO_DEV_CCP_DD \
  --enable CRYPTO_DEV_SP_CCP \
  --module CRYPTO_DEV_CCP_CRYPTO \
  --enable CRYPTO_DEV_SP_PSP \
  --module TEE \
  --module AMDTEE \
  --module AMD_PMC \
  --module AMD_PMF \
  --module AMD_SFH_HID \
  --module AMD_HSMP_ACPI \
  --module AMD_HSMP_PLAT \
  --module AMD_3D_VCACHE \
  --enable AMD_WBRF \
  --module I2C_AMD756 \
  --module I2C_AMD8111 \
  --module I2C_AMD_MP2 \
  --module I2C_DESIGNWARE_PCI \
  --enable I2C_DESIGNWARE_PLATFORM \
  --enable SPI \
  --enable SPI_MASTER \
  --enable SPI_MEM \
  --module SPI_AMD \
  --enable VIRTUALIZATION \
  --module KVM \
  --module KVM_AMD \
  --enable KVM_AMD_SEV \
  --module KVM_INTEL \
  --enable EDAC \
  --module EDAC_AMD64 \
  --module SENSORS_K10TEMP \
  --module AMD_XGBE \
  --module SND_SOC_AMD_ACP \
  --module SND_SOC_AMD_ACP3x \
  --module SND_SOC_AMD_RENOIR \
  --module SND_SOC_AMD_ACP5x \
  --module SND_SOC_AMD_ACP6x \
  --module SND_SOC_AMD_ACP_COMMON \
  --module SND_SOC_AMD_ACP_PCI \
  --module SND_AMD_ASOC_RENOIR \
  --module SND_AMD_ASOC_REMBRANDT \
  --module SND_AMD_ASOC_ACP70 \
  --module SND_SOC_AMD_PS \
  --module SND_SOC_SOF_AMD_TOPLEVEL \
  --module SND_SOC_SOF_AMD_COMMON \
  --module SND_SOC_SOF_AMD_RENOIR \
  --module SND_SOC_SOF_AMD_REMBRANDT \
  --module VFIO \
  --module VFIO_PCI \
  --module VFIO_IOMMU_TYPE1 \
  --enable VFIO_VIRQFD \
  --module BCACHE \
  --module SENSORS_NCT6775 \
  --module SENSORS_NCT6683 \
  --module SENSORS_IT87 \
  --module SENSORS_F71882FG \
  --module SENSORS_W83627EHF \
  --module SENSORS_CORETEMP \
  --module SENSORS_DRIVETEMP \
  --module SENSORS_JC42 \
  --module SENSORS_LM75 \
  --module SCSI_MPT3SAS \
  --module MEGARAID_SAS \
  --module SCSI_AACRAID \
  --module I40E \
  --module ICE \
  --module IXGBE \
  --module IGC \
  --module E1000E \
  --module R8169 \
  --module ATLANTIC \
  --module MLX4_EN \
  --module MLX5_CORE \
  --enable MLX5_CORE_EN \
  --module BNXT \
  --module TUN \
  --module VHOST_NET \
  --module VHOST_VSOCK \
  --module VHOST_SCSI \
  --enable TCP_CONG_BBR \
  --module NTSYNC || true

make olddefconfig

# 5. 使用 ccache 并行编译 Debian 内核安装包
PKG_REV="$(date -u +%Y%m%d)"
PKG_VER="${KVER}-${PKG_REV}"
rm -rf "${BUILD_ROOT}/out" "${BUILD_ROOT}"/linux-*.deb "${BUILD_ROOT}"/linux-*.buildinfo "${BUILD_ROOT}"/linux-*.changes
make -j"$(nproc)" CC="ccache gcc" HOSTCC="ccache gcc" bindeb-pkg LOCALVERSION="${KERNEL_LOCALVERSION}" KDEB_PKGVERSION="${PKG_VER}"

mkdir -p "${BUILD_ROOT}/out"
mv "${BUILD_ROOT}"/linux-image-*"${KERNEL_LOCALVERSION}"_*.deb "${BUILD_ROOT}"/linux-headers-*"${KERNEL_LOCALVERSION}"_*.deb "${BUILD_ROOT}/out/"
cp -f "${REPO_ROOT}"/docker-hades/fnos-*-dv-modules.tar.gz "${BUILD_ROOT}/out/" 2>/dev/null || true
ls -lh "${BUILD_ROOT}/out/"

IMG_DEB=$(ls "${BUILD_ROOT}/out"/linux-image-*"${KERNEL_LOCALVERSION}"_*.deb | head -n 1)
KERNEL_REL=$(dpkg-deb -f "${IMG_DEB}" Package | sed 's/^linux-image-//')
echo "=== 实际生成的内核版本 (KERNELRELEASE): ${KERNEL_REL} (PKG_VER: ${PKG_VER}) ==="

if [[ "${SKIP_DOCKER_PUSH}" == "1" ]]; then
    echo "=== SKIP_DOCKER_PUSH=1，跳过 Docker Hub :kernel 镜像推送 ==="
    exit 0
fi

# 6. 构建并推送 :kernel 安装器镜像
python3 "${REPO_ROOT}/docker-hades/build-kernel-installer.py" \
  --bundle-dir "${BUILD_ROOT}/out" \
  --output-tar "${BUILD_ROOT}/libreelec-hades-dv-kernel.tar" \
  --kernel-ver "${KERNEL_REL}" \
  --pkg-ver "${PKG_VER}" \
  --kernel-hash "${KERNEL_HASH}" \
  --repo "${DOCKERHUB_REPO}" \
  --github-repo "${GITHUB_REPO}"

skopeo copy --retry-times 5 "docker-archive:${BUILD_ROOT}/libreelec-hades-dv-kernel.tar" "docker://docker.io/${DOCKERHUB_REPO}:kernel"
skopeo copy --retry-times 5 "docker://docker.io/${DOCKERHUB_REPO}:kernel" "docker://docker.io/${DOCKERHUB_REPO}:kernel-${KERNEL_REL}"
