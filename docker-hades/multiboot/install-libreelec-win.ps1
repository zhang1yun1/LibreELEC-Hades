<#
.SYNOPSIS
LibreELEC 多分支 Windows UEFI 共存安装器 (支持 1~3 个版本自由选择)

.DESCRIPTION
在保留现有 Windows 10/11 (UEFI + GPT) 系统的前提下，从指定 NTFS 分区末尾无损压缩空间，
创建 FAT32 引导分区 (LE_BOOT) 与隔离存储分区 (LE_STORAGE)，支持自由安装 1~3 个分支:
  - hades : hadesdevls/LibreELEC-Hades
  - flhs  : flhs0606/LibreELEC-Hades
  - cb1   : CroqueMr/libreelec-CB1

.EXAMPLE
.\install-libreelec-win.ps1
.\install-libreelec-win.ps1 -Variants cb1 -SourceDrive D -BootSizeGB 2 -StorageSizeGB 8
.\install-libreelec-win.ps1 -Variants hades,flhs,cb1 -OfflineDir C:\tars
.\install-libreelec-win.ps1 -Update -Variants cb1
.\install-libreelec-win.ps1 -Uninstall
#>

[CmdletBinding()]
param(
    [string]$Variants = "",
    [ValidateSet("windows", "hades", "flhs", "cb1")]
    [string]$DefaultVariant = "windows",
    [string]$SourceDrive = "",
    [int]$BootSizeGB = 4,
    [int]$StorageSizeGB = 16,
    [switch]$Update,
    [string]$RemoveVariant = "",
    [switch]$Uninstall,
    [switch]$PurgePartitions,
    [string]$OfflineDir = "",
    [string]$HadesTar = "",
    [string]$FlhsTar = "",
    [string]$Cb1Tar = "",
    [string]$Mirror = "https://gh-proxy.com",
    [string]$GrubEfi = "",
    [switch]$DryRun,
    [switch]$Yes,
    [switch]$Help
)

$ErrorActionPreference = "Stop"

$SelfRepo = if ($env:HADES_GH_REPO) { $env:HADES_GH_REPO } else { "zhang1yun1/LibreELEC-Hades" }
$SwitchInstallDir = "C:\ProgramData\LibreELEC-MultiBoot"

$VariantMeta = @{
    "hades" = @{
        Repo          = "hadesdevls/LibreELEC-Hades"
        Title         = "LibreELEC - Hades (hadesdevls)"
        FallbackTag   = "v1.2.3"
        FallbackAsset = "LibreELEC-Hades-1.2.3-Generic.x86_64.tar"
    }
    "flhs"  = @{
        Repo          = "flhs0606/LibreELEC-Hades"
        Title         = "LibreELEC - Hades-F (flhs0606)"
        FallbackTag   = "Hades-F1.1.2"
        FallbackAsset = "LibreELEC-Generic.x86_64-13.0-Hades-F1.1.2.tar"
    }
    "cb1"   = @{
        Repo          = "CroqueMr/libreelec-CB1"
        Title         = "LibreELEC - CB1 (CroqueMr)"
        FallbackTag   = "R1.3.0"
        FallbackAsset = "LibreELEC-x86_64-13.0-CB1-R1.3.0.tar"
    }
}

function Show-Usage {
    Write-Host @"
LibreELEC 多分支 Windows UEFI 共存安装器

用法:
  .\install-libreelec-win.ps1 [参数]

常用参数:
  -Variants <列表>         自由选择 1~3 个版本 (如 "cb1"、"hades,cb1"、"hades,flhs,cb1")
  -DefaultVariant <名称>   GRUB 默认启动项: windows(默认) / hades / flhs / cb1
  -SourceDrive <盘符>      要无损缩小腾出空间的 NTFS 盘符 (如 D 或 C)
  -BootSizeGB <整数>       引导分区 LE_BOOT 大小 GB (默认 4，单版本最小 2)
  -StorageSizeGB <整数>    存储分区 LE_STORAGE 大小 GB (默认 16，最小 4)
  -Update                  增量追加或无损更新指定分支 (不动已有 Kodi 配置)
  -RemoveVariant <版本>    移除已安装的某个分支
  -Uninstall               删除 UEFI 启动项与 ESP 中的 GRUB 文件
  -PurgePartitions         与 -Uninstall 联用，同时删除 LE_BOOT 与 LE_STORAGE 分区
  -OfflineDir <目录>       从本地目录自动匹配三个分支的官方 .tar 包
  -HadesTar / -FlhsTar / -Cb1Tar   单独指定对应版本 .tar 路径
  -Mirror <前缀|direct>    GitHub 加速前缀 (默认 https://gh-proxy.com，传 direct 直连)
  -GrubEfi <文件>          指定本地预编译 grubx64.efi (离线时使用)
  -DryRun                  预演检查（输出计划、grub.cfg 与 mount-storage.sh，不改动磁盘/BCD）
  -Yes                     跳过交互确认
"@
}

if ($Help) { Show-Usage; exit 0 }

function Write-Info([string]$msg) { Write-Host "[信息] $msg" -ForegroundColor Cyan }
function Write-Warn([string]$msg) { Write-Warning "[警告] $msg" }
function Fail-Exit([string]$msg)  { Write-Host "[错误] $msg" -ForegroundColor Red; exit 1 }

function Write-Utf8LfFile([string]$Path, [string]$Content) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $lfContent = $Content -replace "`r`n", "`n"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $lfContent, $utf8NoBom)
}

function Write-InitialGrubEnv([string]$Path, [string]$DefaultId) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $body = "# GRUB Environment Block`nsaved_entry=$DefaultId`n"
    $bodyBytes = $utf8NoBom.GetBytes($body)
    if ($bodyBytes.Length -gt 1024) { Fail-Exit "grubenv 初始内容超过 1024 字节" }
    $buf = New-Object byte[] 1024
    [Array]::Copy($bodyBytes, 0, $buf, 0, $bodyBytes.Length)
    for ($i = $bodyBytes.Length; $i -lt 1024; $i++) { $buf[$i] = 0x23 } # '#'
    [System.IO.File]::WriteAllBytes($Path, $buf)
}

function Get-MirroredUrl([string]$RawUrl) {
    $m = $Mirror
    if ([string]::IsNullOrWhiteSpace($m) -or $m -in @("direct", "none", "off", "false")) {
        return $RawUrl
    }
    $m = $m.TrimEnd("/")
    if ($RawUrl -like "https://github.com/*" -or $RawUrl -like "https://raw.githubusercontent.com/*") {
        return "$m/$RawUrl"
    }
    return $RawUrl
}

function Download-WithFallback([string]$RawUrl, [string]$OutFile) {
    $dir = Split-Path -Parent $OutFile
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $part = "$OutFile.part"
    $mirrored = Get-MirroredUrl $RawUrl
    if ($mirrored -ne $RawUrl) {
        Write-Info "尝试通过加速源下载: $mirrored"
        try {
            Invoke-WebRequest -Uri $mirrored -OutFile $part -UseBasicParsing -TimeoutSec 300
            if ((Test-Path $part) -and ((Get-Item $part).Length -gt 0)) {
                Move-Item -Force $part $OutFile
                return
            }
        } catch {
            Write-Warn "加速源下载失败，回退直连下载: $RawUrl"
            if (Test-Path $part) { Remove-Item -Force $part -ErrorAction SilentlyContinue }
        }
    }
    Write-Info "正在下载: $RawUrl"
    Invoke-WebRequest -Uri $RawUrl -OutFile $part -UseBasicParsing -TimeoutSec 600
    Move-Item -Force $part $OutFile
}

function Resolve-ReleaseAsset([string]$Variant) {
    $meta = $VariantMeta[$Variant]
    $apiUrl = "https://api.github.com/repos/$($meta.Repo)/releases/latest"
    try {
        $resp = Invoke-RestMethod -Uri $apiUrl -Headers @{ "User-Agent" = "LibreELEC-WinInstaller" } -TimeoutSec 15
        $tag = [string]$resp.tag_name
        foreach ($asset in $resp.assets) {
            $name = [string]$asset.name
            if ($name -like "*x86_64*.tar" -and $name -notlike "*.img.tar") {
                return @{ Tag = $tag; Url = [string]$asset.browser_download_url }
            }
        }
    } catch {
        Write-Warn "GitHub API 查询 $($meta.Repo) 失败或受限，回退至已验证版本 $($meta.FallbackTag)"
    }
    return @{
        Tag = $meta.FallbackTag
        Url = "https://github.com/$($meta.Repo)/releases/download/$($meta.FallbackTag)/$($meta.FallbackAsset)"
    }
}

function Get-UnusedDriveLetter {
    $used = (Get-PSDrive -PSProvider FileSystem).Name
    foreach ($ch in [char[]]("ZYXWVUTSRQPONMLKJIHGFED")) {
        if ($used -notcontains [string]$ch) { return [string]$ch }
    }
    Fail-Exit "没有可用的临时盘符。"
}

function Get-FatVolumeUuid([string]$DriveLetter) {
    $out = cmd /c "vol ${DriveLetter}:" 2>$null | Out-String
    if ($out -match '([0-9A-Fa-f]{4}-[0-9A-Fa-f]{4})') {
        return $Matches[1].ToUpperInvariant()
    }
    Fail-Exit "无法读取 FAT32 分区 ${DriveLetter}: 的卷序列号 UUID。"
}

function Get-EspPartition {
    $parts = Get-Partition | Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' }
    if (-not $parts) { Fail-Exit "未找到 UEFI EFI 系统分区 (ESP)。" }
    return ($parts | Select-Object -First 1)
}

function Get-MountStorageScriptText {
    return @'
#!/bin/sh
# Managed by libreelec-multiboot
LE_SUBDIR=""
for _arg in $(cat /proc/cmdline); do
  case "$_arg" in
    le_storage=*) LE_SUBDIR="${_arg#*=}" ;;
  esac
done

resolve_partuuid_and_format() {
  _pu="${1#PARTUUID=}"
  _dev=""
  _i=0
  /usr/bin/busybox mount --bind /dev /sysroot/dev
  /usr/bin/busybox mount --bind /proc /sysroot/proc
  /usr/bin/busybox mount --bind /sys /sysroot/sys
  while [ "$_i" -lt 20 ]; do
    _dev="$(/usr/bin/busybox chroot /sysroot /usr/sbin/blkid -l -t "PARTUUID=${_pu}" -o device 2>/dev/null || true)"
    [ -n "$_dev" ] && [ -b "$_dev" ] && break
    _i=$((_i + 1))
    /usr/bin/busybox usleep 500000
  done
  if [ -n "$_dev" ] && [ -b "$_dev" ]; then
    _fstype="$(/usr/bin/busybox chroot /sysroot /usr/sbin/blkid -s TYPE -o value "$_dev" 2>/dev/null || true)"
    if [ -z "$_fstype" ]; then
      echo "First boot: formatting LE_STORAGE ($_dev) as ext4..." > /dev/kmsg
      /usr/bin/busybox chroot /sysroot /usr/sbin/mke2fs -F -q -t ext4 -O ^orphan_file -m 0 -L LE_STORAGE "$_dev"
    fi
  fi
  /usr/bin/busybox umount /sysroot/sys 2>/dev/null || true
  /usr/bin/busybox umount /sysroot/proc 2>/dev/null || true
  /usr/bin/busybox umount /sysroot/dev 2>/dev/null || true
  printf '%s\n' "$_dev"
}

case "$disk" in
  PARTUUID=*)
    _target_dev="$(resolve_partuuid_and_format "$disk")"
    [ -n "$_target_dev" ] || error "mount_storage" "Could not find partition $disk"
    if [ -n "$LE_SUBDIR" ]; then
      /usr/bin/busybox mkdir -p /tmp/le_storage_root
      mount_part "$_target_dev" "/tmp/le_storage_root" "rw,noatime"
      /usr/bin/busybox mkdir -p "/tmp/le_storage_root/${LE_SUBDIR}"
      /usr/bin/busybox mount --bind "/tmp/le_storage_root/${LE_SUBDIR}" /storage
      /usr/bin/busybox umount /tmp/le_storage_root
      /usr/bin/busybox rmdir /tmp/le_storage_root 2>/dev/null || true
    else
      mount_part "$_target_dev" "/storage" "rw,noatime"
    fi
    ;;
  *)
    if [ -n "$LE_SUBDIR" ]; then
      /usr/bin/busybox mkdir -p /tmp/le_storage_root
      mount_part "$disk" "/tmp/le_storage_root" "rw,noatime"
      /usr/bin/busybox mkdir -p "/tmp/le_storage_root/${LE_SUBDIR}"
      /usr/bin/busybox mount --bind "/tmp/le_storage_root/${LE_SUBDIR}" /storage
      /usr/bin/busybox umount /tmp/le_storage_root
      /usr/bin/busybox rmdir /tmp/le_storage_root 2>/dev/null || true
    else
      mount_part "$disk" "/storage" "rw,noatime"
    fi
    ;;
esac
'@
}

function Get-InLeSwitchScriptText {
    return @'
#!/bin/sh
set -eu
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
GRUBENV="${LE_GRUBENV_OVERRIDE:-${SCRIPT_DIR}/boot/grub/grubenv}"
REMOUNT_FLASH_RO=0
[ ! -e "$GRUBENV" ] && [ -f /flash/boot/grub/grubenv ] && GRUBENV="/flash/boot/grub/grubenv"

is_flash_ro() { awk '$2 == "/flash" { if ($4 ~ /(^|,)ro(,|$)/) exit 0; else exit 1 }' /proc/mounts 2>/dev/null; }
prepare_rw() { [ "$GRUBENV" = "/flash/boot/grub/grubenv" ] && is_flash_ro && { mount -o remount,rw /flash; REMOUNT_FLASH_RO=1; }; true; }
restore_ro() { sync; [ "$REMOUNT_FLASH_RO" -eq 1 ] && mount -o remount,ro /flash 2>/dev/null || true; }

write_grubenv() {
    mode="$1"; key="$2"; val="${3:-}"
    mkdir -p "$(dirname "$GRUBENV")"
    tmp="${GRUBENV}.tmp.$$"
    {
        printf '# GRUB Environment Block\n'
        if [ -f "$GRUBENV" ]; then
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in ""|\#*|"$key="*) continue ;; *) printf '%s\n' "$line" ;; esac
            done < "$GRUBENV"
        fi
        [ "$mode" = "set" ] && printf '%s=%s\n' "$key" "$val"
    } > "$tmp"
    cur="$(wc -c < "$tmp" | tr -d ' ')"
    [ "$cur" -le 1024 ] || { rm -f "$tmp"; echo "[错误] grubenv 超过 1024 字节" >&2; exit 1; }
    pad=$((1024 - cur))
    [ "$pad" -gt 0 ] && dd if=/dev/zero bs=1 count="$pad" 2>/dev/null | tr '\0' '#' >> "$tmp"
    [ "$(wc -c < "$tmp" | tr -d ' ')" -eq 1024 ] || { rm -f "$tmp"; exit 1; }
    mv -f "$tmp" "$GRUBENV"
}

[ $# -ge 1 ] || { echo "用法: $0 <status|windows|hades|flhs|cb1> [--no-reboot]"; exit 1; }
TARGET="$1"; shift; NO_REBOOT=0
while [ $# -gt 0 ]; do [ "$1" = "--no-reboot" ] && NO_REBOOT=1; shift; done

if [ "$TARGET" = "status" ]; then
    for v in hades flhs cb1; do
        [ -f "/flash/${v}/VERSION" ] && printf "  [已安装] %-6s : %s\n" "$v" "$(cat "/flash/${v}/VERSION")"
    done
    [ -f "$GRUBENV" ] && grep -E '^(saved_entry|next_entry)=' "$GRUBENV" 2>/dev/null || true
    exit 0
fi

case "$TARGET" in
    windows) ENTRY_ID="windows" ;;
    hades|flhs|cb1) ENTRY_ID="le-${TARGET}" ;;
    *) echo "[错误] 未知目标: $TARGET" >&2; exit 1 ;;
esac

prepare_rw
write_grubenv set next_entry "$ENTRY_ID"
restore_ro
echo "[完成] 已设置下次启动: ${ENTRY_ID}"
if [ "$NO_REBOOT" -eq 0 ]; then
    echo "正在重启..."
    reboot
fi
'@
}

function Build-GrubCfg([string]$BootUuid, [string]$StoragePartUuid, [string]$DefaultKey, [hashtable]$InstalledVersions) {
    $defId = if ($DefaultKey -eq "windows") { "windows" } else { "le-$DefaultKey" }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Generated by install-libreelec-win.ps1")
    [void]$sb.AppendLine("insmod part_gpt")
    [void]$sb.AppendLine("insmod fat")
    [void]$sb.AppendLine("insmod chain")
    [void]$sb.AppendLine("insmod loadenv")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("set timeout=5")
    [void]$sb.AppendLine("set default=`"$defId`"")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("if [ -s /boot/grub/grubenv ]; then")
    [void]$sb.AppendLine("    load_env")
    [void]$sb.AppendLine("    if [ -n `"`${next_entry}`" ]; then")
    [void]$sb.AppendLine("        set default=`"`${next_entry}`"")
    [void]$sb.AppendLine("        set next_entry=")
    [void]$sb.AppendLine("        save_env next_entry")
    [void]$sb.AppendLine("    elif [ -n `"`${saved_entry}`" ]; then")
    [void]$sb.AppendLine("        set default=`"`${saved_entry}`"")
    [void]$sb.AppendLine("    fi")
    [void]$sb.AppendLine("fi")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("menuentry `"Windows Boot Manager`" --id `"windows`" {")
    [void]$sb.AppendLine("    search --no-floppy --file --set=root /EFI/Microsoft/Boot/bootmgfw.efi")
    [void]$sb.AppendLine("    chainloader /EFI/Microsoft/Boot/bootmgfw.efi")
    [void]$sb.AppendLine("}")
    [void]$sb.AppendLine("")

    foreach ($v in @("hades", "flhs", "cb1")) {
        if ($InstalledVersions.ContainsKey($v)) {
            $meta = $VariantMeta[$v]
            $ver = $InstalledVersions[$v]
            [void]$sb.AppendLine("menuentry `"$($meta.Title) $ver`" --id `"le-$v`" {")
            [void]$sb.AppendLine("    terminal_output console")
            [void]$sb.AppendLine("    search --no-floppy --fs-uuid --set=root $BootUuid")
            [void]$sb.AppendLine("    linux /$v/KERNEL boot=UUID=$BootUuid disk=PARTUUID=$StoragePartUuid SYSTEM_IMAGE=$v/SYSTEM le_storage=$v quiet")
            [void]$sb.AppendLine("}")
            [void]$sb.AppendLine("")
        }
    }
    return $sb.ToString()
}

# ------------------------------------------------------------------------------
# 解析用户选择的分支 (支持自由选择 1~3 个)
# ------------------------------------------------------------------------------
function Parse-SelectedVariants([string]$Csv) {
    if ([string]::IsNullOrWhiteSpace($Csv)) {
        Write-Host ""
        Write-Host "请选择要安装的 LibreELEC 版本（支持单选或多选，逗号/空格分隔，例如 3 或 1,3）：" -ForegroundColor Yellow
        Write-Host "  1) hades — hadesdevls/LibreELEC-Hades (原版 Hades DV / HDR10+ / 3D)"
        Write-Host "  2) flhs  — flhs0606/LibreELEC-Hades   (Hades-F 分支)"
        Write-Host "  3) cb1   — CroqueMr/libreelec-CB1     (CB1: FEL / LLDV / 蓝光菜单)"
        Write-Host "  4) all   — 全部三个版本 [默认]"
        $sel = Read-Host "请输入选择 [4]"
        if ([string]::IsNullOrWhiteSpace($sel)) { $sel = "4" }
        $tokens = $sel -split '[,\s]+' | Where-Object { $_ -ne "" }
        $list = @()
        foreach ($t in $tokens) {
            switch ($t.ToLowerInvariant()) {
                { $_ -in @("1", "hades") } { $list += "hades" }
                { $_ -in @("2", "flhs") }  { $list += "flhs" }
                { $_ -in @("3", "cb1") }   { $list += "cb1" }
                { $_ -in @("4", "all") }   { $list = @("hades", "flhs", "cb1"); break }
                default { Fail-Exit "无效版本选择: $t" }
            }
        }
        return @($list | Select-Object -Unique)
    }
    $list = @()
    foreach ($item in ($Csv -split '[,\s]+')) {
        $v = $item.Trim().ToLowerInvariant()
        if ($v -eq "") { continue }
        if ($v -notin @("hades", "flhs", "cb1")) { Fail-Exit "不支持的版本名: $v (允许: hades, flhs, cb1)" }
        if ($list -notcontains $v) { $list += $v }
    }
    if ($list.Count -eq 0) { Fail-Exit "-Variants 不能为空。" }
    return ,$list
}

function Match-OfflineTars {
    $map = @{ "hades" = $HadesTar; "flhs" = $FlhsTar; "cb1" = $Cb1Tar }
    if ($OfflineDir) {
        if (-not (Test-Path $OfflineDir)) { Fail-Exit "离线目录不存在: $OfflineDir" }
        $tars = Get-ChildItem -Path $OfflineDir -Filter "*.tar" -File
        if (-not $map["cb1"]) {
            $hit = $tars | Where-Object { $_.Name -like "*CB1*" -or $_.Name -like "*cb1*" } | Select-Object -First 1
            if ($hit) { $map["cb1"] = $hit.FullName }
        }
        if (-not $map["flhs"]) {
            $hit = $tars | Where-Object { $_.Name -like "*Hades-F*" -or $_.Name -like "*flhs*" } | Select-Object -First 1
            if ($hit) { $map["flhs"] = $hit.FullName }
        }
        if (-not $map["hades"]) {
            $hit = $tars | Where-Object {
                ($_.Name -like "*Hades*" -or $_.Name -like "*hades*") -and
                ($_.Name -notlike "*Hades-F*" -and $_.Name -notlike "*flhs*" -and $_.Name -notlike "*CB1*" -and $_.Name -notlike "*cb1*")
            } | Select-Object -First 1
            if ($hit) { $map["hades"] = $hit.FullName }
        }
    }
    return $map
}

function Extract-And-VerifyTar([string]$Variant, [string]$TarPath, [string]$VerLabel, [string]$DestRoot) {
    Write-Info "校验并解压 ($Variant): $(Split-Path -Leaf $TarPath)"
    $listing = & tar.exe -tf "$TarPath" 2>&1
    if ($LASTEXITCODE -ne 0) { Fail-Exit "tar.exe 读取失败: $TarPath" }

    $kEntry = ($listing | Where-Object { $_ -match '(^|/)target/KERNEL$' } | Select-Object -First 1)
    $sEntry = ($listing | Where-Object { $_ -match '(^|/)target/SYSTEM$' } | Select-Object -First 1)
    $kMd5   = ($listing | Where-Object { $_ -match '(^|/)target/KERNEL\.md5$' } | Select-Object -First 1)
    $sMd5   = ($listing | Where-Object { $_ -match '(^|/)target/SYSTEM\.md5$' } | Select-Object -First 1)
    if (-not $kEntry -or -not $sEntry) { Fail-Exit "tar 包内未找到 target/KERNEL 或 target/SYSTEM: $TarPath" }

    $tmpEx = Join-Path $env:TEMP ("le-win-ex-$Variant-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmpEx -Force | Out-Null
    try {
        $toExtract = @($kEntry, $sEntry)
        if ($kMd5) { $toExtract += $kMd5 }
        if ($sMd5) { $toExtract += $sMd5 }
        & tar.exe -xf "$TarPath" -C "$tmpEx" @toExtract
        if ($LASTEXITCODE -ne 0) { Fail-Exit "解压 $TarPath 失败。" }

        $kPath = Join-Path $tmpEx ($kEntry -replace '/', '\')
        $sPath = Join-Path $tmpEx ($sEntry -replace '/', '\')
        if ($kMd5) {
            $exp = ((Get-Content (Join-Path $tmpEx ($kMd5 -replace '/', '\')) -TotalCount 1) -split '\s+')[0].ToLowerInvariant()
            $act = (Get-FileHash -Algorithm MD5 -Path $kPath).Hash.ToLowerInvariant()
            if ($exp -ne $act) { Fail-Exit "KERNEL MD5 校验失败 ($Variant): 期望 $exp 实际 $act" }
            Write-Info "  KERNEL MD5 校验通过 ($act)"
        }
        if ($sMd5) {
            $exp = ((Get-Content (Join-Path $tmpEx ($sMd5 -replace '/', '\')) -TotalCount 1) -split '\s+')[0].ToLowerInvariant()
            $act = (Get-FileHash -Algorithm MD5 -Path $sPath).Hash.ToLowerInvariant()
            if ($exp -ne $act) { Fail-Exit "SYSTEM MD5 校验失败 ($Variant): 期望 $exp 实际 $act" }
            Write-Info "  SYSTEM MD5 校验通过 ($act)"
        }

        if ($DestRoot) {
            $vDir = Join-Path $DestRoot $Variant
            New-Item -ItemType Directory -Path $vDir -Force | Out-Null
            Copy-Item -Force $kPath (Join-Path $vDir "KERNEL")
            Copy-Item -Force $sPath (Join-Path $vDir "SYSTEM")
            if ($kMd5) { Copy-Item -Force (Join-Path $tmpEx ($kMd5 -replace '/', '\')) (Join-Path $vDir "KERNEL.md5") }
            if ($sMd5) { Copy-Item -Force (Join-Path $tmpEx ($sMd5 -replace '/', '\')) (Join-Path $vDir "SYSTEM.md5") }
            Write-Utf8LfFile (Join-Path $vDir "VERSION") "$VerLabel`n"
        }
    } finally {
        Remove-Item -Recurse -Force $tmpEx -ErrorAction SilentlyContinue
    }
}

function Find-ExistingLeBootVolume {
    $vol = Get-Volume -FileSystemLabel "LE_BOOT" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $vol) { return $null }
    $part = Get-Partition | Where-Object { $_.UniqueId -eq $vol.UniqueId -or ($vol.DriveLetter -and $_.DriveLetter -eq $vol.DriveLetter) } | Select-Object -First 1
    $assignedTemp = $false
    $letter = if ($vol.DriveLetter) { [string]$vol.DriveLetter } else { "" }
    if (-not $letter) {
        $letter = Get-UnusedDriveLetter
        $part | Set-Partition -NewDriveLetter $letter | Out-Null
        $assignedTemp = $true
    }
    return @{ Volume = $vol; Partition = $part; DriveLetter = $letter; TempAssigned = $assignedTemp }
}

# ------------------------------------------------------------------------------
# 预演模式 (-DryRun)
# ------------------------------------------------------------------------------
if ($DryRun) {
    $selected = Parse-SelectedVariants $Variants
    $tarMap = Match-OfflineTars
    $mockVers = @{}
    foreach ($v in $selected) {
        if ($tarMap[$v]) {
            if (-not (Test-Path $tarMap[$v])) { Fail-Exit "离线包不存在: $($tarMap[$v])" }
            $mockVers[$v] = "local:$(Split-Path -Leaf $tarMap[$v])"
            if (Get-Command tar.exe -ErrorAction SilentlyContinue) {
                Extract-And-VerifyTar $v $tarMap[$v] $mockVers[$v] ""
            }
        } else {
            $rel = Resolve-ReleaseAsset $v
            $mockVers[$v] = $rel.Tag
            Write-Info "[Dry-Run] 版本 $v 将下载: $($rel.Tag) -> $($rel.Url)"
        }
    }
    Write-Host ""
    Write-Host "==================== [DRY-RUN] Windows UEFI 共存执行计划 ====================" -ForegroundColor Green
    Write-Host "  选定版本        : $($selected -join ', ') (默认: $DefaultVariant)"
    Write-Host "  引导分区 LE_BOOT: ${BootSizeGB} GB (FAT32)"
    Write-Host "  存储分区        : ${StorageSizeGB} GB (GPT Linux Data，首次启动 LibreELEC 自动格式化 ext4)"
    Write-Host ""
    Write-Host "--- grub.cfg 预览 ---"
    Write-Host (Build-GrubCfg "ABCD-1234" "00000000-0000-0000-0000-000000000000" $DefaultVariant $mockVers)
    Write-Host "==============================================================================="
    exit 0
}

# ------------------------------------------------------------------------------
# 管理员权限与 UEFI 检查
# ------------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Fail-Exit "请以管理员身份运行 PowerShell 后再执行本脚本。"
}
if ($env:firmware_type -and $env:firmware_type -ne "UEFI") {
    Fail-Exit "仅支持 UEFI 启动模式的 Windows；传统 Legacy BIOS 请使用 Linux/U 盘模式 2。"
}

# ------------------------------------------------------------------------------
# 卸载模式 (-Uninstall)
# ------------------------------------------------------------------------------
if ($Uninstall) {
    $leBootInfo = Find-ExistingLeBootVolume
    $metaPath = if ($leBootInfo) { "$($leBootInfo.DriveLetter):\win-multiboot-meta.json" } else { "$SwitchInstallDir\win-multiboot-meta.json" }
    $bcdId = ""
    if (Test-Path $metaPath) {
        try {
            $metaObj = Get-Content $metaPath -Raw | ConvertFrom-Json
            $bcdId = [string]$metaObj.BcdId
        } catch {}
    }
    if ($bcdId) {
        Write-Info "移除 UEFI 启动项: $bcdId"
        bcdedit /delete "$bcdId" /f 2>$null | Out-Null
    }
    $esp = Get-EspPartition
    $espLetter = if ($esp.DriveLetter) { [string]$esp.DriveLetter } else { Get-UnusedDriveLetter }
    $espTemp = (-not $esp.DriveLetter)
    if ($espTemp) { mountvol "${espLetter}:" "$($esp.AccessPaths | Where-Object { $_ -like '\\?\Volume*' } | Select-Object -First 1)" | Out-Null }
    try {
        $efiDir = "${espLetter}:\EFI\libreelec"
        if (Test-Path $efiDir) {
            Remove-Item -Recurse -Force $efiDir
            Write-Info "已删除 $efiDir"
        }
    } finally {
        if ($espTemp) { mountvol "${espLetter}:" /D | Out-Null }
    }

    if ($PurgePartitions -and $leBootInfo) {
        if (-not $Yes) {
            $ans = Read-Host "确认删除 LE_BOOT 与 LE_STORAGE 分区及其中所有数据？输入 YES 确认"
            if ($ans -ne "YES") { Fail-Exit "已取消删除分区。" }
        }
        $metaObj = if (Test-Path $metaPath) { Get-Content $metaPath -Raw | ConvertFrom-Json } else { $null }
        if ($leBootInfo.TempAssigned) {
            $leBootInfo.Partition | Remove-PartitionAccessPath -AccessPath "$($leBootInfo.DriveLetter):\" -ErrorAction SilentlyContinue
        }
        Remove-Partition -DiskNumber $leBootInfo.Partition.DiskNumber -PartitionNumber $leBootInfo.Partition.PartitionNumber -Confirm:$false
        if ($metaObj -and $metaObj.StoragePartUuid) {
            $sp = Get-Partition | Where-Object { ($_.Guid -replace '[{}]', '').ToLowerInvariant() -eq $metaObj.StoragePartUuid.ToLowerInvariant() } | Select-Object -First 1
            if ($sp) { Remove-Partition -DiskNumber $sp.DiskNumber -PartitionNumber $sp.PartitionNumber -Confirm:$false }
        }
        Write-Warn "分区已删除，可在磁盘管理中将未分配空间右键『扩展卷』合并回原 NTFS 分区。"
    } elseif ($leBootInfo -and $leBootInfo.TempAssigned) {
        $leBootInfo.Partition | Remove-PartitionAccessPath -AccessPath "$($leBootInfo.DriveLetter):\" -ErrorAction SilentlyContinue
    }
    Remove-Item -Recurse -Force $SwitchInstallDir -ErrorAction SilentlyContinue
    Write-Info "Windows 共存引导卸载完成。"
    exit 0
}

# ------------------------------------------------------------------------------
# 增量更新 (-Update) / 移除分支 (-RemoveVariant) / 全新分区安装
# ------------------------------------------------------------------------------
if ($Update -or $RemoveVariant) {
    $leBootInfo = Find-ExistingLeBootVolume
    if (-not $leBootInfo) { Fail-Exit "未找到已安装的 LE_BOOT 分区，请先执行全新安装。" }
    $bootRoot = "$($leBootInfo.DriveLetter):"
    try {
        $metaPath = "$bootRoot\win-multiboot-meta.json"
        if (-not (Test-Path $metaPath)) { Fail-Exit "缺少元数据文件: $metaPath" }
        $meta = Get-Content $metaPath -Raw | ConvertFrom-Json
        $bootUuid = [string]$meta.BootUuid
        $storagePartUuid = [string]$meta.StoragePartUuid

        if ($RemoveVariant) {
            $rv = $RemoveVariant.Trim().ToLowerInvariant()
            if ($rv -notin @("hades", "flhs", "cb1")) { Fail-Exit "无效版本: $rv" }
            $vPath = "$bootRoot\$rv"
            if (-not (Test-Path $vPath)) { Fail-Exit "未安装分支 $rv" }
            Remove-Item -Recurse -Force $vPath
            Write-Info "已移除分支引导文件: $vPath（LE_STORAGE 中的 $rv 目录保留）"
        } else {
            $selected = Parse-SelectedVariants $Variants
            $tarMap = Match-OfflineTars
            foreach ($v in $selected) {
                $localTar = $tarMap[$v]
                $verLabel = ""
                $dlTemp = ""
                if ($localTar) {
                    if (-not (Test-Path $localTar)) { Fail-Exit "离线包不存在: $localTar" }
                    $verLabel = "local:$(Split-Path -Leaf $localTar)"
                } else {
                    $rel = Resolve-ReleaseAsset $v
                    $verLabel = $rel.Tag
                    $dlTemp = Join-Path $env:TEMP "le-$v-$($rel.Tag).tar"
                    Download-WithFallback $rel.Url $dlTemp
                    $localTar = $dlTemp
                }
                Extract-And-VerifyTar $v $localTar $verLabel $bootRoot
                if ($dlTemp -and (Test-Path $dlTemp)) { Remove-Item -Force $dlTemp -ErrorAction SilentlyContinue }
            }
        }

        $installed = @{}
        foreach ($v in @("hades", "flhs", "cb1")) {
            if (Test-Path "$bootRoot\$v\KERNEL") {
                $ver = if (Test-Path "$bootRoot\$v\VERSION") { (Get-Content "$bootRoot\$v\VERSION" -TotalCount 1).Trim() } else { "installed" }
                $installed[$v] = $ver
            }
        }
        Write-Utf8LfFile "$bootRoot\boot\grub\grub.cfg" (Build-GrubCfg $bootUuid $storagePartUuid $DefaultVariant $installed)
        Write-Info "已完成更新，当前已装分支: $($installed.Keys -join ', ')"
    } finally {
        if ($leBootInfo.TempAssigned) {
            $leBootInfo.Partition | Remove-PartitionAccessPath -AccessPath "$($leBootInfo.DriveLetter):\" -ErrorAction SilentlyContinue
        }
    }
    exit 0
}

# 全新安装流程
$selected = Parse-SelectedVariants $Variants
$minBootGB = if ($selected.Count -eq 1) { 2 } else { 3 }
if ($BootSizeGB -lt $minBootGB) { Fail-Exit "当前选择 $($selected.Count) 个分支，BootSizeGB 至少需要 ${minBootGB} GB。" }
if ($StorageSizeGB -lt 4) { Fail-Exit "StorageSizeGB 至少需要 4 GB。" }

$tarMap = Match-OfflineTars

# 检査 Secure Boot
try {
    if (Confirm-SecureBootUEFI) {
        Write-Warn "检测到主板当前开启了 Secure Boot！安装完成后请在 BIOS 中关闭 Secure Boot，否则无法引导 flhs/cb1/grubx64.efi。"
    }
} catch {}

# 选择并检査目标 NTFS 分区
if (-not $SourceDrive) {
    Write-Host ""
    Write-Host "当前可用本地磁盘卷：" -ForegroundColor Yellow
    Get-Volume | Where-Object { $_.DriveLetter -and $_.FileSystem -eq "NTFS" -and $_.DriveType -eq "Fixed" } |
        Select-Object DriveLetter, FileSystemLabel, @{N="SizeGB";E={[math]::Round($_.Size/1GB,1)}}, @{N="FreeGB";E={[math]::Round($_.SizeRemaining/1GB,1)}} |
        Format-Table -AutoSize
    $SourceDrive = Read-Host "请输入用于无损压缩腾出空间的 NTFS 盘符 (如 D 或 C)"
}
$SourceDrive = $SourceDrive.Trim().TrimEnd(":").ToUpperInvariant()

$srcPart = Get-Partition -DriveLetter $SourceDrive -ErrorAction SilentlyContinue
if (-not $srcPart) { Fail-Exit "找不到盘符 ${SourceDrive}:" }
$srcDisk = Get-Disk -Number $srcPart.DiskNumber
if ($srcDisk.PartitionStyle -ne "GPT") {
    Fail-Exit "${SourceDrive}: 所在磁盘并非 GPT 分区表（当前: $($srcDisk.PartitionStyle)），不支持 UEFI 共存。"
}

# BitLocker 检查
try {
    $bl = Get-BitLockerVolume -MountPoint "${SourceDrive}:" -ErrorAction SilentlyContinue
    if ($bl -and $bl.ProtectionStatus -eq "On") {
        Fail-Exit "检测到 ${SourceDrive}: 已开启 BitLocker 加密！请先『暂停保护』并备份恢复密钥后再运行安装。"
    }
} catch {
    $bdeOut = (manage-bde -status "${SourceDrive}:" 2>$null | Out-String)
    if ($bdeOut -match 'Protection On|已启用保护') {
        Fail-Exit "检测到 ${SourceDrive}: 已开启 BitLocker 保护！请先暂停保护后再继续。"
    }
}

$needTotalBytes = [int64]($BootSizeGB + $StorageSizeGB) * 1GB
$sup = Get-PartitionSupportedSize -DiskNumber $srcPart.DiskNumber -PartitionNumber $srcPart.PartitionNumber
$shrinkableBytes = $srcPart.Size - $sup.SizeMin
if ($shrinkableBytes -lt $needTotalBytes) {
    Fail-Exit "${SourceDrive}: 可安全压缩空间不足！需要 $([math]::Round($needTotalBytes/1GB,1)) GB，当前可压缩 $([math]::Round($shrinkableBytes/1GB,1)) GB。"
}

if (-not $Yes) {
    Write-Host ""
    Write-Host "即将从 ${SourceDrive}: 末尾无损压缩 $($BootSizeGB + $StorageSizeGB) GB 创建 LE_BOOT(${BootSizeGB}GB) + LE_STORAGE(${StorageSizeGB}GB)，" -ForegroundColor Yellow
    Write-Host "并部署以下分支: $($selected -join ', ')。原 Windows 数据不会清除，但强烈建议重要数据先备份。" -ForegroundColor Yellow
    $ans = Read-Host "请输入 YES 确认开始"
    if ($ans -ne "YES") { Fail-Exit "用户取消。" }
}

# 1. 先拉取并校验 .tar 与 grubx64.efi，确保下载无误后再动分区
$tempDlFiles = @()
$readyTars = @{}
$installedVers = @{}
$grubTemp = Join-Path $env:TEMP "le-win-grubx64.efi"

try {
    foreach ($v in $selected) {
        if ($tarMap[$v]) {
            if (-not (Test-Path $tarMap[$v])) { Fail-Exit "离线包不存在: $($tarMap[$v])" }
            $readyTars[$v] = $tarMap[$v]
            $installedVers[$v] = "local:$(Split-Path -Leaf $tarMap[$v])"
        } else {
            $rel = Resolve-ReleaseAsset $v
            $installedVers[$v] = $rel.Tag
            $dlPath = Join-Path $env:TEMP "le-$v-$($rel.Tag).tar"
            Download-WithFallback $rel.Url $dlPath
            $tempDlFiles += $dlPath
            $readyTars[$v] = $dlPath
        }
        Extract-And-VerifyTar $v $readyTars[$v] $installedVers[$v] ""
    }

    if ($GrubEfi) {
        if (-not (Test-Path $GrubEfi)) { Fail-Exit "指定的 -GrubEfi 不存在: $GrubEfi" }
        Copy-Item -Force $GrubEfi $grubTemp
    } else {
        $grubUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/grubx64.efi"
        Download-WithFallback $grubUrl $grubTemp
    }

    # 2. 压缩 NTFS 分区并创建 LE_BOOT + LE_STORAGE
    Write-Info "正在无损压缩 ${SourceDrive}: ..."
    $newSrcSize = $srcPart.Size - $needTotalBytes
    Resize-Partition -DiskNumber $srcPart.DiskNumber -PartitionNumber $srcPart.PartitionNumber -Size $newSrcSize

    $bootLetter = Get-UnusedDriveLetter
    Write-Info "创建 FAT32 引导分区 LE_BOOT (${BootSizeGB} GB, 临时盘符 ${bootLetter}:)..."
    $bootPart = New-Partition -DiskNumber $srcPart.DiskNumber -Size ([int64]$BootSizeGB * 1GB) -DriveLetter $bootLetter
    Format-Volume -DriveLetter $bootLetter -FileSystem FAT32 -NewFileSystemLabel "LE_BOOT" -Confirm:$false | Out-Null
    $bootUuid = Get-FatVolumeUuid $bootLetter

    Write-Info "创建 Linux 数据分区 LE_STORAGE (${StorageSizeGB} GB, GPT Linux Data)..."
    $storagePart = New-Partition -DiskNumber $srcPart.DiskNumber -Size ([int64]$StorageSizeGB * 1GB) -GptType '{0fc63daf-8483-4772-8e79-3d69d8477de4}'
    $storagePartUuid = ($storagePart.Guid -replace '[{}]', '').ToLowerInvariant()

    # 3. 写入内核、SYSTEM、mount-storage.sh、le-switch.sh、grub.cfg、grubenv
    $bootRoot = "${bootLetter}:"
    foreach ($v in $selected) {
        Extract-And-VerifyTar $v $readyTars[$v] $installedVers[$v] $bootRoot
    }
    Write-Utf8LfFile "$bootRoot\mount-storage.sh" (Get-MountStorageScriptText)
    Write-Utf8LfFile "$bootRoot\le-switch.sh" (Get-InLeSwitchScriptText)
    $defGrubId = if ($DefaultVariant -eq "windows") { "windows" } else { "le-$DefaultVariant" }
    Write-InitialGrubEnv "$bootRoot\boot\grub\grubenv" $defGrubId
    Write-Utf8LfFile "$bootRoot\boot\grub\grub.cfg" (Build-GrubCfg $bootUuid $storagePartUuid $DefaultVariant $installedVers)

    # 4. 复制 grubx64.efi 到 Windows ESP 并注册 UEFI 启动项
    $esp = Get-EspPartition
    $espLetter = if ($esp.DriveLetter) { [string]$esp.DriveLetter } else { Get-UnusedDriveLetter }
    $espTemp = (-not $esp.DriveLetter)
    if ($espTemp) {
        $volGuid = $esp.AccessPaths | Where-Object { $_ -like '\\?\Volume*' } | Select-Object -First 1
        mountvol "${espLetter}:" "$volGuid" | Out-Null
    }
    $bcdId = ""
    try {
        $efiDestDir = "${espLetter}:\EFI\libreelec"
        New-Item -ItemType Directory -Path $efiDestDir -Force | Out-Null
        Copy-Item -Force $grubTemp "$efiDestDir\grubx64.efi"

        $copyOut = (bcdedit /copy "{bootmgr}" /d "LibreELEC MultiBoot" 2>&1 | Out-String)
        $m = [regex]::Match($copyOut, '\{[0-9a-fA-F-]{36}\}')
        if (-not $m.Success) { Fail-Exit "bcdedit 注册 UEFI 启动项失败: $copyOut" }
        $bcdId = $m.Value
        bcdedit /set "$bcdId" path "\EFI\libreelec\grubx64.efi" | Out-Null
        bcdedit /set "{fwbootmgr}" displayorder "$bcdId" /addfirst | Out-Null
    } finally {
        if ($espTemp) { mountvol "${espLetter}:" /D | Out-Null }
    }

    # 5. 保存元数据与本地 le-switch.ps1
    $metaJson = @{
        BootUuid        = $bootUuid
        StoragePartUuid = $storagePartUuid
        BcdId           = $bcdId
        SourceDrive     = $SourceDrive
    } | ConvertTo-Json
    Write-Utf8LfFile "$bootRoot\win-multiboot-meta.json" $metaJson
    New-Item -ItemType Directory -Path $SwitchInstallDir -Force | Out-Null
    Write-Utf8LfFile "$SwitchInstallDir\win-multiboot-meta.json" $metaJson

    $localSwitch = Join-Path $PSScriptRoot "le-switch.ps1"
    if (Test-Path $localSwitch) {
        Copy-Item -Force $localSwitch "$SwitchInstallDir\le-switch.ps1"
    } else {
        try {
            Download-WithFallback "https://github.com/$SelfRepo/releases/download/multiboot-tools/le-switch.ps1" "$SwitchInstallDir\le-switch.ps1"
        } catch {}
    }

    # 移除 LE_BOOT 临时盘符（保留整洁，le-switch.ps1 会按卷标自动挂载访问）
    $bootPart | Remove-PartitionAccessPath -AccessPath "${bootLetter}:\" -ErrorAction SilentlyContinue

    Write-Host ""
    Write-Host "==================== Windows UEFI 共存安装完成 ====================" -ForegroundColor Green
    Write-Host "  已部署分支    : $($selected -join ', ')"
    Write-Host "  LE_BOOT UUID  : $bootUuid"
    Write-Host "  LE_STORAGE ID : PARTUUID=$storagePartUuid (首次进 LibreELEC 自动初始化 ext4)"
    Write-Host "  快速切换命令  : $SwitchInstallDir\le-switch.ps1 <windows|hades|flhs|cb1>"
    Write-Host "  LibreELEC 内切: sh /flash/le-switch.sh <windows|hades|flhs|cb1>"
    Write-Host "  提醒          : 请确保主板 BIOS 已关闭 Secure Boot！"
    Write-Host "==================================================================="
} finally {
    foreach ($f in $tempDlFiles) { Remove-Item -Force $f -ErrorAction SilentlyContinue }
    Remove-Item -Force $grubTemp -ErrorAction SilentlyContinue
}
