<#
.SYNOPSIS
Windows 下 LibreELEC + LineageOS PC + Debian 多启动快速切换助手 (配合 install-libreelec-win.ps1)

.EXAMPLE
.\le-switch.ps1 status
.\le-switch.ps1 cb1
.\le-switch.ps1 lineage
.\le-switch.ps1 debian
.\le-switch.ps1 hades -Reboot
.\le-switch.ps1 windows
#>

param(
    [Parameter(Position = 0)]
    [string]$Target = "status",
    [switch]$Reboot,
    [switch]$NoReboot,
    [switch]$Default
)

$ErrorActionPreference = "Stop"

function Write-GrubEnv1024([string]$Path, [string]$Mode, [string]$Key, [string]$Val) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $lines = @("# GRUB Environment Block")
    if (Test-Path $Path) {
        $raw = [System.IO.File]::ReadAllText($Path, $utf8NoBom) -replace "`r`n", "`n"
        foreach ($l in ($raw -split "`n")) {
            if ([string]::IsNullOrWhiteSpace($l) -or $l.StartsWith("#")) { continue }
            if ($l.StartsWith("$Key=")) { continue }
            $lines += $l
        }
    }
    if ($Mode -eq "set") {
        $lines += "$Key=$Val"
    }
    $text = ($lines -join "`n") + "`n"
    $bytes = $utf8NoBom.GetBytes($text)
    if ($bytes.Length -gt 1024) {
        throw "grubenv 内容超过 1024 字节！"
    }
    $buf = New-Object byte[] 1024
    [Array]::Copy($bytes, 0, $buf, 0, $bytes.Length)
    for ($i = $bytes.Length; $i -lt 1024; $i++) { $buf[$i] = 0x23 }
    [System.IO.File]::WriteAllBytes($Path, $buf)
}

$vol = Get-Volume -FileSystemLabel "LE_BOOT" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $vol) {
    Write-Host "[错误] 未找到卷标为 LE_BOOT 的引导分区。" -ForegroundColor Red
    exit 1
}

$part = $vol | Get-Partition -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $part) {
    $part = Get-Partition | Where-Object {
        ($_.AccessPaths -contains $vol.UniqueId) -or
        ($vol.DriveLetter -and [string]$vol.DriveLetter -ne "`0" -and $_.DriveLetter -eq $vol.DriveLetter)
    } | Select-Object -First 1
}
if (-not $part) {
    Write-Host "[错误] 找到 LE_BOOT 卷，但无法定位对应的磁盘分区。" -ForegroundColor Red
    exit 1
}
$tempAssigned = $false
$letter = if ($vol.DriveLetter -and [string]$vol.DriveLetter -ne "`0") { [string]$vol.DriveLetter } else { "" }
if (-not $letter) {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host "[错误] LE_BOOT 未分配盘符，挂载需要管理员权限。请以管理员身份运行 PowerShell。" -ForegroundColor Red
        exit 1
    }
    $used = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($n in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue).Name) {
        if ($n) { [void]$used.Add(([string]$n).Substring(0, 1)) }
    }
    foreach ($p in (Get-Partition -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and [string]$_.DriveLetter -ne "`0" })) {
        [void]$used.Add(([string]$p.DriveLetter).Substring(0, 1))
    }
    foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
        if ($d.Name) { [void]$used.Add($d.Name.Substring(0, 1)) }
    }
    foreach ($ch in [char[]]("ZYXWVUTSRQPONMLKJIHGFED")) {
        $s = [string]$ch
        if (-not $used.Contains($s)) { $letter = $s; break }
    }
    if (-not $letter) {
        Write-Host "[错误] 没有可用的临时盘符。" -ForegroundColor Red
        exit 1
    }
    $part | Set-Partition -NewDriveLetter $letter | Out-Null
    $tempAssigned = $true
}

try {
    $bootRoot = "${letter}:"
    $grubenv = "$bootRoot\boot\grub\grubenv"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)

    if ($Target -eq "status") {
        Write-Host "=== LibreELEC Windows 共存多启动状态 ===" -ForegroundColor Cyan
        foreach ($v in @("hades", "flhs", "cb1", "lineage", "debian")) {
            $vf = "$bootRoot\$v\VERSION"
            if (Test-Path $vf) {
                $ver = (Get-Content $vf -TotalCount 1).Trim()
                Write-Host ("  [已安装] {0,-7} : {1}" -f $v, $ver)
            }
        }
        if (Test-Path $grubenv) {
            $raw = [System.IO.File]::ReadAllText($grubenv, $utf8NoBom) -replace "`r`n", "`n"
            foreach ($l in ($raw -split "`n")) {
                if ($l -match '^saved_entry=(.+)$') { Write-Host "  默认启动项 (saved_entry) : $($Matches[1].TrimEnd('#'))" }
                elseif ($l -match '^next_entry=(.+)$') { Write-Host "  下次单次启动 (next_entry): $($Matches[1].TrimEnd('#'))" }
            }
        }
        exit 0
    }

    $targetKey = $Target.ToLowerInvariant()
    $entryId = switch ($targetKey) {
        "windows" { "windows" }
        "hades"   { "le-hades" }
        "flhs"    { "le-flhs" }
        "cb1"     { "le-cb1" }
        "lineage" { "lineage" }
        "debian"  { "debian" }
        default   {
            Write-Host "[错误] 未知目标 '$Target' (可选: status, windows, hades, flhs, cb1, lineage, debian)" -ForegroundColor Red
            exit 1
        }
    }
    if ($targetKey -eq "lineage") {
        if (-not (Test-Path "$bootRoot\lineage\VERSION")) {
            Write-Host "[错误] LineageOS PC 尚未安装 (未找到 $bootRoot\lineage\VERSION)，拒绝切换。" -ForegroundColor Red
            exit 1
        }
    } elseif ($targetKey -eq "debian") {
        if (-not (Test-Path "$bootRoot\debian\VERSION")) {
            Write-Host "[错误] Debian 尚未配置安装 (未找到 $bootRoot\debian\VERSION)，拒绝切换。" -ForegroundColor Red
            exit 1
        }
    } elseif ($targetKey -ne "windows" -and -not (Test-Path "$bootRoot\$targetKey\KERNEL")) {
        Write-Host "[错误] 分支 '$targetKey' 尚未安装 (未找到 $bootRoot\$targetKey\KERNEL)，拒绝切换。" -ForegroundColor Red
        exit 1
    }

    if ($Default) {
        Write-GrubEnv1024 $grubenv "set" "saved_entry" $entryId
        Write-GrubEnv1024 $grubenv "unset" "next_entry" ""
        Write-Host "[完成] 已将默认启动项永久设为: $entryId" -ForegroundColor Green
    } else {
        Write-GrubEnv1024 $grubenv "set" "next_entry" $entryId
        Write-Host "[完成] 已设置下次单次启动进入: $entryId" -ForegroundColor Green
    }

    if ($Reboot) {
        Restart-Computer -Force
    } elseif (-not $NoReboot) {
        $ans = Read-Host "是否立即重启计算机？[y/N]"
        if ($ans -match '^(y|Y|yes|YES)$') { Restart-Computer -Force }
    }
} finally {
    if ($tempAssigned -and $part -and $letter) {
        $part | Remove-PartitionAccessPath -AccessPath "${letter}:\" -ErrorAction SilentlyContinue
    }
}
