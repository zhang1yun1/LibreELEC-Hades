#!/usr/bin/env bash
set -euo pipefail

# LibreELEC 多分支统一安装器 (三合一: 原生无 Docker / 专用启动盘 / 宿主机 GRUB2 共存)
# 支持任意选择 1~3 个版本独立安装、增量追加、单版本更新或移除:
#   - hades : hadesdevls/LibreELEC-Hades
#   - flhs  : flhs0606/LibreELEC-Hades
#   - cb1   : CroqueMr/libreelec-CB1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_GH_MIRROR="https://gh-proxy.com"
GH_MIRROR="${LE_GH_MIRROR:-$DEFAULT_GH_MIRROR}"
THREADS="${LE_THREADS:-8}"
SELF_REPO="${HADES_GH_REPO:-zhang1yun1/LibreELEC-Hades}"

# ------------------------------------------------------------------------------
# 共享与各模式配置变量
# ------------------------------------------------------------------------------
MODE=""
VARIANTS_CSV=""
VARIANTS_EXPLICIT=0
DEFAULT_VARIANT=""
DEFAULT_EXPLICIT=0
UPDATE_MODE=0
REMOVE_VARIANT=""
UNINSTALL_MODE=0
PURGE_MODE=0
DRY_RUN=0
ASSUME_YES=0

OFFLINE_DIR=""
TAR_HADES=""
TAR_FLHS=""
TAR_CB1=""

# 模式 1 (native) 参数
NATIVE_INSTALL_DIR="/opt/libreelec-hades"
NATIVE_STORAGE_ROOT="/var/lib/libreelec-hades"
NATIVE_KERNEL_MODE="auto"   # auto | full | safe | fnos | none
NATIVE_NO_START=0
NATIVE_EXTRA_MEDIA=()

# 模式 2 (disk) 参数
DISK_DEVICE=""
DISK_IMAGE=""
DISK_IMAGE_SIZE="12G"
DISK_BOOT_SIZE_MIB=4096
DISK_BOOT_PART=""
DISK_GRUB_EFI=""
DISK_NO_BOOTLOADER=0
DISK_SET_DEFAULT=""
DISK_FIXED_DEFAULT=0

# 模式 3 (host) 参数
HOST_BASE_DIR="/var/lib/le-multiboot"
HOST_STORAGE_DIR=""
HOST_SHOW_MENU=0
GRUB_SCRIPT="/etc/grub.d/40_libreelec_multiboot"
HOST_SWITCH_BIN="/usr/local/bin/le-switch"

WORK_TMP=""
LOOP_DEV=""
BOOT_MNT=""
STORAGE_MNT=""

cleanup() {
    local rc=$?
    set +e
    if [[ -n "$BOOT_MNT" ]] && mountpoint -q "$BOOT_MNT" 2>/dev/null; then
        umount "$BOOT_MNT" 2>/dev/null || true
    fi
    if [[ -n "$STORAGE_MNT" ]] && mountpoint -q "$STORAGE_MNT" 2>/dev/null; then
        umount "$STORAGE_MNT" 2>/dev/null || true
    fi
    if [[ -n "$LOOP_DEV" ]] && losetup "$LOOP_DEV" >/dev/null 2>&1; then
        losetup -d "$LOOP_DEV" 2>/dev/null || true
    fi
    if [[ -n "$WORK_TMP" && -d "$WORK_TMP" ]]; then
        rm -rf "$WORK_TMP" 2>/dev/null || true
    fi
    exit "$rc"
}
trap cleanup EXIT

log_info() { echo "[信息] $*"; }
log_warn() { echo "[警告] $*" >&2; }
log_err()  { echo "[错误] $*" >&2; }
die()      { log_err "$*"; exit 1; }

usage() {
    cat << 'EOF'
LibreELEC 多分支统一安装器 (支持 1~3 个版本自由选择: hades / flhs / cb1)

直接运行 (无参数) 将进入交互式向导；也可通过 --mode 指定模式：
  1) --mode native : Debian / Ubuntu / 飞牛 FnOS 无 Docker 原生安装（支持按分支匹配宿主机内核或驱动模块）
  2) --mode disk   : 专用多启动 U 盘 / 移动固态 / .img 磁盘镜像制作与更新
  3) --mode host   : 现有 Debian / Ubuntu / 飞牛 FnOS GRUB2 多启动共存安装

通用选项:
  --mode <native|disk|host> 安装模式
  --variants <列表>         自由选择 1~3 个版本，逗号分隔 (默认 hades,flhs,cb1)
                            例: --variants cb1  或  --variants hades,cb1
  --default <版本>          默认激活或启动的版本 (hades|flhs|cb1)
  --update                  增量追加或无损更新指定 --variants (保留已有 /storage 与其它版本)
  --remove-variant <版本>   移除指定分支（保留或配合 --purge 清理对应文件）
  --hades-tar <文件>        本地 hadesdevls/LibreELEC-Hades 官方 .tar 包
  --flhs-tar <文件>         本地 flhs0606/LibreELEC-Hades 官方 .tar 包
  --cb1-tar <文件>          本地 CroqueMr/libreelec-CB1 官方 .tar 包
  --offline-dir <目录>      从离线目录自动匹配三个分支的 .tar 包
  --mirror <前缀|direct>    GitHub 加速源 (默认 https://gh-proxy.com，传 direct 直连)
  --threads <1-16>          多线程并发下载数 (默认 8，支持 aria2c 或并行 curl 分段；传 1 回退单线程)
  --dry-run                 预演检查（不写磁盘/不改引导，非 root 也可运行）
  --yes                     跳过交互式确认提示
  -h, --help                显示此帮助信息

模式 1 (--mode native) 专属选项:
  --storage <根目录>        存储根目录 (默认 /var/lib/libreelec-hades，分版本建子目录)
  --media <宿主机:容器路径> 额外映射媒体目录 (可重复多次，如 /mnt/nas:/media/nas)
  --no-kernel               跳过安装/注入宿主机杜比视界内核与驱动模块
  --full-kernel             安装独立 -dv 定制内核 (.deb)
  --safe-boot               安装定制内核但仅设置下次单次试引导
  --fnos-dv                 使用飞牛 FnOS 无损核显驱动模块注入
  --no-start                安装后暂不立即启动 systemd 服务
  --uninstall [--purge]     卸载原生 Kodi 服务（--purge 一并删除存储）

模式 2 (--mode disk) 专属选项:
  --device <块设备>         目标 U 盘或独立测试硬盘 (如 /dev/sdb)
  --image <文件路径>        生成可烧录盘镜像 (如 ./le-multiboot.img)
  --image-size <大小>       --image 大小 (默认 12G，最小 6G)
  --boot-size <MiB>         FAT32 引导分区大小 (默认 4096；单版本至少 1536，多版本至少 3072)
  --boot-part <分区>        --update / --remove-variant / --set-default 时显式指定 LE_BOOT 分区
  --set-default <版本>      直接修改已有启动盘的默认启动系统 (hades|flhs|cb1)
  --fixed-default           固定默认系统（关闭 savedefault，不再记住上次选择）
  --grub-efi <文件>         指定预编译 BOOTX64.EFI / grubx64.efi
  --no-bootloader           跳过写入 GRUB 引导器

模式 3 (--mode host) 专属选项:
  --base-dir <目录>         宿主机存放内核与 SYSTEM 的目录 (默认 /var/lib/le-multiboot)
  --storage-dir <目录>      指定独立的持久化存储根目录 (默认 <base-dir>/storage)
  --show-menu               自动把 /etc/default/grub 改为显示 5 秒菜单
  --uninstall [--purge]     卸载宿主机 GRUB 启动项与 le-switch 命令
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)          MODE="${2:?--mode 需要参数}"; shift 2 ;;
        --variants)      VARIANTS_CSV="${2:?--variants 需要参数}"; VARIANTS_EXPLICIT=1; shift 2 ;;
        --default)       DEFAULT_VARIANT="${2:?--default 需要参数}"; DEFAULT_EXPLICIT=1; shift 2 ;;
        --update)        UPDATE_MODE=1; shift ;;
        --remove-variant) REMOVE_VARIANT="${2:?--remove-variant 需要参数}"; shift 2 ;;
        --uninstall)     UNINSTALL_MODE=1; shift ;;
        --purge)         PURGE_MODE=1; shift ;;
        --offline-dir)   OFFLINE_DIR="${2:?--offline-dir 需要参数}"; shift 2 ;;
        --hades-tar)     TAR_HADES="${2:?--hades-tar 需要参数}"; shift 2 ;;
        --flhs-tar)      TAR_FLHS="${2:?--flhs-tar 需要参数}"; shift 2 ;;
        --cb1-tar)       TAR_CB1="${2:?--cb1-tar 需要参数}"; shift 2 ;;
        --mirror)        GH_MIRROR="${2:?--mirror 需要参数}"; shift 2 ;;
        --threads)       THREADS="${2:?--threads 需要参数}"; shift 2 ;;
        --dry-run)       DRY_RUN=1; shift ;;
        --yes|-y)        ASSUME_YES=1; shift ;;
        # native
        --storage)       NATIVE_STORAGE_ROOT="${2:?--storage 需要参数}"; shift 2 ;;
        --media)         NATIVE_EXTRA_MEDIA+=("${2:?--media 需要参数}"); shift 2 ;;
        --no-kernel)     NATIVE_KERNEL_MODE="none"; shift ;;
        --full-kernel)   NATIVE_KERNEL_MODE="full"; shift ;;
        --safe-boot)     NATIVE_KERNEL_MODE="safe"; shift ;;
        --fnos-dv)       NATIVE_KERNEL_MODE="fnos"; shift ;;
        --no-start)      NATIVE_NO_START=1; shift ;;
        # disk
        --device)        DISK_DEVICE="${2:?--device 需要参数}"; shift 2 ;;
        --image)         DISK_IMAGE="${2:?--image 需要参数}"; shift 2 ;;
        --image-size)    DISK_IMAGE_SIZE="${2:?--image-size 需要参数}"; shift 2 ;;
        --boot-size)     DISK_BOOT_SIZE_MIB="${2:?--boot-size 需要参数}"; shift 2 ;;
        --boot-part)     DISK_BOOT_PART="${2:?--boot-part 需要参数}"; shift 2 ;;
        --set-default)   DISK_SET_DEFAULT="${2:?--set-default 需要参数}"; shift 2 ;;
        --fixed-default) DISK_FIXED_DEFAULT=1; shift ;;
        --grub-efi)      DISK_GRUB_EFI="${2:?--grub-efi 需要参数}"; shift 2 ;;
        --no-bootloader) DISK_NO_BOOTLOADER=1; shift ;;
        # host
        --base-dir)      HOST_BASE_DIR="${2:?--base-dir 需要参数}"; shift 2 ;;
        --storage-dir)   HOST_STORAGE_DIR="${2:?--storage-dir 需要参数}"; shift 2 ;;
        --show-menu)     HOST_SHOW_MENU=1; shift ;;
        -h|--help)       usage; exit 0 ;;
        *)               die "未知参数: $1 (使用 --help 查看帮助)" ;;
    esac
done

# ------------------------------------------------------------------------------
# 交互式向导（未指定 --mode 且在交互终端中运行）
# ------------------------------------------------------------------------------
prompt_variants_interactive() {
    echo ""
    echo "请选择要安装的 LibreELEC 版本（可输入单个数字，或逗号/空格分隔多个，如 1,3 或 4）："
    echo "  1) hades — hadesdevls/LibreELEC-Hades (原版 Hades: DV / HDR10+ / 3D)"
    echo "  2) flhs  — flhs0606/LibreELEC-Hades   (Hades-F 分支)"
    echo "  3) cb1   — CroqueMr/libreelec-CB1     (CB1: FEL / LLDV / 蓝光菜单)"
    echo "  4) all   — 全部三个版本 [默认]"
    printf "请输入选择 [4]: "
    read -r vsel
    vsel="${vsel:-4}"
    local tokens picked=()
    vsel="${vsel//,/ }"
    for tok in $vsel; do
        case "${tok,,}" in
            1|hades) picked+=("hades") ;;
            2|flhs)  picked+=("flhs") ;;
            3|cb1)   picked+=("cb1") ;;
            4|all)   picked=("hades" "flhs" "cb1"); break ;;
            *)       die "无效选择: $tok" ;;
        esac
    done
    local IFS=','
    VARIANTS_CSV="${picked[*]}"
    VARIANTS_EXPLICIT=1
}

if [[ -z "$MODE" ]]; then
    if [[ ! -t 0 ]]; then
        die "非交互式环境下必须显式传入 --mode <native|disk|host>（使用 --help 查看用法）。"
    fi
    echo "================================================================"
    echo "  LibreELEC 多分支统一安装向导 (x86_64 杜比视界对比测试)"
    echo "================================================================"
    echo "请选择部署模式："
    echo "  1) 模式 1 [native] : Debian / Ubuntu / 飞牛 FnOS 无 Docker 原生安装"
    echo "                       （可选 1~3 个版本，按分支匹配宿主机内核或飞牛驱动模块）"
    echo "  2) 模式 2 [disk]   : 制作专用多启动 U 盘 / 独立硬盘 / .img 镜像"
    echo "                       （每套独立原生 KERNEL + SYSTEM，100% 保真）"
    echo "  3) 模式 3 [host]   : 现有 Debian / Ubuntu / 飞牛 GRUB2 多启动共存安装"
    echo "                       （免重新分区，每套独立原生 KERNEL + SYSTEM + le-switch 切换）"
    echo ""
    printf "请输入模式编号 [1-3]: "
    read -r msel
    case "$msel" in
        1|native) MODE="native" ;;
        2|disk)   MODE="disk" ;;
        3|host)   MODE="host" ;;
        *)        die "无效模式编号: $msel" ;;
    esac

    if [[ "$UNINSTALL_MODE" -eq 0 && -z "$REMOVE_VARIANT" && -z "$DISK_SET_DEFAULT" && "$VARIANTS_EXPLICIT" -eq 0 ]]; then
        prompt_variants_interactive
    fi

    if [[ "$MODE" == "disk" && "$UNINSTALL_MODE" -eq 0 && -z "$REMOVE_VARIANT" && -z "$DISK_SET_DEFAULT" && "$DEFAULT_EXPLICIT" -eq 0 ]]; then
        local def_cand=()
        IFS=',' read -r -a def_cand <<< "$VARIANTS_CSV"
        if [[ ${#def_cand[@]} -gt 1 ]]; then
            echo ""
            echo "请选择默认启动的 LibreELEC 分支（也可记住上次选择）："
            local i=1
            for dv in "${def_cand[@]}"; do
                echo "  ${i}) ${dv} — $(variant_title "$dv")"
                i=$((i + 1))
            done
            printf "请输入默认分支编号 [1]: "
            read -r dsel
            dsel="${dsel:-1}"
            if [[ "$dsel" =~ ^[0-9]+$ ]] && (( dsel >= 1 && dsel <= ${#def_cand[@]} )); then
                DEFAULT_VARIANT="${def_cand[$((dsel - 1))]}"
                DEFAULT_EXPLICIT=1
            else
                die "无效默认分支编号: $dsel"
            fi
            printf "下次开机策略: [1] 记住上次选择 (savedefault)  [2] 始终固定为 ${DEFAULT_VARIANT} [1]: "
            read -r rsel
            [[ "${rsel:-1}" == "2" ]] && DISK_FIXED_DEFAULT=1
        fi
    fi

    if [[ "$MODE" == "disk" && -z "$DISK_DEVICE" && -z "$DISK_IMAGE" && -z "$DISK_BOOT_PART" ]]; then
        echo ""
        command -v lsblk >/dev/null 2>&1 && lsblk -d -o NAME,SIZE,MODEL,TRAN
        printf "请输入目标磁盘设备 (如 /dev/sdb) 或输出镜像路径 (如 ./le-multiboot.img): "
        read -r dtarget
        [[ -n "$dtarget" ]] || die "未输入目标设备或镜像路径。"
        if [[ "$dtarget" == /dev/* ]]; then
            DISK_DEVICE="$dtarget"
        else
            DISK_IMAGE="$dtarget"
        fi
    fi
fi

case "$MODE" in
    native|disk|host) ;;
    *) die "不支持的模式 '${MODE}'，必须为 native、disk 或 host。" ;;
esac

[[ -n "$VARIANTS_CSV" ]] || VARIANTS_CSV="hades,flhs,cb1"
[[ "$THREADS" =~ ^[0-9]+$ ]] && (( THREADS >= 1 && THREADS <= 16 )) || die "--threads 必须为 1~16 的整数: ${THREADS}"

if [[ "$PURGE_MODE" -eq 1 && "$UNINSTALL_MODE" -eq 0 && -z "$REMOVE_VARIANT" ]]; then
    die "--purge 仅可与 --uninstall 或 --remove-variant 联用。"
fi

# ------------------------------------------------------------------------------
# 共用元数据与版本解析 / 下载 / 校验辅助函数
# ------------------------------------------------------------------------------
variant_repo() {
    case "$1" in
        hades) echo "hadesdevls/LibreELEC-Hades" ;;
        flhs)  echo "flhs0606/LibreELEC-Hades" ;;
        cb1)   echo "CroqueMr/libreelec-CB1" ;;
        *)     return 1 ;;
    esac
}

variant_title() {
    case "$1" in
        hades) echo "LibreELEC - Hades (hadesdevls)" ;;
        flhs)  echo "LibreELEC - Hades-F (flhs0606)" ;;
        cb1)   echo "LibreELEC - CB1 (CroqueMr)" ;;
        *)     return 1 ;;
    esac
}

variant_fallback_tag() {
    case "$1" in
        hades) echo "v1.2.3" ;;
        flhs)  echo "Hades-F1.1.2" ;;
        cb1)   echo "R1.3.0" ;;
    esac
}

variant_fallback_asset() {
    case "$1" in
        hades) echo "LibreELEC-Hades-1.2.3-Generic.x86_64.tar" ;;
        flhs)  echo "LibreELEC-Generic.x86_64-13.0-Hades-F1.1.2.tar" ;;
        cb1)   echo "LibreELEC-x86_64-13.0-CB1-R1.3.0.tar" ;;
    esac
}

parse_variants_list() {
    IFS=',' read -r -a RAW_VARIANTS <<< "$VARIANTS_CSV"
    VARIANTS=()
    for v in "${RAW_VARIANTS[@]}"; do
        v="${v// /}"
        [[ -z "$v" ]] && continue
        case "$v" in
            hades|flhs|cb1) ;;
            *) die "不支持的版本名: '${v}'，允许值为 hades、flhs、cb1。" ;;
        esac
        local dup=0 seen
        for seen in "${VARIANTS[@]+"${VARIANTS[@]}"}"; do
            [[ "$seen" == "$v" ]] && dup=1
        done
        [[ "$dup" -eq 0 ]] && VARIANTS+=("$v")
    done
    [[ ${#VARIANTS[@]} -gt 0 ]] || die "--variants 不能为空。"

    if [[ -z "$DEFAULT_VARIANT" ]]; then
        DEFAULT_VARIANT="${VARIANTS[0]}"
    fi
    case "$DEFAULT_VARIANT" in
        hades|flhs|cb1) ;;
        *) die "--default 必须为 hades、flhs 或 cb1。" ;;
    esac
}

resolve_offline_tars() {
    if [[ -n "$OFFLINE_DIR" ]]; then
        [[ -d "$OFFLINE_DIR" ]] || die "离线目录不存在: ${OFFLINE_DIR}"
        shopt -s nullglob
        if [[ -z "$TAR_CB1" ]]; then
            for f in "$OFFLINE_DIR"/*CB1*.tar "$OFFLINE_DIR"/*cb1*.tar; do
                [[ -f "$f" ]] && TAR_CB1="$f" && break
            done
        fi
        if [[ -z "$TAR_FLHS" ]]; then
            for f in "$OFFLINE_DIR"/*Hades-F*.tar "$OFFLINE_DIR"/*flhs*.tar; do
                [[ -f "$f" ]] && TAR_FLHS="$f" && break
            done
        fi
        if [[ -z "$TAR_HADES" ]]; then
            for f in "$OFFLINE_DIR"/*Hades*.tar "$OFFLINE_DIR"/*hades*.tar; do
                [[ -f "$f" ]] || continue
                case "$(basename "$f")" in
                    *Hades-F*|*flhs*|*CB1*|*cb1*) continue ;;
                esac
                TAR_HADES="$f"
                break
            done
        fi
        shopt -u nullglob
    fi
}

get_local_tar() {
    case "$1" in
        hades) echo "$TAR_HADES" ;;
        flhs)  echo "$TAR_FLHS" ;;
        cb1)   echo "$TAR_CB1" ;;
    esac
}

apply_gh_mirror() {
    local raw_url="$1"
    local m="${GH_MIRROR}"
    case "$m" in
        ""|direct|DIRECT|none|NONE|off|OFF|false|FALSE)
            echo "$raw_url"
            ;;
        *)
            case "$raw_url" in
                https://github.com/*|https://raw.githubusercontent.com/*)
                    echo "${m%/}/${raw_url}"
                    ;;
                *)
                    echo "$raw_url"
                    ;;
            esac
            ;;
    esac
}

resolve_release() {
    local variant="$1"
    local repo fallback_tag fallback_asset api_url json tag url
    repo="$(variant_repo "$variant")"
    fallback_tag="$(variant_fallback_tag "$variant")"
    fallback_asset="$(variant_fallback_asset "$variant")"
    api_url="https://api.github.com/repos/${repo}/releases/latest"

    if command -v curl >/dev/null 2>&1 && json="$(curl -fsSL --connect-timeout 10 --max-time 20 "$api_url" 2>/dev/null)"; then
        if command -v python3 >/dev/null 2>&1; then
            local parsed
            parsed="$(python3 -c '
import json, sys
d = json.load(sys.stdin)
tag = d.get("tag_name", "")
url = ""
for a in d.get("assets", []):
    name = a.get("name", "")
    if name.endswith(".tar") and "x86_64" in name and not name.endswith(".img.tar"):
        url = a.get("browser_download_url", "")
        break
print(tag)
print(url)
' <<< "$json" 2>/dev/null || true)"
            tag="$(echo "$parsed" | sed -n '1p')"
            url="$(echo "$parsed" | sed -n '2p')"
        else
            tag="$(echo "$json" | grep -m1 '"tag_name"' | sed -E 's/.*"tag_name":[[:space:]]*"([^"]+)".*/\1/' || true)"
            url="$(echo "$json" | grep '"browser_download_url"' | grep 'x86_64' | grep '\.tar"' | head -n1 | sed -E 's/.*"browser_download_url":[[:space:]]*"([^"]+)".*/\1/' || true)"
        fi
        if [[ -n "$tag" && -n "$url" ]]; then
            echo "${tag}|${url}"
            return 0
        fi
    fi

    log_warn "GitHub API 查询 ${repo} 失败或受限，回退至已验证版本 ${fallback_tag}" >&2
    echo "${fallback_tag}|https://github.com/${repo}/releases/download/${fallback_tag}/${fallback_asset}"
}

download_multithread_url() {
    local url="$1"
    local out_part="$2"
    local threads="$3"
    (( threads > 1 )) || return 1

    if command -v aria2c >/dev/null 2>&1; then
        log_info "使用 aria2c (${threads} 线程) 下载: ${url}"
        if aria2c --allow-overwrite=true --auto-file-renaming=false --continue=true --file-allocation=none \
            -x "$threads" -s "$threads" -k 2M --max-tries=3 --retry-wait=2 \
            --connect-timeout=15 --timeout=30 --lowest-speed-limit=10K --summary-interval=5 --console-log-level=warn \
            -d "$(dirname "$out_part")" -o "$(basename "$out_part")" "$url" && [[ -s "$out_part" ]]; then
            rm -f "${out_part}.aria2"
            return 0
        fi
        rm -f "$out_part" "${out_part}.aria2"
        return 1
    fi

    local hdr clen=0 accept_ranges=0
    hdr="$(curl -fsSLI --connect-timeout 10 --max-time 15 "$url" 2>/dev/null | tr -d '\r' || true)"
    if [[ -n "$hdr" ]]; then
        read -r clen accept_ranges < <(printf '%s\n' "$hdr" | awk '
            BEGIN { IGNORECASE=1; cl=0; ar=0 }
            /^HTTP\// { cl=0; ar=0 }
            /^content-length:[[:space:]]*[0-9]+/ { sub(/^content-length:[[:space:]]*/, ""); cl=$1 }
            /^accept-ranges:[[:space:]]*bytes/ { ar=1 }
            END { print cl+0, ar+0 }
        ')
    fi
    (( clen >= 4194304 && accept_ranges == 1 )) || return 1

    log_info "使用内置 curl (${threads} 线程分段，总计 $((clen / 1048576)) MiB) 下载: ${url}"
    local seg_dir="${out_part}.segs.$$"
    rm -rf "$seg_dir"
    mkdir -p "$seg_dir"

    local chunk=$(( (clen + threads - 1) / threads ))
    local pids=() seg_files=()
    local i s e seg
    for (( i = 0; i < threads; i++ )); do
        s=$(( i * chunk ))
        (( s < clen )) || break
        e=$(( s + chunk - 1 ))
        (( e >= clen )) && e=$(( clen - 1 ))
        seg="${seg_dir}/part.$(printf '%02d' "$i")"
        seg_files+=("$seg")
        curl -fsSL --connect-timeout 15 --retry 2 -r "${s}-${e}" -o "$seg" "$url" 2>/dev/null &
        pids+=($!)
    done

    local rc=0
    for pid in "${pids[@]}"; do
        if ! wait "$pid"; then
            rc=1
        fi
    done

    if [[ "$rc" -eq 0 ]]; then
        local total=0 sz=0
        for seg in "${seg_files[@]}"; do
            if [[ ! -f "$seg" ]]; then rc=1; break; fi
            sz="$(wc -c < "$seg" | tr -d ' ')"
            total=$(( total + sz ))
        done
        if [[ "$rc" -eq 0 && "$total" -eq "$clen" ]]; then
            cat "${seg_files[@]}" > "$out_part"
            rm -rf "$seg_dir"
            return 0
        fi
    fi

    rm -rf "$seg_dir" "$out_part"
    return 1
}

download_with_fallback() {
    local raw_url="$1"
    local out_file="$2"
    local multi_thread="${3:-0}"
    local mirrored
    mirrored="$(apply_gh_mirror "$raw_url")"

    command -v curl >/dev/null 2>&1 || die "在线下载需要 curl 工具。"
    mkdir -p "$(dirname "$out_file")"
    if [[ "$mirrored" != "$raw_url" ]]; then
        log_info "尝试通过镜像下载: ${mirrored}"
        if [[ "$multi_thread" -eq 1 ]] && download_multithread_url "$mirrored" "${out_file}.part" "$THREADS"; then
            mv -f "${out_file}.part" "$out_file"
            return 0
        fi
        if curl -fL --connect-timeout 15 --retry 2 -o "${out_file}.part" "$mirrored" && [[ -s "${out_file}.part" ]]; then
            mv -f "${out_file}.part" "$out_file"
            return 0
        fi
        log_warn "镜像下载失败，回退直连下载: ${raw_url}"
        rm -f "${out_file}.part"
    fi
    log_info "正在下载: ${raw_url}"
    if [[ "$multi_thread" -eq 1 ]] && download_multithread_url "$raw_url" "${out_file}.part" "$THREADS"; then
        mv -f "${out_file}.part" "$out_file"
        return 0
    fi
    curl -fL --connect-timeout 15 --retry 2 -o "${out_file}.part" "$raw_url"
    mv -f "${out_file}.part" "$out_file"
}

prepare_variant_tars() {
    declare -gA TAR_MAP=()
    declare -gA VARIANT_VERSIONS=()
    for v in "${VARIANTS[@]}"; do
        local ltar
        ltar="$(get_local_tar "$v")"
        if [[ -n "$ltar" ]]; then
            [[ -f "$ltar" ]] || die "指定的离线包不存在 ($v): ${ltar}"
            TAR_MAP["$v"]="$ltar"
            VARIANT_VERSIONS["$v"]="local:$(basename "$ltar")"
            log_info "版本 ${v} 使用本地离线包: ${ltar}"
        else
            local res tag url
            res="$(resolve_release "$v")"
            tag="${res%%|*}"
            url="${res#*|}"
            VARIANT_VERSIONS["$v"]="$tag"
            if [[ "$DRY_RUN" -eq 1 ]]; then
                log_info "[Dry-Run] 版本 ${v} 将下载: ${tag} -> ${url}"
                TAR_MAP["$v"]=""
            else
                local dl_path="${WORK_TMP}/${v}-${tag}.tar"
                download_with_fallback "$url" "$dl_path" 1
                TAR_MAP["$v"]="$dl_path"
            fi
        fi
    done
}

# verify_and_extract_tar <variant> <tarball> <ver_label> <out_kind: verify-only|full|system-only> [dest_dir]
verify_and_extract_tar() {
    local variant="$1"
    local tarball="$2"
    local version_label="$3"
    local out_kind="$4"
    local dest_dir="${5:-}"

    log_info "校验并解析压缩包 ($variant): $(basename "$tarball")"
    local listing kernel_entry system_entry kernel_md5_entry system_md5_entry
    listing="$(tar -tf "$tarball")" || die "无法读取 tar 包: $tarball"

    kernel_entry="$(echo "$listing" | grep -E '(^|.*/)target/KERNEL$' | head -n1 || true)"
    system_entry="$(echo "$listing" | grep -E '(^|.*/)target/SYSTEM$' | head -n1 || true)"
    kernel_md5_entry="$(echo "$listing" | grep -E '(^|.*/)target/KERNEL\.md5$' | head -n1 || true)"
    system_md5_entry="$(echo "$listing" | grep -E '(^|.*/)target/SYSTEM\.md5$' | head -n1 || true)"

    if [[ "$out_kind" == "system-only" ]]; then
        [[ -n "$system_entry" ]] || die "tar 包内未找到 target/SYSTEM: $tarball"
    else
        [[ -n "$kernel_entry" && -n "$system_entry" ]] || die "tar 包内未找到 target/KERNEL 或 target/SYSTEM: $tarball"
    fi

    local ex_dir="${WORK_TMP}/extract_${variant}_${out_kind}"
    rm -rf "$ex_dir"
    mkdir -p "$ex_dir"

    local extract_list=("$system_entry")
    [[ -n "$system_md5_entry" ]] && extract_list+=("$system_md5_entry")
    if [[ "$out_kind" != "system-only" && -n "$kernel_entry" ]]; then
        extract_list+=("$kernel_entry")
        [[ -n "$kernel_md5_entry" ]] && extract_list+=("$kernel_md5_entry")
    fi

    tar -xf "$tarball" -C "$ex_dir" "${extract_list[@]}"

    local s_src="${ex_dir}/${system_entry}"
    if [[ -n "$system_md5_entry" && -f "${ex_dir}/${system_md5_entry}" ]]; then
        local expected actual
        expected="$(awk '{print $1}' "${ex_dir}/${system_md5_entry}" | head -n1)"
        actual="$(md5sum "$s_src" | awk '{print $1}')"
        [[ "$expected" == "$actual" ]] || die "SYSTEM MD5 校验失败 ($variant): 期望 $expected 实际 $actual"
        log_info "  SYSTEM MD5 校验通过 ($actual)"
    fi

    if [[ "$out_kind" != "system-only" && -n "$kernel_entry" ]]; then
        local k_src="${ex_dir}/${kernel_entry}"
        if [[ -n "$kernel_md5_entry" && -f "${ex_dir}/${kernel_md5_entry}" ]]; then
            local expected actual
            expected="$(awk '{print $1}' "${ex_dir}/${kernel_md5_entry}" | head -n1)"
            actual="$(md5sum "$k_src" | awk '{print $1}')"
            [[ "$expected" == "$actual" ]] || die "KERNEL MD5 校验失败 ($variant): 期望 $expected 实际 $actual"
            log_info "  KERNEL MD5 校验通过 ($actual)"
        fi
    fi

    if [[ "$out_kind" == "full" ]]; then
        local v_dir="${dest_dir}/${variant}"
        mkdir -p "$v_dir"
        cp -f "${ex_dir}/${kernel_entry}" "${v_dir}/KERNEL.tmp"
        cp -f "$s_src" "${v_dir}/SYSTEM.tmp"
        mv -f "${v_dir}/KERNEL.tmp" "${v_dir}/KERNEL"
        mv -f "${v_dir}/SYSTEM.tmp" "${v_dir}/SYSTEM"
        [[ -n "$kernel_md5_entry" && -f "${ex_dir}/${kernel_md5_entry}" ]] && cp -f "${ex_dir}/${kernel_md5_entry}" "${v_dir}/KERNEL.md5"
        [[ -n "$system_md5_entry" && -f "${ex_dir}/${system_md5_entry}" ]] && cp -f "${ex_dir}/${system_md5_entry}" "${v_dir}/SYSTEM.md5"
        echo "$version_label" > "${v_dir}/VERSION"
    elif [[ "$out_kind" == "system-only" ]]; then
        local v_dir="${dest_dir}/${variant}"
        mkdir -p "$v_dir"
        cp -f "$s_src" "${v_dir}/SYSTEM.squashfs.tmp"
        mv -f "${v_dir}/SYSTEM.squashfs.tmp" "${v_dir}/SYSTEM.squashfs"
        echo "$version_label" > "${v_dir}/VERSION"
    fi
    rm -rf "$ex_dir"
}

generate_mount_storage_sh() {
    cat << 'EOF'
#!/bin/sh
# Managed by libreelec-multiboot
LE_SUBDIR=""
for _arg in $(cat /proc/cmdline); do
  case "$_arg" in
    le_storage=*) LE_SUBDIR="${_arg#*=}" ;;
  esac
done

if [ "$disk" = "le-subvol" ] && [ -n "$LE_SUBDIR" ]; then
  /usr/bin/busybox mount -o remount,rw /flash
  /usr/bin/busybox mkdir -p "/flash/${LE_SUBDIR}"
  /usr/bin/busybox mount --bind "/flash/${LE_SUBDIR}" /storage
elif [ -n "$LE_SUBDIR" ]; then
  /usr/bin/busybox mkdir -p /tmp/le_storage_root
  mount_part "$disk" "/tmp/le_storage_root" "rw,noatime"
  /usr/bin/busybox mkdir -p "/tmp/le_storage_root/${LE_SUBDIR}"
  /usr/bin/busybox mount --bind "/tmp/le_storage_root/${LE_SUBDIR}" /storage
  /usr/bin/busybox umount /tmp/le_storage_root
  /usr/bin/busybox rmdir /tmp/le_storage_root 2>/dev/null || true
else
  mount_part "$disk" "/storage" "rw,noatime"
fi
EOF
}

# ==============================================================================
# 模式 1: Debian / Ubuntu / 飞牛 FnOS 无 Docker 原生安装 (支持 1~3 分支 & 配套内核)
# ==============================================================================
emit_embedded_systemctl_shim() {
    cat << 'EOF'
#!/bin/sh
# kodi-dv-systemctl-shim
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
}

emit_embedded_start_kodi_sh() {
    if [[ -f "${SCRIPT_DIR}/../start-kodi.sh" ]]; then
        cat "${SCRIPT_DIR}/../start-kodi.sh"
        return 0
    fi
    cat << 'EOF'
#!/bin/sh
set -e

has_pending_restore() {
    for _f in /storage/.restore/*.tar /storage/.restore/*.tar.bz2 /storage/.restore/*.tar.gz /storage/.restore/*.tar.xz /storage/.restore/*.tar.zst; do
        [ -f "$_f" ] && return 0
    done
    return 1
}

apply_pending_restore_or_reset() {
    if has_pending_restore || [ -f /storage/.cache/reset_soft ] || [ -f /storage/.cache/reset_hard ]; then
        python3 - << 'PY'
import os, shutil, tarfile
RESTORE_DIR = "/storage/.restore"
SOFT_DIRS = ["/storage/.kodi", "/storage/.cache", "/storage/.config"]
EXTS = (".tar", ".tar.bz2", ".tar.gz", ".tar.xz", ".tar.zst")
def clear_dir_contents(path):
    if not os.path.isdir(path): return True
    with os.scandir(path) as it:
        for entry in it:
            try:
                if entry.is_symlink() or not entry.is_dir(follow_symlinks=False): os.unlink(entry.path)
                else: shutil.rmtree(entry.path)
            except OSError: pass
    return True
def find_backup():
    if not os.path.isdir(RESTORE_DIR): return None
    for name in sorted(os.listdir(RESTORE_DIR)):
        if name.endswith(EXTS) and os.path.isfile(os.path.join(RESTORE_DIR, name)):
            return os.path.join(RESTORE_DIR, name)
    return None
if os.path.isfile("/storage/.cache/reset_hard"):
    try: os.remove("/storage/.cache/reset_hard")
    except OSError: pass
    clear_dir_contents("/storage"); os.sync()
elif os.path.isfile("/storage/.cache/reset_soft"):
    try: os.remove("/storage/.cache/reset_soft")
    except OSError: pass
    for d in SOFT_DIRS: clear_dir_contents(d)
    os.sync()
else:
    bf = find_backup()
    if bf:
        if tarfile.is_tarfile(bf):
            for d in SOFT_DIRS: clear_dir_contents(d)
            with tarfile.open(bf, "r:*") as tf: tf.extractall(path="/", filter="fully_trusted")
        try: os.remove(bf)
        except OSError: pass
        os.sync()
PY
    fi
}

ensure_runtime_env() {
    mkdir -p /var
    if [ ! -L /var/run ]; then
        rm -rf /var/run
        ln -sfn /run /var/run
    fi
    mkdir -p /storage/.kodi/temp /storage/.kodi/userdata /storage/.cache /storage/.config /storage/.ssh /storage/backup /storage/.restore /var/log /run/libreelec /run/dbus
    if [ ! -s /storage/.cache/systemd-machine-id ] && [ -x /usr/bin/dbus-uuidgen ]; then
        /usr/bin/dbus-uuidgen --ensure=/storage/.cache/systemd-machine-id 2>/dev/null || true
    fi
    if [ -x /usr/bin/dbus-daemon ] && ! pgrep -x dbus-daemon >/dev/null 2>&1; then
        rm -f /run/dbus/pid /run/dbus/system_bus_socket
        /usr/bin/dbus-daemon --system --fork >/var/log/dbus.log 2>&1 || true
    fi
    [ -f /etc/ssl/cacert.pem.system ] && cp -f /etc/ssl/cacert.pem.system /run/libreelec/cacert.pem
    HAS_INTEL=0; HAS_AMD=0
    for vfile in /sys/class/drm/renderD*/device/vendor; do
        [ -f "$vfile" ] || continue
        case "$(cat "$vfile" 2>/dev/null || true)" in
            0x8086) HAS_INTEL=1 ;;
            0x1002) HAS_AMD=1 ;;
        esac
    done
    if [ -z "${LIBVA_DRIVER_NAME:-}" ] || [ "${LIBVA_DRIVER_NAME:-}" = "auto" ]; then
        if [ "$HAS_AMD" -eq 1 ] && [ "$HAS_INTEL" -eq 0 ]; then export LIBVA_DRIVER_NAME=radeonsi
        elif [ "$HAS_INTEL" -eq 1 ]; then export LIBVA_DRIVER_NAME=iHD
        fi
    fi
    for bdj_bin in /usr/bin/bdj-service /usr/lib/kodi/bdj-service /usr/libexec/bdj-service; do
        if [ -x "$bdj_bin" ] && ! pgrep -f "$(basename "$bdj_bin")" >/dev/null 2>&1; then
            "$bdj_bin" >/var/log/bdj-service.log 2>&1 &
        fi
    done
    rm -f /storage/.kodi/temp/*.lock
}

KODI_PID=""
STOP_REQUESTED=0
trap 'STOP_REQUESTED=1; [ -n "$KODI_PID" ] && kill -TERM "$KODI_PID" 2>/dev/null || true' TERM INT

while :; do
    apply_pending_restore_or_reset
    ensure_runtime_env
    rm -f /run/libreelec/.kodi-restart
    /usr/lib/kodi/kodi.bin --standalone -fs --audio-backend=alsa "$@" &
    KODI_PID=$!
    set +e; wait "$KODI_PID"; KODI_RC=$?; set -e
    KODI_PID=""
    [ "$STOP_REQUESTED" -eq 1 ] && exit "$KODI_RC"
    if [ -f /run/libreelec/.kodi-restart ] || has_pending_restore || [ -f /storage/.cache/reset_soft ] || [ -f /storage/.cache/reset_hard ]; then
        rm -f /run/libreelec/.kodi-restart
        continue
    fi
    exit "$KODI_RC"
done
EOF
}

run_mode_native() {
    NATIVE_STORAGE_ROOT="${NATIVE_STORAGE_ROOT%/}"
    [[ -n "$NATIVE_STORAGE_ROOT" ]] || NATIVE_STORAGE_ROOT="/var/lib/libreelec-hades"

    if [[ "$UNINSTALL_MODE" -eq 1 ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[Dry-Run] 模式 1 卸载: 将调用 kodi-dv uninstall $( [[ "$PURGE_MODE" -eq 1 ]] && echo '--purge' )"
            return 0
        fi
        [[ "$(id -u)" -eq 0 ]] || die "卸载模式 1 需要 root 权限。"
        if command -v kodi-dv >/dev/null 2>&1; then
            local uargs=()
            [[ "$PURGE_MODE" -eq 1 ]] && uargs+=(--purge)
            kodi-dv uninstall "${uargs[@]}"
        else
            systemctl stop libreelec-hades.service 2>/dev/null || true
            systemctl disable libreelec-hades.service 2>/dev/null || true
            rm -f /etc/systemd/system/libreelec-hades.service /usr/local/bin/kodi-dv
            rm -rf "$NATIVE_INSTALL_DIR" /etc/libreelec-hades /var/cache/libreelec-hades /var/cache/kodi-dv
            [[ "$PURGE_MODE" -eq 1 ]] && rm -rf "$NATIVE_STORAGE_ROOT"
            systemctl daemon-reload || true
        fi
        return 0
    fi

    if [[ -n "$REMOVE_VARIANT" ]]; then
        case "$REMOVE_VARIANT" in hades|flhs|cb1) ;; *) die "--remove-variant 无效: $REMOVE_VARIANT" ;; esac
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[Dry-Run] 模式 1 将移除分支 ${REMOVE_VARIANT} (${NATIVE_INSTALL_DIR}/variants/${REMOVE_VARIANT})"
            return 0
        fi
        [[ "$(id -u)" -eq 0 ]] || die "需要 root 权限。"
        local remaining=() v
        for v in hades flhs cb1; do
            [[ "$v" == "$REMOVE_VARIANT" ]] && continue
            [[ -f "${NATIVE_INSTALL_DIR}/variants/${v}/SYSTEM.squashfs" ]] && remaining+=("$v")
        done
        [[ ${#remaining[@]} -gt 0 ]] || die "不能移除最后一个分支 '${REMOVE_VARIANT}'；如需完全卸载请用 --uninstall。"
        rm -rf "${NATIVE_INSTALL_DIR}/variants/${REMOVE_VARIANT}"
        [[ "$PURGE_MODE" -eq 1 ]] && rm -rf "${NATIVE_STORAGE_ROOT}/${REMOVE_VARIANT}"
        if [[ -f /etc/libreelec-hades/config.env ]]; then
            # shellcheck disable=SC1091
            source /etc/libreelec-hades/config.env
            if [[ "${ACTIVE_VARIANT:-}" == "$REMOVE_VARIANT" ]]; then
                kodi-dv switch "${remaining[0]}" --no-reboot
            fi
        fi
        log_info "已从模式 1 移除分支: ${REMOVE_VARIANT}"
        return 0
    fi

    parse_variants_list
    resolve_offline_tars

    if [[ "$DRY_RUN" -eq 0 ]]; then
        [[ "$(id -u)" -eq 0 ]] || die "模式 1 安装需要 root 权限（预演检查可加 --dry-run）。"
        [[ "$(uname -m)" == "x86_64" ]] || die "仅支持 x86_64 架构。"
        if [[ ! -f /etc/debian_version ]] || ! command -v dpkg >/dev/null 2>&1; then
            die "模式 1 (native) 适用于 Debian / Ubuntu / 飞牛 FnOS。"
        fi
        for req in unshare mount chroot sha256sum md5sum tar systemctl; do
            command -v "$req" >/dev/null 2>&1 || die "缺少必要系统工具: ${req}"
        done
    else
        for req in tar md5sum; do
            command -v "$req" >/dev/null 2>&1 || die "缺少必要工具: ${req}"
        done
    fi

    WORK_TMP="$(mktemp -d /tmp/le-native-multi.XXXXXX)"
    prepare_variant_tars

    for v in "${VARIANTS[@]}"; do
        if [[ -n "${TAR_MAP[$v]}" ]]; then
            verify_and_extract_tar "$v" "${TAR_MAP[$v]}" "${VARIANT_VERSIONS[$v]}" "system-only" "${WORK_TMP}/verify_dummy"
            rm -rf "${WORK_TMP}/verify_dummy"
        fi
    done

    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo ""
        echo "==================== [DRY-RUN] 模式 1 (native) 执行计划 ===================="
        echo "  模式       : $( [[ "$UPDATE_MODE" -eq 1 ]] && echo "增量更新/追加" || echo "Debian/Ubuntu/FnOS 无 Docker 原生安装" )"
        echo "  安装分支   : ${VARIANTS[*]} (默认激活: ${DEFAULT_VARIANT})"
        echo "  分支镜像   : ${NATIVE_INSTALL_DIR}/variants/<${VARIANTS[*]// /|}>/SYSTEM.squashfs"
        echo "  存储根目录 : ${NATIVE_STORAGE_ROOT}/<${VARIANTS[*]// /|}>"
        echo "  内核策略   : ${NATIVE_KERNEL_MODE} (支持按各分支拉取对应 -dv/-hades-dv/-cb1-dv 内核或飞牛模块)"
        echo "============================================================================"
        return 0
    fi

    local was_active=0
    systemctl is-active --quiet libreelec-hades.service 2>/dev/null && was_active=1
    if [[ "$was_active" -eq 1 ]]; then
        systemctl stop libreelec-hades.service || true
    fi

    mkdir -p "${NATIVE_INSTALL_DIR}/variants" "${NATIVE_INSTALL_DIR}/shims" "${NATIVE_STORAGE_ROOT}" /etc/libreelec-hades

    # 1. 部署 shims（使任意官方原版 SYSTEM 直接具备设定跳转/备份还原/systemctl 兼容能力）
    emit_embedded_start_kodi_sh > "${NATIVE_INSTALL_DIR}/shims/start-kodi.sh"
    emit_embedded_systemctl_shim > "${NATIVE_INSTALL_DIR}/shims/systemctl-shim"
    chmod 0755 "${NATIVE_INSTALL_DIR}/shims/start-kodi.sh" "${NATIVE_INSTALL_DIR}/shims/systemctl-shim"

    # 2. 部署升级版 kodi-dv 管理工具
    if [[ -f "${SCRIPT_DIR}/../native/kodi-dv" ]]; then
        install -m 0755 "${SCRIPT_DIR}/../native/kodi-dv" /usr/local/bin/kodi-dv
    else
        download_with_fallback "https://github.com/${SELF_REPO}/releases/download/native-hades-dv/kodi-dv" "${WORK_TMP}/kodi-dv"
        install -m 0755 "${WORK_TMP}/kodi-dv" /usr/local/bin/kodi-dv
    fi

    # 3. 提取各选定分支的 SYSTEM.squashfs 与独立存储目录
    for v in "${VARIANTS[@]}"; do
        mkdir -p "${NATIVE_STORAGE_ROOT}/${v}"
        log_info "正在部署模式 1 分支 ${v} (${VARIANT_VERSIONS[$v]})..."
        verify_and_extract_tar "$v" "${TAR_MAP[$v]}" "${VARIANT_VERSIONS[$v]}" "system-only" "${NATIVE_INSTALL_DIR}/variants"
    done

    # 4. 写入/更新配置文件与 systemd 服务
    local media_mounts="/media:/var/media"
    for m in "${NATIVE_EXTRA_MEDIA[@]}"; do
        media_mounts+=" ${m}"
    done
    local active_v="$DEFAULT_VARIANT"
    if [[ "$UPDATE_MODE" -eq 1 && -f /etc/libreelec-hades/config.env ]]; then
        # shellcheck disable=SC1091
        source /etc/libreelec-hades/config.env
        [[ -n "${ACTIVE_VARIANT:-}" && -f "${NATIVE_INSTALL_DIR}/variants/${ACTIVE_VARIANT}/SYSTEM.squashfs" ]] && active_v="$ACTIVE_VARIANT"
        [[ -n "${MEDIA_MOUNTS:-}" && ${#NATIVE_EXTRA_MEDIA[@]} -eq 0 ]] && media_mounts="$MEDIA_MOUNTS"
    fi

    cat > /etc/libreelec-hades/config.env << EOF
INSTALL_DIR="${NATIVE_INSTALL_DIR}"
STORAGE_ROOT="${NATIVE_STORAGE_ROOT}"
STORAGE_DIR="${NATIVE_STORAGE_ROOT}/${active_v}"
ACTIVE_VARIANT="${active_v}"
MEDIA_MOUNTS="${media_mounts}"
LIBVA_DRIVER_NAME="auto"
STOP_DISPLAY_MANAGER="auto"
GH_MIRROR="${GH_MIRROR}"
GITHUB_REPO="${SELF_REPO}"
KODI_EXTRA_ARGS=""
EOF

    ln -sfn "${NATIVE_INSTALL_DIR}/variants/${active_v}/SYSTEM.squashfs" "${NATIVE_INSTALL_DIR}/SYSTEM.squashfs"
    cp -f "${NATIVE_INSTALL_DIR}/variants/${active_v}/VERSION" "${NATIVE_INSTALL_DIR}/VERSION"

    cat > /etc/systemd/system/libreelec-hades.service << 'EOF'
[Unit]
Description=LibreELEC Dolby Vision (Native SquashFS Containerless)
After=network-online.target systemd-udev-settle.service
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/kodi-dv _run
ExecStopPost=/usr/local/bin/kodi-dv _post-stop
Restart=on-failure
RestartSec=3
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable libreelec-hades.service >/dev/null 2>&1 || true

    # 5. 安装对应分支宿主机内核 / 飞牛模块
    if [[ "$NATIVE_KERNEL_MODE" != "none" ]]; then
        local km_flag=""
        case "$NATIVE_KERNEL_MODE" in
            full) km_flag="--full-kernel" ;;
            safe) km_flag="--safe-boot" ;;
            fnos) km_flag="--fnos-dv" ;;
        esac
        for v in "${VARIANTS[@]}"; do
            local k_args=(--variant "$v")
            [[ -n "$km_flag" ]] && k_args+=("$km_flag")
            [[ -n "$OFFLINE_DIR" ]] && k_args+=(--offline "$OFFLINE_DIR")
            [[ "$v" != "$active_v" ]] && k_args+=(--no-activate)
            log_info "安装/缓存分支 ${v} 配套宿主机内核或驱动模块..."
            if ! /usr/local/bin/kodi-dv kernel-install "${k_args[@]}"; then
                log_warn "分支 ${v} 的宿主机内核/模块暂未获取成功，已继续部署用户态（可稍后用 kodi-dv kernel-install --variant ${v} 补装）。"
            fi
        done
    fi

    if [[ "$NATIVE_NO_START" -eq 0 ]] && [[ "$was_active" -eq 1 || "$NATIVE_KERNEL_MODE" == "none" ]]; then
        systemctl start libreelec-hades.service || true
    fi

    echo ""
    echo "==================== 模式 1 (native) 部署完成 ===================="
    /usr/local/bin/kodi-dv list
    echo ""
    echo "常用管理命令："
    echo "  kodi-dv list                 查看所有分支、存储及配套内核"
    echo "  sudo kodi-dv switch <分支>   一键切换 branches + 联动切换内核/驱动"
    echo "  sudo kodi-dv start / stop    手动启停 Kodi 服务"
    echo "=================================================================="
}

# ==============================================================================
# 模式 2: 专用多启动 U 盘 / 独立硬盘 / .img 制作与更新
# ==============================================================================
part_path() {
    local dev="$1" num="$2"
    if [[ "$dev" =~ [0-9]$ ]]; then echo "${dev}p${num}"; else echo "${dev}${num}"; fi
}

parse_size_bytes() {
    local raw="$1"
    if command -v numfmt >/dev/null 2>&1; then
        numfmt --from=iec "${raw%B}" 2>/dev/null || return 1
    else
        local num="${raw%[GgMmKk]}" unit="${raw#$num}"
        [[ "$num" =~ ^[0-9]+$ ]] || return 1
        case "$unit" in
            G|g) echo $(( num * 1024 * 1024 * 1024 )) ;;
            M|m) echo $(( num * 1024 * 1024 )) ;;
            K|k) echo $(( num * 1024 )) ;;
            "")  echo "$num" ;;
            *)   return 1 ;;
        esac
    fi
}

check_device_safety() {
    local dev="$1"
    [[ -b "$dev" ]] || die "目标块设备不存在: ${dev}"
    local dev_real root_src root_pk root_disk
    dev_real="$(readlink -f "$dev")"
    if command -v findmnt >/dev/null 2>&1; then
        root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
        if [[ -n "$root_src" && -b "$root_src" ]]; then
            root_pk="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n1 || true)"
            if [[ -n "$root_pk" ]]; then
                root_disk="$(readlink -f "/dev/${root_pk}")"
                [[ "$dev_real" == "$root_disk" ]] && die "安全拒绝：${dev} 是当前系统根分区所在磁盘！"
            fi
        fi
    fi
    local dev_bytes min_bytes
    dev_bytes="$(lsblk -b -dn -o SIZE "$dev" 2>/dev/null || echo 0)"
    min_bytes=$(( 6 * 1024 * 1024 * 1024 ))
    (( dev_bytes >= min_bytes )) || die "目标设备容量不足 6 GiB。"

    if [[ "$UPDATE_MODE" -eq 0 && -z "$REMOVE_VARIANT" ]]; then
        local mounted_parts
        mounted_parts="$(lsblk -ln -o NAME,MOUNTPOINT "$dev" | awk '$2 != "" {print $1 " -> " $2}')"
        [[ -z "$mounted_parts" ]] || die "目标设备存在已挂载的分区，请先卸载：\n${mounted_parts}"
    fi
}

generate_disk_le_switch_sh() {
    cat << 'EOF'
#!/bin/sh
set -eu
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
GRUBENV="${LE_GRUBENV_OVERRIDE:-${SCRIPT_DIR}/boot/grub/grubenv}"
REMOUNT_FLASH_RO=0

if [ ! -e "$GRUBENV" ] && [ -f /flash/boot/grub/grubenv ]; then
    GRUBENV="/flash/boot/grub/grubenv"
fi

is_flash_ro() {
    awk '$2 == "/flash" { if ($4 ~ /(^|,)ro(,|$)/) exit 0; else exit 1 }' /proc/mounts 2>/dev/null
}

prepare_rw() {
    if [ "$GRUBENV" = "/flash/boot/grub/grubenv" ] && is_flash_ro; then
        mount -o remount,rw /flash
        REMOUNT_FLASH_RO=1
    fi
}

restore_ro() {
    sync
    if [ "$REMOUNT_FLASH_RO" -eq 1 ]; then
        mount -o remount,ro /flash 2>/dev/null || true
    fi
}

write_grubenv() {
    mode="$1"; key="$2"; val="${3:-}"
    dir="$(dirname "$GRUBENV")"
    mkdir -p "$dir"
    tmp="${GRUBENV}.tmp.$$"
    {
        printf '# GRUB Environment Block\n'
        if [ -f "$GRUBENV" ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    ""|\#*) continue ;;
                    "${key}="*) continue ;;
                    *) printf '%s\n' "$line" ;;
                esac
            done < "$GRUBENV"
        fi
        [ "$mode" = "set" ] && printf '%s=%s\n' "$key" "$val"
    } > "$tmp"
    cur_size="$(wc -c < "$tmp" | tr -d ' ')"
    if [ "$cur_size" -gt 1024 ]; then rm -f "$tmp"; echo "[错误] grubenv 超过 1024 字节" >&2; exit 1; fi
    pad=$((1024 - cur_size))
    [ "$pad" -gt 0 ] && dd if=/dev/zero bs=1 count="$pad" 2>/dev/null | tr '\0' '#' >> "$tmp"
    final_size="$(wc -c < "$tmp" | tr -d ' ')"
    [ "$final_size" -eq 1024 ] || { rm -f "$tmp"; echo "[错误] grubenv 长度非 1024 字节" >&2; exit 1; }
    mv -f "$tmp" "$GRUBENV"
}

if [ $# -lt 1 ]; then
    echo "用法: $0 <status|hades|flhs|cb1> [--no-reboot] [--default]"
    exit 1
fi

TARGET="$1"; shift
NO_REBOOT=0; SET_DEFAULT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-reboot) NO_REBOOT=1 ;;
        --default)   SET_DEFAULT=1 ;;
        *) echo "未知选项: $1" >&2; exit 1 ;;
    esac
    shift
done

if [ "$TARGET" = "status" ]; then
    echo "=== LibreELEC 多启动盘状态 ==="
    for v in hades flhs cb1; do
        for vf in "${SCRIPT_DIR}/${v}/VERSION" "/flash/${v}/VERSION"; do
            if [ -f "$vf" ]; then
                printf "  [已安装] %-6s : %s\n" "$v" "$(cat "$vf")"
                break
            fi
        done
    done
    echo "  grubenv 路径    : $GRUBENV"
    [ -f "$GRUBENV" ] && grep -E '^(saved_entry|next_entry)=' "$GRUBENV" 2>/dev/null || true
    exit 0
fi

case "$TARGET" in
    hades|flhs|cb1) ENTRY_ID="le-${TARGET}" ;;
    *) echo "[错误] 未知版本 '${TARGET}'，可选: status, hades, flhs, cb1" >&2; exit 1 ;;
esac

prepare_rw
if [ "$SET_DEFAULT" -eq 1 ]; then
    write_grubenv set saved_entry "$ENTRY_ID"
    write_grubenv unset next_entry
    echo "[完成] 已将默认启动项永久设为: ${ENTRY_ID}"
else
    write_grubenv set next_entry "$ENTRY_ID"
    echo "[完成] 已将下次启动项设为: ${ENTRY_ID}"
fi
restore_ro

if [ "$NO_REBOOT" -eq 0 ]; then
    echo "正在重启进入 ${ENTRY_ID}..."
    reboot
fi
EOF
}

write_initial_grubenv() {
    local grubenv_path="$1" default_id="$2"
    LE_GRUBENV_OVERRIDE="$grubenv_path" sh -c '
        tmp="${LE_GRUBENV_OVERRIDE}.tmp.$$"
        { printf "# GRUB Environment Block\nsaved_entry=%s\n" "'"$default_id"'"; } > "$tmp"
        cur="$(wc -c < "$tmp" | tr -d " ")"
        pad=$((1024 - cur))
        dd if=/dev/zero bs=1 count="$pad" 2>/dev/null | tr "\0" "#" >> "$tmp"
        mv -f "$tmp" "$LE_GRUBENV_OVERRIDE"
    '
}

install_disk_grub_theme() {
    local boot_mnt="$1"
    local dest="${boot_mnt}/boot/grub"
    mkdir -p "$dest"
    if [[ -f "${SCRIPT_DIR}/theme/theme.txt" ]]; then
        log_info "安装本地深色影院风 GRUB2 主题..."
        rm -rf "${dest}/theme"
        mkdir -p "${dest}/theme"
        cp -rf "${SCRIPT_DIR}/theme/"* "${dest}/theme/"
        rm -f "${dest}/theme/generate-theme.py"
        return 0
    fi
    local theme_tgz="${WORK_TMP}/multiboot-theme.tar.gz"
    local theme_url="https://github.com/${SELF_REPO}/releases/download/multiboot-tools/multiboot-theme.tar.gz"
    if command -v curl >/dev/null 2>&1 && download_with_fallback "$theme_url" "$theme_tgz" 2>/dev/null; then
        rm -rf "${dest}/theme"
        tar -xzf "$theme_tgz" -C "$dest"
        log_info "已下载安装深色影院风 GRUB2 主题。"
    else
        log_warn "未能获取图形主题包，将自动使用图形后备/纯文本启动菜单。"
    fi
}

generate_disk_grub_cfg() {
    local boot_uuid="$1" storage_uuid="$2" default_var="$3" boot_dir="$4" fixed_default="${5:-0}"
    cat << EOF
# Generated by install-libreelec.sh (--mode disk)
insmod part_gpt
insmod part_msdos
insmod fat
insmod loadenv
insmod all_video
insmod gfxterm
insmod gfxmenu
insmod png
insmod font

set timeout=8
set default="le-${default_var}"
set gfxmode=1920x1080,1280x720,auto
set gfxpayload=keep

if terminal_output gfxterm; then
    set _le_theme=""
    if [ -f /boot/grub/theme/theme.txt ]; then
        set _le_theme="/boot/grub/theme"
    elif [ -f (memdisk)/boot/grub/theme/theme.txt ]; then
        set _le_theme="(memdisk)/boot/grub/theme"
    fi
    if [ -n "\${_le_theme}" ]; then
        loadfont \${_le_theme}/fonts/jost-18.pf2
        loadfont \${_le_theme}/fonts/jost-26.pf2
        loadfont \${_le_theme}/fonts/jost-35.pf2
        set theme=\${_le_theme}/theme.txt
    fi
fi

EOF
    if [[ "$fixed_default" -eq 0 ]]; then
        cat << EOF
function savedefault {
    if [ -z "\${boot_once}" ]; then
        saved_entry="\${chosen}"
        save_env saved_entry
    fi
}

EOF
    fi
    cat << EOF
if [ -s /boot/grub/grubenv ]; then
    load_env
    if [ -n "\${next_entry}" ]; then
        set default="\${next_entry}"
        set next_entry=
        save_env next_entry
        set boot_once=true
    elif [ -n "\${saved_entry}" ]; then
        set default="\${saved_entry}"
    fi
fi

EOF
    local menu_variants=()
    if [[ "$boot_dir" == "DRYRUN" ]]; then
        menu_variants=("${VARIANTS[@]}")
    else
        for v in hades flhs cb1; do
            [[ -f "${boot_dir}/${v}/KERNEL" && -f "${boot_dir}/${v}/SYSTEM" ]] && menu_variants+=("$v")
        done
    fi
    for v in "${menu_variants[@]}"; do
        local title ver_str=""
        title="$(variant_title "$v")"
        if [[ "$boot_dir" != "DRYRUN" && -f "${boot_dir}/${v}/VERSION" ]]; then
            ver_str=" $(cat "${boot_dir}/${v}/VERSION")"
        else
            ver_str=" (${VARIANT_VERSIONS[$v]:-latest})"
        fi
        echo "menuentry \"${title}${ver_str}\" --class ${v} --id \"le-${v}\" {"
        [[ "$fixed_default" -eq 0 ]] && echo "    savedefault"
        cat << EOF
    terminal_output console
    search --no-floppy --fs-uuid --set=root ${boot_uuid}
    linux /${v}/KERNEL boot=UUID=${boot_uuid} disk=UUID=${storage_uuid} SYSTEM_IMAGE=${v}/SYSTEM le_storage=${v} quiet
}

EOF
    done
}

sync_disk_hades_grub_mirror() {
    local boot_dir="$1"
    local boot_uuid="$2"
    local storage_uuid="$3"
    local mirror_file="${boot_dir}/grub.cfg"
    if [[ -f "${boot_dir}/hades/KERNEL" && -f "${boot_dir}/hades/SYSTEM" && -n "$storage_uuid" ]]; then
        cat << EOF > "$mirror_file"
# Mirror for LibreELEC Hades 2.0+ boot-menu verification (hades_menu_lines).
# Active GRUB2 multi-boot menu lives at /boot/grub/grub.cfg.
set default="Hades"

menuentry "Hades" {
    search --no-floppy --fs-uuid --set=root ${boot_uuid}
    linux /hades/KERNEL boot=UUID=${boot_uuid} disk=UUID=${storage_uuid} SYSTEM_IMAGE=hades/SYSTEM le_storage=hades quiet
}
EOF
    elif [[ -f "$mirror_file" ]] && head -n 1 "$mirror_file" 2>/dev/null | grep -q '^# Mirror for LibreELEC Hades 2\.0+'; then
        rm -f "$mirror_file"
    fi
}

run_mode_disk() {
    [[ -n "$DISK_DEVICE" || -n "$DISK_IMAGE" || -n "$DISK_BOOT_PART" ]] || die "模式 2 必须指定 --device <设备> 或 --image <镜像>。"
    [[ -n "$DISK_DEVICE" && -n "$DISK_IMAGE" ]] && die "--device 与 --image 不能同时指定。"
    [[ -n "$DISK_BOOT_PART" && "$UPDATE_MODE" -eq 0 && -z "$REMOVE_VARIANT" && -z "$DISK_SET_DEFAULT" ]] && die "--boot-part 仅可与 --update / --remove-variant / --set-default 联用。"

    if [[ -n "$DISK_SET_DEFAULT" ]]; then
        case "$DISK_SET_DEFAULT" in
            hades|flhs|cb1) ;;
            *) die "--set-default 必须为 hades、flhs 或 cb1。" ;;
        esac
    fi

    parse_variants_list
    resolve_offline_tars

    local min_boot_mib=3072
    [[ ${#VARIANTS[@]} -eq 1 ]] && min_boot_mib=1536
    if ! [[ "$DISK_BOOT_SIZE_MIB" =~ ^[0-9]+$ ]] || (( DISK_BOOT_SIZE_MIB < min_boot_mib )); then
        die "--boot-size 对于当前选择的 ${#VARIANTS[@]} 个版本至少需要 ${min_boot_mib} MiB。"
    fi

    if [[ -n "$DISK_IMAGE" ]]; then
        local img_bytes min_img_bytes=$(( 6 * 1024 * 1024 * 1024 ))
        img_bytes="$(parse_size_bytes "$DISK_IMAGE_SIZE")" || die "无法解析 --image-size: ${DISK_IMAGE_SIZE}"
        (( img_bytes >= min_img_bytes )) || die "--image-size 至少需要 6G。"
    fi

    [[ -n "$DISK_GRUB_EFI" && ! -f "$DISK_GRUB_EFI" ]] && die "指定的 --grub-efi 不存在: ${DISK_GRUB_EFI}"

    if [[ "$DRY_RUN" -eq 0 ]]; then
        [[ "$(id -u)" -eq 0 ]] || die "实际写盘需要 root 权限，请使用 sudo 运行 (预演可加 --dry-run)。"
        for req in tar md5sum mount umount blkid; do
            command -v "$req" >/dev/null 2>&1 || die "缺少必要工具: ${req}"
        done
        if [[ "$UPDATE_MODE" -eq 0 && -z "$REMOVE_VARIANT" && -z "$DISK_SET_DEFAULT" ]]; then
            for req in parted mkfs.vfat mkfs.ext4 lsblk; do
                command -v "$req" >/dev/null 2>&1 || die "缺少必要工具: ${req}"
            done
        fi
        [[ -n "$DISK_IMAGE" ]] && { command -v losetup >/dev/null 2>&1 || die "--image 模式需要 losetup。"; }
        if [[ "$UPDATE_MODE" -eq 0 && -z "$REMOVE_VARIANT" && -z "$DISK_SET_DEFAULT" && "$DISK_NO_BOOTLOADER" -eq 0 && -z "$DISK_GRUB_EFI" ]]; then
            if ! command -v grub-install >/dev/null 2>&1 || [[ ! -d /usr/lib/grub/x86_64-efi ]]; then
                die "缺少 grub-install 或 /usr/lib/grub/x86_64-efi。请安装 grub-efi-amd64-bin 或传 --grub-efi。"
            fi
        fi
    else
        for req in tar md5sum; do
            command -v "$req" >/dev/null 2>&1 || die "缺少必要工具: ${req}"
        done
    fi

    WORK_TMP="$(mktemp -d /tmp/le-disk-multi.XXXXXX)"

    if [[ -z "$REMOVE_VARIANT" && -z "$DISK_SET_DEFAULT" ]]; then
        prepare_variant_tars
        for v in "${VARIANTS[@]}"; do
            if [[ -n "${TAR_MAP[$v]}" ]]; then
                verify_and_extract_tar "$v" "${TAR_MAP[$v]}" "${VARIANT_VERSIONS[$v]}" "verify-only"
            fi
        done
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo ""
        echo "==================== [DRY-RUN] 模式 2 (disk) 执行计划 ===================="
        echo "  目标       : ${DISK_IMAGE:-${DISK_DEVICE:-$DISK_BOOT_PART}}"
        if [[ -n "$REMOVE_VARIANT" ]]; then
            echo "  操作       : 从启动盘移除分支 ${REMOVE_VARIANT}"
        elif [[ -n "$DISK_SET_DEFAULT" ]]; then
            echo "  操作       : 修改默认启动分支为 ${DISK_SET_DEFAULT} (fixed_default=${DISK_FIXED_DEFAULT})"
        else
            echo "  操作       : $( [[ "$UPDATE_MODE" -eq 1 ]] && echo "增量更新/追加" || echo "全新 GPT 分区制作" )"
            echo "  选定分支   : ${VARIANTS[*]} (默认: ${DEFAULT_VARIANT}, fixed_default=${DISK_FIXED_DEFAULT})"
            echo "  GPT 分区   : p1 1-2MiB(bios_grub) | p2 2-$((2 + DISK_BOOT_SIZE_MIB))MiB(LE_BOOT FAT32) | p3 剩余(LE_STORAGE ext4)"
            echo ""
            echo "--- 生成的 grub.cfg 预览 ---"
            generate_disk_grub_cfg "DRY-RUN-BOOT-UUID" "DRY-RUN-STORAGE-UUID" "$DEFAULT_VARIANT" "DRYRUN" "$DISK_FIXED_DEFAULT"
        fi
        echo "=========================================================================="
        return 0
    fi

    local target_dev="$DISK_DEVICE" part_boot="" part_storage=""
    if [[ -n "$DISK_IMAGE" ]]; then
        if [[ "$UPDATE_MODE" -eq 1 || -n "$REMOVE_VARIANT" || -n "$DISK_SET_DEFAULT" ]]; then
            [[ -f "$DISK_IMAGE" ]] || die "镜像文件不存在: ${DISK_IMAGE}"
        else
            log_info "创建稀疏镜像: ${DISK_IMAGE} (${DISK_IMAGE_SIZE})"
            mkdir -p "$(dirname "$DISK_IMAGE")"
            truncate -s "$DISK_IMAGE_SIZE" "$DISK_IMAGE"
        fi
        LOOP_DEV="$(losetup --partscan --find --show "$DISK_IMAGE")"
        target_dev="$LOOP_DEV"
    elif [[ -n "$DISK_DEVICE" ]]; then
        check_device_safety "$DISK_DEVICE"
        target_dev="$DISK_DEVICE"
    fi

    if [[ "$UPDATE_MODE" -eq 0 && -z "$REMOVE_VARIANT" && -z "$DISK_SET_DEFAULT" ]]; then
        if [[ -n "$DISK_DEVICE" && "$ASSUME_YES" -eq 0 ]]; then
            echo ""
            lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINT "$target_dev"
            echo "警告：即将清空设备 ${target_dev} 的所有数据并重建 GPT 分区表！"
            printf "请输入大写的 YES 确认继续: "
            read -r confirm
            [[ "$confirm" == "YES" ]] || die "用户取消操作。"
        fi
        local boot_end_mib=$((2 + DISK_BOOT_SIZE_MIB))
        parted -s "$target_dev" mklabel gpt
        parted -s "$target_dev" mkpart biosboot 1MiB 2MiB
        parted -s "$target_dev" set 1 bios_grub on
        parted -s "$target_dev" mkpart LE_BOOT fat32 2MiB "${boot_end_mib}MiB"
        parted -s "$target_dev" set 2 esp on
        parted -s "$target_dev" mkpart LE_STORAGE ext4 "${boot_end_mib}MiB" 100%
        partprobe "$target_dev" 2>/dev/null || true
        udevadm settle 2>/dev/null || sleep 2

        part_boot="$(part_path "$target_dev" 2)"
        part_storage="$(part_path "$target_dev" 3)"
        mkfs.vfat -F 32 -n LE_BOOT "$part_boot" >/dev/null
        mkfs.ext4 -F -q -O ^orphan_file -m 0 -L LE_STORAGE "$part_storage"
    else
        if [[ -n "$DISK_BOOT_PART" ]]; then
            part_boot="$DISK_BOOT_PART"
        else
            part_boot="$(blkid -L LE_BOOT "$target_dev"* 2>/dev/null | head -n1 || true)"
            [[ -z "$part_boot" ]] && part_boot="$(part_path "$target_dev" 2)"
            [[ ! -b "$part_boot" ]] && part_boot="$(part_path "$target_dev" 1)"
        fi
        [[ -b "$part_boot" ]] || die "未找到 LE_BOOT 分区。"
        part_storage="$(blkid -L LE_STORAGE "$target_dev"* 2>/dev/null | head -n1 || true)"
        [[ -z "$part_storage" && -n "$target_dev" ]] && part_storage="$(part_path "$target_dev" 3)"
    fi

    BOOT_MNT="${WORK_TMP}/mnt_boot"
    STORAGE_MNT="${WORK_TMP}/mnt_storage"
    mkdir -p "$BOOT_MNT" "$STORAGE_MNT"
    mount "$part_boot" "$BOOT_MNT"
    local boot_uuid storage_uuid
    boot_uuid="$(blkid -s UUID -o value "$part_boot")"

    if [[ -n "$part_storage" && -b "$part_storage" ]]; then
        storage_uuid="$(blkid -s UUID -o value "$part_storage")"
        if [[ -z "$DISK_SET_DEFAULT" ]]; then
            mount "$part_storage" "$STORAGE_MNT"
            for v in hades flhs cb1; do mkdir -p "${STORAGE_MNT}/${v}"; done
            mkdir -p "${STORAGE_MNT}/media-shared"
            if [[ -n "$REMOVE_VARIANT" && "$PURGE_MODE" -eq 1 ]]; then
                rm -rf "${STORAGE_MNT:?}/${REMOVE_VARIANT}"
            fi
            umount "$STORAGE_MNT"
        fi
    else
        storage_uuid="$(grep -oE 'disk=UUID=[^ ]+' "${BOOT_MNT}/boot/grub/grub.cfg" 2>/dev/null | head -n1 | cut -d= -f3 || true)"
        [[ -n "$storage_uuid" ]] || die "无法确定 LE_STORAGE UUID。"
    fi

    local effective_fixed="$DISK_FIXED_DEFAULT"
    if [[ "$UPDATE_MODE" -eq 1 || -n "$REMOVE_VARIANT" ]] && [[ -f "${BOOT_MNT}/boot/grub/.fixed_default" ]]; then
        effective_fixed=1
    fi

    if [[ -n "$DISK_SET_DEFAULT" ]]; then
        [[ -f "${BOOT_MNT}/${DISK_SET_DEFAULT}/KERNEL" ]] || die "分支 '${DISK_SET_DEFAULT}' 尚未安装，无法设为默认。"
        LE_GRUBENV_OVERRIDE="${BOOT_MNT}/boot/grub/grubenv" sh "${BOOT_MNT}/le-switch.sh" "$DISK_SET_DEFAULT" --default --no-reboot
        if [[ "$DISK_FIXED_DEFAULT" -eq 1 ]]; then
            touch "${BOOT_MNT}/boot/grub/.fixed_default"
            effective_fixed=1
        fi
        install_disk_grub_theme "$BOOT_MNT"
        generate_disk_grub_cfg "$boot_uuid" "$storage_uuid" "$DISK_SET_DEFAULT" "$BOOT_MNT" "$effective_fixed" > "${BOOT_MNT}/boot/grub/grub.cfg"
        sync_disk_hades_grub_mirror "$BOOT_MNT" "$boot_uuid" "$storage_uuid"
        sync
        umount "$BOOT_MNT"
        log_info "已将默认启动项设为 ${DISK_SET_DEFAULT} (fixed_default=${effective_fixed})"
        return 0
    fi

    if [[ -n "$REMOVE_VARIANT" ]]; then
        case "$REMOVE_VARIANT" in hades|flhs|cb1) ;; *) die "--remove-variant 无效: $REMOVE_VARIANT" ;; esac
        local remaining=()
        for v in hades flhs cb1; do
            [[ "$v" == "$REMOVE_VARIANT" ]] && continue
            [[ -f "${BOOT_MNT}/${v}/KERNEL" ]] && remaining+=("$v")
        done
        [[ ${#remaining[@]} -gt 0 ]] || die "不能移除启动盘上的最后一个分支。"
        rm -rf "${BOOT_MNT:?}/${REMOVE_VARIANT}"
        generate_disk_grub_cfg "$boot_uuid" "$storage_uuid" "${remaining[0]}" "$BOOT_MNT" "$effective_fixed" > "${BOOT_MNT}/boot/grub/grub.cfg"
        sync_disk_hades_grub_mirror "$BOOT_MNT" "$boot_uuid" "$storage_uuid"
        sync
        umount "$BOOT_MNT"
        log_info "已从启动盘移除分支: ${REMOVE_VARIANT}，剩余分支: ${remaining[*]}"
        return 0
    fi

    for v in "${VARIANTS[@]}"; do
        log_info "部署分支 ${v} (${VARIANT_VERSIONS[$v]}) -> ${BOOT_MNT}/${v}"
        verify_and_extract_tar "$v" "${TAR_MAP[$v]}" "${VARIANT_VERSIONS[$v]}" "full" "$BOOT_MNT"
    done

    mkdir -p "${BOOT_MNT}/boot/grub" "${BOOT_MNT}/EFI/BOOT"
    if [[ "$UPDATE_MODE" -eq 0 && "$DISK_NO_BOOTLOADER" -eq 0 ]]; then
        if [[ -n "$DISK_GRUB_EFI" ]]; then
            cp -f "$DISK_GRUB_EFI" "${BOOT_MNT}/EFI/BOOT/BOOTX64.EFI"
        else
            grub-install --target=x86_64-efi --efi-directory="$BOOT_MNT" --boot-directory="${BOOT_MNT}/boot" --removable --no-nvram
        fi
        if [[ -d /usr/lib/grub/i386-pc ]] && command -v grub-install >/dev/null 2>&1; then
            grub-install --target=i386-pc --boot-directory="${BOOT_MNT}/boot" "$target_dev" || log_warn "Legacy BIOS GRUB 写入跳过"
        fi
    fi

    install_disk_grub_theme "$BOOT_MNT"
    generate_mount_storage_sh > "${BOOT_MNT}/mount-storage.sh"
    generate_disk_le_switch_sh > "${BOOT_MNT}/le-switch.sh"
    chmod +x "${BOOT_MNT}/le-switch.sh"
    if [[ "$effective_fixed" -eq 1 ]]; then
        touch "${BOOT_MNT}/boot/grub/.fixed_default"
    else
        rm -f "${BOOT_MNT}/boot/grub/.fixed_default"
    fi
    [[ ! -f "${BOOT_MNT}/boot/grub/grubenv" ]] && write_initial_grubenv "${BOOT_MNT}/boot/grub/grubenv" "le-${DEFAULT_VARIANT}"
    generate_disk_grub_cfg "$boot_uuid" "$storage_uuid" "$DEFAULT_VARIANT" "$BOOT_MNT" "$effective_fixed" > "${BOOT_MNT}/boot/grub/grub.cfg"
    sync_disk_hades_grub_mirror "$BOOT_MNT" "$boot_uuid" "$storage_uuid"
    cat << 'EOF' > "${BOOT_MNT}/EFI/BOOT/grub.cfg"
search --no-floppy --file --set=root /boot/grub/grub.cfg
set prefix=($root)/boot/grub
configfile /boot/grub/grub.cfg
EOF
    sync
    umount "$BOOT_MNT"

    echo ""
    echo "==================== 模式 2 (disk) 部署完成 ===================="
    echo "  目标设备/镜像 : ${DISK_IMAGE:-$target_dev}"
    echo "  已选部署分支  : ${VARIANTS[*]} (默认: ${DEFAULT_VARIANT}, fixed=${effective_fixed})"
    echo "  LibreELEC 内切: sh /flash/le-switch.sh <hades|flhs|cb1> [--default]"
    echo "================================================================"
}

# ==============================================================================
# 模式 3: 现有 Debian / Ubuntu / 飞牛 FnOS GRUB2 共存安装
# ==============================================================================
resolve_existing_parent() {
    local p="$1"
    [[ "$p" != /* ]] && p="$(pwd)/${p}"
    local cur="$p"
    while [[ ! -e "$cur" && "$cur" != "/" ]]; do cur="$(dirname "$cur")"; done
    readlink -f "$cur"
}

normalize_abs_path() {
    local p="$1"
    [[ "$p" != /* ]] && p="$(pwd)/${p}"
    [[ -e "$p" ]] && { readlink -f "$p"; return 0; }
    local suffix="" cur="$p" base parent_real
    while [[ ! -e "$cur" && "$cur" != "/" ]]; do
        base="$(basename "$cur")"
        suffix="${base}${suffix:+/$suffix}"
        cur="$(dirname "$cur")"
    done
    parent_real="$(readlink -f "$cur")"
    if [[ "$parent_real" == "/" ]]; then echo "/${suffix}"; else echo "${parent_real}/${suffix}"; fi
}

lookup_uuid() {
    local dev="$1" uuid=""
    if command -v blkid >/dev/null 2>&1; then
        uuid="$(blkid -s UUID -o value "$dev" 2>/dev/null || true)"
    fi
    if [[ -z "$uuid" && -d /dev/disk/by-uuid ]]; then
        local dev_real entry
        dev_real="$(readlink -f "$dev")"
        for entry in /dev/disk/by-uuid/*; do
            [[ -e "$entry" ]] || continue
            [[ "$(readlink -f "$entry")" == "$dev_real" ]] && { uuid="$(basename "$entry")"; break; }
        done
    fi
    echo "$uuid"
}

grub_fs_module() {
    case "$1" in
        ext4)  echo "ext2" ;;
        vfat)  echo "fat" ;;
        btrfs) echo "btrfs" ;;
        f2fs)  echo "f2fs" ;;
        *)     return 1 ;;
    esac
}

inspect_partition() {
    local input_path="$1" role="$2"
    command -v findmnt >/dev/null 2>&1 || die "缺少 findmnt 工具。"
    local abs_path probe_dir src fstype target opts uuid rel avail_kib
    abs_path="$(normalize_abs_path "$input_path")"
    probe_dir="$(resolve_existing_parent "$abs_path")"
    src="$(findmnt -no SOURCE --target "$probe_dir" 2>/dev/null || true)"
    fstype="$(findmnt -no FSTYPE --target "$probe_dir" 2>/dev/null || true)"
    target="$(findmnt -no TARGET --target "$probe_dir" 2>/dev/null || true)"
    opts="$(findmnt -no OPTIONS --target "$probe_dir" 2>/dev/null || true)"
    src="${src%%\[*}"

    [[ -n "$src" && -n "$fstype" && -n "$target" ]] || die "无法探测 ${role} (${abs_path}) 所在分区。"
    case "$src" in
        /dev/mapper/*|/dev/dm-*)
            die "${role} (${abs_path}) 位于 LVM / Device-Mapper (${src}) 上，LibreELEC initramfs 未内置 dm-mod。\n请改用普通 ext4 分区路径或改用模式 2 (--mode disk)。"
            ;;
        /dev/*) ;;
        *)
            die "${role} (${abs_path}) 所在挂载源 (${src}, ${fstype}) 不是本地块设备，无法直接从其引导。"
            ;;
    esac
    case "$fstype" in
        ext4|vfat|f2fs) ;;
        btrfs)
            if [[ ",${opts}," =~ ,subvol=([^,]+) ]] && [[ "${BASH_REMATCH[1]}" != "/" ]]; then
                die "${role} (${abs_path}) 位于非根 Btrfs 子卷 (subvol=${BASH_REMATCH[1]})，建议改用普通 ext4 分区或模式 2。"
            fi
            ;;
        *)
            die "${role} (${abs_path}) 文件系统 '${fstype}' 不受支持，仅支持 ext4 / vfat / f2fs / btrfs(根子卷)。"
            ;;
    esac

    uuid="$(lookup_uuid "$src")"
    if [[ -z "$uuid" ]]; then
        [[ "$DRY_RUN" -eq 1 ]] && uuid="DRY-RUN-UUID-FOR-${fstype^^}" || die "无法获取 ${src} 的分区 UUID。"
    fi
    if [[ "$target" == "/" ]]; then rel="${abs_path#/}"; else rel="${abs_path#${target}}"; rel="${rel#/}"; fi
    [[ -n "$rel" ]] || die "${role} 不能直接设为分区根目录 '${target}'，请使用子目录。"
    avail_kib="$(df -Pk "$probe_dir" | awk 'NR==2 {print $4}')"
    INSP_ABS="$abs_path"; INSP_SOURCE="$src"; INSP_FSTYPE="$fstype"; INSP_TARGET="$target"
    INSP_UUID="$uuid"; INSP_REL="$rel"; INSP_AVAIL_MIB=$(( ${avail_kib:-0} / 1024 ))
}

detect_grub_update_cmd() {
    if command -v update-grub >/dev/null 2>&1; then
        echo "update-grub"
    elif command -v grub-mkconfig >/dev/null 2>&1; then
        [[ -d /boot/grub ]] && echo "grub-mkconfig -o /boot/grub/grub.cfg" || echo "grub-mkconfig -o /boot/grub2/grub.cfg"
    elif command -v grub2-mkconfig >/dev/null 2>&1; then
        [[ -d /boot/grub2 ]] && echo "grub2-mkconfig -o /boot/grub2/grub.cfg" || echo "grub2-mkconfig -o /boot/grub/grub.cfg"
    fi
}

detect_grubenv_info() {
    local candidate=""
    for p in /boot/grub/grubenv /boot/grub2/grubenv /boot/efi/EFI/*/grubenv; do
        [[ -e "$p" ]] && { candidate="$p"; break; }
    done
    [[ -z "$candidate" ]] && { [[ -d /boot/grub2 ]] && candidate="/boot/grub2/grubenv" || candidate="/boot/grub/grubenv"; }
    GRUBENV_HOST_PATH="$candidate"
    local pdir g_src g_target g_uuid g_rel
    pdir="$(resolve_existing_parent "$candidate")"
    g_src="$(findmnt -no SOURCE --target "$pdir" 2>/dev/null || true)"; g_src="${g_src%%\[*}"
    g_target="$(findmnt -no TARGET --target "$pdir" 2>/dev/null || true)"
    g_uuid=""; [[ -n "$g_src" && "$g_src" == /dev/* ]] && g_uuid="$(lookup_uuid "$g_src")"
    if [[ "$g_target" == "/" ]]; then g_rel="${candidate#/}"; else g_rel="${candidate#${g_target}}"; g_rel="${g_rel#/}"; fi
    GRUBENV_PART_UUID="${g_uuid:-$BOOT_UUID}"
    GRUBENV_REL_IN_PART="$g_rel"
}

generate_host_grub_d_script() {
    local mode="$1"
    cat << 'HEADER'
#!/bin/sh
exec tail -n +3 "$0"
HEADER
    local menu_variants=()
    if [[ "$mode" == "preview" ]]; then
        menu_variants=("${VARIANTS[@]}")
    else
        for v in hades flhs cb1; do
            [[ -f "${BOOT_ABS}/${v}/KERNEL" && -f "${BOOT_ABS}/${v}/SYSTEM" ]] && menu_variants+=("$v")
        done
    fi
    for v in "${menu_variants[@]}"; do
        local title ver_str=""
        title="$(variant_title "$v")"
        if [[ "$mode" == "actual" && -f "${BOOT_ABS}/${v}/VERSION" ]]; then
            ver_str=" $(cat "${BOOT_ABS}/${v}/VERSION")"
        else
            ver_str=" (${VARIANT_VERSIONS[$v]:-latest})"
        fi
        cat << EOF
menuentry "${title}${ver_str}" --id "le-${v}" {
	insmod part_gpt
	insmod part_msdos
	insmod ${BOOT_GRUB_MOD}
	search --no-floppy --fs-uuid --set=root ${BOOT_UUID}
	linux /${BOOT_REL}/${v}/KERNEL boot=UUID=${BOOT_UUID} disk=${CMDLINE_DISK} SYSTEM_IMAGE=${BOOT_REL}/${v}/SYSTEM le_storage=${STORAGE_REL}/${v} nofsck quiet
}
EOF
    done
}

generate_host_le_switch() {
    cat << EOF
#!/usr/bin/env bash
set -euo pipefail
BASE_DIR="${BOOT_ABS}"
STORAGE_DIR="${STORAGE_ABS}"
GRUBENV="${GRUBENV_HOST_PATH}"

usage() {
    cat << 'USAGE'
用法:
  le-switch status                       查看已安装版本及下次启动状态
  sudo le-switch <hades|flhs|cb1|host>   设置下次单次启动目标（--reboot/-r 立即重启，--no-reboot 不重启）
USAGE
}

write_grubenv_posix() {
    local mode="\$1" key="\$2" val="\${3:-}"
    mkdir -p "\$(dirname "\$GRUBENV")"
    local tmp="\${GRUBENV}.tmp.\$\$"
    {
        printf '# GRUB Environment Block\n'
        if [[ -f "\$GRUBENV" ]]; then
            while IFS= read -r line || [[ -n "\$line" ]]; do
                case "\$line" in ""|\#*|"\${key}="*) continue ;; *) printf '%s\n' "\$line" ;; esac
            done < "\$GRUBENV"
        fi
        [[ "\$mode" == "set" ]] && printf '%s=%s\n' "\$key" "\$val"
    } > "\$tmp"
    local cur pad; cur="\$(wc -c < "\$tmp" | tr -d ' ')"
    pad=\$((1024 - cur))
    (( pad > 0 )) && dd if=/dev/zero bs=1 count="\$pad" 2>/dev/null | tr '\0' '#' >> "\$tmp"
    mv -f "\$tmp" "\$GRUBENV"
}

[[ \$# -ge 1 ]] || { usage; exit 1; }
TARGET="\$1"; shift
DO_REBOOT="ask"
while [[ \$# -gt 0 ]]; do
    case "\$1" in
        -r|--reboot|-y) DO_REBOOT="yes" ;;
        --no-reboot)    DO_REBOOT="no" ;;
        -h|--help)      usage; exit 0 ;;
        *) echo "[错误] 未知参数: \$1" >&2; exit 1 ;;
    esac
    shift
done

if [[ "\$TARGET" == "status" ]]; then
    echo "=== LibreELEC 多版本共存状态 (模式 3) ==="
    for v in hades flhs cb1; do
        if [[ -f "\${BASE_DIR}/\${v}/KERNEL" && -f "\${BASE_DIR}/\${v}/SYSTEM" ]]; then
            local ver="未知" du_sz="0"
            [[ -f "\${BASE_DIR}/\${v}/VERSION" ]] && ver="\$(cat "\${BASE_DIR}/\${v}/VERSION")"
            [[ -d "\${STORAGE_DIR}/\${v}" ]] && du_sz="\$(du -sh "\${STORAGE_DIR}/\${v}" 2>/dev/null | awk '{print \$1}')"
            printf "  - %-6s | 版本: %-20s | 存储: %s\n" "\$v" "\$ver" "\$du_sz"
        fi
    done
    grep -E '^(saved_entry|next_entry)=' "\$GRUBENV" 2>/dev/null || true
    exit 0
fi

[[ "\$(id -u)" -eq 0 ]] || { echo "[错误] 请使用 sudo 运行" >&2; exit 1; }
case "\$TARGET" in
    hades|flhs|cb1)
        [[ -f "\${BASE_DIR}/\${TARGET}/KERNEL" ]] || { echo "[错误] 分支 \${TARGET} 尚未安装" >&2; exit 1; }
        if command -v grub-reboot >/dev/null 2>&1; then grub-reboot "le-\${TARGET}"
        else write_grubenv_posix set next_entry "le-\${TARGET}"; fi
        echo "[完成] 下次单次启动已设为: le-\${TARGET}"
        ;;
    host)
        if command -v grub-editenv >/dev/null 2>&1; then grub-editenv "\$GRUBENV" unset next_entry
        else write_grubenv_posix unset next_entry; fi
        echo "[完成] 已恢复下次启动进入宿主机。"
        ;;
    *) echo "[错误] 未知目标: \$TARGET" >&2; exit 1 ;;
esac

if [[ "\$DO_REBOOT" == "yes" ]]; then
    systemctl reboot || reboot
elif [[ "\$DO_REBOOT" == "ask" && -t 0 ]]; then
    printf "是否立即重启? [y/N]: "; read -r ans
    [[ "\$ans" =~ ^(y|Y|yes|YES)$ ]] && { systemctl reboot || reboot; }
fi
EOF
}

generate_host_in_le_switch_sh() {
    cat << EOF
#!/bin/sh
set -eu
BOOT_UUID="${BOOT_UUID}"
BASE_REL="${BOOT_REL}"
GRUBENV_PART_UUID="${GRUBENV_PART_UUID}"
GRUBENV_REL="${GRUBENV_REL_IN_PART}"
MNT_NEEDED=0
MNT_DIR="/tmp/le_grubenv_mnt.\$\$"
REMOUNT_FLASH_RO=0

if [ "\$GRUBENV_PART_UUID" = "\$BOOT_UUID" ]; then
    GRUBENV="/flash/\${GRUBENV_REL}"
else
    MNT_NEEDED=1
    GRUBENV="\${MNT_DIR}/\${GRUBENV_REL}"
fi

cleanup_mnt() {
    sync 2>/dev/null || true
    [ "\$MNT_NEEDED" -eq 1 ] && [ -d "\$MNT_DIR" ] && { umount "\$MNT_DIR" 2>/dev/null || true; rmdir "\$MNT_DIR" 2>/dev/null || true; }
    [ "\$REMOUNT_FLASH_RO" -eq 1 ] && mount -o remount,ro /flash 2>/dev/null || true
}
trap cleanup_mnt EXIT

is_flash_ro() { awk '\$2 == "/flash" { if (\$4 ~ /(^|,)ro(,|\$)/) exit 0; else exit 1 }' /proc/mounts 2>/dev/null; }

open_grubenv_rw() {
    if [ -n "\${LE_GRUBENV_OVERRIDE:-}" ]; then GRUBENV="\$LE_GRUBENV_OVERRIDE"; MNT_NEEDED=0; return 0; fi
    if [ "\$MNT_NEEDED" -eq 0 ]; then
        if is_flash_ro; then mount -o remount,rw /flash; REMOUNT_FLASH_RO=1; fi
    else
        mkdir -p "\$MNT_DIR"; mount "UUID=\${GRUBENV_PART_UUID}" "\$MNT_DIR"
    fi
}

write_grubenv() {
    mode="\$1"; key="\$2"; val="\${3:-}"
    mkdir -p "\$(dirname "\$GRUBENV")"
    tmp="\${GRUBENV}.tmp.\$\$"
    {
        printf '# GRUB Environment Block\n'
        if [ -f "\$GRUBENV" ]; then
            while IFS= read -r line || [ -n "\$line" ]; do
                case "\$line" in ""|\#*|"\${key}="*) continue ;; *) printf '%s\n' "\$line" ;; esac
            done < "\$GRUBENV"
        fi
        [ "\$mode" = "set" ] && printf '%s=%s\n' "\$key" "\$val"
    } > "\$tmp"
    cur_size="\$(wc -c < "\$tmp" | tr -d ' ')"
    [ "\$cur_size" -le 1024 ] || { rm -f "\$tmp"; echo "[错误] grubenv 超过 1024 字节" >&2; exit 1; }
    pad=\$((1024 - cur_size))
    [ "\$pad" -gt 0 ] && dd if=/dev/zero bs=1 count="\$pad" 2>/dev/null | tr '\0' '#' >> "\$tmp"
    [ "\$(wc -c < "\$tmp" | tr -d ' ')" -eq 1024 ] || { rm -f "\$tmp"; echo "[错误] grubenv 长度非 1024" >&2; exit 1; }
    mv -f "\$tmp" "\$GRUBENV"
}

[ \$# -ge 1 ] || { echo "用法: \$0 <status|hades|flhs|cb1|host> [--no-reboot]"; exit 1; }
TARGET="\$1"; shift; NO_REBOOT=0
while [ \$# -gt 0 ]; do
    case "\$1" in --no-reboot) NO_REBOOT=1 ;; *) exit 1 ;; esac
    shift
done

open_grubenv_rw
if [ "\$TARGET" = "status" ]; then
    for v in hades flhs cb1; do
        [ -f "/flash/\${BASE_REL}/\${v}/VERSION" ] && printf "  [已安装] %-6s : %s\n" "\$v" "\$(cat "/flash/\${BASE_REL}/\${v}/VERSION")"
    done
    grep -E '^(saved_entry|next_entry)=' "\$GRUBENV" 2>/dev/null || true
    exit 0
fi
case "\$TARGET" in
    hades|flhs|cb1) write_grubenv set next_entry "le-\${TARGET}"; echo "[完成] 下次启动: le-\${TARGET}" ;;
    host) write_grubenv unset next_entry; echo "[完成] 下次启动回到宿主机" ;;
    *) echo "[错误] 未知目标: \$TARGET" >&2; exit 1 ;;
esac
if [ "\$NO_REBOOT" -eq 0 ]; then
    echo "正在重启..."
    reboot
fi
EOF
}

run_mode_host() {
    HOST_BASE_DIR="${HOST_BASE_DIR%/}"; [[ -n "$HOST_BASE_DIR" ]] || HOST_BASE_DIR="/"
    if [[ -z "$HOST_STORAGE_DIR" ]]; then HOST_STORAGE_DIR="${HOST_BASE_DIR}/storage"; else HOST_STORAGE_DIR="${HOST_STORAGE_DIR%/}"; fi

    if [[ "$UNINSTALL_MODE" -eq 1 ]]; then
        [[ "$DRY_RUN" -eq 1 || "$(id -u)" -eq 0 ]] || die "卸载需要 root 权限。"
        local meta="${HOST_BASE_DIR}/.multiboot-meta.env" boot_mnt="" m_stor="$HOST_STORAGE_DIR"
        # shellcheck disable=SC1090
        [[ -f "$meta" ]] && { source "$meta"; boot_mnt="${MULTIBOOT_BOOT_TARGET:-}"; m_stor="${MULTIBOOT_STORAGE_DIR:-$HOST_STORAGE_DIR}"; }
        [[ -z "$boot_mnt" ]] && command -v findmnt >/dev/null 2>&1 && boot_mnt="$(findmnt -no TARGET --target "$(resolve_existing_parent "$HOST_BASE_DIR")" 2>/dev/null || true)"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[Dry-Run] 模式 3 卸载: 删除 ${GRUB_SCRIPT} ${HOST_SWITCH_BIN}"
            return 0
        fi
        rm -f "$GRUB_SCRIPT" "$HOST_SWITCH_BIN"
        if [[ -n "$boot_mnt" && -f "${boot_mnt%/}/mount-storage.sh" ]] && grep -q '# Managed by libreelec-multiboot' "${boot_mnt%/}/mount-storage.sh" 2>/dev/null; then
            rm -f "${boot_mnt%/}/mount-storage.sh"
        fi
        if [[ "$PURGE_MODE" -eq 1 ]]; then
            rm -rf "$HOST_BASE_DIR"
            [[ "$m_stor" != "$HOST_BASE_DIR" && "$m_stor" != "${HOST_BASE_DIR}/"* ]] && rm -rf "$m_stor"
        fi
        local gcmd; gcmd="$(detect_grub_update_cmd)"
        [[ -n "$gcmd" ]] && eval "$gcmd"
        log_info "模式 3 卸载完成。"
        return 0
    fi

    parse_variants_list
    resolve_offline_tars
    [[ "$DRY_RUN" -eq 0 && "$(id -u)" -ne 0 ]] && die "模式 3 安装需要 root 权限（预演可加 --dry-run）。"
    for req in tar md5sum findmnt; do command -v "$req" >/dev/null 2>&1 || die "缺少工具: $req"; done
    if [[ "$DRY_RUN" -eq 0 ]]; then
        [[ -d /etc/grub.d ]] || die "未检测到 /etc/grub.d。"
        [[ -n "$(detect_grub_update_cmd)" ]] || die "未找到 update-grub / grub-mkconfig。"
    fi

    inspect_partition "$HOST_BASE_DIR" "基础目录 (--base-dir)"
    BOOT_ABS="$INSP_ABS"; BOOT_SRC="$INSP_SOURCE"; BOOT_FSTYPE="$INSP_FSTYPE"; BOOT_TARGET="$INSP_TARGET"
    BOOT_UUID="$INSP_UUID"; BOOT_REL="$INSP_REL"; BOOT_AVAIL_MIB="$INSP_AVAIL_MIB"
    BOOT_GRUB_MOD="$(grub_fs_module "$BOOT_FSTYPE")"

    inspect_partition "$HOST_STORAGE_DIR" "存储目录 (--storage-dir)"
    STORAGE_ABS="$INSP_ABS"; STORAGE_SRC="$INSP_SOURCE"; STORAGE_FSTYPE="$INSP_FSTYPE"; STORAGE_TARGET="$INSP_TARGET"
    STORAGE_UUID="$INSP_UUID"; STORAGE_REL="$INSP_REL"; STORAGE_AVAIL_MIB="$INSP_AVAIL_MIB"

    if [[ "$BOOT_UUID" == "$STORAGE_UUID" && "$BOOT_TARGET" == "$STORAGE_TARGET" ]]; then
        SAME_PART=1; CMDLINE_DISK="le-subvol"
    else
        SAME_PART=0; CMDLINE_DISK="UUID=${STORAGE_UUID}"
    fi

    local mount_storage_path="${BOOT_TARGET%/}/mount-storage.sh"
    if [[ -f "$mount_storage_path" ]] && ! grep -q '# Managed by libreelec-multiboot' "$mount_storage_path" 2>/dev/null; then
        die "${mount_storage_path} 已存在且非本脚本创建，已中止。"
    fi

    detect_grubenv_info
    WORK_TMP="$(mktemp -d /tmp/le-host-multi.XXXXXX)"

    if [[ -n "$REMOVE_VARIANT" ]]; then
        case "$REMOVE_VARIANT" in hades|flhs|cb1) ;; *) die "--remove-variant 无效: $REMOVE_VARIANT" ;; esac
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[Dry-Run] 模式 3 将移除分支 ${REMOVE_VARIANT} (${BOOT_ABS}/${REMOVE_VARIANT}) 并刷新 GRUB"
            return 0
        fi
        local remaining=()
        for v in hades flhs cb1; do
            [[ "$v" == "$REMOVE_VARIANT" ]] && continue
            [[ -f "${BOOT_ABS}/${v}/KERNEL" ]] && remaining+=("$v")
        done
        [[ ${#remaining[@]} -gt 0 ]] || die "不能移除最后一个分支；请直接运行 --uninstall。"
        rm -rf "${BOOT_ABS:?}/${REMOVE_VARIANT}"
        [[ "$PURGE_MODE" -eq 1 ]] && rm -rf "${STORAGE_ABS:?}/${REMOVE_VARIANT}"
        generate_host_grub_d_script actual > "$GRUB_SCRIPT"
        chmod 755 "$GRUB_SCRIPT"
        eval "$(detect_grub_update_cmd)"
        log_info "已移除分支 ${REMOVE_VARIANT}，剩余: ${remaining[*]}"
        return 0
    fi

    local need_mib=$(( ${#VARIANTS[@]} * 1000 ))
    if [[ "$UPDATE_MODE" -eq 0 && "$BOOT_AVAIL_MIB" -lt "$need_mib" ]]; then
        [[ "$DRY_RUN" -eq 1 ]] && log_warn "[Dry-Run] 分区可用空间 ${BOOT_AVAIL_MIB} MiB < ${need_mib} MiB" || die "分区可用空间不足 (${BOOT_AVAIL_MIB} MiB < ${need_mib} MiB)"
    fi

    prepare_variant_tars
    for v in "${VARIANTS[@]}"; do
        [[ -n "${TAR_MAP[$v]}" ]] && verify_and_extract_tar "$v" "${TAR_MAP[$v]}" "${VARIANT_VERSIONS[$v]}" "verify-only"
    done

    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo ""
        echo "==================== [DRY-RUN] 模式 3 (host) 执行计划 ===================="
        echo "  基础目录   : ${BOOT_ABS} (${BOOT_SRC}, ${BOOT_FSTYPE}, UUID=${BOOT_UUID})"
        echo "  存储目录   : ${STORAGE_ABS} (同分区=${SAME_PART}, disk=${CMDLINE_DISK})"
        echo "  选定分支   : ${VARIANTS[*]}"
        echo ""
        echo "--- 生成的 ${GRUB_SCRIPT} 预览 ---"
        generate_host_grub_d_script preview
        echo "=========================================================================="
        return 0
    fi

    mkdir -p "$BOOT_ABS" "$STORAGE_ABS"
    for v in "${VARIANTS[@]}"; do
        mkdir -p "${STORAGE_ABS}/${v}"
        log_info "正在部署分支 ${v} (${VARIANT_VERSIONS[$v]}) -> ${BOOT_ABS}/${v}"
        verify_and_extract_tar "$v" "${TAR_MAP[$v]}" "${VARIANT_VERSIONS[$v]}" "full" "$BOOT_ABS"
    done

    generate_mount_storage_sh > "$mount_storage_path"
    chmod 755 "$mount_storage_path"
    cat << EOF > "${BOOT_ABS}/.multiboot-meta.env"
MULTIBOOT_BOOT_TARGET="${BOOT_TARGET}"
MULTIBOOT_BASE_DIR="${BOOT_ABS}"
MULTIBOOT_STORAGE_DIR="${STORAGE_ABS}"
EOF
    generate_host_in_le_switch_sh > "${BOOT_ABS}/le-switch.sh"
    chmod +x "${BOOT_ABS}/le-switch.sh"
    generate_host_le_switch > "$HOST_SWITCH_BIN"
    chmod +x "$HOST_SWITCH_BIN"
    generate_host_grub_d_script actual > "$GRUB_SCRIPT"
    chmod 755 "$GRUB_SCRIPT"

    if [[ -f /etc/default/grub && "$HOST_SHOW_MENU" -eq 1 ]]; then
        cp -n /etc/default/grub /etc/default/grub.le-multiboot.bak 2>/dev/null || true
        grep -q '^GRUB_TIMEOUT_STYLE=' /etc/default/grub && sed -i 's/^GRUB_TIMEOUT_STYLE=.*/GRUB_TIMEOUT_STYLE=menu/' /etc/default/grub || echo 'GRUB_TIMEOUT_STYLE=menu' >> /etc/default/grub
        sed -i 's/^GRUB_TIMEOUT=0$/GRUB_TIMEOUT=5/' /etc/default/grub 2>/dev/null || true
    fi

    eval "$(detect_grub_update_cmd)"
    echo ""
    echo "==================== 模式 3 (host) 部署完成 ===================="
    echo "  已部署分支  : ${VARIANTS[*]}"
    echo "  宿主机切换  : le-switch status | sudo le-switch <hades|flhs|cb1|host>"
    echo "  LibreELEC内 : sh /flash/${BOOT_REL}/le-switch.sh <hades|flhs|cb1|host>"
    echo "================================================================"
}

# ------------------------------------------------------------------------------
# 主分发入口
# ------------------------------------------------------------------------------
case "$MODE" in
    native) run_mode_native ;;
    disk)   run_mode_disk ;;
    host)   run_mode_host ;;
esac
