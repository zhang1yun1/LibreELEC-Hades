<#
.SYNOPSIS
Windows 下 LibreELEC 多启动快速切换助手 (配合 install-libreelec-win.ps1)

.EXAMPLE
.\le-switch.ps1 status
.\le-switch.ps1 cb1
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

$part = Get-Partition | Where-Object { $_.UniqueId -eq $vol.UniqueId -or ($vol.DriveLetter -and $_.DriveLetter -eq $vol.DriveLetter) } | Select-Object -First 1
$tempAssigned = $false
$letter = if ($vol.DriveLetter) { [string]$vol.DriveLetter } else { "" }
if (-not $letter) {
    $used = (Get-PSDrive -PSProvider FileSystem).Name
    foreach ($ch in [char[]]("ZYXWVUTSRQPONMLKJIHGFED")) {
        if ($used -notcontains [string]$ch) { $letter = [string]$ch; break }
    }
    $part | Set-Partition -NewDriveLetter $letter | Out-Null
    $tempAssigned = $true
}

try {
    $bootRoot = "${letter}:"
    $grubenv = "$bootRoot\boot\grub\grubenv"

    if ($Target -eq "status") {
        Write-Host "=== LibreELEC Windows 共存多启动状态 ===" -ForegroundColor Cyan
        foreach ($v in @("hades", "flhs", "cb1")) {
            $vf = "$bootRoot\$v\VERSION"
            if (Test-Path $vf) {
                $ver = (Get-Content $vf -TotalCount 1).Trim()
                Write-Host ("  [已安装] {0,-6} : {1}" -f $v, $ver)
            }
        }
        if (Test-Path $grubenv) {
            $raw = [System.IO.File]::ReadAllText($grubenv) -replace "`r`n", "`n"
            foreach ($l in ($raw -split "`n")) {
                if ($l -match '^(saved_entry|next_entry)=') { Write-Host "  $l" }
            }
        }
        exit 0
    }

    $entryId = switch ($Target.ToLowerInvariant()) {
        "windows" { "windows" }
        "hades"   { "le-hades" }
        "flhs"    { "le-flhs" }
        "cb1"     { "le-cb1" }
        default   {
            Write-Host "[错误] 未知目标 '$Target' (可选: status, windows, hades, flhs, cb1)" -ForegroundColor Red
            exit 1
        }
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
    if ($tempAssigned) {
        $part | Remove-PartitionAccessPath -AccessPath "${letter}:\" -ErrorAction SilentlyContinue
    }
}
