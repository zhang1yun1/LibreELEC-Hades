<#
.SYNOPSIS
LibreELEC + LineageOS PC + Debian 多系统 Windows UEFI 共存安装器 (支持 0~3 个 LibreELEC 分支 + 可选 LineageOS PC + 可选 Debian 自由组合)

.DESCRIPTION
在保留现有 Windows 10/11 (UEFI + GPT) 系统的前提下，支持从指定 NTFS 分区无损创建引导与存储环境，
自由选择以下系统组合 (任意至少 1 项):
  - hades   : hadesdevls/LibreELEC-Hades
  - flhs    : flhs0606/LibreELEC-Hades
  - cb1     : CroqueMr/libreelec-CB1
  - lineage : mateusseiboth/android_device_pc_x86_64 (LineageOS 24.0 / Android 17 桌面版，文件夹方式安装于未加密 NTFS 分区)
  - debian  : Debian 13 (trixie，默认) / Debian 12 (bookworm) 官方 netboot/gtk 图形安装器 + 未分配空间预留 + preseed 保护 NVRAM

.EXAMPLE
.\install-libreelec-win.ps1
.\install-libreelec-win.ps1 -Variants cb1,lineage,debian -SourceDrive D
.\install-libreelec-win.ps1 -Variants debian -DebianSuite trixie -DebianSizeGB 32 -SourceDrive D
.\install-libreelec-win.ps1 -Variants hades,flhs,cb1,lineage -OfflineDir C:\tars
.\install-libreelec-win.ps1 -Update -Variants debian
.\install-libreelec-win.ps1 -Uninstall
#>

[CmdletBinding()]
param(
    [string[]]$Variants = @(),
    [ValidateSet("windows", "hades", "flhs", "cb1", "lineage", "debian")]
    [string]$DefaultVariant = "windows",
    [string]$SetDefault = "",
    [switch]$RememberLast,
    [switch]$RefreshBootloader,
    [string]$SourceDrive = "",
    [int]$BootSizeGB = 4,
    [int]$StorageSizeGB = 16,
    [ValidateSet("", "gapps", "microg")]
    [string]$LineageFlavor = "",
    [ValidateSet(0, 8, 16, 32, 64, 128)]
    [int]$LineageDataSizeGB = 0,
    [string]$LineageDrive = "",
    [string]$LineageFolder = "lineage",
    [string]$LineagePackage = "",
    [switch]$LineageNoNouveau,
    [switch]$LineageResetData,
    [ValidateSet("", "trixie", "bookworm")]
    [string]$DebianSuite = "",
    [int]$DebianSizeGB = 0,
    [string]$DebianMirror = "",
    [string]$DebianFirmware = "auto",
    [switch]$Update,
    [string]$RemoveVariant = "",
    [switch]$Uninstall,
    [switch]$PurgePartitions,
    [string]$OfflineDir = "",
    [string]$HadesTar = "",
    [string]$FlhsTar = "",
    [string]$Cb1Tar = "",
    [string]$Mirror = "auto",
    [ValidateRange(1, 16)]
    [int]$Threads = 8,
    [string]$GrubEfi = "",
    [switch]$DryRun,
    [switch]$Yes,
    [switch]$Help
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$SelfRepo = if ($env:HADES_GH_REPO) { $env:HADES_GH_REPO } else { "zhang1yun1/LibreELEC-Hades" }
$SwitchInstallDir = "C:\ProgramData\LibreELEC-MultiBoot"
$LineageUpdatesUrl = "https://raw.githubusercontent.com/mateusseiboth/lineage-pc-updates/main/updates.json"
$DefaultMirrorPool = @(
    "https://gh-proxy.org",
    "https://v4.gh-proxy.org",
    "https://v6.gh-proxy.org",
    "https://cdn.gh-proxy.org",
    "https://gh-proxy.com",
    "direct"
)
$script:MirrorQueue = $null
$script:CachedShaSumsPath = ""
$script:Aria2cUnavailable = $false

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
        FallbackTag   = "Hades-F1.2.3"
        FallbackAsset = "LibreELEC-Generic.x86_64-13.0-Hades-F1.2.3.tar"
    }
    "cb1"   = @{
        Repo          = "CroqueMr/libreelec-CB1"
        Title         = "LibreELEC - CB1 (CroqueMr)"
        FallbackTag   = "R1.3.0"
        FallbackAsset = "LibreELEC-x86_64-13.0-CB1-R1.3.0.tar"
    }
    "lineage" = @{
        Repo          = "mateusseiboth/android_device_pc_x86_64"
        Title         = "LineageOS PC (Android 17)"
        FallbackTag   = ""
        FallbackAsset = ""
    }
    "debian" = @{
        Repo          = ""
        Title         = "Debian GNU/Linux (默认 13 trixie)"
        FallbackTag   = ""
        FallbackAsset = ""
    }
}

function Show-Usage {
    Write-Host @"
LibreELEC + LineageOS PC + Debian 多系统 Windows UEFI 共存安装器

用法:
  .\install-libreelec-win.ps1 [参数]

常用参数:
  -Variants <列表>         自由组合 (如 "cb1"、"lineage"、"debian"、"cb1,debian"、"all-le"、"all")
  -DefaultVariant <名称>   GRUB 默认启动项: windows(默认) / hades / flhs / cb1 / lineage / debian
  -SetDefault <名称>       直接修改已有安装的默认启动项 (windows / hades / flhs / cb1 / lineage / debian)
  -RememberLast            开启『记住上次选择』模式 (savedefault，开机自动默认上次选中的系统)
  -RefreshBootloader       无损刷新 ESP 内的 grubx64.efi 与美化版 grub.cfg (不重分区)
  -SourceDrive <盘符>      要无损缩小腾出多启动分区/未分配空间的 NTFS 盘符 (如 D 或 C)
  -BootSizeGB <整数>       引导分区 LE_BOOT 大小 GB (含 LibreELEC 默认 4；仅 LineageOS/Debian 默认 1)
  -StorageSizeGB <整数>    存储分区 LE_STORAGE 大小 GB (默认 16，最小 4；未选 LibreELEC 时不创建)
  -LineageFlavor <版本>    LineageOS PC 版本: gapps (谷歌服务) 或 microg (开源替代)
  -LineageDataSizeGB <GB>  LineageOS data.img 虚拟容量: 8 / 16 / 32(默认) / 64 / 128 (稀疏按需占用)
  -LineageDrive <盘符>     存放 LineageOS 文件夹的未加密 NTFS 盘符 (建议非系统盘，如 D)
  -LineageFolder <目录名>  LineageOS 文件夹名 (默认 lineage)
  -LineagePackage <路径>   指定本地 LineageOS .iso 或 OTA .tar 文件路径 (免在线下载)
  -LineageNoNouveau        为 LineageOS 主菜单默认追加 nouveau.modeset=0 (适合双显卡笔记本)
  -LineageResetData        快速重建全新的 LineageOS data.img 稀疏镜像 (修复损坏或重置数据)
  -DebianSuite <代号>      Debian 版本: trixie (Debian 13，默认) 或 bookworm (Debian 12)
  -DebianSizeGB <整数>     为 Debian 预留的末尾未分配空间大小 GB (默认 32，最小 12)
  -DebianMirror <域名>     Debian 镜像站域名 (默认 mirrors.tuna.tsinghua.edu.cn)
  -DebianFirmware <模式>   Debian 无线/网卡固件注入: auto(默认，匹配本机网卡)/all/none/包名列表
  -Update                  增量追加或无损更新指定系统/分支 (保留已有用户数据)
  -RemoveVariant <版本>    移除已安装的某个分支、lineage 或 debian
  -Uninstall               删除 UEFI 启动项与 ESP 中的 GRUB 文件
  -PurgePartitions         与 -Uninstall 联用，同时删除 LE_BOOT 与 LE_STORAGE 分区
  -OfflineDir <目录>       从本地目录自动匹配各分支 .tar 及 LineageOS 安装包 (.iso/.tar)
  -HadesTar / -FlhsTar / -Cb1Tar   单独指定对应 LibreELEC 版本 .tar 路径
  -Mirror <auto|前缀|direct>  GitHub 加速策略 (默认 auto 自动测速择优，支持自定义前缀或 direct 直连)
  -Threads <1-16>          多线程并发下载连接数 (默认 8，自动拉取 aria2c.exe；传 1 回退单线程)
  -GrubEfi <文件>          指定本地预编译 grubx64.efi (离线时使用)
  -DryRun                  预演检查（输出计划、grub.cfg 与挂载配置，不改动磁盘/BCD）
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

function Write-GrubEnv1024([string]$Path, [string]$Mode, [string]$Key, [string]$Val) {
    $parent = Split-Path -Parent $Path
    if ($parent -and -not (Test-Path $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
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
    if ($bytes.Length -gt 1024) { Fail-Exit "grubenv 内容超过 1024 字节！" }
    $buf = New-Object byte[] 1024
    [Array]::Copy($bytes, 0, $buf, 0, $bytes.Length)
    for ($i = $bytes.Length; $i -lt 1024; $i++) { $buf[$i] = 0x23 } # '#'
    [System.IO.File]::WriteAllBytes($Path, $buf)
}

function Read-GrubEnvMap([string]$Path) {
    $map = @{}
    if (-not (Test-Path $Path)) { return $map }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $raw = [System.IO.File]::ReadAllText($Path, $utf8NoBom) -replace "`r`n", "`n"
    foreach ($l in ($raw -split "`n")) {
        if ([string]::IsNullOrWhiteSpace($l) -or $l.StartsWith("#")) { continue }
        $idx = $l.IndexOf('=')
        if ($idx -gt 0) {
            $k = $l.Substring(0, $idx).Trim()
            $v = $l.Substring($idx + 1).TrimEnd('#').Trim()
            $map[$k] = $v
        }
    }
    return $map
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

function Format-SpeedText([double]$Bps) {
    if ($Bps -ge 1MB) { return ("{0:N2} MB/s" -f ($Bps / 1MB)) }
    return ("{0:N1} KB/s" -f ($Bps / 1KB))
}

function Get-MirroredUrl([string]$RawUrl, [string]$Prefix = "") {
    $m = if ($Prefix) { $Prefix } else { $Mirror }
    if ([string]::IsNullOrWhiteSpace($m) -or $m -in @("direct", "none", "off", "false", "auto")) {
        return $RawUrl
    }
    $m = $m.TrimEnd("/")
    if ($RawUrl -like "https://github.com/*" -or $RawUrl -like "https://raw.githubusercontent.com/*" -or $RawUrl -like "https://api.github.com/*") {
        return "$m/$RawUrl"
    }
    return $RawUrl
}

function Select-FastestMirror {
    $probeRaw = "https://github.com/$SelfRepo/releases/download/multiboot-tools/grubx64.efi"
    Write-Info "正在并行测速 GitHub 加速源与直连（最多约 6 秒）..."

    $results = @()
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        $jobs = @()
        foreach ($prefix in $DefaultMirrorPool) {
            $label = if ($prefix -eq "direct") { "直连 GitHub" } else { $prefix }
            $probeUrl = if ($prefix -eq "direct") { $probeRaw } else { "$($prefix.TrimEnd('/'))/$probeRaw" }
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $curl.Source
            $psi.Arguments = "-sSL --connect-timeout 4 --max-time 6 -r 0-524287 -o NUL -w `"%{http_code}|%{size_download}|%{time_total}|%{speed_download}`" `"$probeUrl`""
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $proc = New-Object System.Diagnostics.Process
            $proc.StartInfo = $psi
            [void]$proc.Start()
            $outTask = $proc.StandardOutput.ReadToEndAsync()
            $errTask = $proc.StandardError.ReadToEndAsync()
            $jobs += [PSCustomObject]@{
                Prefix  = $prefix
                Label   = $label
                Proc    = $proc
                OutTask = $outTask
                ErrTask = $errTask
            }
        }

        $deadline = [DateTime]::UtcNow.AddSeconds(8)
        foreach ($j in $jobs) {
            $remMs = [int][Math]::Max(50, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            if (-not $j.Proc.WaitForExit($remMs)) {
                try { $j.Proc.Kill() } catch {}
            }
        }

        foreach ($j in $jobs) {
            $rawMetric = ""
            try {
                if ($j.OutTask.Wait(500)) { $rawMetric = $j.OutTask.Result.Trim() }
            } catch {}
            try { $j.Proc.Dispose() } catch {}

            $ok = $false
            $speed = 0.0
            $elapsed = 0.0
            $code = 0
            $size = [int64]0
            $inv = [System.Globalization.CultureInfo]::InvariantCulture
            if ($rawMetric -match '^(\d+)\|(\d+)\|([0-9.]+)\|([0-9.]+)$') {
                $code = [int]$Matches[1]
                $size = [int64]$Matches[2]
                [void][double]::TryParse($Matches[3], [System.Globalization.NumberStyles]::Float, $inv, [ref]$elapsed)
                [void][double]::TryParse($Matches[4], [System.Globalization.NumberStyles]::Float, $inv, [ref]$speed)
                if (($code -eq 200 -or $code -eq 206) -and $size -ge 65536 -and $speed -gt 0) {
                    $ok = $true
                }
            }
            if ($ok) {
                Write-Host ("  [测速] {0,-26} -> {1} ({2:N2}s)" -f $j.Label, (Format-SpeedText $speed), $elapsed)
            } else {
                Write-Host ("  [测速] {0,-26} -> 不可用/超时 (HTTP {1})" -f $j.Label, $code) -ForegroundColor DarkGray
            }
            $results += [PSCustomObject]@{
                Prefix   = $j.Prefix
                Label    = $j.Label
                Ok       = $ok
                SpeedBps = $speed
            }
        }
    } else {
        foreach ($prefix in $DefaultMirrorPool) {
            $label = if ($prefix -eq "direct") { "直连 GitHub" } else { $prefix }
            $probeUrl = if ($prefix -eq "direct") { $probeRaw } else { "$($prefix.TrimEnd('/'))/$probeRaw" }
            $ok = $false
            $speed = 0.0
            $elapsed = 0.0
            try {
                $req = [System.Net.HttpWebRequest]::Create($probeUrl)
                $req.Method = "GET"
                $req.UserAgent = "LibreELEC-WinInstaller"
                $req.Timeout = 5000
                $req.ReadWriteTimeout = 5000
                $req.AddRange(0, 262143)
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                $resp = $req.GetResponse()
                try {
                    $stream = $resp.GetResponseStream()
                    $buf = New-Object byte[] 16384
                    $total = [int64]0
                    while (($n = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
                        $total += $n
                    }
                    $sw.Stop()
                    $elapsed = [Math]::Max(0.01, $sw.Elapsed.TotalSeconds)
                    if ($total -ge 65536) {
                        $speed = $total / $elapsed
                        $ok = $true
                    }
                } finally {
                    $resp.Close()
                }
            } catch {}
            if ($ok) {
                Write-Host ("  [测速] {0,-26} -> {1} ({2:N2}s)" -f $label, (Format-SpeedText $speed), $elapsed)
            } else {
                Write-Host ("  [测速] {0,-26} -> 不可用/超时" -f $label) -ForegroundColor DarkGray
            }
            $results += [PSCustomObject]@{
                Prefix   = $prefix
                Label    = $label
                Ok       = $ok
                SpeedBps = $speed
            }
        }
    }

    $valid = @($results | Where-Object { $_.Ok } | Sort-Object -Property SpeedBps -Descending)
    $queue = @()
    foreach ($item in $valid) {
        if ($queue -notcontains $item.Prefix) { $queue += $item.Prefix }
    }
    if ($queue.Count -eq 0) {
        Write-Warn "所有加速源与直连测速均未通过，将按默认顺序回退尝试。"
        $queue = @("https://gh-proxy.org", "https://gh-proxy.com", "direct")
    } else {
        $winner = $valid[0]
        Write-Info ("已自动选择最快下载源: {0} ({1})" -f $winner.Label, (Format-SpeedText $winner.SpeedBps))
        if ($queue -notcontains "direct") { $queue += "direct" }
    }
    $script:MirrorQueue = $queue
    return ,([string[]]$queue)
}

function Get-MirrorQueue {
    if ($script:MirrorQueue -and $script:MirrorQueue.Count -gt 0) {
        return ,([string[]]$script:MirrorQueue)
    }
    $m = if ($Mirror) { $Mirror.Trim() } else { "auto" }
    if ($m -in @("direct", "none", "off", "false")) {
        $script:MirrorQueue = @("direct")
    } elseif ($m -eq "auto") {
        return (Select-FastestMirror)
    } else {
        $script:MirrorQueue = @($m.TrimEnd("/"), "direct")
    }
    return ,([string[]]$script:MirrorQueue)
}

function Get-CachedShaSumsPath {
    if ($script:CachedShaSumsPath -and (Test-Path $script:CachedShaSumsPath)) {
        return $script:CachedShaSumsPath
    }
    $tmp = Join-Path $env:TEMP ("le-win-shasums-" + $PID + ".txt")
    try {
        Download-WithFallback "https://github.com/$SelfRepo/releases/download/multiboot-tools/SHA256SUMS.txt" $tmp
        $script:CachedShaSumsPath = $tmp
        return $tmp
    } catch {
        Remove-Item -Force $tmp -ErrorAction SilentlyContinue
        return ""
    }
}

function Ensure-Aria2cExe {
    if ($script:Aria2cUnavailable -or $Threads -le 1) { return "" }
    $cmd = Get-Command aria2c.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $localBeside = Join-Path $PSScriptRoot "aria2c.exe"
    if (Test-Path $localBeside) { return $localBeside }
    $cached = Join-Path $SwitchInstallDir "aria2c.exe"
    if (Test-Path $cached) { return $cached }

    New-Item -ItemType Directory -Path $SwitchInstallDir -Force | Out-Null
    $aUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/aria2c.exe"
    $tmpA = Join-Path $env:TEMP ("le-aria2c-" + [guid]::NewGuid().ToString("N") + ".exe")
    try {
        $shaPath = Get-CachedShaSumsPath
        Write-Info "正在获取便携多线程下载组件 aria2c.exe（首次缓存至 $SwitchInstallDir）..."
        Download-WithFallback $aUrl $tmpA
        if ($shaPath -and (Test-Path $shaPath)) {
            $line = Get-Content $shaPath | Where-Object { $_ -match '^[0-9a-fA-F]{64}\s+\*?aria2c\.exe$' } | Select-Object -First 1
            if ($line) {
                $exp = ($line -split '\s+')[0].ToLowerInvariant()
                $act = (Get-FileHash -Algorithm SHA256 -Path $tmpA).Hash.ToLowerInvariant()
                if ($exp -ne $act) { throw "aria2c.exe SHA256 校验失败: 期望 $exp 实际 $act" }
            }
        }
        $bytes = [System.IO.File]::ReadAllBytes($tmpA)
        if ($bytes.Length -lt 65536 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
            throw "aria2c.exe 不是有效的 Windows 可执行文件"
        }
        $peOff = [BitConverter]::ToUInt32($bytes, 0x3C)
        if ($peOff + 6 -gt $bytes.Length -or [BitConverter]::ToUInt16($bytes, $peOff + 4) -ne 0x8664) {
            throw "aria2c.exe 架构校验非 x86_64"
        }
        Move-Item -Force $tmpA $cached
        return $cached
    } catch {
        Write-Warn "获取 aria2c.exe 失败 ($($_.Exception.Message))，将自动回退单线程 curl 下载。"
        $script:Aria2cUnavailable = $true
        return ""
    } finally {
        Remove-Item -Force $tmpA -ErrorAction SilentlyContinue
    }
}

function Invoke-Aria2Download([string]$Url, [string]$OutPart, [int]$ConnCount) {
    $aria2 = Ensure-Aria2cExe
    if (-not $aria2) { throw "aria2c unavailable" }
    $dir = Split-Path -Parent $OutPart
    if (-not $dir) { $dir = "." }
    $leaf = Split-Path -Leaf $OutPart
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & $aria2 `
            "--allow-overwrite=true" `
            "--auto-file-renaming=false" `
            "--continue=true" `
            "--file-allocation=none" `
            "-x" "$ConnCount" `
            "-s" "$ConnCount" `
            "-k" "2M" `
            "--max-tries=3" `
            "--retry-wait=2" `
            "--connect-timeout=15" `
            "--timeout=30" `
            "--lowest-speed-limit=10K" `
            "--summary-interval=5" `
            "--console-log-level=warn" `
            "-U" "curl/8.5.0" `
            "-d" "$dir" `
            "-o" "$leaf" `
            "$Url" | Out-Host
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevPref
    }
    if ($code -ne 0 -or -not (Test-Path $OutPart) -or ((Get-Item $OutPart).Length -le 0)) {
        throw "aria2c 下载失败 (exit=$code): $Url"
    }
}

function Invoke-SingleDownload([string]$Url, [string]$OutPart, [int]$TimeoutSec) {
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        $prevPref = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            & $curl.Source -fL --connect-timeout 20 --retry 2 --max-time $TimeoutSec -o $OutPart $Url
            $code = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevPref
        }
        if ($code -ne 0 -or -not (Test-Path $OutPart) -or ((Get-Item $OutPart).Length -le 0)) {
            throw "curl.exe 下载失败 (exit=$code): $Url"
        }
        return
    }
    $prevProg = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        Invoke-WebRequest -Uri $Url -OutFile $OutPart -UseBasicParsing -TimeoutSec $TimeoutSec
    } finally {
        $ProgressPreference = $prevProg
    }
    if (-not (Test-Path $OutPart) -or ((Get-Item $OutPart).Length -le 0)) {
        throw "Invoke-WebRequest 下载得到空文件: $Url"
    }
}

function Download-WithFallback([string]$RawUrl, [string]$OutFile, [switch]$MultiThread) {
    $dir = Split-Path -Parent $OutFile
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $part = "$OutFile.part"
    $aria2Meta = "$part.aria2"
    if (Test-Path $part) { Remove-Item -Force $part -ErrorAction SilentlyContinue }
    if (Test-Path $aria2Meta) { Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue }

    $useMt = ($MultiThread -and $Threads -gt 1)

    if ($RawUrl -notlike "https://github.com/*" -and $RawUrl -notlike "https://raw.githubusercontent.com/*" -and $RawUrl -notlike "https://api.github.com/*") {
        Write-Info "正在下载: $RawUrl"
        try {
            if ($useMt) {
                try {
                    Invoke-Aria2Download $RawUrl $part $Threads
                    Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
                    Move-Item -Force $part $OutFile
                    return
                } catch {
                    Remove-Item -Force $part -ErrorAction SilentlyContinue
                    Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
                }
            }
            Invoke-SingleDownload $RawUrl $part 600
            Move-Item -Force $part $OutFile
            return
        } catch {
            if (Test-Path $part) { Remove-Item -Force $part -ErrorAction SilentlyContinue }
            Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
            throw
        }
    }

    $queue = Get-MirrorQueue
    $lastErr = $null
    for ($i = 0; $i -lt $queue.Count; $i++) {
        $prefix = $queue[$i]
        $targetUrl = Get-MirroredUrl $RawUrl $prefix
        $label = if ($prefix -eq "direct") { "直连 GitHub" } else { $prefix }
        $timeout = if ($prefix -eq "direct") { 600 } else { 300 }
        Write-Info ("尝试通过 [{0}]{1} 下载: {2}" -f $label, $(if ($useMt) { " (${Threads}线程)" } else { "" }), $targetUrl)
        try {
            $mtDone = $false
            if ($useMt) {
                try {
                    Invoke-Aria2Download $targetUrl $part $Threads
                    $mtDone = $true
                } catch {
                    Remove-Item -Force $part -ErrorAction SilentlyContinue
                    Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
                }
            }
            if (-not $mtDone) {
                Invoke-SingleDownload $targetUrl $part $timeout
            }
            Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
            Move-Item -Force $part $OutFile
            if ($i -gt 0) {
                $reordered = @($prefix) + @($queue | Where-Object { $_ -ne $prefix })
                $script:MirrorQueue = $reordered
            }
            return
        } catch {
            $lastErr = $_
            Write-Warn "[$label] 下载失败，尝试下一个候选源..."
            if (Test-Path $part) { Remove-Item -Force $part -ErrorAction SilentlyContinue }
            Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
        }
    }
    if ($lastErr) { throw $lastErr }
    Fail-Exit "下载失败: $RawUrl"
}

function Test-ValidEfiBinary([string]$Path) {
    if (-not (Test-Path $Path)) { return $false }
    $item = Get-Item $Path -ErrorAction SilentlyContinue
    if (-not $item -or $item.Length -lt 65536) { return $false }
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try {
            $br = New-Object System.IO.BinaryReader($fs)
            if ($br.ReadByte() -ne 0x4D -or $br.ReadByte() -ne 0x5A) { return $false } # 'MZ'
            $fs.Seek(0x3C, [System.IO.SeekOrigin]::Begin) | Out-Null
            $peOffset = $br.ReadUInt32()
            if ($peOffset -lt 0x40 -or ($peOffset + 96) -gt $item.Length) { return $false }
            $fs.Seek($peOffset, [System.IO.SeekOrigin]::Begin) | Out-Null
            if ($br.ReadUInt32() -ne 0x00004550) { return $false } # 'PE\0\0'
            $machine = $br.ReadUInt16()
            if ($machine -ne 0x8664) { return $false } # x86_64
            $fs.Seek($peOffset + 24, [System.IO.SeekOrigin]::Begin) | Out-Null
            $optMagic = $br.ReadUInt16()
            if ($optMagic -ne 0x020B) { return $false } # PE32+
            $fs.Seek($peOffset + 24 + 68, [System.IO.SeekOrigin]::Begin) | Out-Null
            $subsystem = $br.ReadUInt16()
            if ($subsystem -ne 10) { return $false } # IMAGE_SUBSYSTEM_EFI_APPLICATION
            return $true
        } finally {
            $fs.Dispose()
        }
    } catch {
        return $false
    }
}

function Test-MirroredUrlExists([string]$RawUrl) {
    $queue = Get-MirrorQueue
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    foreach ($prefix in $queue) {
        $targetUrl = Get-MirroredUrl $RawUrl $prefix
        if ($curl) {
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                & $curl.Source -fsSL --connect-timeout 6 --max-time 10 -r 0-0 -o NUL "$targetUrl" 2>$null
                if ($LASTEXITCODE -eq 0) { return $true }
            } finally {
                $ErrorActionPreference = $prevPref
            }
        } else {
            try {
                $null = Invoke-WebRequest -Method Head -Uri $targetUrl -TimeoutSec 8 -UseBasicParsing
                return $true
            } catch {}
        }
    }
    return $false
}

function Resolve-ReleaseAsset([string]$Variant) {
    $meta = $VariantMeta[$Variant]
    $apiUrl = "https://api.github.com/repos/$($meta.Repo)/releases/latest"
    $queue = Get-MirrorQueue

    # Tier 1: 通过测速加速队列与直连查询 GitHub API 最新正式版
    foreach ($prefix in $queue) {
        $targetApi = Get-MirroredUrl $apiUrl $prefix
        try {
            $resp = Invoke-RestMethod -Uri $targetApi -Headers @{ "User-Agent" = "LibreELEC-WinInstaller" } -TimeoutSec 10
            $tag = [string]$resp.tag_name
            foreach ($asset in $resp.assets) {
                $name = [string]$asset.name
                if ($name -like "*x86_64*.tar" -and $name -notlike "*.img.tar") {
                    return @{ Tag = $tag; Url = [string]$asset.browser_download_url }
                }
            }
        } catch {}
    }

    # Tier 2: 若 API 受限/超时，拉取 releases.atom 解析最新正式 tag 并探测下载文件
    $tmpAtom = Join-Path $env:TEMP ("le-atom-$Variant-" + [guid]::NewGuid().ToString("N") + ".xml")
    try {
        Download-WithFallback "https://github.com/$($meta.Repo)/releases.atom" $tmpAtom
        $atomTxt = Get-Content $tmpAtom -Raw
        $tagMatches = [regex]::Matches($atomTxt, '/releases/tag/([^"''<>\s]+)')
        $latestTag = ""
        foreach ($tm in $tagMatches) {
            $candTag = [Uri]::UnescapeDataString($tm.Groups[1].Value).Trim()
            if (-not $candTag -or $candTag -match '(?i)(rc|alpha|beta|pre)') { continue }
            $latestTag = $candTag
            break
        }
        if ($latestTag) {
            $verNoV = $latestTag.TrimStart('v', 'V')
            $candFiles = switch ($Variant) {
                "hades" { @("LibreELEC-Hades-${verNoV}-Generic.x86_64.tar", "LibreELEC-Generic.x86_64-${verNoV}.tar") }
                "flhs"  { @("LibreELEC-Generic.x86_64-13.0-${latestTag}.tar", "LibreELEC-Hades-${verNoV}-Generic.x86_64.tar") }
                "cb1"   { @("LibreELEC-x86_64-13.0-CB1-${latestTag}.tar", "LibreELEC-Generic.x86_64-13.0-CB1-${latestTag}.tar") }
                default { @() }
            }
            foreach ($cf in $candFiles) {
                $candUrl = "https://github.com/$($meta.Repo)/releases/download/${latestTag}/${cf}"
                if (Test-MirroredUrlExists $candUrl) {
                    Write-Info "通过 releases.atom 探测到 $($meta.Repo) 最新版本: $latestTag ($cf)"
                    return @{ Tag = $latestTag; Url = $candUrl }
                }
            }
        }
    } catch {
    } finally {
        Remove-Item -Force $tmpAtom -ErrorAction SilentlyContinue
    }

    # Tier 3: 最终静态兜底
    Write-Warn "查询 $($meta.Repo) 最新版本失败，回退至已验证版本 $($meta.FallbackTag)"
    return @{
        Tag = $meta.FallbackTag
        Url = "https://github.com/$($meta.Repo)/releases/download/$($meta.FallbackTag)/$($meta.FallbackAsset)"
    }
}

function Get-UnusedDriveLetter {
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
        if (-not $used.Contains($s)) { return $s }
    }
    Fail-Exit "没有可用的临时盘符。"
}

function Get-FatVolumeUuid([string]$DriveLetter) {
    $dl = $DriveLetter.Trim().TrimEnd(":").ToUpperInvariant()
    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        $ld = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='${dl}:'" -ErrorAction SilentlyContinue
        if ($ld -and $ld.VolumeSerialNumber -and $ld.VolumeSerialNumber -match '^[0-9A-Fa-f]{8}$') {
            $hex = $ld.VolumeSerialNumber.ToUpperInvariant()
            return ($hex.Substring(0, 4) + "-" + $hex.Substring(4, 4))
        }
        $out = cmd /c "vol ${dl}:" 2>$null | Out-String
        if ($out -match '([0-9A-Fa-f]{4}-[0-9A-Fa-f]{4})') {
            return $Matches[1].ToUpperInvariant()
        }
        Start-Sleep -Milliseconds 500
    }
    Fail-Exit "无法读取 FAT32 分区 ${dl}: 的卷序列号 UUID。"
}

function Get-EspPartition {
    $espGuid = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
    $bootDiskNums = @(Get-Disk -ErrorAction SilentlyContinue | Where-Object { $_.IsSystem -or $_.IsBoot } | Select-Object -ExpandProperty Number)
    $allEsps = @(Get-Partition | Where-Object { $_.GptType -eq $espGuid })
    if (-not $allEsps -or $allEsps.Count -eq 0) { Fail-Exit "未找到 UEFI EFI 系统分区 (ESP)。" }
    $preferred = $allEsps | Where-Object { $bootDiskNums -contains $_.DiskNumber } | Select-Object -First 1
    if ($preferred) { return $preferred }
    return ($allEsps | Select-Object -First 1)
}

function Mount-EspTemporary($EspPartition) {
    $existing = if ($EspPartition.DriveLetter -and [string]$EspPartition.DriveLetter -ne "`0") { [string]$EspPartition.DriveLetter } else { "" }
    if ($existing) {
        return @{ Letter = $existing; TempMounted = $false }
    }
    $letter = Get-UnusedDriveLetter
    $volGuid = $EspPartition.AccessPaths | Where-Object { $_ -like '\\?\Volume*' } | Select-Object -First 1
    $mounted = $false
    if ($volGuid) {
        & mountvol "${letter}:" "$volGuid" 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path "${letter}:\")) { $mounted = $true }
    }
    if (-not $mounted) {
        & mountvol "${letter}:" /S 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path "${letter}:\")) { $mounted = $true }
    }
    if (-not $mounted) {
        Fail-Exit "无法临时挂载 EFI 系统分区 (ESP) 到 ${letter}:。"
    }
    return @{ Letter = $letter; TempMounted = $true }
}

function Dismount-EspTemporary($EspMountInfo) {
    if ($EspMountInfo -and $EspMountInfo.TempMounted -and $EspMountInfo.Letter) {
        & mountvol "$($EspMountInfo.Letter):" /D 2>&1 | Out-Null
    }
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
  [ -n "$_pu" ] || return 0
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
    _actual_pu="$(/usr/bin/busybox chroot /sysroot /usr/sbin/blkid -s PARTUUID -o value "$_dev" 2>/dev/null | /usr/bin/busybox tr 'A-F' 'a-f' || true)"
    _expect_pu="$(printf '%s' "$_pu" | /usr/bin/busybox tr 'A-F' 'a-f')"
    _fstype="$(/usr/bin/busybox chroot /sysroot /usr/sbin/blkid -s TYPE -o value "$_dev" 2>/dev/null || true)"
    if [ "$_actual_pu" = "$_expect_pu" ] && [ -z "$_fstype" ]; then
      echo "First boot: formatting LE_STORAGE ($_dev, PARTUUID=$_pu) as ext4..." >/dev/kmsg 2>&1 || true
      /usr/bin/busybox chroot /sysroot /usr/sbin/mke2fs -F -q -t ext4 -O ^orphan_file -m 0 -L LE_STORAGE "$_dev" >/dev/kmsg 2>&1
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

[ $# -ge 1 ] || { echo "用法: $0 <status|windows|hades|flhs|cb1|lineage|debian> [--no-reboot] [--default]"; exit 1; }
TARGET="$1"; shift; NO_REBOOT=0; SET_DEFAULT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-reboot) NO_REBOOT=1 ;;
        --default)   SET_DEFAULT=1 ;;
        *) echo "未知选项: $1" >&2; exit 1 ;;
    esac
    shift
done

if [ "$TARGET" = "status" ]; then
    for v in hades flhs cb1 lineage debian; do
        for vf in "${SCRIPT_DIR}/${v}/VERSION" "/flash/${v}/VERSION"; do
            if [ -f "$vf" ]; then
                printf "  [已安装] %-7s : %s\n" "$v" "$(cat "$vf")"
                break
            fi
        done
    done
    [ -f "$GRUBENV" ] && grep -E '^(saved_entry|next_entry)=' "$GRUBENV" 2>/dev/null || true
    exit 0
fi

case "$TARGET" in
    windows) ENTRY_ID="windows" ;;
    hades|flhs|cb1)
        if [ ! -f "${SCRIPT_DIR}/${TARGET}/KERNEL" ] && [ ! -f "/flash/${TARGET}/KERNEL" ]; then
            echo "[错误] 分支 ${TARGET} 未安装，拒绝切换。" >&2
            exit 1
        fi
        ENTRY_ID="le-${TARGET}"
        ;;
    lineage)
        if [ ! -f "${SCRIPT_DIR}/lineage/VERSION" ] && [ ! -f "/flash/lineage/VERSION" ]; then
            echo "[错误] LineageOS PC 未安装，拒绝切换。" >&2
            exit 1
        fi
        ENTRY_ID="lineage"
        ;;
    debian)
        if [ ! -f "${SCRIPT_DIR}/debian/VERSION" ] && [ ! -f "/flash/debian/VERSION" ]; then
            echo "[错误] Debian 尚未配置，拒绝切换。" >&2
            exit 1
        fi
        ENTRY_ID="debian"
        ;;
    *) echo "[错误] 未知目标: $TARGET" >&2; exit 1 ;;
esac

prepare_rw
if [ "$SET_DEFAULT" -eq 1 ]; then
    write_grubenv set saved_entry "$ENTRY_ID"
    write_grubenv unset next_entry
    echo "[完成] 已将默认启动项永久设为: ${ENTRY_ID}"
else
    write_grubenv set next_entry "$ENTRY_ID"
    echo "[完成] 已设置下次启动: ${ENTRY_ID}"
fi
restore_ro
if [ "$NO_REBOOT" -eq 0 ]; then
    echo "正在重启..."
    reboot
fi
'@
}

function Get-DebianLeSwitchScriptText([string]$BootUuid) {
    $tpl = @'
#!/bin/sh
set -eu
BOOT_UUID="__BOOT_UUID__"

[ $# -ge 1 ] || { echo "用法: sudo $0 <status|windows|hades|flhs|cb1|lineage|debian> [--no-reboot] [--default]"; exit 1; }
TARGET="$1"; shift; NO_REBOOT=0; SET_DEFAULT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --no-reboot) NO_REBOOT=1 ;;
        --default)   SET_DEFAULT=1 ;;
        *) echo "未知选项: $1" >&2; exit 1 ;;
    esac
    shift
done

MNT_TEMP=""
cleanup() {
    sync 2>/dev/null || true
    if [ -n "$MNT_TEMP" ]; then
        umount "$MNT_TEMP" 2>/dev/null || true
        rmdir "$MNT_TEMP" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

if [ -n "${LE_GRUBENV_OVERRIDE:-}" ]; then
    GRUBENV="$LE_GRUBENV_OVERRIDE"
    BOOT_DIR="$(CDPATH= cd -- "$(dirname -- "$GRUBENV")/../.." 2>/dev/null && pwd || dirname "$GRUBENV")"
else
    [ "$(id -u)" -eq 0 ] || { echo "[错误] 请使用 sudo 运行: sudo le-switch $TARGET ..." >&2; exit 1; }
    DEV=""
    [ -n "$BOOT_UUID" ] && DEV="$(blkid -U "$BOOT_UUID" 2>/dev/null || true)"
    [ -z "$DEV" ] && DEV="$(blkid -L LE_BOOT 2>/dev/null || true)"
    [ -n "$DEV" ] || { echo "[错误] 未找到 LE_BOOT 分区 (UUID=$BOOT_UUID)。" >&2; exit 1; }
    BOOT_DIR="$(findmnt -nr -o TARGET -S "$DEV" 2>/dev/null | head -n 1 || true)"
    if [ -z "$BOOT_DIR" ]; then
        MNT_TEMP="/tmp/le-boot-mnt.$$"
        mkdir -p "$MNT_TEMP"
        mount -t vfat "$DEV" "$MNT_TEMP"
        BOOT_DIR="$MNT_TEMP"
    fi
    GRUBENV="${BOOT_DIR}/boot/grub/grubenv"
fi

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

if [ "$TARGET" = "status" ]; then
    for v in hades flhs cb1 lineage debian; do
        if [ -f "${BOOT_DIR}/${v}/VERSION" ]; then
            printf "  [已安装] %-7s : %s\n" "$v" "$(cat "${BOOT_DIR}/${v}/VERSION")"
        fi
    done
    [ -f "$GRUBENV" ] && grep -E '^(saved_entry|next_entry)=' "$GRUBENV" 2>/dev/null || true
    exit 0
fi

case "$TARGET" in
    windows) ENTRY_ID="windows" ;;
    hades|flhs|cb1)
        [ -f "${BOOT_DIR}/${TARGET}/KERNEL" ] || { echo "[错误] 分支 ${TARGET} 未安装。" >&2; exit 1; }
        ENTRY_ID="le-${TARGET}" ;;
    lineage)
        [ -f "${BOOT_DIR}/lineage/VERSION" ] || { echo "[错误] LineageOS PC 未安装。" >&2; exit 1; }
        ENTRY_ID="lineage" ;;
    debian)
        [ -f "${BOOT_DIR}/debian/VERSION" ] || { echo "[错误] Debian 未配置。" >&2; exit 1; }
        ENTRY_ID="debian" ;;
    *) echo "[错误] 未知目标: $TARGET" >&2; exit 1 ;;
esac

if [ "$SET_DEFAULT" -eq 1 ]; then
    write_grubenv set saved_entry "$ENTRY_ID"
    write_grubenv unset next_entry
    echo "[完成] 默认启动项已永久设为: ${ENTRY_ID}"
else
    write_grubenv set next_entry "$ENTRY_ID"
    echo "[完成] 下次启动将进入: ${ENTRY_ID}"
fi
cleanup
MNT_TEMP=""
if [ "$NO_REBOOT" -eq 0 ]; then
    echo "正在重启..."
    systemctl reboot 2>/dev/null || reboot
fi
'@
    return $tpl.Replace("__BOOT_UUID__", $BootUuid)
}

function Build-GrubCfg([string]$BootUuid, [string]$StoragePartUuid, [string]$DefaultKey, [hashtable]$InstalledVersions, [string]$EspUuid = "", [bool]$EnableRememberLast = $false, $LineageConfig = $null, $DebianConfig = $null) {
    $defId = switch ($DefaultKey) {
        "windows" { "windows" }
        "lineage" { "lineage" }
        "debian"  { "debian" }
        default   { "le-$DefaultKey" }
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Generated by install-libreelec-win.ps1")
    [void]$sb.AppendLine("insmod part_gpt")
    [void]$sb.AppendLine("insmod fat")
    [void]$sb.AppendLine("insmod ext2")
    [void]$sb.AppendLine("insmod btrfs")
    [void]$sb.AppendLine("insmod ntfs")
    [void]$sb.AppendLine("insmod exfat")
    [void]$sb.AppendLine("insmod probe")
    [void]$sb.AppendLine("insmod chain")
    [void]$sb.AppendLine("insmod loadenv")
    [void]$sb.AppendLine("insmod all_video")
    [void]$sb.AppendLine("insmod gfxterm")
    [void]$sb.AppendLine("insmod gfxmenu")
    [void]$sb.AppendLine("insmod png")
    [void]$sb.AppendLine("insmod font")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("set timeout=5")
    [void]$sb.AppendLine("set default=`"$defId`"")
    [void]$sb.AppendLine("set gfxmode=1920x1080,1280x720,auto")
    [void]$sb.AppendLine("set gfxpayload=keep")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("if terminal_output gfxterm; then")
    [void]$sb.AppendLine("    set _le_theme=`"`"")
    [void]$sb.AppendLine("    if [ -f (memdisk)/boot/grub/theme/theme.txt ]; then")
    [void]$sb.AppendLine("        set _le_theme=`"(memdisk)/boot/grub/theme`"")
    [void]$sb.AppendLine("    elif [ -f /boot/grub/theme/theme.txt ]; then")
    [void]$sb.AppendLine("        set _le_theme=`"/boot/grub/theme`"")
    [void]$sb.AppendLine("    fi")
    [void]$sb.AppendLine("    if [ -n `"`${_le_theme}`" ]; then")
    [void]$sb.AppendLine("        loadfont `${_le_theme}/fonts/jost-18.pf2")
    [void]$sb.AppendLine("        loadfont `${_le_theme}/fonts/jost-26.pf2")
    [void]$sb.AppendLine("        loadfont `${_le_theme}/fonts/jost-35.pf2")
    [void]$sb.AppendLine("        set theme=`${_le_theme}/theme.txt")
    [void]$sb.AppendLine("    fi")
    [void]$sb.AppendLine("fi")
    [void]$sb.AppendLine("")
    if ($EnableRememberLast) {
        [void]$sb.AppendLine("function savedefault {")
        [void]$sb.AppendLine("    if [ -z `"`${boot_once}`" ]; then")
        [void]$sb.AppendLine("        saved_entry=`"`${chosen}`"")
        [void]$sb.AppendLine("        save_env saved_entry")
        [void]$sb.AppendLine("    fi")
        [void]$sb.AppendLine("}")
        [void]$sb.AppendLine("")
    }
    [void]$sb.AppendLine("if [ -s /boot/grub/grubenv ]; then")
    [void]$sb.AppendLine("    load_env")
    [void]$sb.AppendLine("    if [ -n `"`${next_entry}`" ]; then")
    [void]$sb.AppendLine("        set default=`"`${next_entry}`"")
    [void]$sb.AppendLine("        set next_entry=")
    [void]$sb.AppendLine("        save_env next_entry")
    [void]$sb.AppendLine("        set boot_once=true")
    [void]$sb.AppendLine("    elif [ -n `"`${saved_entry}`" ]; then")
    [void]$sb.AppendLine("        set default=`"`${saved_entry}`"")
    [void]$sb.AppendLine("    fi")
    [void]$sb.AppendLine("fi")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("menuentry `"Windows Boot Manager`" --class windows --id `"windows`" {")
    if ($EnableRememberLast) {
        [void]$sb.AppendLine("    savedefault")
    }
    if ($EspUuid) {
        [void]$sb.AppendLine("    search --no-floppy --fs-uuid --set=root $EspUuid")
        [void]$sb.AppendLine("    if [ ! -f /EFI/Microsoft/Boot/bootmgfw.efi ]; then")
        [void]$sb.AppendLine("        search --no-floppy --file --set=root /EFI/Microsoft/Boot/bootmgfw.efi")
        [void]$sb.AppendLine("    fi")
    } else {
        [void]$sb.AppendLine("    search --no-floppy --file --set=root /EFI/Microsoft/Boot/bootmgfw.efi")
    }
    [void]$sb.AppendLine("    chainloader /EFI/Microsoft/Boot/bootmgfw.efi")
    [void]$sb.AppendLine("}")
    [void]$sb.AppendLine("")

    foreach ($v in @("hades", "flhs", "cb1")) {
        if ($InstalledVersions.ContainsKey($v)) {
            $meta = $VariantMeta[$v]
            $ver = $InstalledVersions[$v]
            [void]$sb.AppendLine("menuentry `"$($meta.Title) $ver`" --class $v --id `"le-$v`" {")
            if ($EnableRememberLast) {
                [void]$sb.AppendLine("    savedefault")
            }
            [void]$sb.AppendLine("    terminal_output console")
            [void]$sb.AppendLine("    search --no-floppy --fs-uuid --set=root $BootUuid")
            [void]$sb.AppendLine("    linux /$v/KERNEL boot=UUID=$BootUuid disk=PARTUUID=$StoragePartUuid SYSTEM_IMAGE=$v/SYSTEM le_storage=$v quiet")
            [void]$sb.AppendLine("}")
            [void]$sb.AppendLine("")
        }
    }

    if ($LineageConfig -and $LineageConfig.Installed) {
        $lFolder = ([string]$LineageConfig.Folder).Trim().Trim('/\')
        $lId = ([string]$LineageConfig.InstallId).Trim()
        $lVer = (([string]$LineageConfig.Version) -replace '["$\\`]', '_')
        $lFlavor = (([string]$LineageConfig.Flavor) -replace '["$\\`]', '_')
        $lNoNouveau = [bool]$LineageConfig.NoNouveau
        $lBaseCmd = "androidboot.hardware=pc androidboot.selinux=permissive firmware_class.path=/vendor/firmware console=tty0 loglevel=4 printk.devkmsg=on pc.src=$lFolder pc.id=$lId"
        $lExtra = if ($lNoNouveau) { "nouveau.modeset=0 quiet" } else { "quiet" }

        [void]$sb.AppendLine("menuentry `"LineageOS PC (Android 17 - $lFlavor $lVer)`" --class lineage --id `"lineage`" {")
        if ($EnableRememberLast) {
            [void]$sb.AppendLine("    savedefault")
        }
        [void]$sb.AppendLine("    terminal_output console")
        [void]$sb.AppendLine("    search --no-floppy --set=root --file /$lFolder/install-$lId.id")
        [void]$sb.AppendLine("    linux /$lFolder/kernel $lBaseCmd $lExtra")
        [void]$sb.AppendLine("    initrd /$lFolder/initrd.img")
        [void]$sb.AppendLine("}")
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("submenu `"LineageOS PC - More Options`" --class lineage --id `"lineage-more`" {")
        [void]$sb.AppendLine("    menuentry `"LineageOS PC (Safe Graphics / nomodeset)`" --class lineage {")
        [void]$sb.AppendLine("        terminal_output console")
        [void]$sb.AppendLine("        search --no-floppy --set=root --file /$lFolder/install-$lId.id")
        [void]$sb.AppendLine("        linux /$lFolder/kernel $lBaseCmd nomodeset")
        [void]$sb.AppendLine("        initrd /$lFolder/initrd.img")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("    menuentry `"LineageOS PC (Disable NVIDIA GPU / nouveau.modeset=0)`" --class lineage {")
        [void]$sb.AppendLine("        terminal_output console")
        [void]$sb.AppendLine("        search --no-floppy --set=root --file /$lFolder/install-$lId.id")
        [void]$sb.AppendLine("        linux /$lFolder/kernel $lBaseCmd nouveau.modeset=0 quiet")
        [void]$sb.AppendLine("        initrd /$lFolder/initrd.img")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("    menuentry `"LineageOS PC (Debug: ADB over network :5555)`" --class lineage {")
        [void]$sb.AppendLine("        terminal_output console")
        [void]$sb.AppendLine("        search --no-floppy --set=root --file /$lFolder/install-$lId.id")
        [void]$sb.AppendLine("        linux /$lFolder/kernel $lBaseCmd androidboot.pc.adb=1")
        [void]$sb.AppendLine("        initrd /$lFolder/initrd.img")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("}")
        [void]$sb.AppendLine("")
    }

    if ($DebianConfig -and $DebianConfig.Installed) {
        $dSuite = (([string]$DebianConfig.Suite) -replace '["$\\`]', '_')
        $dVerNum = if ($DebianConfig.VersionNum) { ([string]$DebianConfig.VersionNum) -replace '["$\\`]', '_' } elseif ($dSuite -eq "bookworm") { "12" } else { "13" }
        $dId = ([string]$DebianConfig.InstallId).Trim()
        $dInitrdArgs = if ($DebianConfig.HasFirmware) {
            "/debian-installer/initrd.gz /debian-installer/firmware.cpio.gz /debian-installer/preseed.cpio.gz"
        } else {
            "/debian-installer/initrd.gz /debian-installer/preseed.cpio.gz"
        }

        [void]$sb.AppendLine("menuentry `"Debian $dVerNum ($dSuite) GNU/Linux`" --class debian --id `"debian`" {")
        if ($EnableRememberLast) {
            [void]$sb.AppendLine("    savedefault")
        }
        [void]$sb.AppendLine("    if search --no-floppy --set=deb_part --file /boot/.debian-multiboot-$dId.id; then")
        [void]$sb.AppendLine("        set root=(`${deb_part})")
        [void]$sb.AppendLine("        set deb_uuid=`"`"")
        [void]$sb.AppendLine("        probe --set=deb_uuid --fs-uuid (`${deb_part})")
        [void]$sb.AppendLine("        if [ -f /vmlinuz -a -f /initrd.img -a -n `"`${deb_uuid}`" ]; then")
        [void]$sb.AppendLine("            linux /vmlinuz root=UUID=`${deb_uuid} ro quiet")
        [void]$sb.AppendLine("            initrd /initrd.img")
        [void]$sb.AppendLine("        elif [ -f /boot/grub/grub.cfg ]; then")
        [void]$sb.AppendLine("            set prefix=(`${deb_part})/boot/grub")
        [void]$sb.AppendLine("            configfile /boot/grub/grub.cfg")
        [void]$sb.AppendLine("        fi")
        [void]$sb.AppendLine("    elif search --no-floppy --set=deb_part --file /.debian-multiboot-$dId.id; then")
        [void]$sb.AppendLine("        set root=(`${deb_part})")
        [void]$sb.AppendLine("        if [ -f /grub/grub.cfg ]; then")
        [void]$sb.AppendLine("            set prefix=(`${deb_part})/grub")
        [void]$sb.AppendLine("            configfile /grub/grub.cfg")
        [void]$sb.AppendLine("        fi")
        [void]$sb.AppendLine("    else")
        [void]$sb.AppendLine("        search --no-floppy --fs-uuid --set=root $BootUuid")
        [void]$sb.AppendLine("        linux /debian-installer/linux --- quiet")
        [void]$sb.AppendLine("        initrd $dInitrdArgs")
        [void]$sb.AppendLine("    fi")
        [void]$sb.AppendLine("}")
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("submenu `"Debian $dVerNum ($dSuite) - More Options`" --class debian --id `"debian-more`" {")
        [void]$sb.AppendLine("    menuentry `"Debian $dVerNum (Graphical Installer / Reinstall / Rescue)`" --class debian {")
        [void]$sb.AppendLine("        search --no-floppy --fs-uuid --set=root $BootUuid")
        [void]$sb.AppendLine("        linux /debian-installer/linux --- quiet")
        [void]$sb.AppendLine("        initrd $dInitrdArgs")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("    menuentry `"Debian $dVerNum (Text Installer / Safe Graphics)`" --class debian {")
        [void]$sb.AppendLine("        terminal_output console")
        [void]$sb.AppendLine("        search --no-floppy --fs-uuid --set=root $BootUuid")
        [void]$sb.AppendLine("        linux /debian-installer/linux DEBIAN_FRONTEND=text nomodeset")
        [void]$sb.AppendLine("        initrd $dInitrdArgs")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("    menuentry `"Debian $dVerNum (Installed System - Safe Graphics / nomodeset)`" --class debian {")
        [void]$sb.AppendLine("        terminal_output console")
        [void]$sb.AppendLine("        if search --no-floppy --set=deb_part --file /boot/.debian-multiboot-$dId.id; then")
        [void]$sb.AppendLine("            set root=(`${deb_part})")
        [void]$sb.AppendLine("            set deb_uuid=`"`"")
        [void]$sb.AppendLine("            probe --set=deb_uuid --fs-uuid (`${deb_part})")
        [void]$sb.AppendLine("            if [ -f /vmlinuz -a -f /initrd.img -a -n `"`${deb_uuid}`" ]; then")
        [void]$sb.AppendLine("                linux /vmlinuz root=UUID=`${deb_uuid} ro nomodeset")
        [void]$sb.AppendLine("                initrd /initrd.img")
        [void]$sb.AppendLine("            elif [ -f /boot/grub/grub.cfg ]; then")
        [void]$sb.AppendLine("                set prefix=(`${deb_part})/boot/grub")
        [void]$sb.AppendLine("                configfile /boot/grub/grub.cfg")
        [void]$sb.AppendLine("            fi")
        [void]$sb.AppendLine("        fi")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("    menuentry `"Debian $dVerNum (Chain Native Debian GRUB Menu)`" --class debian {")
        [void]$sb.AppendLine("        if search --no-floppy --set=deb_part --file /boot/.debian-multiboot-$dId.id; then")
        [void]$sb.AppendLine("            set root=(`${deb_part})")
        [void]$sb.AppendLine("            set prefix=(`${deb_part})/boot/grub")
        [void]$sb.AppendLine("            configfile /boot/grub/grub.cfg")
        [void]$sb.AppendLine("        elif search --no-floppy --set=deb_part --file /.debian-multiboot-$dId.id; then")
        [void]$sb.AppendLine("            set root=(`${deb_part})")
        [void]$sb.AppendLine("            set prefix=(`${deb_part})/grub")
        [void]$sb.AppendLine("            configfile /grub/grub.cfg")
        [void]$sb.AppendLine("        fi")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("}")
        [void]$sb.AppendLine("")
    }
    return $sb.ToString()
}

function Build-HadesGrubMirrorCfg([string]$BootUuid, [string]$StoragePartUuid) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# Mirror for LibreELEC Hades 2.0+ boot-menu verification (hades_menu_lines).")
    [void]$sb.AppendLine("# Active GRUB2 multi-boot menu lives at /boot/grub/grub.cfg.")
    [void]$sb.AppendLine("set default=`"Hades`"")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("menuentry `"Hades`" {")
    [void]$sb.AppendLine("    search --no-floppy --fs-uuid --set=root $BootUuid")
    [void]$sb.AppendLine("    linux /hades/KERNEL boot=UUID=$BootUuid disk=PARTUUID=$StoragePartUuid SYSTEM_IMAGE=hades/SYSTEM le_storage=hades quiet")
    [void]$sb.AppendLine("}")
    return $sb.ToString()
}

function Sync-HadesGrubMirror([string]$BootRoot, [string]$BootUuid, [string]$StoragePartUuid, [hashtable]$InstalledVersions) {
    $mirrorPath = "$BootRoot\grub.cfg"
    if ($InstalledVersions -and $InstalledVersions.ContainsKey("hades") -and $StoragePartUuid) {
        Write-Utf8LfFile $mirrorPath (Build-HadesGrubMirrorCfg $BootUuid $StoragePartUuid)
    } elseif (Test-Path $mirrorPath) {
        $first = (Get-Content $mirrorPath -TotalCount 1 -ErrorAction SilentlyContinue)
        if ($first -like "# Mirror for LibreELEC Hades 2.0+*") {
            Remove-Item -Force $mirrorPath -ErrorAction SilentlyContinue
        }
    }
}

function Prompt-DefaultBootChoice([string[]]$CandidateVariants, [ref]$RememberFlag) {
    Write-Host ""
    Write-Host "请选择默认启动系统：" -ForegroundColor Yellow
    Write-Host "  1) Windows (固定默认进入 Windows) [默认]"
    $idx = 2
    $idxMap = @{ "1" = "windows" }
    foreach ($v in $CandidateVariants) {
        $title = $VariantMeta[$v].Title
        Write-Host "  $idx) $title"
        $idxMap["$idx"] = $v
        $idx++
    }
    Write-Host "  R) 记住上次启动选择 (自动默认上一次开机选择的系统)"
    $pick = Read-Host "请输入选择 [1]"
    if ([string]::IsNullOrWhiteSpace($pick)) { $pick = "1" }
    $pickNorm = $pick.Trim().ToLowerInvariant()
    if ($pickNorm -in @("r", "remember")) {
        $RememberFlag.Value = $true
        return "windows"
    }
    if ($idxMap.ContainsKey($pickNorm)) {
        $RememberFlag.Value = $false
        return $idxMap[$pickNorm]
    }
    if ($pickNorm -eq "windows" -or $CandidateVariants -contains $pickNorm) {
        $RememberFlag.Value = $false
        return $pickNorm
    }
    Fail-Exit "无效的默认启动项选择: $pick"
}

function Read-SizeGBChoice([string]$Title, [string]$Hint, [int]$DefaultGB, [int]$MinGB, [int]$MaxGB) {
    $effDefault = [math]::Max($MinGB, [math]::Min($DefaultGB, $MaxGB))
    while ($true) {
        Write-Host ""
        Write-Host $Title -ForegroundColor Yellow
        if ($Hint) { Write-Host $Hint -ForegroundColor Gray }
        $raw = Read-Host "请输入容量 GB ($MinGB~$MaxGB，直接输入数字即可) [$effDefault]"
        if ([string]::IsNullOrWhiteSpace($raw)) { return $effDefault }
        $clean = $raw.Trim().ToLowerInvariant() -replace '\s*(gb|g)$', ''
        $val = 0
        if ([int]::TryParse($clean, [ref]$val) -and $val -ge $MinGB -and $val -le $MaxGB) {
            return $val
        }
        Write-Warn "无效容量 '$raw'，请输入 $MinGB 到 $MaxGB 之间的整数 GB。"
    }
}

# ------------------------------------------------------------------------------
# 解析用户选择的系统组合 (0~3 个 LibreELEC + 0~1 个 LineageOS PC + 0~1 个 Debian)
# ------------------------------------------------------------------------------
function Parse-SelectedVariants([string[]]$RawVariants) {
    $Csv = if ($RawVariants) { ($RawVariants -join ",").Trim() } else { "" }
    $orderedAll = @("hades", "flhs", "cb1", "lineage", "debian")
    if ([string]::IsNullOrWhiteSpace($Csv)) {
        Write-Host ""
        Write-Host "请选择要安装的系统（支持单选或多选自由组合，逗号/空格分隔，例如 5 或 3,5）：" -ForegroundColor Yellow
        Write-Host "  1) hades   — hadesdevls/LibreELEC-Hades (原版 Hades DV / HDR10+ / 3D)"
        Write-Host "  2) flhs    — flhs0606/LibreELEC-Hades   (Hades-F 分支)"
        Write-Host "  3) cb1     — CroqueMr/libreelec-CB1     (CB1: FEL / LLDV / 蓝光菜单)"
        Write-Host "  4) lineage — LineageOS 24.0 PC          (Android 17 桌面版, GApps/microG 可选)"
        Write-Host "  5) debian  — Debian 13 (trixie) / 12    (完整 Linux 系统, 官方图形网络安装器)"
        Write-Host "  6) all-le  — 全部三个 LibreELEC 分支 [默认]"
        Write-Host "  7) all     — 全部系统 (3x LibreELEC + LineageOS PC + Debian)"
        $sel = Read-Host "请输入选择 [6]"
        if ([string]::IsNullOrWhiteSpace($sel)) { $sel = "6" }
        $tokens = $sel -split '[,\s]+' | Where-Object { $_ -ne "" }
        $picked = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($t in $tokens) {
            switch ($t.ToLowerInvariant()) {
                { $_ -in @("1", "hades") }   { [void]$picked.Add("hades") }
                { $_ -in @("2", "flhs") }    { [void]$picked.Add("flhs") }
                { $_ -in @("3", "cb1") }     { [void]$picked.Add("cb1") }
                { $_ -in @("4", "lineage", "android") } { [void]$picked.Add("lineage") }
                { $_ -in @("5", "debian", "deb") }      { [void]$picked.Add("debian") }
                { $_ -in @("6", "all-le") }  { [void]$picked.Add("hades"); [void]$picked.Add("flhs"); [void]$picked.Add("cb1") }
                { $_ -in @("7", "all") }     { foreach ($x in $orderedAll) { [void]$picked.Add($x) } }
                default { Fail-Exit "无效版本选择: $t" }
            }
        }
        $out = @($orderedAll | Where-Object { $picked.Contains($_) })
        if ($out.Count -eq 0) { Fail-Exit "至少需选择一个系统。" }
        return ,([string[]]$out)
    }
    $picked = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($item in ($Csv -split '[,\s]+')) {
        $v = $item.Trim().ToLowerInvariant()
        if ($v -eq "") { continue }
        if ($v -eq "all") { return ,([string[]]$orderedAll) }
        if ($v -eq "all-le") {
            [void]$picked.Add("hades"); [void]$picked.Add("flhs"); [void]$picked.Add("cb1")
            continue
        }
        if ($v -eq "android") { $v = "lineage" }
        if ($v -eq "deb") { $v = "debian" }
        if ($v -notin $orderedAll) { Fail-Exit "不支持的系统名: $v (允许: hades, flhs, cb1, lineage, debian, all-le, all)" }
        [void]$picked.Add($v)
    }
    $out = @($orderedAll | Where-Object { $picked.Contains($_) })
    if ($out.Count -eq 0) { Fail-Exit "-Variants 不能为空。" }
    return ,([string[]]$out)
}

function Test-DriveBitLockerClean([string]$DriveLetter) {
    $dl = $DriveLetter.Trim().TrimEnd(":").ToUpperInvariant()
    $blChecked = $false
    try {
        $bl = Get-BitLockerVolume -MountPoint "${dl}:" -ErrorAction SilentlyContinue
        if ($bl) {
            $blChecked = $true
            if ($bl.ProtectionStatus -eq "On" -or $bl.LockStatus -eq "Locked" -or $bl.VolumeStatus -match "InProgress|Paused") {
                Fail-Exit "检测到 ${dl}: 已开启或处于 BitLocker 加密状态 ($($bl.VolumeStatus))！请先完全解密或暂停保护并备份恢复密钥后再继续。"
            }
            if ($bl.VolumeStatus -ne "FullyDecrypted") {
                Write-Warn "${dl}: BitLocker 状态为 $($bl.VolumeStatus)，请确保已备份恢复密钥！"
            }
        }
    } catch {}
    if (-not $blChecked) {
        $prevPref = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $bdeOut = (manage-bde -status "${dl}:" 2>$null | Out-String)
        } finally {
            $ErrorActionPreference = $prevPref
        }
        if ($bdeOut -match 'Protection On|已启用保护|Locked|已锁定') {
            Fail-Exit "检测到 ${dl}: 已开启 BitLocker 保护！请先暂停保护后再继续。"
        }
    }
}

function Test-WindowsFastStartup([string]$DriveLetter, [bool]$AllowInteractive, [string]$ReasonHint = "") {
    $osLetter = $env:SystemDrive.TrimEnd(":").ToUpperInvariant()
    if ($DriveLetter.Trim().TrimEnd(":").ToUpperInvariant() -ne $osLetter) { return }
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"
    try {
        $val = (Get-ItemProperty -Path $regPath -Name "HiberbootEnabled" -ErrorAction SilentlyContinue).HiberbootEnabled
        if ($val -eq 1) {
            Write-Warn "检测到 Windows 系统开启了『快速启动 (Fast Startup)』。"
            if ($ReasonHint) {
                Write-Warn $ReasonHint
            } else {
                Write-Warn "快速启动会使系统盘在 Windows 关机后仍带有休眠锁标记，可能导致 LineageOS 内核 (ntfs3) 拒绝挂载或部分双系统无线网卡 (如 MT7921e) 固件复位异常。"
            }
            if ($AllowInteractive) {
                $ans = Read-Host "是否现在关闭 Windows 快速启动 (HiberbootEnabled=0)？[y/N]"
                if ($ans -match '^(y|Y|yes|YES)$') {
                    Set-ItemProperty -Path $regPath -Name "HiberbootEnabled" -Value 0 -Type DWord
                    Write-Info "已关闭 Windows 快速启动。"
                }
            }
        }
    } catch {}
}

function Get-GpuProfile {
    $names = @()
    try {
        $names = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Name)
    } catch {}
    $hasNvidia = $false
    $hasOther = $false
    foreach ($n in $names) {
        if ($n -match 'NVIDIA') { $hasNvidia = $true }
        elseif ($n -match 'Intel|AMD|Radeon|UHD|Iris|HD Graphics|Vega|Arc') { $hasOther = $true }
    }
    return @{
        Names      = $names
        HasNvidia  = $hasNvidia
        HasHybrid  = ($hasNvidia -and $hasOther)
        NvidiaOnly = ($hasNvidia -and -not $hasOther)
    }
}

function Find-LocalLineagePackage {
    if ($LineagePackage) {
        if (-not (Test-Path $LineagePackage)) { Fail-Exit "指定的 -LineagePackage 不存在: $LineagePackage" }
        $ext = [System.IO.Path]::GetExtension($LineagePackage).ToLowerInvariant()
        if ($ext -notin @(".iso", ".tar")) { Fail-Exit "-LineagePackage 仅支持 .iso 或 .tar 文件: $LineagePackage" }
        return $LineagePackage
    }
    if ($OfflineDir -and (Test-Path $OfflineDir)) {
        $iso = Get-ChildItem -Path $OfflineDir -Filter "*.iso" -File | Where-Object { $_.Name -like "*lineage*pc*" -or $_.Name -like "*capiva*" } | Select-Object -First 1
        if ($iso) { return $iso.FullName }
        $tar = Get-ChildItem -Path $OfflineDir -Filter "*.tar" -File | Where-Object { $_.Name -like "*lineage-pc-update*" } | Select-Object -First 1
        if ($tar) { return $tar.FullName }
    }
    return ""
}

function Resolve-LineageUpdateInfo([string]$Flavor) {
    $tmpJson = Join-Path $env:TEMP ("lineage-updates-" + [guid]::NewGuid().ToString("N") + ".json")
    try {
        Download-WithFallback $LineageUpdatesUrl $tmpJson
        $obj = Get-Content $tmpJson -Raw | ConvertFrom-Json
        $entry = $obj.updates.$Flavor
        if (-not $entry -or -not $entry.url) {
            Fail-Exit "updates.json 中未找到 $Flavor 版本的下载信息。"
        }
        return @{
            Flavor  = $Flavor
            Version = [string]$entry.version
            Build   = [string]$entry.build
            Url     = [string]$entry.url
            Size    = [int64]$entry.size
            Sha256  = ([string]$entry.sha256).ToLowerInvariant()
        }
    } finally {
        Remove-Item -Force $tmpJson -ErrorAction SilentlyContinue
    }
}

function Download-WithResume([string]$Url, [string]$OutFile, [int64]$ExpectedSize = 0, [string]$ExpectedSha256 = "") {
    $dir = Split-Path -Parent $OutFile
    if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $part = "$OutFile.part"
    $aria2Meta = "$part.aria2"

    for ($round = 0; $round -lt 2; $round++) {
        $needDl = $true
        if ((Test-Path $OutFile) -and ($ExpectedSize -le 0 -or (Get-Item $OutFile).Length -eq $ExpectedSize)) {
            $needDl = $false
        } elseif ((Test-Path $part) -and (-not (Test-Path $aria2Meta)) -and $ExpectedSize -gt 0 -and (Get-Item $part).Length -eq $ExpectedSize) {
            Move-Item -Force $part $OutFile
            $needDl = $false
        }

        if ($needDl) {
            $downloaded = $false
            if ($Threads -gt 1) {
                $aria2 = Ensure-Aria2cExe
                if ($aria2) {
                    for ($aTry = 1; $aTry -le 3; $aTry++) {
                        Write-Info "正在使用 aria2c ($Threads 线程，第 $aTry/3 次，支持断点续传): $Url"
                        try {
                            Invoke-Aria2Download $Url $part $Threads
                            Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
                            Move-Item -Force $part $OutFile
                            $downloaded = $true
                            break
                        } catch {
                            Write-Warn "aria2c 线程下载中断，保留断点进度，准备重试..."
                            Start-Sleep -Seconds 2
                        }
                    }
                }
            }

            if (-not $downloaded) {
                if (Test-Path $aria2Meta) {
                    # 若从 aria2 多段分片切换到 curl 单线程，不连续空洞无法直接被 -C - 接续，清理后由 curl 重新拉取
                    Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
                    Remove-Item -Force $part -ErrorAction SilentlyContinue
                }
                $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
                if ($curl) {
                    $ok = $false
                    for ($attempt = 1; $attempt -le 4; $attempt++) {
                        Write-Info "正在使用 curl (单线程第 $attempt/4 次，支持断点续传): $Url"
                        $prevPref = $ErrorActionPreference
                        $ErrorActionPreference = "Continue"
                        try {
                            & $curl.Source -fL -C - --connect-timeout 20 --retry 2 --retry-delay 3 --speed-limit 10240 --speed-time 30 -o "$part" "$Url"
                            $code = $LASTEXITCODE
                        } finally {
                            $ErrorActionPreference = $prevPref
                        }
                        if ($code -eq 0 -and (Test-Path $part) -and (Get-Item $part).Length -gt 0) {
                            $ok = $true
                            break
                        }
                        if ($code -eq 33) {
                            Write-Warn "服务器不支持当前断点位置 (HTTP 416)，清理临时分片重新拉取..."
                            Remove-Item -Force $part -ErrorAction SilentlyContinue
                        } else {
                            Write-Warn "下载中断 (exit=$code)，保留已下载分片，准备自动切换镜像续传..."
                        }
                        Start-Sleep -Seconds 2
                    }
                    if (-not $ok) {
                        Fail-Exit "下载失败 ($Url)。已保留断点文件 $part，稍后重新运行脚本或使用 -LineagePackage 指定本地包即可继续。"
                    }
                    Move-Item -Force $part $OutFile
                } else {
                    Download-WithFallback $Url $OutFile
                }
            }
        }

        $actualLen = (Get-Item $OutFile).Length
        if ($ExpectedSize -gt 0 -and $actualLen -ne $ExpectedSize) {
            Write-Warn "文件大小校验不符 (期望 $ExpectedSize 字节，实际 $actualLen 字节)，删除并重试..."
            Remove-Item -Force $OutFile -ErrorAction SilentlyContinue
            Remove-Item -Force $part -ErrorAction SilentlyContinue
            Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
            continue
        }
        if ($ExpectedSha256) {
            Write-Info "正在校验文件 SHA256..."
            $actSha = (Get-FileHash -Algorithm SHA256 -Path $OutFile).Hash.ToLowerInvariant()
            if ($actSha -ne $ExpectedSha256.ToLowerInvariant()) {
                Write-Warn "SHA256 校验不匹配 (期望 $ExpectedSha256 实际 $actSha)，删除并重试..."
                Remove-Item -Force $OutFile -ErrorAction SilentlyContinue
                Remove-Item -Force $part -ErrorAction SilentlyContinue
                Remove-Item -Force $aria2Meta -ErrorAction SilentlyContinue
                continue
            }
            Write-Info "  SHA256 校验通过 ($actSha)"
        }
        return
    }
    Fail-Exit "文件校验多次失败: $OutFile"
}

function Ensure-ZstdExe([string]$ShaSumsPath = "") {
    $cmd = Get-Command zstd.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $localBeside = Join-Path $PSScriptRoot "zstd.exe"
    if (Test-Path $localBeside) { return $localBeside }
    $cached = Join-Path $SwitchInstallDir "zstd.exe"
    if (Test-Path $cached) { return $cached }

    New-Item -ItemType Directory -Path $SwitchInstallDir -Force | Out-Null
    $zUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/zstd.exe"
    $tmpZ = Join-Path $env:TEMP ("le-zstd-" + [guid]::NewGuid().ToString("N") + ".exe")
    try {
        Download-WithFallback $zUrl $tmpZ
        if ($ShaSumsPath -and (Test-Path $ShaSumsPath)) {
            $line = Get-Content $ShaSumsPath | Where-Object { $_ -match '^[0-9a-fA-F]{64}\s+\*?zstd\.exe$' } | Select-Object -First 1
            if ($line) {
                $exp = ($line -split '\s+')[0].ToLowerInvariant()
                $act = (Get-FileHash -Algorithm SHA256 -Path $tmpZ).Hash.ToLowerInvariant()
                if ($exp -ne $act) { Fail-Exit "zstd.exe SHA256 校验失败: 期望 $exp 实际 $act" }
            }
        }
        $bytes = [System.IO.File]::ReadAllBytes($tmpZ)
        if ($bytes.Length -lt 65536 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
            Fail-Exit "下载的 zstd.exe 不是有效的 Windows 可执行文件。"
        }
        Move-Item -Force $tmpZ $cached
        return $cached
    } finally {
        Remove-Item -Force $tmpZ -ErrorAction SilentlyContinue
    }
}

function Expand-SparseExt4Template([string]$TemplateGzPath, [string]$OutImgPath) {
    $parent = Split-Path -Parent $OutImgPath
    if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $tmpPath = "$OutImgPath.tmp"
    Remove-Item -Force $tmpPath -ErrorAction SilentlyContinue

    [System.IO.File]::WriteAllBytes($tmpPath, [byte[]]@())
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & fsutil.exe sparse setflag "$tmpPath" 2>&1 | Out-Null
    } catch {} finally {
        $ErrorActionPreference = $prevPref
    }

    $inFs = $null; $gz = $null; $br = $null; $outFs = $null
    try {
        $inFs = [System.IO.File]::OpenRead($TemplateGzPath)
        $gz = New-Object System.IO.Compression.GZipStream($inFs, [System.IO.Compression.CompressionMode]::Decompress)
        $br = New-Object System.IO.BinaryReader($gz)
        $magic = [System.Text.Encoding]::ASCII.GetString($br.ReadBytes(4))
        if ($magic -ne "EXS1") { Fail-Exit "ext4 模板格式无效 ($magic): $TemplateGzPath" }
        $totalSize = [int64]$br.ReadUInt64()
        if ($totalSize -le 0) { Fail-Exit "ext4 模板尺寸异常: $totalSize" }

        $outFs = [System.IO.File]::Open($tmpPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $outFs.SetLength($totalSize)
        while ($true) {
            $offset = [int64]$br.ReadUInt64()
            $len = [int]$br.ReadUInt32()
            if ($len -eq 0) { break }
            if ($offset -lt 0 -or ($offset + $len) -gt $totalSize) {
                Fail-Exit "ext4 模板偏移越界: offset=$offset len=$len total=$totalSize"
            }
            $chunk = $br.ReadBytes($len)
            if ($chunk.Length -ne $len) { Fail-Exit "ext4 模板数据提前结束。" }
            [void]$outFs.Seek($offset, [System.IO.SeekOrigin]::Begin)
            $outFs.Write($chunk, 0, $chunk.Length)
        }
        $outFs.Flush()
        $outFs.Dispose(); $outFs = $null
        $actualLen = (Get-Item $tmpPath).Length
        if ($actualLen -ne $totalSize) {
            Fail-Exit "生成的 data.img 尺寸不匹配: 期望 $totalSize 实际 $actualLen"
        }
        Move-Item -Force $tmpPath $OutImgPath
    } finally {
        if ($outFs) { $outFs.Dispose() }
        if ($br) { $br.Dispose() }
        if ($gz) { $gz.Dispose() }
        if ($inFs) { $inFs.Dispose() }
        Remove-Item -Force $tmpPath -ErrorAction SilentlyContinue
    }
}

function Prompt-LineageOptions([string]$SuggestedDrive, [bool]$IsUpdateExisting, $ExistingLineage) {
    $folder = $LineageFolder.Trim().Trim('/\')
    if (-not $folder -or $folder -notmatch '^[A-Za-z0-9._-]+$') {
        Fail-Exit "-LineageFolder 名称不合法（仅允许字母、数字、._-）: $LineageFolder"
    }

    $localPkg = Find-LocalLineagePackage
    $flavor = $LineageFlavor.Trim().ToLowerInvariant()
    if (-not $flavor) {
        if ($localPkg -match '(microg)') {
            $flavor = "microg"
        } elseif ($localPkg -match '(gapps)') {
            $flavor = "gapps"
        } elseif ($IsUpdateExisting -and $ExistingLineage -and $ExistingLineage.Flavor -in @("gapps", "microg")) {
            if ($Yes) {
                $flavor = [string]$ExistingLineage.Flavor
            } else {
                Write-Host ""
                Write-Host "请选择要更新的 LineageOS PC 版本（当前已装: $($ExistingLineage.Flavor)）：" -ForegroundColor Yellow
                Write-Host "  1) gapps  — 内置 Google Play 服务 (GApps)"
                Write-Host "  2) microg — 开源替代方案 microG（无谷歌全家桶、更轻量）"
                $defPick = if ($ExistingLineage.Flavor -eq "microg") { "2" } else { "1" }
                $fSel = Read-Host "请输入选择 [$defPick]"
                if ([string]::IsNullOrWhiteSpace($fSel)) { $fSel = $defPick }
                $flavor = switch ($fSel.Trim().ToLowerInvariant()) {
                    { $_ -in @("1", "gapps") }  { "gapps" }
                    { $_ -in @("2", "microg") } { "microg" }
                    default { Fail-Exit "无效版本选择: $fSel" }
                }
            }
        } elseif ($Yes) {
            $flavor = "gapps"
        } else {
            Write-Host ""
            Write-Host "请选择 LineageOS 24.0 PC 版本：" -ForegroundColor Yellow
            Write-Host "  1) gapps  — 内置 Google Play 服务 (GApps) [默认]"
            Write-Host "  2) microg — 开源替代方案 microG（更轻量、无谷歌全家桶）"
            $fSel = Read-Host "请输入选择 [1]"
            if ([string]::IsNullOrWhiteSpace($fSel)) { $fSel = "1" }
            $flavor = switch ($fSel.Trim().ToLowerInvariant()) {
                { $_ -in @("1", "gapps") }  { "gapps" }
                { $_ -in @("2", "microg") } { "microg" }
                default { Fail-Exit "无效版本选择: $fSel" }
            }
        }
    }

    $drive = ""
    if ($IsUpdateExisting -and $ExistingLineage -and $ExistingLineage.DriveLetter -and -not $LineageDrive) {
        $drive = ([string]$ExistingLineage.DriveLetter).Trim().TrimEnd(":").ToUpperInvariant()
    } elseif ($LineageDrive) {
        $drive = $LineageDrive.Trim().TrimEnd(":").ToUpperInvariant()
    } else {
        $ntfsVols = @(Get-Volume | Where-Object { $_.DriveLetter -and $_.FileSystem -eq "NTFS" -and $_.DriveType -eq "Fixed" })
        $osLetter = $env:SystemDrive.TrimEnd(":").ToUpperInvariant()
        $nonOs = $ntfsVols | Where-Object { ([string]$_.DriveLetter).ToUpperInvariant() -ne $osLetter } | Select-Object -First 1
        $defDrive = if ($nonOs) { [string]$nonOs.DriveLetter } elseif ($SuggestedDrive) { $SuggestedDrive } else { $osLetter }
        if ($Yes -or $DryRun) {
            $drive = $defDrive
        } else {
            Write-Host ""
            Write-Host "请选择存放 LineageOS PC ($folder 文件夹) 的未加密 NTFS 盘符（优先推荐非系统盘）：" -ForegroundColor Yellow
            $ntfsVols | Select-Object DriveLetter, FileSystemLabel, @{N="SizeGB";E={[math]::Round($_.Size/1GB,1)}}, @{N="FreeGB";E={[math]::Round($_.SizeRemaining/1GB,1)}} | Format-Table -AutoSize | Out-Host
            $dAns = Read-Host "请输入盘符 [$defDrive]"
            if ([string]::IsNullOrWhiteSpace($dAns)) { $dAns = $defDrive }
            $drive = $dAns.Trim().TrimEnd(":").ToUpperInvariant()
        }
    }

    if (-not $DryRun) {
        $lVol = Get-Volume -DriveLetter $drive -ErrorAction SilentlyContinue
        if (-not $lVol -or $lVol.FileSystem -ne "NTFS" -or $lVol.DriveType -ne "Fixed") {
            Fail-Exit "${drive}: 不是本地固定 NTFS 卷，无法存放 LineageOS。"
        }
        Test-DriveBitLockerClean $drive
        Test-WindowsFastStartup $drive (-not $Yes)
    }

    if ($IsUpdateExisting -and $ExistingLineage -and $ExistingLineage.Folder) {
        $folder = ([string]$ExistingLineage.Folder).Trim().Trim('/\')
    }
    $existingDataPath = "${drive}:\$folder\data.img"
    $reuseData = (Test-Path $existingDataPath)
    $dataSizeGB = $LineageDataSizeGB
    if (-not $reuseData) {
        if ($dataSizeGB -eq 0) {
            if ($Yes -or $DryRun) {
                $dataSizeGB = 32
            } else {
                Write-Host ""
                Write-Host "请选择 Android data.img 虚拟容量（NTFS 稀疏文件按实际使用动态占用空间）：" -ForegroundColor Yellow
                Write-Host "  1) 8 GB   2) 16 GB   3) 32 GB [默认]   4) 64 GB   5) 128 GB"
                $sAns = Read-Host "请输入编号或容量 [3]"
                if ([string]::IsNullOrWhiteSpace($sAns)) { $sAns = "3" }
                $dataSizeGB = switch ($sAns.Trim().ToLowerInvariant()) {
                    { $_ -in @("1", "8", "8g", "8gb") }       { 8 }
                    { $_ -in @("2", "16", "16g", "16gb") }    { 16 }
                    { $_ -in @("3", "32", "32g", "32gb") }    { 32 }
                    { $_ -in @("4", "64", "64g", "64gb") }    { 64 }
                    { $_ -in @("5", "128", "128g", "128gb") } { 128 }
                    default { Fail-Exit "无效 data.img 容量选择: $sAns (可选: 8/16/32/64/128)" }
                }
            }
        }
    } elseif ($ExistingLineage -and $ExistingLineage.DataSizeGB) {
        $dataSizeGB = [int]$ExistingLineage.DataSizeGB
    }

    $installId = ""
    if ($IsUpdateExisting -and $ExistingLineage -and $ExistingLineage.InstallId) {
        $installId = [string]$ExistingLineage.InstallId
    } else {
        $existingIdFile = Get-ChildItem -Path "${drive}:\$folder" -Filter "install-*.id" -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($existingIdFile -and $existingIdFile.Name -match '^install-([A-Za-z0-9_-]+)\.id$') {
            $installId = $Matches[1]
        } else {
            $installId = [guid]::NewGuid().ToString("N").Substring(0, 8)
        }
    }

    $gpu = Get-GpuProfile
    $noNouveau = [bool]$LineageNoNouveau
    if (-not $PSBoundParameters.ContainsKey("LineageNoNouveau") -and $gpu.HasHybrid) {
        $noNouveau = $true
        Write-Info "检测到双显卡含 NVIDIA 独显 ($($gpu.Names -join ', '))，已默认启用 nouveau.modeset=0。"
    } elseif ($gpu.NvidiaOnly) {
        Write-Warn "检测到纯 NVIDIA 显卡 ($($gpu.Names -join ', '))：LineageOS PC 上游暂不支持 NVIDIA 独显，若无法进入桌面请在启动菜单『More Options』中尝试 Safe Graphics。"
    }

    return @{
        Flavor        = $flavor
        DriveLetter   = $drive
        Folder        = $folder
        InstallId     = $installId
        DataSizeGB    = $dataSizeGB
        ReuseDataImg  = $reuseData
        LocalPackage  = $localPkg
        NoNouveau     = $noNouveau
    }
}

function Stage-LineageArtifacts([hashtable]$Opt, [string]$ShaSumsPath = "") {
    $drive = $Opt.DriveLetter
    $cacheDir = "${drive}:\.le-win-lineage-cache"
    New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null

    $pkgPath = $Opt.LocalPackage
    $verLabel = ""
    if ($pkgPath) {
        $leaf = Split-Path -Leaf $pkgPath
        if ($leaf -match '(\d{8}-\d{4})') { $verLabel = $Matches[1] } else { $verLabel = "local:$leaf" }
        Write-Info "使用本地 LineageOS 安装包: $pkgPath"
    } else {
        $meta = Resolve-LineageUpdateInfo $Opt.Flavor
        $verLabel = $meta.Version
        $pkgPath = Join-Path $cacheDir "lineage-pc-update-$verLabel-$($Opt.Flavor).tar"
        Download-WithResume $meta.Url $pkgPath $meta.Size $meta.Sha256
    }

    $zstdPath = ""
    if ([System.IO.Path]::GetExtension($pkgPath).ToLowerInvariant() -eq ".tar") {
        $zstdPath = Ensure-ZstdExe $ShaSumsPath
    }

    $tplPath = ""
    if (-not $Opt.ReuseDataImg) {
        $gb = $Opt.DataSizeGB
        $tplName = "ext4-data-${gb}g.exs.gz"
        $tplPath = Join-Path $cacheDir $tplName
        $tplUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/$tplName"
        Download-WithFallback $tplUrl $tplPath
        if ($ShaSumsPath -and (Test-Path $ShaSumsPath)) {
            $line = Get-Content $ShaSumsPath | Where-Object { $_ -match "^([0-9a-fA-F]{64})\s+\*?$([regex]::Escape($tplName))$" } | Select-Object -First 1
            if ($line) {
                $exp = ($line -split '\s+')[0].ToLowerInvariant()
                $act = (Get-FileHash -Algorithm SHA256 -Path $tplPath).Hash.ToLowerInvariant()
                if ($exp -ne $act) { Fail-Exit "$tplName SHA256 校验失败: 期望 $exp 实际 $act" }
                Write-Info "  $tplName SHA256 校验通过"
            }
        }
    }

    return @{
        Version         = $verLabel
        PackagePath     = $pkgPath
        DeletePkgAfter  = (-not [bool]$Opt.LocalPackage)
        ZstdExe         = $zstdPath
        TemplateGzPath  = $tplPath
        CacheDir        = $cacheDir
    }
}

function Apply-StagedLineage([hashtable]$Opt, [hashtable]$Stage, [string]$BootRoot) {
    $drive = $Opt.DriveLetter
    $folder = $Opt.Folder
    $destDir = "${drive}:\$folder"
    $tmpEx = Join-Path $destDir (".tmp-extract-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    New-Item -ItemType Directory -Path $tmpEx -Force | Out-Null

    try {
        $pkgPath = $Stage.PackagePath
        $ext = [System.IO.Path]::GetExtension($pkgPath).ToLowerInvariant()
        if ($ext -eq ".iso") {
            Write-Info "挂载 LineageOS ISO 并提取核心镜像..."
            $img = Mount-DiskImage -ImagePath $pkgPath -PassThru
            try {
                Start-Sleep -Milliseconds 500
                $vol = $img | Get-Volume | Select-Object -First 1
                if (-not $vol -or -not $vol.DriveLetter) { Fail-Exit "无法获取挂载 ISO 的盘符。" }
                $srcRoot = "$($vol.DriveLetter):\lineage"
                foreach ($f in @("kernel", "initrd.img", "system.img")) {
                    $sp = Join-Path $srcRoot $f
                    if (-not (Test-Path $sp)) { Fail-Exit "ISO 内缺少 lineage\$f ($sp)" }
                    Write-Info "  拷贝 $f -> $tmpEx\$f ..."
                    Copy-Item -Force $sp (Join-Path $tmpEx $f)
                }
            } finally {
                Dismount-DiskImage -ImagePath $pkgPath -ErrorAction SilentlyContinue | Out-Null
            }
        } elseif ($ext -eq ".tar") {
            Write-Info "校验并解压 LineageOS OTA 更新包 ($(Split-Path -Leaf $pkgPath))..."
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                $listing = & tar.exe -tf "$pkgPath" 2>&1
                $tCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prevPref
            }
            if ($tCode -ne 0) { Fail-Exit "tar.exe 读取失败: $pkgPath" }
            foreach ($rawE in $listing) {
                $eStr = [string]$rawE
                if ($eStr -match '(^|[\\/])\.\.([\\/]|$)' -or $eStr.StartsWith('/') -or $eStr.StartsWith('\')) {
                    Fail-Exit "LineageOS tar 包包含不安全路径: $eStr"
                }
            }
            $mEntry = ($listing | Where-Object { $_ -match '^(\./)?manifest\.json$' } | Select-Object -First 1)
            $kEntry = ($listing | Where-Object { $_ -match '^(\./)?kernel$' } | Select-Object -First 1)
            $iEntry = ($listing | Where-Object { $_ -match '^(\./)?initrd\.img$' } | Select-Object -First 1)
            $sEntry = ($listing | Where-Object { $_ -match '^(\./)?system\.img\.zst$' } | Select-Object -First 1)
            if (-not $kEntry -or -not $iEntry -or -not $sEntry) {
                Fail-Exit "LineageOS OTA 包缺少 kernel / initrd.img / system.img.zst"
            }

            $toEx = @($kEntry, $iEntry, $sEntry)
            if ($mEntry) { $toEx = @($mEntry) + $toEx }
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                & tar.exe -xf "$pkgPath" -C "$tmpEx" @toEx 2>&1 | Out-Null
                $exCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prevPref
            }
            if ($exCode -ne 0) { Fail-Exit "解压 LineageOS OTA 包失败。" }

            $manifest = $null
            if ($mEntry) {
                $mp = Join-Path $tmpEx ($mEntry -replace '/', '\')
                if (Test-Path $mp) {
                    $manifest = Get-Content $mp -Raw | ConvertFrom-Json
                    if ($manifest.version) { $Stage.Version = [string]$manifest.version }
                    if ($manifest.flavor) { $Opt.Flavor = [string]$manifest.flavor }
                }
            }
            $kTmp = Join-Path $tmpEx ($kEntry -replace '/', '\')
            $iTmp = Join-Path $tmpEx ($iEntry -replace '/', '\')
            $szTmp = Join-Path $tmpEx ($sEntry -replace '/', '\')
            $sTmp = Join-Path $tmpEx "system.img"

            if ($manifest -and $manifest.files) {
                foreach ($mf in $manifest.files) {
                    $checkPath = switch ([string]$mf.role) {
                        "kernel" { $kTmp }
                        "initrd" { $iTmp }
                        "system" { $szTmp }
                        default  { "" }
                    }
                    if ($checkPath -and $mf.sha256) {
                        $act = (Get-FileHash -Algorithm SHA256 -Path $checkPath).Hash.ToLowerInvariant()
                        if ($act -ne ([string]$mf.sha256).ToLowerInvariant()) {
                            Fail-Exit "$($mf.name) SHA256 校验失败: 期望 $($mf.sha256) 实际 $act"
                        }
                    }
                }
            }

            Write-Info "正在解压 system.img.zst -> system.img (约 5 GB，请稍候)..."
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                & "$($Stage.ZstdExe)" -d -f -q "$szTmp" -o "$sTmp" | Out-Host
                $zCode = $LASTEXITCODE
            } finally {
                $ErrorActionPreference = $prevPref
            }
            if ($zCode -ne 0 -or -not (Test-Path $sTmp)) { Fail-Exit "zstd 解压 system.img.zst 失败 (exit=$zCode)" }
            Remove-Item -Force $szTmp -ErrorAction SilentlyContinue

            if ($manifest -and $manifest.files) {
                $sysMeta = $manifest.files | Where-Object { $_.role -eq "system" } | Select-Object -First 1
                if ($sysMeta -and $sysMeta.image_size -and (Get-Item $sTmp).Length -ne [int64]$sysMeta.image_size) {
                    Fail-Exit "system.img 解压尺寸校验失败: 期望 $($sysMeta.image_size) 实际 $((Get-Item $sTmp).Length)"
                }
                if ($sysMeta -and $sysMeta.image_sha256) {
                    Write-Info "正在校验解压后的 system.img SHA256..."
                    $actSys = (Get-FileHash -Algorithm SHA256 -Path $sTmp).Hash.ToLowerInvariant()
                    if ($actSys -ne ([string]$sysMeta.image_sha256).ToLowerInvariant()) {
                        Fail-Exit "system.img 解压后 SHA256 校验失败: 期望 $($sysMeta.image_sha256) 实际 $actSys"
                    }
                }
            }
            $destKernelTmp = Join-Path $tmpEx "kernel"
            $destInitrdTmp = Join-Path $tmpEx "initrd.img"
            if ($kTmp -ne $destKernelTmp) { Move-Item -Force $kTmp $destKernelTmp }
            if ($iTmp -ne $destInitrdTmp) { Move-Item -Force $iTmp $destInitrdTmp }
        }

        foreach ($f in @("kernel", "initrd.img", "system.img")) {
            Move-Item -Force (Join-Path $tmpEx $f) (Join-Path $destDir $f)
        }
        New-Item -ItemType Directory -Path (Join-Path $destDir "metadata") -Force | Out-Null
        Write-Utf8LfFile (Join-Path $destDir "install-$($Opt.InstallId).id") ""

        $dataImgPath = Join-Path $destDir "data.img"
        $needInitData = (-not (Test-Path $dataImgPath)) -or [bool]$LineageResetData
        if ((-not $needInitData) -and (-not $Yes) -and (-not (Test-Path (Join-Path $destDir "metadata\pc-logs\boot-1")))) {
            $ansFix = Read-Host "检测到 $destDir 尚未成功启动过 Android（可能存在旧版 data.img 损坏），是否重建空白 data.img？[Y/n]"
            if ([string]::IsNullOrWhiteSpace($ansFix) -or $ansFix -match '^(y|Y|yes|YES)$') {
                $needInitData = $true
            }
        }
        if ($needInitData) {
            if (-not $Stage.TemplateGzPath -or -not (Test-Path $Stage.TemplateGzPath)) {
                $gbFix = $Opt.DataSizeGB
                if ($gbFix -le 0) { $gbFix = 32 }
                $tplFix = Join-Path $env:TEMP ("le-ext4-fix-${gbFix}g-" + [guid]::NewGuid().ToString("N") + ".exs.gz")
                $tplUrlFix = "https://github.com/$SelfRepo/releases/download/multiboot-tools/ext4-data-${gbFix}g.exs.gz"
                Download-WithFallback $tplUrlFix $tplFix
                Write-Info "正在初始化 ${gbFix} GB 稀疏 ext4 用户数据镜像 ($dataImgPath)..."
                Expand-SparseExt4Template $tplFix $dataImgPath
                Remove-Item -Force $tplFix -ErrorAction SilentlyContinue
            } else {
                Write-Info "正在初始化 $($Opt.DataSizeGB) GB 稀疏 ext4 用户数据镜像 ($dataImgPath)..."
                Expand-SparseExt4Template $Stage.TemplateGzPath $dataImgPath
            }
        } else {
            Write-Info "检测到已有 data.img，已原样保留用户数据 ($dataImgPath)。"
        }

        $verInfo = "$($Stage.Version) ($($Opt.Flavor)) [$destDir]"
        Write-Utf8LfFile (Join-Path $destDir "VERSION") "$verInfo`n"
        New-Item -ItemType Directory -Path "$BootRoot\lineage" -Force | Out-Null
        Write-Utf8LfFile "$BootRoot\lineage\VERSION" "$verInfo`n"

        if ($Stage.DeletePkgAfter -and $Stage.PackagePath -and (Test-Path $Stage.PackagePath)) {
            Remove-Item -Force $Stage.PackagePath -ErrorAction SilentlyContinue
        }
        if ($Stage.TemplateGzPath -and (Test-Path $Stage.TemplateGzPath)) {
            Remove-Item -Force $Stage.TemplateGzPath -ErrorAction SilentlyContinue
        }
        if ($Stage.CacheDir -and (Test-Path $Stage.CacheDir)) {
            $rem = Get-ChildItem -Path $Stage.CacheDir -Force -ErrorAction SilentlyContinue
            if (-not $rem -or $rem.Count -eq 0) {
                Remove-Item -Force $Stage.CacheDir -ErrorAction SilentlyContinue
            }
        }
    } finally {
        Remove-Item -Recurse -Force $tmpEx -ErrorAction SilentlyContinue
    }

    return @{
        Installed   = $true
        Flavor      = $Opt.Flavor
        Version     = $Stage.Version
        DriveLetter = $Opt.DriveLetter
        Folder      = $Opt.Folder
        InstallId   = $Opt.InstallId
        DataSizeGB  = $Opt.DataSizeGB
        NoNouveau   = [bool]$Opt.NoNouveau
    }
}

function Resolve-DebianFirmwarePackages([string]$Mode) {
    $m = if ([string]::IsNullOrWhiteSpace($Mode)) { "auto" } else { $Mode.Trim().ToLowerInvariant() }
    if ($m -in @("none", "off", "false", "0", "skip")) {
        return ,([string[]]@())
    }
    $allWifi = @("firmware-mediatek", "firmware-iwlwifi", "firmware-realtek", "firmware-atheros", "firmware-brcm80211")
    if ($m -eq "all") {
        return ,([string[]]$allWifi)
    }
    $picked = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if ($m -eq "auto") {
        try {
            $devs = Get-CimInstance Win32_PnPEntity -ErrorAction SilentlyContinue | Where-Object {
                ($_.PNPClass -in @("Net", "Bluetooth")) -or ($_.DeviceID -match '^(PCI|USB)\\(VEN|VID)_')
            }
            foreach ($d in $devs) {
                $did = [string]$d.DeviceID
                $dname = [string]$d.Name
                $pcls = [string]$d.PNPClass
                $hids = if ($d.HardwareID) { ($d.HardwareID -join " ") } else { "" }
                $blob = "$did $hids $dname"
                if ($did -match '^(ROOT|SWD|BTH|BTHLE)\\' -or $dname -match 'Hyper-V|VMware|VirtualBox|WAN Miniport|Loopback|TAP-Windows|Kernel Debug') {
                    continue
                }
                if ($pcls -notin @("Net", "Bluetooth") -and $dname -notmatch 'Wi-?Fi|Wireless|WLAN|802\.11|Ethernet|RZ608|RZ616|RZ7|MT79') {
                    continue
                }
                if ($blob -match 'VEN_14C3|VID_0E8D|MediaTek|RZ608|RZ616|RZ738|MT79') { [void]$picked.Add("firmware-mediatek") }
                if ($blob -match 'VEN_10EC|VID_0BDA|Realtek.*(88\d\d|89\d\d|RTL8|Wi-?Fi|Wireless|GbE|2\.5GbE|PCIe)') { [void]$picked.Add("firmware-realtek") }
                if ($blob -match 'VEN_17CB|VEN_168C|VID_0CF3|Qualcomm|Atheros|QCNFA|QCA6|QCA9|WCN\d') { [void]$picked.Add("firmware-atheros") }
                if ($blob -match 'VEN_14E4|VID_0A5C|Broadcom.*(802\.11|BCM43|Wireless)') { [void]$picked.Add("firmware-brcm80211") }
                if (($blob -match 'VEN_8086|VID_8087') -and ($dname -match 'Wi-?Fi|Wireless|AX2|AX1|BE2|AC-?\d|Centrino|Dual Band|Bluetooth')) {
                    [void]$picked.Add("firmware-iwlwifi")
                }
            }
        } catch {}
        if ($picked.Count -eq 0) {
            foreach ($fb in @("firmware-mediatek", "firmware-iwlwifi", "firmware-realtek")) { [void]$picked.Add($fb) }
        }
        $out = @($allWifi | Where-Object { $picked.Contains($_) })
        return ,([string[]]$out)
    }

    $aliasMap = @{
        "mediatek" = "firmware-mediatek"
        "mtk"      = "firmware-mediatek"
        "mt7921e"  = "firmware-mediatek"
        "iwlwifi"  = "firmware-iwlwifi"
        "intel"    = "firmware-iwlwifi"
        "realtek"  = "firmware-realtek"
        "rtl"      = "firmware-realtek"
        "atheros"  = "firmware-atheros"
        "qualcomm" = "firmware-atheros"
        "brcm"     = "firmware-brcm80211"
        "broadcom" = "firmware-brcm80211"
    }
    foreach ($tok in ($m -split '[,\s]+')) {
        if (-not $tok) { continue }
        $pkgName = if ($aliasMap.ContainsKey($tok)) { $aliasMap[$tok] } elseif ($tok -match '^firmware-') { $tok } else { "firmware-$tok" }
        [void]$picked.Add($pkgName)
    }
    return ,([string[]]($picked | ForEach-Object { $_ }))
}

function Write-NewcCpioEntry($Stream, [ref]$InoCounter, [ref]$BytesWritten, [int]$Mode, [int]$Nlink, [string]$RelPath, [byte[]]$Data) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $ascii = [System.Text.Encoding]::ASCII
    $nameBytes = $utf8NoBom.GetBytes($RelPath + "`0")
    $inoVal = 0
    if ($RelPath -ne "TRAILER!!!") {
        $inoVal = [int]$InoCounter.Value
        $InoCounter.Value = $inoVal + 1
    }
    $dataLen = if ($Data) { $Data.Length } else { 0 }
    $hdr = ("070701{0:X8}{1:X8}{2:X8}{3:X8}{4:X8}{5:X8}{6:X8}{7:X8}{8:X8}{9:X8}{10:X8}{11:X8}{12:X8}" -f `
        $inoVal, $Mode, 0, 0, $Nlink, 0, $dataLen, 0, 0, 0, 0, $nameBytes.Length, 0)
    $hdrBytes = $ascii.GetBytes($hdr)
    $Stream.Write($hdrBytes, 0, $hdrBytes.Length)
    $Stream.Write($nameBytes, 0, $nameBytes.Length)
    $BytesWritten.Value += ($hdrBytes.Length + $nameBytes.Length)
    $namePad = (4 - (($hdrBytes.Length + $nameBytes.Length) % 4)) % 4
    for ($i = 0; $i -lt $namePad; $i++) { $Stream.WriteByte(0); $BytesWritten.Value++ }
    if ($dataLen -gt 0) {
        $Stream.Write($Data, 0, $dataLen)
        $BytesWritten.Value += $dataLen
        $dataPad = (4 - ($dataLen % 4)) % 4
        for ($i = 0; $i -lt $dataPad; $i++) { $Stream.WriteByte(0); $BytesWritten.Value++ }
    }
}

function Ensure-CpioAncestorDirs($Stream, [ref]$InoCounter, [ref]$BytesWritten, $EmittedSet, [string]$NormPath) {
    $parts = $NormPath -split '/'
    if ($parts.Count -le 1) { return }
    $acc = ""
    for ($i = 0; $i -lt ($parts.Count - 1); $i++) {
        $acc = if ($acc) { "$acc/$($parts[$i])" } else { $parts[$i] }
        if ($EmittedSet.Add("d:$acc")) {
            Write-NewcCpioEntry $Stream $InoCounter $BytesWritten 0x41ED 2 $acc ([byte[]]@())
        }
    }
}

function Read-DebianNonFreeIndex([string]$MirrorHost, [string]$Suite, [string]$TempGzPath) {
    $url = "https://$MirrorHost/debian/dists/$Suite/non-free-firmware/binary-amd64/Packages.gz"
    Download-WithFallback $url $TempGzPath -MultiThread
    $map = @{}
    $fs = [System.IO.File]::OpenRead($TempGzPath)
    try {
        $gz = New-Object System.IO.Compression.GZipStream($fs, [System.IO.Compression.CompressionMode]::Decompress)
        try {
            $sr = New-Object System.IO.StreamReader($gz, [System.Text.Encoding]::UTF8)
            try {
                $curPkg = ""; $curFile = ""; $curSha = ""
                while ($null -ne ($line = $sr.ReadLine())) {
                    if ([string]::IsNullOrWhiteSpace($line)) {
                        if ($curPkg -and $curFile) {
                            $map[$curPkg] = @{ Filename = $curFile; Sha256 = $curSha }
                        }
                        $curPkg = ""; $curFile = ""; $curSha = ""
                        continue
                    }
                    if ($line.StartsWith("Package: ")) { $curPkg = $line.Substring(9).Trim() }
                    elseif ($line.StartsWith("Filename: ")) { $curFile = $line.Substring(10).Trim() }
                    elseif ($line.StartsWith("SHA256: ")) { $curSha = $line.Substring(8).Trim().ToLowerInvariant() }
                }
                if ($curPkg -and $curFile) {
                    $map[$curPkg] = @{ Filename = $curFile; Sha256 = $curSha }
                }
            } finally { $sr.Dispose() }
        } finally { $gz.Dispose() }
    } finally { $fs.Dispose() }
    return $map
}

function Extract-DebDataTar([string]$DebPath, [string]$OutDir) {
    $ascii = [System.Text.Encoding]::ASCII
    $fs = [System.IO.File]::OpenRead($DebPath)
    try {
        $magic = New-Object byte[] 8
        if ($fs.Read($magic, 0, 8) -ne 8 -or $ascii.GetString($magic) -ne "!<arch>`n") {
            throw "无效 .deb (非 ar 归档): $DebPath"
        }
        $hdr = New-Object byte[] 60
        $buf = New-Object byte[] 65536
        while ($fs.Position + 60 -le $fs.Length) {
            if ($fs.Read($hdr, 0, 60) -ne 60) { break }
            $mName = $ascii.GetString($hdr, 0, 16).Trim().TrimEnd('/')
            $mSizeStr = $ascii.GetString($hdr, 48, 10).Trim()
            [int64]$mSize = 0
            if (-not [int64]::TryParse($mSizeStr, [ref]$mSize) -or $mSize -lt 0) {
                throw ".deb 成员大小解析异常 ($mName): $mSizeStr"
            }
            if ($mName -like "data.tar*") {
                $outPath = Join-Path $OutDir $mName
                $ofs = [System.IO.File]::Create($outPath)
                try {
                    [int64]$rem = $mSize
                    while ($rem -gt 0) {
                        $toRead = [int][math]::Min($rem, $buf.Length)
                        $r = $fs.Read($buf, 0, $toRead)
                        if ($r -le 0) { throw "读取 $mName 时意外截断" }
                        $ofs.Write($buf, 0, $r)
                        $rem -= $r
                    }
                } finally { $ofs.Dispose() }
                return $outPath
            }
            $skip = $mSize + ($mSize % 2)
            [void]$fs.Seek($skip, [System.IO.SeekOrigin]::Current)
        }
    } finally { $fs.Dispose() }
    throw "在 .deb 中未找到 data.tar*: $DebPath"
}

function Read-ExactBytes($Stream, [byte[]]$Buf, [int]$Count) {
    $tot = 0
    while ($tot -lt $Count) {
        $n = $Stream.Read($Buf, $tot, $Count - $tot)
        if ($n -le 0) { break }
        $tot += $n
    }
    return $tot
}

function Add-TarEntriesToCpio([string]$RawTarPath, $OutGzStream, [ref]$InoCounter, [ref]$BytesWritten, $EmittedSet) {
    $ascii = [System.Text.Encoding]::ASCII
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $blk = New-Object byte[] 512
    $fs = [System.IO.File]::OpenRead($RawTarPath)
    try {
        $nextLongName = ""
        $nextLongLink = ""
        $paxPath = ""
        $paxLink = ""
        $paxSize = -1
        while ((Read-ExactBytes $fs $blk 512) -eq 512) {
            $allZero = $true
            for ($i = 0; $i -lt 512; $i++) { if ($blk[$i] -ne 0) { $allZero = $false; break } }
            if ($allZero) { break }

            $rawName = ($ascii.GetString($blk, 0, 100) -split "`0", 2)[0]
            $sizeStr = ($ascii.GetString($blk, 124, 12) -split "`0", 2)[0].Trim()
            [int64]$hdrSize = if ($sizeStr) { [Convert]::ToInt64($sizeStr, 8) } else { 0 }
            $typeByte = $blk[156]
            $typeCh = if ($typeByte -eq 0) { '0' } else { [char]$typeByte }
            $rawLink = ($ascii.GetString($blk, 157, 100) -split "`0", 2)[0]
            $magic = $ascii.GetString($blk, 257, 5)
            $prefix = if ($magic -eq "ustar") { ($ascii.GetString($blk, 345, 155) -split "`0", 2)[0] } else { "" }
            $combinedName = if ($prefix) { "$prefix/$rawName" } else { $rawName }

            $padLen = [int]((512 - ($hdrSize % 512)) % 512)
            if ($typeCh -eq 'L' -or $typeCh -eq 'K' -or $typeCh -eq 'x' -or $typeCh -eq 'g') {
                $metaBuf = New-Object byte[] $hdrSize
                if ($hdrSize -gt 0) { [void](Read-ExactBytes $fs $metaBuf ([int]$hdrSize)) }
                if ($padLen -gt 0) { [void]$fs.Seek($padLen, [System.IO.SeekOrigin]::Current) }
                if ($typeCh -eq 'L') {
                    $nextLongName = $utf8.GetString($metaBuf).TrimEnd("`0")
                } elseif ($typeCh -eq 'K') {
                    $nextLongLink = $utf8.GetString($metaBuf).TrimEnd("`0")
                } elseif ($typeCh -eq 'x') {
                    $paxTxt = $utf8.GetString($metaBuf)
                    foreach ($pl in ($paxTxt -split "`n")) {
                        if ($pl -match '^\d+\s+([^=]+)=(.*)$') {
                            switch ($Matches[1]) {
                                "path"     { $paxPath = $Matches[2] }
                                "linkpath" { $paxLink = $Matches[2] }
                                "size"     { [int64]$v = 0; if ([int64]::TryParse($Matches[2], [ref]$v)) { $paxSize = $v } }
                            }
                        }
                    }
                }
                continue
            }

            $effPath = if ($paxPath) { $paxPath } elseif ($nextLongName) { $nextLongName } else { $combinedName }
            $effLink = if ($paxLink) { $paxLink } elseif ($nextLongLink) { $nextLongLink } else { $rawLink }
            $effSize = if ($paxSize -ge 0) { $paxSize } else { $hdrSize }
            $nextLongName = ""; $nextLongLink = ""; $paxPath = ""; $paxLink = ""; $paxSize = -1

            $norm = ($effPath -replace '\\', '/').Trim()
            $norm = $norm -replace '^(\./)+', ''
            $norm = $norm.TrimStart('/').TrimEnd('/')
            if ($norm -eq "lib/firmware") { $norm = "usr/lib/firmware" }
            elseif ($norm -like "lib/firmware/*") { $norm = "usr/" + $norm }

            $wantEntry = ($norm -eq "usr/lib/firmware" -or $norm -like "usr/lib/firmware/*")
            if (-not $wantEntry) {
                $skipTotal = $effSize + ((512 - ($effSize % 512)) % 512)
                if ($skipTotal -gt 0) { [void]$fs.Seek($skipTotal, [System.IO.SeekOrigin]::Current) }
                continue
            }

            if ($typeCh -eq '5') {
                Ensure-CpioAncestorDirs $OutGzStream $InoCounter $BytesWritten $EmittedSet $norm
                if ($EmittedSet.Add("d:$norm")) {
                    Write-NewcCpioEntry $OutGzStream $InoCounter $BytesWritten 0x41ED 2 $norm ([byte[]]@())
                }
                $skipTotal = $effSize + ((512 - ($effSize % 512)) % 512)
                if ($skipTotal -gt 0) { [void]$fs.Seek($skipTotal, [System.IO.SeekOrigin]::Current) }
            } elseif ($typeCh -eq '2') {
                $skipTotal = $effSize + ((512 - ($effSize % 512)) % 512)
                if ($skipTotal -gt 0) { [void]$fs.Seek($skipTotal, [System.IO.SeekOrigin]::Current) }
                Ensure-CpioAncestorDirs $OutGzStream $InoCounter $BytesWritten $EmittedSet $norm
                if ($EmittedSet.Add("f:$norm")) {
                    $linkBytes = $utf8.GetBytes($effLink)
                    Write-NewcCpioEntry $OutGzStream $InoCounter $BytesWritten 0xA1FF 1 $norm $linkBytes
                }
            } elseif ($typeCh -eq '0') {
                $fBytes = New-Object byte[] $effSize
                if ($effSize -gt 0) {
                    if ((Read-ExactBytes $fs $fBytes ([int]$effSize)) -ne $effSize) {
                        throw "读取 tar 文件 $norm 截断"
                    }
                }
                $fPad = [int]((512 - ($effSize % 512)) % 512)
                if ($fPad -gt 0) { [void]$fs.Seek($fPad, [System.IO.SeekOrigin]::Current) }
                Ensure-CpioAncestorDirs $OutGzStream $InoCounter $BytesWritten $EmittedSet $norm
                if ($EmittedSet.Add("f:$norm")) {
                    Write-NewcCpioEntry $OutGzStream $InoCounter $BytesWritten 0x81A4 1 $norm $fBytes
                }
            } else {
                $skipTotal = $effSize + ((512 - ($effSize % 512)) % 512)
                if ($skipTotal -gt 0) { [void]$fs.Seek($skipTotal, [System.IO.SeekOrigin]::Current) }
            }
        }
    } finally { $fs.Dispose() }
}

function Add-DirFilesToCpioFallback([string]$ExDir, $OutGzStream, [ref]$InoCounter, [ref]$BytesWritten, $EmittedSet) {
    $rootLen = $ExDir.TrimEnd('\').Length + 1
    foreach ($item in (Get-ChildItem -Path $ExDir -Recurse -Force -ErrorAction SilentlyContinue)) {
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
        $rel = ($item.FullName.Substring($rootLen) -replace '\\', '/').Trim('/')
        if ($rel -eq "lib/firmware") { $rel = "usr/lib/firmware" }
        elseif ($rel -like "lib/firmware/*") { $rel = "usr/" + $rel }
        if ($rel -ne "usr/lib/firmware" -and $rel -notlike "usr/lib/firmware/*") { continue }
        Ensure-CpioAncestorDirs $OutGzStream $InoCounter $BytesWritten $EmittedSet $rel
        if ($item.PSIsContainer) {
            if ($EmittedSet.Add("d:$rel")) {
                Write-NewcCpioEntry $OutGzStream $InoCounter $BytesWritten 0x41ED 2 $rel ([byte[]]@())
            }
        } else {
            if ($EmittedSet.Add("f:$rel")) {
                $bytes = [System.IO.File]::ReadAllBytes($item.FullName)
                Write-NewcCpioEntry $OutGzStream $InoCounter $BytesWritten 0x81A4 1 $rel $bytes
            }
        }
    }
}

function Build-DebianFirmwareCpioGz([string]$MirrorHost, [string]$Suite, [string[]]$PkgNames, [string]$StageDir, [string]$OutCpioGzPath, [ref]$ResolvedPkgs) {
    $ResolvedPkgs.Value = @()
    if (-not $PkgNames -or $PkgNames.Count -eq 0) { return $false }

    $idxGz = Join-Path $StageDir "nonfree-Packages.gz"
    $index = Read-DebianNonFreeIndex $MirrorHost $Suite $idxGz

    $targets = New-Object 'System.Collections.Generic.List[string]'
    $seenPkg = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $PkgNames) {
        $cand = $p
        if (-not $index.ContainsKey($cand) -and $cand -eq "firmware-mediatek" -and $Suite -eq "bookworm" -and $index.ContainsKey("firmware-misc-nonfree")) {
            $cand = "firmware-misc-nonfree"
        }
        if ($index.ContainsKey($cand)) {
            if ($seenPkg.Add($cand)) { [void]$targets.Add($cand) }
        } else {
            Write-Warn "镜像 [$MirrorHost] 的 $Suite/non-free-firmware 中未找到 $cand，已跳过。"
        }
    }
    if ($targets.Count -eq 0) { return $false }

    $parent = Split-Path -Parent $OutCpioGzPath
    if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }

    $emitted = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $inoRef = 1
    [int64]$bytesRef = 0
    $fsOut = [System.IO.File]::Create($OutCpioGzPath)
    try {
        $gzOut = New-Object System.IO.Compression.GZipStream($fsOut, [System.IO.Compression.CompressionMode]::Compress, $true)
        try {
            foreach ($pkg in $targets) {
                $meta = $index[$pkg]
                $pkgWork = Join-Path $StageDir ("fw-$pkg-" + [guid]::NewGuid().ToString("N"))
                New-Item -ItemType Directory -Path $pkgWork -Force | Out-Null
                try {
                    $debPath = Join-Path $pkgWork "$pkg.deb"
                    $debUrl = "https://$MirrorHost/debian/$($meta.Filename)"
                    Write-Info "  拉取并打包无线/网卡固件包: $pkg ..."
                    Download-WithFallback $debUrl $debPath -MultiThread
                    if ($meta.Sha256) {
                        $act = (Get-FileHash -Algorithm SHA256 -Path $debPath).Hash.ToLowerInvariant()
                        if ($act -ne $meta.Sha256) {
                            throw "$pkg SHA256 校验失败: 期望 $($meta.Sha256) 实际 $act"
                        }
                    }

                    $dataTarPath = Extract-DebDataTar $debPath $pkgWork
                    Remove-Item -Force $debPath -ErrorAction SilentlyContinue

                    $rawTar = Join-Path $pkgWork "raw.tar"
                    $dataLeaf = Split-Path -Leaf $dataTarPath
                    $converted = $false
                    Push-Location $pkgWork
                    try {
                        $prevPref = $ErrorActionPreference
                        $ErrorActionPreference = "Continue"
                        try {
                            & tar.exe --format=pax -cf "raw.tar" "@$dataLeaf" 2>&1 | Out-Null
                            if ($LASTEXITCODE -eq 0 -and (Test-Path $rawTar) -and (Get-Item $rawTar).Length -gt 0) {
                                $converted = $true
                            }
                        } finally {
                            $ErrorActionPreference = $prevPref
                        }
                    } finally {
                        Pop-Location
                    }

                    if ($converted) {
                        Add-TarEntriesToCpio $rawTar $gzOut ([ref]$inoRef) ([ref]$bytesRef) $emitted
                    } else {
                        $exDir = Join-Path $pkgWork "ex"
                        New-Item -ItemType Directory -Path $exDir -Force | Out-Null
                        $prevPref = $ErrorActionPreference
                        $ErrorActionPreference = "Continue"
                        try {
                            & tar.exe -xf "$dataTarPath" -C "$exDir" usr/lib/firmware lib/firmware ./usr/lib/firmware ./lib/firmware 2>&1 | Out-Null
                        } finally {
                            $ErrorActionPreference = $prevPref
                        }
                        Add-DirFilesToCpioFallback $exDir $gzOut ([ref]$inoRef) ([ref]$bytesRef) $emitted
                    }
                } finally {
                    Remove-Item -Recurse -Force $pkgWork -ErrorAction SilentlyContinue
                }
            }
            Write-NewcCpioEntry $gzOut ([ref]$inoRef) ([ref]$bytesRef) 0 1 "TRAILER!!!" ([byte[]]@())
            $rem512 = [int]($bytesRef % 512)
            if ($rem512 -ne 0) {
                $pad512 = 512 - $rem512
                for ($i = 0; $i -lt $pad512; $i++) { $gzOut.WriteByte(0) }
            }
        } finally {
            $gzOut.Dispose()
        }
    } finally {
        $fsOut.Dispose()
    }

    $ResolvedPkgs.Value = [string[]]$targets.ToArray()
    Write-Info ("  已生成 firmware.cpio.gz ({0:N1} MB，含 {1} 条固件记录 -> 装机时自动加载 WiFi/BT)" -f ((Get-Item $OutCpioGzPath).Length / 1MB), $emitted.Count)
    return $true
}

function Prompt-DebianOptions([bool]$IsUpdateExisting, $ExistingDebian, [int]$MaxReserveGB = 0) {
    $suite = ""
    if ($DebianSuite) {
        $suite = $DebianSuite.Trim().ToLowerInvariant()
    } elseif ($IsUpdateExisting -and $ExistingDebian -and $ExistingDebian.Suite) {
        $suite = ([string]$ExistingDebian.Suite).Trim().ToLowerInvariant()
    }
    if (-not $suite) {
        if ($Yes -or $DryRun) {
            $suite = "trixie"
        } else {
            Write-Host ""
            Write-Host "请选择要安装的 Debian 版本：" -ForegroundColor Yellow
            Write-Host "  1) trixie   — Debian 13 (最新稳定版，内核与桌面环境更新) [默认]"
            Write-Host "  2) bookworm — Debian 12 (上一代稳定版 / 长期支持)"
            $pickS = Read-Host "请输入选择 [1]"
            $pickNorm = if ([string]::IsNullOrWhiteSpace($pickS)) { "1" } else { $pickS.Trim().ToLowerInvariant() }
            $suite = switch ($pickNorm) {
                { $_ -in @("1", "13", "trixie") }   { "trixie" }
                { $_ -in @("2", "12", "bookworm") } { "bookworm" }
                default { Fail-Exit "无效 Debian 版本选择: $pickS (可选 trixie / bookworm)" }
            }
        }
    }
    $verNum = if ($suite -eq "bookworm") { "12" } else { "13" }
    $VariantMeta["debian"].Title = "Debian $verNum ($suite) GNU/Linux"

    $mirrorRaw = ""
    if ($DebianMirror) {
        $mirrorRaw = $DebianMirror.Trim()
    } elseif ($IsUpdateExisting -and $ExistingDebian -and $ExistingDebian.MirrorHost) {
        $mirrorRaw = ([string]$ExistingDebian.MirrorHost).Trim()
    }
    if (-not $mirrorRaw) {
        if ($Yes -or $DryRun) {
            $mirrorRaw = "mirrors.tuna.tsinghua.edu.cn"
        } else {
            Write-Host ""
            Write-Host "请选择 Debian 官方网络安装源镜像（将用于拉取安装器并预配置 apt 源）：" -ForegroundColor Yellow
            Write-Host "  1) mirrors.tuna.tsinghua.edu.cn — 清华大学开源镜像站 [默认]"
            Write-Host "  2) mirrors.ustc.edu.cn          — 中国科大开源镜像站"
            Write-Host "  3) deb.debian.org               — Debian 官方全球 CDN"
            Write-Host "  或直接输入自定义镜像域名 (例如 mirrors.aliyun.com)"
            $pickM = Read-Host "请输入编号或域名 [1]"
            $pickMNorm = if ([string]::IsNullOrWhiteSpace($pickM)) { "1" } else { $pickM.Trim() }
            $mirrorRaw = switch ($pickMNorm.ToLowerInvariant()) {
                "1" { "mirrors.tuna.tsinghua.edu.cn" }
                "2" { "mirrors.ustc.edu.cn" }
                "3" { "deb.debian.org" }
                default { $pickMNorm }
            }
        }
    }
    $mirrorHost = ($mirrorRaw -replace '^https?://', '').Split('/')[0].Trim().TrimEnd('/')
    if ($mirrorHost -notmatch '^[a-zA-Z0-9.-]+$') {
        Fail-Exit "无效 Debian 镜像域名: $mirrorRaw"
    }

    $reserveGB = 0
    if (-not $IsUpdateExisting -and $MaxReserveGB -gt 0) {
        if ($DebianSizeGB -gt 0) {
            if ($DebianSizeGB -lt 12) { Fail-Exit "DebianSizeGB 至少需要 12 GB。" }
            if ($DebianSizeGB -gt $MaxReserveGB) { Fail-Exit "DebianSizeGB ($DebianSizeGB GB) 超出当前磁盘可压缩上限 (${MaxReserveGB} GB)。" }
            $reserveGB = $DebianSizeGB
        } elseif ($Yes -or $DryRun) {
            if ($MaxReserveGB -lt 12) { Fail-Exit "剩余可压缩空间不足 12 GB，无法为 Debian 预留空间。" }
            $reserveGB = [math]::Min(32, $MaxReserveGB)
        } else {
            $debHint = "常用推荐: 20 GB (轻量/服务器) / 32 GB (默认桌面版) / 64 GB / 128 GB；`n当前可为 Debian 预留上限 ${MaxReserveGB} GB（将以连续未分配空间保留在磁盘末尾）"
            $reserveGB = Read-SizeGBChoice "请设置预留给 Debian $verNum ($suite) 的磁盘空间：" $debHint 32 12 $MaxReserveGB
        }
    } elseif ($ExistingDebian -and $ExistingDebian.ReserveGB) {
        $reserveGB = [int]$ExistingDebian.ReserveGB
    }

    $installId = ""
    if ($IsUpdateExisting -and $ExistingDebian -and $ExistingDebian.InstallId -and ([string]$ExistingDebian.InstallId -match '^[0-9a-fA-F]{8}$')) {
        $installId = ([string]$ExistingDebian.InstallId).ToLowerInvariant()
    } else {
        $installId = [guid]::NewGuid().ToString("N").Substring(0, 8)
    }

    $fwPkgs = Resolve-DebianFirmwarePackages $DebianFirmware
    if ($fwPkgs.Count -gt 0) {
        Write-Info "检测到需为 Debian 安装器注入闭源网卡/WiFi 固件: $($fwPkgs -join ', ')"
    } else {
        Write-Info "已禁用 Debian 安装器 WiFi 固件自动注入 (-DebianFirmware none)。"
    }

    return @{
        Suite            = $suite
        VersionNum       = $verNum
        MirrorHost       = $mirrorHost
        ReserveGB        = $reserveGB
        InstallId        = $installId
        FirmwarePackages = $fwPkgs
    }
}

function Build-DebianPreseedText([hashtable]$Opt) {
    $lateParts = @(
        "touch /target/boot/.debian-multiboot-$($Opt.InstallId).id",
        "mkdir -p /target/usr/local/bin",
        "cp /le-switch-debian /target/usr/local/bin/le-switch",
        "chmod 0755 /target/usr/local/bin/le-switch"
    )
    $lateCmd = $lateParts -join " && "
    if ($Opt.FirmwarePackages -and $Opt.FirmwarePackages.Count -gt 0) {
        $fwListStr = ($Opt.FirmwarePackages -join " ")
        $lateCmd += " && ( in-target apt-get update && in-target apt-get install -y --no-install-recommends $fwListStr || true )"
    }
    $lines = @(
        "# Debian $($Opt.VersionNum) ($($Opt.Suite)) preseed - Managed by install-libreelec-win.ps1",
        "d-i hw-detect/load_firmware boolean true",
        "d-i mirror/country string manual",
        "d-i mirror/http/hostname string $($Opt.MirrorHost)",
        "d-i mirror/http/directory string /debian",
        "d-i mirror/http/proxy string",
        "d-i mirror/suite string $($Opt.Suite)",
        "d-i apt-setup/non-free-firmware boolean true",
        "d-i apt-setup/contrib boolean true",
        "d-i grub-installer/with_other_os boolean true",
        "d-i grub-installer/only_debian boolean false",
        "d-i grub-installer/update-nvram boolean false",
        "d-i grub-installer/force-efi-extra-removable boolean false",
        "d-i preseed/late_command string $lateCmd"
    )
    return (($lines -join "`n") + "`n")
}

function Write-PreseedCpioGz([string]$PreseedText, [string]$SwitchScriptText, [string]$OutCpioGzPath) {
    $parent = Split-Path -Parent $OutCpioGzPath
    if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $preseedBytes = $utf8NoBom.GetBytes(($PreseedText -replace "`r`n", "`n"))
    $switchBytes = $utf8NoBom.GetBytes(($SwitchScriptText -replace "`r`n", "`n"))

    $ms = New-Object System.IO.MemoryStream
    try {
        $inoRef = 1
        [int64]$bytesRef = 0
        Write-NewcCpioEntry $ms ([ref]$inoRef) ([ref]$bytesRef) 0x81A4 1 "preseed.cfg" $preseedBytes
        Write-NewcCpioEntry $ms ([ref]$inoRef) ([ref]$bytesRef) 0x81ED 1 "le-switch-debian" $switchBytes
        Write-NewcCpioEntry $ms ([ref]$inoRef) ([ref]$bytesRef) 0 1 "TRAILER!!!" ([byte[]]@())
        $rem512 = [int]($bytesRef % 512)
        if ($rem512 -ne 0) {
            $pad512 = 512 - $rem512
            for ($i = 0; $i -lt $pad512; $i++) { $ms.WriteByte(0) }
        }
        $cpioBytes = $ms.ToArray()
        $fs = [System.IO.File]::Create($OutCpioGzPath)
        try {
            $gz = New-Object System.IO.Compression.GZipStream($fs, [System.IO.Compression.CompressionMode]::Compress, $true)
            try {
                $gz.Write($cpioBytes, 0, $cpioBytes.Length)
            } finally {
                $gz.Dispose()
            }
        } finally {
            $fs.Dispose()
        }
    } finally {
        $ms.Dispose()
    }
}

function Stage-DebianInstaller([hashtable]$Opt) {
    $stageDir = Join-Path $env:TEMP ("le-deb-stage-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
    $candidates = @($Opt.MirrorHost, "mirrors.tuna.tsinghua.edu.cn", "mirrors.ustc.edu.cn", "deb.debian.org") | Select-Object -Unique
    $lastErr = $null

    foreach ($m in $candidates) {
        $base = "https://$m/debian/dists/$($Opt.Suite)/main/installer-amd64/current/images"
        $shaFile = Join-Path $stageDir "SHA256SUMS"
        $linuxFile = Join-Path $stageDir "linux"
        $initrdFile = Join-Path $stageDir "initrd.gz"
        $fwCpioFile = Join-Path $stageDir "firmware.cpio.gz"
        foreach ($f in @($shaFile, $linuxFile, $initrdFile, $fwCpioFile)) {
            if (Test-Path $f) { Remove-Item -Force $f -ErrorAction SilentlyContinue }
        }
        try {
            Write-Info "从镜像 [$m] 拉取 Debian $($Opt.VersionNum) ($($Opt.Suite)) netboot/gtk 安装器..."
            Download-WithFallback "$base/SHA256SUMS" $shaFile
            $shaLines = Get-Content $shaFile
            $expLinux = ""
            $expInitrd = ""
            foreach ($line in $shaLines) {
                if ($line -match '^([0-9a-fA-F]{64})\s+\*?\.?/?netboot/gtk/debian-installer/amd64/linux$') {
                    $expLinux = $Matches[1].ToLowerInvariant()
                } elseif ($line -match '^([0-9a-fA-F]{64})\s+\*?\.?/?netboot/gtk/debian-installer/amd64/initrd\.gz$') {
                    $expInitrd = $Matches[1].ToLowerInvariant()
                }
            }

            Download-WithFallback "$base/netboot/gtk/debian-installer/amd64/linux" $linuxFile -MultiThread
            if ((Get-Item $linuxFile).Length -lt 1MB) { throw "linux 文件过小，疑似下载异常" }
            if ($expLinux) {
                $actLinux = (Get-FileHash -Algorithm SHA256 -Path $linuxFile).Hash.ToLowerInvariant()
                if ($actLinux -ne $expLinux) { throw "linux SHA256 校验失败: 期望 $expLinux 实际 $actLinux" }
                Write-Info "  debian-installer/linux SHA256 校验通过"
            }

            Download-WithFallback "$base/netboot/gtk/debian-installer/amd64/initrd.gz" $initrdFile -MultiThread
            if ((Get-Item $initrdFile).Length -lt 10MB) { throw "initrd.gz 文件过小，疑似下载异常" }
            if ($expInitrd) {
                $actInitrd = (Get-FileHash -Algorithm SHA256 -Path $initrdFile).Hash.ToLowerInvariant()
                if ($actInitrd -ne $expInitrd) { throw "initrd.gz SHA256 校验失败: 期望 $expInitrd 实际 $actInitrd" }
                Write-Info "  debian-installer/initrd.gz SHA256 校验通过"
            }

            $hasFw = $false
            $resolvedFw = @()
            if ($Opt.FirmwarePackages -and $Opt.FirmwarePackages.Count -gt 0) {
                $hasFw = Build-DebianFirmwareCpioGz $m $Opt.Suite $Opt.FirmwarePackages $stageDir $fwCpioFile ([ref]$resolvedFw)
                $Opt.FirmwarePackages = $resolvedFw
            }

            $Opt.MirrorHost = $m
            return @{
                Suite       = $Opt.Suite
                LinuxPath   = $linuxFile
                InitrdPath  = $initrdFile
                FwCpioPath  = if ($hasFw) { $fwCpioFile } else { "" }
                HasFirmware = $hasFw
                StageDir    = $stageDir
                MirrorUsed  = $m
            }
        } catch {
            $lastErr = $_
            Write-Warn "Debian 镜像 [$m] 拉取失败: $($_.Exception.Message)，尝试下一个候选镜像..."
        }
    }

    Remove-Item -Recurse -Force $stageDir -ErrorAction SilentlyContinue
    if ($lastErr) { Fail-Exit "所有 Debian 镜像均下载失败: $($lastErr.Exception.Message)" }
    Fail-Exit "未能下载 Debian netboot/gtk 安装器。"
}

function Apply-StagedDebianInstaller([hashtable]$Opt, [hashtable]$Stage, [string]$BootRoot, [string]$BootUuid) {
    $diDir = "$BootRoot\debian-installer"
    $verDir = "$BootRoot\debian"
    New-Item -ItemType Directory -Path $diDir -Force | Out-Null
    New-Item -ItemType Directory -Path $verDir -Force | Out-Null

    try {
        Copy-Item -Force $Stage.LinuxPath "$diDir\linux"
        Copy-Item -Force $Stage.InitrdPath "$diDir\initrd.gz"
        $dstFw = "$diDir\firmware.cpio.gz"
        if ($Stage.HasFirmware -and $Stage.FwCpioPath -and (Test-Path $Stage.FwCpioPath)) {
            Copy-Item -Force $Stage.FwCpioPath $dstFw
        } elseif (Test-Path $dstFw) {
            Remove-Item -Force $dstFw -ErrorAction SilentlyContinue
        }

        $preseedText = Build-DebianPreseedText $Opt
        $debSwitchText = Get-DebianLeSwitchScriptText $BootUuid
        Write-Utf8LfFile "$diDir\preseed.cfg" $preseedText
        Write-PreseedCpioGz $preseedText $debSwitchText "$diDir\preseed.cpio.gz"

        Write-Utf8LfFile "$verDir\VERSION" "$($Opt.VersionNum)-$($Opt.Suite) ($($Opt.MirrorHost))`n"
        $fwNote = if ($Stage.HasFirmware) { " + firmware.cpio.gz ($($Opt.FirmwarePackages -join ', '))" } else { "" }
        Write-Info "已部署 Debian $($Opt.VersionNum) ($($Opt.Suite)) 安装器${fwNote}与 preseed.cpio.gz -> $diDir"
    } finally {
        if ($Stage.StageDir -and (Test-Path $Stage.StageDir)) {
            Remove-Item -Recurse -Force $Stage.StageDir -ErrorAction SilentlyContinue
        }
    }

    return @{
        Installed        = $true
        Suite            = $Opt.Suite
        VersionNum       = $Opt.VersionNum
        MirrorHost       = $Opt.MirrorHost
        ReserveGB        = $Opt.ReserveGB
        InstallId        = $Opt.InstallId
        HasFirmware      = [bool]$Stage.HasFirmware
        FirmwarePackages = @($Opt.FirmwarePackages)
    }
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
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $listing = & tar.exe -tf "$TarPath" 2>&1
        $tarCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevPref
    }
    if ($tarCode -ne 0) { Fail-Exit "tar.exe 读取失败: $TarPath" }

    foreach ($rawEntry in $listing) {
        $entryStr = [string]$rawEntry
        if ($entryStr -match '(^|[\\/])\.\.([\\/]|$)' -or $entryStr.StartsWith('/') -or $entryStr.StartsWith('\')) {
            Fail-Exit "tar 包包含不安全路径: $entryStr"
        }
    }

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
        $prevPref = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            & tar.exe -xf "$TarPath" -C "$tmpEx" @toExtract 2>&1 | Out-Null
            $exCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevPref
        }
        if ($exCode -ne 0) { Fail-Exit "解压 $TarPath 失败。" }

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
    $part = $vol | Get-Partition -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $part) {
        $part = Get-Partition | Where-Object {
            ($_.AccessPaths -contains $vol.UniqueId) -or
            ($vol.DriveLetter -and [string]$vol.DriveLetter -ne "`0" -and $_.DriveLetter -eq $vol.DriveLetter)
        } | Select-Object -First 1
    }
    if (-not $part) { Fail-Exit "找到卷标为 LE_BOOT 的卷，但无法定位对应的磁盘分区。" }
    $assignedTemp = $false
    $letter = if ($vol.DriveLetter -and [string]$vol.DriveLetter -ne "`0") { [string]$vol.DriveLetter } else { "" }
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
    $selectedLe = @($selected | Where-Object { $_ -notin @("lineage", "debian") })
    $wantLineage = ($selected -contains "lineage")
    $wantDebian = ($selected -contains "debian")
    if ($selectedLe.Count -eq 0 -and -not $PSBoundParameters.ContainsKey("BootSizeGB")) {
        $BootSizeGB = 1
    }

    $tarMap = Match-OfflineTars
    $mockVers = @{}
    foreach ($v in $selectedLe) {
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

    $mockLineage = $null
    if ($wantLineage) {
        $lOpt = Prompt-LineageOptions $SourceDrive $false $null
        $lVer = "dryrun"
        if ($lOpt.LocalPackage) {
            $lVer = "local:$(Split-Path -Leaf $lOpt.LocalPackage)"
            Write-Info "[Dry-Run] LineageOS 将使用本地包: $($lOpt.LocalPackage)"
        } else {
            $lInfo = Resolve-LineageUpdateInfo $lOpt.Flavor
            $lVer = $lInfo.Version
            Write-Info "[Dry-Run] LineageOS ($($lOpt.Flavor)) 将下载: $($lInfo.Version) ($([math]::Round($lInfo.Size/1GB,2)) GB) -> $($lInfo.Url)"
        }
        $mockLineage = @{
            Installed   = $true
            Flavor      = $lOpt.Flavor
            Version     = $lVer
            DriveLetter = $lOpt.DriveLetter
            Folder      = $lOpt.Folder
            InstallId   = $lOpt.InstallId
            DataSizeGB  = $lOpt.DataSizeGB
            NoNouveau   = $lOpt.NoNouveau
        }
    }

    $mockDebian = $null
    if ($wantDebian) {
        $dOpt = Prompt-DebianOptions $false $null 500
        $dBase = "https://$($dOpt.MirrorHost)/debian/dists/$($dOpt.Suite)/main/installer-amd64/current/images/netboot/gtk/debian-installer/amd64"
        $fwDesc = if ($dOpt.FirmwarePackages.Count -gt 0) { " + firmware.cpio.gz ($($dOpt.FirmwarePackages -join ', '))" } else { "" }
        Write-Info "[Dry-Run] Debian $($dOpt.VersionNum) ($($dOpt.Suite)) 将拉取: $dBase/{linux,initrd.gz}$fwDesc 并生成 preseed.cpio.gz"
        $mockDebian = @{
            Installed        = $true
            Suite            = $dOpt.Suite
            VersionNum       = $dOpt.VersionNum
            MirrorHost       = $dOpt.MirrorHost
            ReserveGB        = $dOpt.ReserveGB
            InstallId        = $dOpt.InstallId
            HasFirmware      = ($dOpt.FirmwarePackages.Count -gt 0)
            FirmwarePackages = @($dOpt.FirmwarePackages)
        }
    }

    Write-Host ""
    Write-Host "==================== [DRY-RUN] Windows UEFI 共存执行计划 ====================" -ForegroundColor Green
    Write-Host "  选定系统        : $($selected -join ', ') (默认: $DefaultVariant, 记住上次选择: $([bool]$RememberLast))"
    Write-Host "  引导分区 LE_BOOT: ${BootSizeGB} GB (FAT32)"
    if ($selectedLe.Count -gt 0) {
        Write-Host "  存储分区        : ${StorageSizeGB} GB (GPT Linux Data，首次启动 LibreELEC 自动格式化 ext4)"
    } else {
        Write-Host "  存储分区        : (未选择 LibreELEC，无需创建 LE_STORAGE)"
    }
    if ($mockLineage) {
        Write-Host "  LineageOS PC    : $($mockLineage.Flavor) | $($mockLineage.DriveLetter):\$($mockLineage.Folder) | data.img $($mockLineage.DataSizeGB) GB 稀疏镜像 | nouveau.modeset=0: $($mockLineage.NoNouveau)"
    }
    if ($mockDebian) {
        $fwDryStr = if ($mockDebian.HasFirmware) { $mockDebian.FirmwarePackages -join ', ' } else { "未启用" }
        Write-Host "  Debian          : Debian $($mockDebian.VersionNum) ($($mockDebian.Suite)) | 镜像源 $($mockDebian.MirrorHost) | 预留未分配空间 $($mockDebian.ReserveGB) GB | 无线固件: $fwDryStr"
    }
    Write-Host ""
    Write-Host "--- grub.cfg 预览 ---"
    $mockStorageUuid = if ($selectedLe.Count -gt 0) { "00000000-0000-0000-0000-000000000000" } else { "" }
    Write-Host (Build-GrubCfg "ABCD-1234" $mockStorageUuid $DefaultVariant $mockVers "" ([bool]$RememberLast) $mockLineage $mockDebian)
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
    $metaPath = if ($leBootInfo -and (Test-Path "$($leBootInfo.DriveLetter):\win-multiboot-meta.json")) {
        "$($leBootInfo.DriveLetter):\win-multiboot-meta.json"
    } else {
        "$SwitchInstallDir\win-multiboot-meta.json"
    }
    $metaObj = $null
    $bcdId = ""
    if (Test-Path $metaPath) {
        try {
            $metaObj = Get-Content $metaPath -Raw | ConvertFrom-Json
            $bcdId = [string]$metaObj.BcdId
        } catch {}
    }
    $protectedBcdIds = @("{bootmgr}", "{fwbootmgr}", "{default}", "{current}", "{memdiag}")
    if ($bcdId) {
        if ($bcdId -match '^\{[0-9a-fA-F-]{36}\}$' -and ($protectedBcdIds -notcontains $bcdId.ToLowerInvariant())) {
            $enumOut = (bcdedit /enum "$bcdId" 2>&1 | Out-String)
            if ($enumOut -match 'libreelec\\grubx64\.efi' -or $enumOut -match 'LibreELEC MultiBoot') {
                Write-Info "移除 UEFI 启动项: $bcdId"
                bcdedit /delete "$bcdId" /f 2>&1 | Out-Null
            } else {
                Write-Warn "BCD 项 $bcdId 未匹配到 LibreELEC MultiBoot，跳过删除以保护系统引导。"
            }
        } else {
            Write-Warn "元数据中的 BcdId ($bcdId) 格式异常或受保护，跳过 BCD 删除。"
        }
    }
    $esp = Get-EspPartition
    $espMount = Mount-EspTemporary $esp
    try {
        $efiDir = "$($espMount.Letter):\EFI\libreelec"
        if (Test-Path $efiDir) {
            Remove-Item -Recurse -Force $efiDir
            Write-Info "已删除 $efiDir"
        }
    } finally {
        Dismount-EspTemporary $espMount
    }

    if ($PurgePartitions -and $leBootInfo) {
        if (-not $Yes) {
            $ans = Read-Host "确认删除 LE_BOOT 与 LE_STORAGE 分区及其中所有数据？输入 YES 确认"
            if ($ans -ne "YES") { Fail-Exit "已取消删除分区。" }
        }
        $bootPart = $leBootInfo.Partition
        $bootVol = $leBootInfo.Volume
        $osLetter = $env:SystemDrive.TrimEnd(":")
        $espGuid = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
        if ($bootVol.FileSystem -ne "FAT32" -or $bootVol.FileSystemLabel -ne "LE_BOOT" -or
            $bootPart.GptType -eq $espGuid -or $bootPart.Type -in @("System", "Recovery", "Reserved") -or
            ($bootPart.DriveLetter -and [string]$bootPart.DriveLetter -eq $osLetter)) {
            Fail-Exit "安全拒绝：LE_BOOT 分区校验未通过，中止删除分区。"
        }
        if ($leBootInfo.TempAssigned) {
            $bootPart | Remove-PartitionAccessPath -AccessPath "$($leBootInfo.DriveLetter):\" -ErrorAction SilentlyContinue
        }
        Remove-Partition -DiskNumber $bootPart.DiskNumber -PartitionNumber $bootPart.PartitionNumber -Confirm:$false
        if ($metaObj -and $metaObj.StoragePartUuid) {
            $linuxDataGuid = '{0fc63daf-8483-4772-8e79-3d69d8477de4}'
            $sp = Get-Partition | Where-Object { ($_.Guid -replace '[{}]', '').ToLowerInvariant() -eq $metaObj.StoragePartUuid.ToLowerInvariant() } | Select-Object -First 1
            if ($sp) {
                $spHasLetter = ($sp.DriveLetter -and [string]$sp.DriveLetter -ne "`0")
                if ($sp.GptType -eq $linuxDataGuid -and (-not $spHasLetter) -and $sp.Type -notin @("System", "Recovery", "Reserved", "Basic")) {
                    Remove-Partition -DiskNumber $sp.DiskNumber -PartitionNumber $sp.PartitionNumber -Confirm:$false
                } elseif ($sp.GptType -eq $linuxDataGuid -and (-not $spHasLetter)) {
                    Remove-Partition -DiskNumber $sp.DiskNumber -PartitionNumber $sp.PartitionNumber -Confirm:$false
                } else {
                    Write-Warn "安全跳过：StoragePartUuid ($($metaObj.StoragePartUuid)) 不是无盘符 GPT Linux Data 分区，未删除。"
                }
            }
        }
        Write-Warn "分区已删除，可在磁盘管理中将未分配空间右键『扩展卷』合并回原 NTFS 分区。"
    } elseif ($leBootInfo -and $leBootInfo.TempAssigned) {
        $leBootInfo.Partition | Remove-PartitionAccessPath -AccessPath "$($leBootInfo.DriveLetter):\" -ErrorAction SilentlyContinue
    }

    if ($metaObj -and $metaObj.PSObject.Properties["Lineage"] -and $metaObj.Lineage -and $metaObj.Lineage.Installed) {
        $lDir = "$($metaObj.Lineage.DriveLetter):\$($metaObj.Lineage.Folder)"
        if (Test-Path $lDir) {
            if ($PurgePartitions -and -not $Yes) {
                $ansLin = Read-Host "是否同时删除 LineageOS 文件夹及 Android 数据 ($lDir)？输入 YES 删除，其它保留"
                if ($ansLin -eq "YES") {
                    Remove-Item -Recurse -Force $lDir
                    Write-Info "已删除 $lDir"
                } else {
                    Write-Warn "已保留 LineageOS 文件夹: $lDir"
                }
            } else {
                Write-Warn "LineageOS 文件夹未自动删除（含 data.img 用户数据），如需清理请手动删除: $lDir"
            }
        }
    }
    if ($metaObj -and $metaObj.PSObject.Properties["Debian"] -and $metaObj.Debian -and $metaObj.Debian.Installed) {
        Write-Warn "若此前已完成 Debian 装机，Debian 自身独立的 Linux 分区未自动删除以防误删数据；如不再需要，请在 Windows『磁盘管理』中手动删除并合并。"
    }

    Remove-Item -Recurse -Force $SwitchInstallDir -ErrorAction SilentlyContinue
    Write-Info "Windows 共存引导卸载完成。"
    exit 0
}

# ------------------------------------------------------------------------------
# 检测已存在 LE_BOOT 时的交互管理菜单
# ------------------------------------------------------------------------------
$explicitRememberOverride = $null
if (-not $Uninstall -and -not $Update -and -not $RemoveVariant -and -not $SetDefault -and -not $RefreshBootloader -and -not $LineageResetData) {
    $existingBoot = Find-ExistingLeBootVolume
    if ($existingBoot) {
        if ($Yes) {
            if ($existingBoot.TempAssigned) {
                $existingBoot.Partition | Remove-PartitionAccessPath -AccessPath "$($existingBoot.DriveLetter):\" -ErrorAction SilentlyContinue
            }
            Fail-Exit "检测到已存在 LE_BOOT 分区！如需追加/更新请加 -Update；设默认请加 -SetDefault；刷新美化页请加 -RefreshBootloader；卸载请加 -Uninstall。"
        }
        $bootRoot = "$($existingBoot.DriveLetter):"
        $installedNow = @()
        $grubenvPath = "$bootRoot\boot\grub\grubenv"
        $envNow = Read-GrubEnvMap $grubenvPath
        $metaNow = $null
        if (Test-Path "$bootRoot\win-multiboot-meta.json") {
            try { $metaNow = Get-Content "$bootRoot\win-multiboot-meta.json" -Raw | ConvertFrom-Json } catch {}
        }
        foreach ($v in @("hades", "flhs", "cb1")) {
            if (Test-Path "$bootRoot\$v\KERNEL") { $installedNow += $v }
        }
        $lineageSummary = ""
        if ($metaNow -and $metaNow.PSObject.Properties["Lineage"] -and $metaNow.Lineage -and $metaNow.Lineage.Installed) {
            $installedNow += "lineage"
            $lineageSummary = "$($metaNow.Lineage.Flavor) $($metaNow.Lineage.Version) ($($metaNow.Lineage.DriveLetter):\$($metaNow.Lineage.Folder))"
        } elseif (Test-Path "$bootRoot\lineage\VERSION") {
            $installedNow += "lineage"
            $lineageSummary = (Get-Content "$bootRoot\lineage\VERSION" -TotalCount 1).Trim()
        }
        $debianSummary = ""
        if ($metaNow -and $metaNow.PSObject.Properties["Debian"] -and $metaNow.Debian -and $metaNow.Debian.Installed) {
            $installedNow += "debian"
            $debianSummary = "Debian $($metaNow.Debian.VersionNum) ($($metaNow.Debian.Suite)) | 镜像源: $($metaNow.Debian.MirrorHost)"
        } elseif (Test-Path "$bootRoot\debian\VERSION") {
            $installedNow += "debian"
            $debianSummary = (Get-Content "$bootRoot\debian\VERSION" -TotalCount 1).Trim()
        }
        if ($existingBoot.TempAssigned) {
            $existingBoot.Partition | Remove-PartitionAccessPath -AccessPath "$($existingBoot.DriveLetter):\" -ErrorAction SilentlyContinue
        }

        Write-Host ""
        Write-Host "==================== 检测到已安装 LibreELEC MultiBoot ====================" -ForegroundColor Cyan
        Write-Host "  已安装系统 : $(if ($installedNow.Count -gt 0) { $installedNow -join ', ' } else { '(无)' })"
        if ($lineageSummary) {
            Write-Host "  LineageOS  : $lineageSummary"
        }
        if ($debianSummary) {
            Write-Host "  Debian     : $debianSummary"
        }
        Write-Host "  当前默认项 : $(if ($envNow.ContainsKey('saved_entry')) { $envNow['saved_entry'] } else { 'windows' })"
        if ($envNow.ContainsKey('next_entry') -and $envNow['next_entry']) {
            Write-Host "  下次单次项 : $($envNow['next_entry'])"
        }
        Write-Host ""
        Write-Host "请选择要执行的操作："
        Write-Host "  1) 设置默认启动系统（固定默认 或 开启/关闭记住上次选择）"
        Write-Host "  2) 立即切换下次启动系统（单次生效并可重启）"
        Write-Host "  3) 增量追加或更新系统 (LibreELEC 分支 / LineageOS PC / Debian)"
        Write-Host "  4) 升级美化图形引导页（刷新 grubx64.efi 与 grub.cfg）"
        Write-Host "  5) 移除某个系统/分支"
        Write-Host "  6) 卸载多启动引导"
        if ($installedNow -contains "lineage") {
            Write-Host "  7) 修复/重建 LineageOS data.img（仅下载几十 KB 模板，免重下 2 GB 系统）"
        }
        Write-Host "  0) 退出"
        $act = Read-Host "请输入编号 [0]"
        switch ($act.Trim()) {
            "1" {
                $remFlag = $false
                $SetDefault = Prompt-DefaultBootChoice $installedNow ([ref]$remFlag)
                $explicitRememberOverride = $remFlag
            }
            "2" {
                $swList = @("windows") + $installedNow
                $pick = Read-Host "请输入目标 ($($swList -join '/'))"
                if ($swList -contains $pick.Trim().ToLowerInvariant()) {
                    $swScript = Join-Path $SwitchInstallDir "le-switch.ps1"
                    if (-not (Test-Path $swScript)) { $swScript = Join-Path $PSScriptRoot "le-switch.ps1" }
                    & $swScript $pick.Trim().ToLowerInvariant()
                }
                exit 0
            }
            "3" { $Update = [switch]$true }
            "4" { $RefreshBootloader = [switch]$true }
            "5" {
                if ($installedNow.Count -eq 0) { Fail-Exit "没有可移除的系统。" }
                $RemoveVariant = Read-Host "请输入要移除的系统 ($($installedNow -join '/'))"
            }
            "6" {
                $Uninstall = [switch]$true
                $ansP = Read-Host "是否同时删除 LE_BOOT 与 LE_STORAGE 分区？[y/N]"
                if ($ansP -match '^(y|Y|yes|YES)$') { $PurgePartitions = [switch]$true }
                & $PSCommandPath -Uninstall -PurgePartitions:$PurgePartitions
                exit 0
            }
            "7" {
                if ($installedNow -notcontains "lineage") { Fail-Exit "未安装 LineageOS PC。" }
                $LineageResetData = [switch]$true
            }
            default { exit 0 }
        }
    }
}

# ------------------------------------------------------------------------------
# 维护模式: -Update / -RemoveVariant / -SetDefault / -RefreshBootloader / -LineageResetData
# ------------------------------------------------------------------------------
if ($Update -or $RemoveVariant -or $SetDefault -or $RefreshBootloader -or $LineageResetData) {
    $leBootInfo = Find-ExistingLeBootVolume
    if (-not $leBootInfo) { Fail-Exit "未找到已安装的 LE_BOOT 分区，请先执行全新安装。" }
    $bootRoot = "$($leBootInfo.DriveLetter):"
    try {
        $metaPath = "$bootRoot\win-multiboot-meta.json"
        if (-not (Test-Path $metaPath)) { Fail-Exit "缺少元数据文件: $metaPath" }
        $meta = Get-Content $metaPath -Raw | ConvertFrom-Json
        $bootUuid = [string]$meta.BootUuid
        $storagePartUuid = if ($meta.PSObject.Properties["StoragePartUuid"]) { [string]$meta.StoragePartUuid } else { "" }
        $espUuid = if ($meta.PSObject.Properties["EspUuid"]) { [string]$meta.EspUuid } else { "" }
        $rememberOpt = if ($null -ne $explicitRememberOverride) { [bool]$explicitRememberOverride } elseif ($RememberLast) { $true } elseif ($meta.PSObject.Properties["RememberLast"]) { [bool]$meta.RememberLast } else { $false }
        $existingLineage = if ($meta.PSObject.Properties["Lineage"] -and $meta.Lineage -and $meta.Lineage.Installed) {
            @{
                Installed   = [bool]$meta.Lineage.Installed
                Flavor      = [string]$meta.Lineage.Flavor
                Version     = [string]$meta.Lineage.Version
                DriveLetter = [string]$meta.Lineage.DriveLetter
                Folder      = [string]$meta.Lineage.Folder
                InstallId   = [string]$meta.Lineage.InstallId
                DataSizeGB  = [int]$meta.Lineage.DataSizeGB
                NoNouveau   = [bool]$meta.Lineage.NoNouveau
            }
        } else { $null }
        $hadLineageBefore = ($null -ne $existingLineage -and $existingLineage.Installed)
        $existingDebian = if ($meta.PSObject.Properties["Debian"] -and $meta.Debian -and $meta.Debian.Installed) {
            @{
                Installed        = [bool]$meta.Debian.Installed
                Suite            = [string]$meta.Debian.Suite
                VersionNum       = if ($meta.Debian.PSObject.Properties["VersionNum"]) { [string]$meta.Debian.VersionNum } elseif ([string]$meta.Debian.Suite -eq "bookworm") { "12" } else { "13" }
                MirrorHost       = [string]$meta.Debian.MirrorHost
                ReserveGB        = if ($meta.Debian.PSObject.Properties["ReserveGB"]) { [int]$meta.Debian.ReserveGB } else { 0 }
                InstallId        = [string]$meta.Debian.InstallId
                HasFirmware      = if ($meta.Debian.PSObject.Properties["HasFirmware"]) { [bool]$meta.Debian.HasFirmware } else { (Test-Path "$bootRoot\debian-installer\firmware.cpio.gz") }
                FirmwarePackages = if ($meta.Debian.PSObject.Properties["FirmwarePackages"] -and $meta.Debian.FirmwarePackages) { @($meta.Debian.FirmwarePackages) } else { @() }
            }
        } else { $null }
        $hadDebianBefore = ($null -ne $existingDebian -and $existingDebian.Installed)
        $needEfiRefresh = [bool]$RefreshBootloader

        $grubenvPath = "$bootRoot\boot\grub\grubenv"
        $envMap = Read-GrubEnvMap $grubenvPath

        if ($RemoveVariant) {
            $rv = $RemoveVariant.Trim().ToLowerInvariant()
            if ($rv -notin @("hades", "flhs", "cb1", "lineage", "debian")) { Fail-Exit "无效版本: $rv (可选 hades/flhs/cb1/lineage/debian)" }
            if ($rv -eq "lineage") {
                if (-not $hadLineageBefore -and -not (Test-Path "$bootRoot\lineage")) {
                    Fail-Exit "未安装 LineageOS PC。"
                }
                if (Test-Path "$bootRoot\lineage") { Remove-Item -Recurse -Force "$bootRoot\lineage" }
                if ($existingLineage) {
                    $lDir = "$($existingLineage.DriveLetter):\$($existingLineage.Folder)"
                    if ((Test-Path $lDir) -and -not $Yes) {
                        $ansDel = Read-Host "是否同时删除 LineageOS 目录 ($lDir，含 Android 用户数据 data.img)？输入 YES 删除，其它保留"
                        if ($ansDel -eq "YES") {
                            Remove-Item -Recurse -Force $lDir
                            Write-Info "已删除 LineageOS 目录: $lDir"
                        } else {
                            Write-Info "已保留 LineageOS 目录与数据: $lDir"
                        }
                    } elseif ($existingLineage) {
                        Write-Info "已移除 LineageOS 启动项，数据目录保留在: $lDir"
                    }
                }
                $existingLineage = $null
                if ($envMap["saved_entry"] -eq "lineage") {
                    Write-GrubEnv1024 $grubenvPath "set" "saved_entry" "windows"
                }
                if ($envMap["next_entry"] -eq "lineage") {
                    Write-GrubEnv1024 $grubenvPath "unset" "next_entry" ""
                }
            } elseif ($rv -eq "debian") {
                if (-not $hadDebianBefore -and -not (Test-Path "$bootRoot\debian") -and -not (Test-Path "$bootRoot\debian-installer")) {
                    Fail-Exit "未配置 Debian。"
                }
                if (Test-Path "$bootRoot\debian-installer") { Remove-Item -Recurse -Force "$bootRoot\debian-installer" }
                if (Test-Path "$bootRoot\debian") { Remove-Item -Recurse -Force "$bootRoot\debian" }
                $existingDebian = $null
                if ($envMap["saved_entry"] -eq "debian") {
                    Write-GrubEnv1024 $grubenvPath "set" "saved_entry" "windows"
                }
                if ($envMap["next_entry"] -eq "debian") {
                    Write-GrubEnv1024 $grubenvPath "unset" "next_entry" ""
                }
                Write-Info "已移除 LE_BOOT 中的 Debian 引导与网络安装器（若 Debian 已安装到独立 Linux 分区，请在 Windows『磁盘管理』中按需手动删除）。"
            } else {
                $vPath = "$bootRoot\$rv"
                if (-not (Test-Path $vPath)) { Fail-Exit "未安装分支 $rv" }
                Remove-Item -Recurse -Force $vPath
                if ($envMap["saved_entry"] -eq "le-$rv") {
                    Write-GrubEnv1024 $grubenvPath "set" "saved_entry" "windows"
                }
                if ($envMap["next_entry"] -eq "le-$rv") {
                    Write-GrubEnv1024 $grubenvPath "unset" "next_entry" ""
                }
                Write-Info "已移除分支引导文件: $vPath（LE_STORAGE 中的 $rv 目录保留）"
            }
        } elseif ($Update) {
            $selected = Parse-SelectedVariants $Variants
            $selectedLe = @($selected | Where-Object { $_ -notin @("lineage", "debian") })
            $wantLineage = ($selected -contains "lineage")
            $wantDebian = ($selected -contains "debian")
            if ($selectedLe.Count -gt 0 -and [string]::IsNullOrWhiteSpace($storagePartUuid)) {
                Fail-Exit "当前 LE_BOOT 未创建 LE_STORAGE 分区，无法通过 -Update 追加 LibreELEC 分支。"
            }
            $tarMap = Match-OfflineTars
            foreach ($v in $selectedLe) {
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
                    Download-WithFallback $rel.Url $dlTemp -MultiThread
                    $localTar = $dlTemp
                }
                Extract-And-VerifyTar $v $localTar $verLabel $bootRoot
                if ($dlTemp -and (Test-Path $dlTemp)) { Remove-Item -Force $dlTemp -ErrorAction SilentlyContinue }
            }
            if ($wantLineage) {
                $lOpt = Prompt-LineageOptions ([string]$meta.SourceDrive) $hadLineageBefore $existingLineage
                $lVol = Get-Volume -DriveLetter $lOpt.DriveLetter
                if ($lVol.SizeRemaining -lt 10GB) {
                    Fail-Exit "$($lOpt.DriveLetter): 可用空间不足 ($([math]::Round($lVol.SizeRemaining/1GB,1)) GB)，更新/解压 LineageOS 至少需预留 10 GB。"
                }
                $shaUpd = Join-Path $env:TEMP ("le-win-sha-upd-" + [guid]::NewGuid().ToString("N") + ".txt")
                try {
                    try { Download-WithFallback "https://github.com/$SelfRepo/releases/download/multiboot-tools/SHA256SUMS.txt" $shaUpd } catch {}
                    $lStage = Stage-LineageArtifacts $lOpt $shaUpd
                    $existingLineage = Apply-StagedLineage $lOpt $lStage $bootRoot
                } finally {
                    Remove-Item -Force $shaUpd -ErrorAction SilentlyContinue
                }
                if (-not $hadLineageBefore) { $needEfiRefresh = $true }
            }
            if ($wantDebian) {
                if (-not $hadDebianBefore) {
                    $freeGptDisk = Get-Disk | Where-Object { $_.PartitionStyle -eq "GPT" -and $_.LargestFreeExtent -ge 12GB } | Select-Object -First 1
                    if (-not $freeGptDisk) {
                        Write-Warn "当前所有 GPT 磁盘均未检测到 >= 12 GB 的连续未分配空间。"
                        Write-Warn "您仍可先将 Debian 安装器写入 LE_BOOT，然后在 Windows『磁盘管理』中压缩出 >= 12 GB (推荐 32 GB) 未分配空间后再重启安装。"
                        if (-not $Yes) {
                            $ansCont = Read-Host "是否继续将 Debian 安装器写入 LE_BOOT？[Y/n]"
                            if ($ansCont -match '^(n|N|no|NO)$') { Fail-Exit "用户取消追加 Debian。" }
                        }
                    } else {
                        Write-Info "检测到磁盘 #$($freeGptDisk.Number) 存在 $([math]::Round($freeGptDisk.LargestFreeExtent/1GB,1)) GB 连续未分配空间，可供 Debian 装机使用。"
                    }
                }
                $dOpt = Prompt-DebianOptions $hadDebianBefore $existingDebian 0
                if (-not $Yes) {
                    Test-WindowsFastStartup ($env:SystemDrive.TrimEnd(":")) $true "快速启动可能使部分双系统无线网卡 (如 MediaTek MT7921e) 固件状态残留导致 Debian 识别异常，建议关闭。"
                }
                $dStage = Stage-DebianInstaller $dOpt
                $existingDebian = Apply-StagedDebianInstaller $dOpt $dStage $bootRoot $bootUuid
                if (-not $hadDebianBefore -or -not (Test-Path "$bootRoot\boot\grub\grub.cfg")) { $needEfiRefresh = $true }
            }
        } elseif ($LineageResetData) {
            if (-not $hadLineageBefore) { Fail-Exit "未找到已安装的 LineageOS PC 记录，无法重建 data.img。" }
            $lDir = "$($existingLineage.DriveLetter):\$($existingLineage.Folder)"
            $targetGb = if ($LineageDataSizeGB -gt 0) { $LineageDataSizeGB } elseif ($existingLineage.DataSizeGB -gt 0) { [int]$existingLineage.DataSizeGB } else { 32 }
            $dataImgPath = Join-Path $lDir "data.img"
            if (-not $Yes) {
                $hasBooted = (Test-Path (Join-Path $lDir "metadata\pc-logs\boot-1"))
                if ($hasBooted) {
                    $ansR = Read-Host "确认删除并重建 $dataImgPath (${targetGb} GB，将清空 Android 用户数据)？输入 YES 确认"
                    if ($ansR -ne "YES") { Fail-Exit "用户取消。" }
                } else {
                    Write-Info "检测到尚未成功启动过 Android，将直接用已修复的模板重建 $dataImgPath (${targetGb} GB)..."
                }
            }
            $tplName = "ext4-data-${targetGb}g.exs.gz"
            $tplTmp = Join-Path $env:TEMP ("le-reset-ext4-${targetGb}g-" + [guid]::NewGuid().ToString("N") + ".exs.gz")
            try {
                $shaPath = Get-CachedShaSumsPath
                Download-WithFallback "https://github.com/$SelfRepo/releases/download/multiboot-tools/$tplName" $tplTmp
                if ($shaPath -and (Test-Path $shaPath)) {
                    $line = Get-Content $shaPath | Where-Object { $_ -match "^([0-9a-fA-F]{64})\s+\*?$([regex]::Escape($tplName))$" } | Select-Object -First 1
                    if ($line) {
                        $exp = ($line -split '\s+')[0].ToLowerInvariant()
                        $act = (Get-FileHash -Algorithm SHA256 -Path $tplTmp).Hash.ToLowerInvariant()
                        if ($exp -ne $act) { Fail-Exit "$tplName SHA256 校验失败: 期望 $exp 实际 $act" }
                    }
                }
                New-Item -ItemType Directory -Path (Join-Path $lDir "metadata") -Force | Out-Null
                Write-Info "正在重建 ${targetGb} GB 稀疏 ext4 镜像: $dataImgPath ..."
                Expand-SparseExt4Template $tplTmp $dataImgPath
                $existingLineage.DataSizeGB = $targetGb
                Write-Info "data.img 重建完成！现在可直接重启选择 LineageOS PC 进入系统。"
            } finally {
                Remove-Item -Force $tplTmp -ErrorAction SilentlyContinue
            }
        }

        $installed = @{}
        foreach ($v in @("hades", "flhs", "cb1")) {
            if (Test-Path "$bootRoot\$v\KERNEL") {
                $ver = if (Test-Path "$bootRoot\$v\VERSION") { (Get-Content "$bootRoot\$v\VERSION" -TotalCount 1).Trim() } else { "installed" }
                $installed[$v] = $ver
            }
        }
        $hasLineage = ($null -ne $existingLineage -and [bool]$existingLineage.Installed)
        $hasDebian = ($null -ne $existingDebian -and [bool]$existingDebian.Installed)
        if ($hasDebian) {
            $VariantMeta["debian"].Title = "Debian $($existingDebian.VersionNum) ($($existingDebian.Suite)) GNU/Linux"
        }

        $effectiveDefault = $DefaultVariant
        if ($SetDefault) {
            $sd = $SetDefault.Trim().ToLowerInvariant()
            if ($sd -notin @("windows", "hades", "flhs", "cb1", "lineage", "debian")) { Fail-Exit "-SetDefault 无效: $SetDefault (可选 windows/hades/flhs/cb1/lineage/debian)" }
            if ($sd -eq "lineage" -and -not $hasLineage) {
                Fail-Exit "LineageOS PC 尚未安装，无法设为默认启动项。"
            }
            if ($sd -eq "debian" -and -not $hasDebian) {
                Fail-Exit "Debian 尚未配置，无法设为默认启动项。"
            }
            if ($sd -notin @("windows", "lineage", "debian") -and -not $installed.ContainsKey($sd)) {
                Fail-Exit "分支 '$sd' 尚未安装，无法设为默认启动项。"
            }
            $effectiveDefault = $sd
            $targetGrubId = switch ($sd) {
                "windows" { "windows" }
                "lineage" { "lineage" }
                "debian"  { "debian" }
                default   { "le-$sd" }
            }
            Write-GrubEnv1024 $grubenvPath "set" "saved_entry" $targetGrubId
            Write-GrubEnv1024 $grubenvPath "unset" "next_entry" ""
            Write-Info "已将默认启动系统设置为: $targetGrubId (记住上次选择: $rememberOpt)"
        } elseif (-not $PSBoundParameters.ContainsKey("DefaultVariant") -and $envMap.ContainsKey("saved_entry")) {
            $curSaved = $envMap["saved_entry"]
            if ($curSaved -eq "windows") {
                $effectiveDefault = "windows"
            } elseif ($curSaved -eq "lineage" -and $hasLineage) {
                $effectiveDefault = "lineage"
            } elseif ($curSaved -eq "debian" -and $hasDebian) {
                $effectiveDefault = "debian"
            } elseif ($curSaved -match '^le-(hades|flhs|cb1)$' -and $installed.ContainsKey($Matches[1])) {
                $effectiveDefault = $Matches[1]
            }
        } elseif ($effectiveDefault -eq "lineage" -and -not $hasLineage) {
            $effectiveDefault = "windows"
        } elseif ($effectiveDefault -eq "debian" -and -not $hasDebian) {
            $effectiveDefault = "windows"
        } elseif ($effectiveDefault -notin @("windows", "lineage", "debian") -and -not $installed.ContainsKey($effectiveDefault)) {
            $effectiveDefault = "windows"
        }

        if ($needEfiRefresh) {
            $grubTempRef = Join-Path $env:TEMP ("le-win-grubx64-" + [guid]::NewGuid().ToString("N") + ".efi")
            $shaTempRef = Join-Path $env:TEMP ("le-win-sha-" + [guid]::NewGuid().ToString("N") + ".txt")
            try {
                if ($GrubEfi) {
                    if (-not (Test-Path $GrubEfi)) { Fail-Exit "指定的 -GrubEfi 不存在: $GrubEfi" }
                    Copy-Item -Force $GrubEfi $grubTempRef
                } else {
                    $grubUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/grubx64.efi"
                    Download-WithFallback $grubUrl $grubTempRef -MultiThread
                    $shaUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/SHA256SUMS.txt"
                    try {
                        Download-WithFallback $shaUrl $shaTempRef
                        $shaLine = Get-Content $shaTempRef | Where-Object { $_ -match '^[0-9a-fA-F]{64}\s+\*?grubx64\.efi$' } | Select-Object -First 1
                        if ($shaLine) {
                            $expSha = ($shaLine -split '\s+')[0].ToLowerInvariant()
                            $actSha = (Get-FileHash -Algorithm SHA256 -Path $grubTempRef).Hash.ToLowerInvariant()
                            if ($expSha -ne $actSha) { Fail-Exit "grubx64.efi SHA256 校验失败" }
                        }
                    } catch {
                        if ($_.Exception.Message -like "*SHA256 校验失败*") { throw }
                    }
                }
                if (-not (Test-ValidEfiBinary $grubTempRef)) { Fail-Exit "下载的 grubx64.efi 无效！" }
                $esp = Get-EspPartition
                $espMount = Mount-EspTemporary $esp
                try {
                    if (-not $espUuid) { try { $espUuid = Get-FatVolumeUuid $espMount.Letter } catch {} }
                    $efiDestDir = "$($espMount.Letter):\EFI\libreelec"
                    New-Item -ItemType Directory -Path $efiDestDir -Force | Out-Null
                    Copy-Item -Force $grubTempRef "$efiDestDir\grubx64.efi"
                    Write-Info "已刷新 ESP 引导器: $efiDestDir\grubx64.efi"
                } finally {
                    Dismount-EspTemporary $espMount
                }
                if ($meta.BcdId -and ([string]$meta.BcdId -match '^\{[0-9a-fA-F-]{36}\}$')) {
                    try { bcdedit /set "{fwbootmgr}" displayorder "$($meta.BcdId)" /addfirst 2>&1 | Out-Null } catch {}
                }
            } finally {
                Remove-Item -Force $grubTempRef -ErrorAction SilentlyContinue
                Remove-Item -Force $shaTempRef -ErrorAction SilentlyContinue
            }
            Write-Utf8LfFile "$bootRoot\le-switch.sh" (Get-InLeSwitchScriptText)
            $localSwUpd = Join-Path $PSScriptRoot "le-switch.ps1"
            if (Test-Path $localSwUpd) {
                New-Item -ItemType Directory -Path $SwitchInstallDir -Force | Out-Null
                Copy-Item -Force $localSwUpd "$SwitchInstallDir\le-switch.ps1"
            } else {
                try {
                    New-Item -ItemType Directory -Path $SwitchInstallDir -Force | Out-Null
                    Download-WithFallback "https://github.com/$SelfRepo/releases/download/multiboot-tools/le-switch.ps1" "$SwitchInstallDir\le-switch.ps1"
                } catch {}
            }
        }

        Write-Utf8LfFile "$bootRoot\boot\grub\grub.cfg" (Build-GrubCfg $bootUuid $storagePartUuid $effectiveDefault $installed $espUuid $rememberOpt $existingLineage $existingDebian)
        Sync-HadesGrubMirror $bootRoot $bootUuid $storagePartUuid $installed
        $metaNew = @{
            BootUuid        = $bootUuid
            StoragePartUuid = $storagePartUuid
            EspUuid         = $espUuid
            BcdId           = [string]$meta.BcdId
            SourceDrive     = [string]$meta.SourceDrive
            RememberLast    = [bool]$rememberOpt
            Lineage         = $existingLineage
            Debian          = $existingDebian
        } | ConvertTo-Json -Depth 4
        Write-Utf8LfFile $metaPath $metaNew
        New-Item -ItemType Directory -Path $SwitchInstallDir -Force | Out-Null
        Write-Utf8LfFile "$SwitchInstallDir\win-multiboot-meta.json" $metaNew
        $summaryList = @($installed.Keys)
        if ($hasLineage) { $summaryList += "lineage" }
        if ($hasDebian) { $summaryList += "debian" }
        Write-Info "配置已更新，当前已装系统: $(if ($summaryList.Count -gt 0) { $summaryList -join ', ' } else { '(无)' })"
    } finally {
        if ($leBootInfo.TempAssigned) {
            $leBootInfo.Partition | Remove-PartitionAccessPath -AccessPath "$($leBootInfo.DriveLetter):\" -ErrorAction SilentlyContinue
        }
        if ($script:CachedShaSumsPath) { Remove-Item -Force $script:CachedShaSumsPath -ErrorAction SilentlyContinue }
    }
    exit 0
}

# 全新安装流程
if (Get-Volume -FileSystemLabel "LE_BOOT" -ErrorAction SilentlyContinue) {
    Fail-Exit "检测到已存在 LE_BOOT 分区！如需追加或更新系统请加 -Update；如需重装请先运行 -Uninstall -PurgePartitions。"
}

$selected = Parse-SelectedVariants $Variants
$selectedLe = @($selected | Where-Object { $_ -notin @("lineage", "debian") })
$wantLineage = ($selected -contains "lineage")
$wantDebian = ($selected -contains "debian")
$needStorage = ($selectedLe.Count -gt 0)

if (-not $needStorage -and -not $PSBoundParameters.ContainsKey("BootSizeGB")) {
    $BootSizeGB = 1
}

if (-not $PSBoundParameters.ContainsKey("DefaultVariant") -and -not $RememberLast -and -not $Yes) {
    $remTemp = $false
    $DefaultVariant = Prompt-DefaultBootChoice $selected ([ref]$remTemp)
    if ($remTemp) { $RememberLast = [switch]$true }
}
if ($DefaultVariant -ne "windows" -and ($selected -notcontains $DefaultVariant)) {
    Fail-Exit "默认启动项 '$DefaultVariant' 不在所选安装系统 ($($selected -join ', ')) 中。"
}
$minBootGB = if (-not $needStorage) { 1 } elseif ($selectedLe.Count -eq 1) { 2 } else { 3 }
if ($PSBoundParameters.ContainsKey("BootSizeGB")) {
    if ($BootSizeGB -lt $minBootGB) { Fail-Exit "当前系统组合 BootSizeGB 至少需要 ${minBootGB} GB。" }
    if ($BootSizeGB -gt 32) { Fail-Exit "Windows FAT32 格式化限制 BootSizeGB 最大为 32 GB。" }
}
if ($needStorage -and $PSBoundParameters.ContainsKey("StorageSizeGB") -and $StorageSizeGB -lt 4) {
    Fail-Exit "StorageSizeGB 至少需要 4 GB。"
}

$tarMap = Match-OfflineTars

# 检査 Secure Boot
try {
    if (Confirm-SecureBootUEFI) {
        Write-Warn "检测到主板当前开启了 Secure Boot！安装完成后请在 BIOS 中关闭 Secure Boot，否则无法引导系统及 grubx64.efi。"
    }
} catch {}

# 选择并检査用于无损压缩腾出 LE_BOOT (+ LE_STORAGE / Debian 空间) 的 NTFS 分区
if (-not $SourceDrive) {
    Write-Host ""
    Write-Host "当前可用本地磁盘卷：" -ForegroundColor Yellow
    Get-Volume | Where-Object { $_.DriveLetter -and $_.FileSystem -eq "NTFS" -and $_.DriveType -eq "Fixed" } |
        Select-Object DriveLetter, FileSystemLabel, @{N="SizeGB";E={[math]::Round($_.Size/1GB,1)}}, @{N="FreeGB";E={[math]::Round($_.SizeRemaining/1GB,1)}} |
        Format-Table -AutoSize | Out-Host
    $partPieces = @("LE_BOOT")
    if ($needStorage) { $partPieces += "LE_STORAGE" }
    if ($wantDebian) { $partPieces += "Debian未分配空间" }
    $partDesc = $partPieces -join " + "
    $SourceDrive = Read-Host "请输入用于无损压缩腾出 $partDesc 的 NTFS 盘符 (如 D 或 C)"
}
$SourceDrive = $SourceDrive.Trim().TrimEnd(":").ToUpperInvariant()

$srcVol = Get-Volume -DriveLetter $SourceDrive -ErrorAction SilentlyContinue
if (-not $srcVol -or $srcVol.FileSystem -ne "NTFS" -or $srcVol.DriveType -ne "Fixed") {
    Fail-Exit "${SourceDrive}: 不是本地固定 NTFS 卷。"
}
$srcPart = Get-Partition -DriveLetter $SourceDrive -ErrorAction SilentlyContinue
if (-not $srcPart -or $srcPart.Type -ne "Basic") { Fail-Exit "找不到或不支持的分区 ${SourceDrive}:" }
$srcDisk = Get-Disk -Number $srcPart.DiskNumber
if ($srcDisk.PartitionStyle -ne "GPT") {
    Fail-Exit "${SourceDrive}: 所在磁盘并非 GPT 分区表（当前: $($srcDisk.PartitionStyle)），不支持 UEFI 共存。"
}
Test-DriveBitLockerClean $SourceDrive

$alignMarginBytes = [int64]16MB
$sup = Get-PartitionSupportedSize -DiskNumber $srcPart.DiskNumber -PartitionNumber $srcPart.PartitionNumber
$shrinkableBytes = $srcPart.Size - $sup.SizeMin
$osLetter = $env:SystemDrive.TrimEnd(":").ToUpperInvariant()
$minKeepBytes = if ($SourceDrive -eq $osLetter) { [int64]10GB } else { [int64]1GB }
$maxShrinkBytes = [math]::Min(($shrinkableBytes - $alignMarginBytes), ($srcVol.SizeRemaining - $minKeepBytes))
$maxShrinkGB = [int][math]::Floor($maxShrinkBytes / 1GB)

$minStorageReq = if ($needStorage) { 4 } else { 0 }
$minDebReq = if ($wantDebian) { 12 } else { 0 }
$minNeededTotal = $minBootGB + $minStorageReq + $minDebReq
if ($maxShrinkGB -lt $minNeededTotal) {
    Fail-Exit "${SourceDrive}: 当前可安全缩容上限约为 $([math]::Max(0, $maxShrinkGB)) GB，不足最小需求 ${minNeededTotal} GB。"
}

if ($needStorage -and -not $Yes) {
    if (-not $PSBoundParameters.ContainsKey("BootSizeGB")) {
        $maxBootPrompt = [math]::Min(32, ($maxShrinkGB - $minStorageReq - $minDebReq))
        $bootPresets = if ($minBootGB -le 2) { "常用推荐: 2 GB (单分支紧凑) / 4 GB (默认) / 6 GB / 8 GB" } else { "常用推荐: 3 GB (紧凑) / 4 GB (默认) / 6 GB / 8 GB" }
        $BootSizeGB = Read-SizeGBChoice "请设置引导分区 LE_BOOT (FAT32，存放内核与 SYSTEM) 的大小：" "$bootPresets；${SourceDrive}: 当前可用缩容总额上限约 $maxShrinkGB GB" 4 $minBootGB $maxBootPrompt
    }
    if (-not $PSBoundParameters.ContainsKey("StorageSizeGB")) {
        $maxStoragePrompt = $maxShrinkGB - $BootSizeGB - $minDebReq
        $storageHint = "常用推荐: 8 GB / 16 GB (默认) / 32 GB / 64 GB / 128 GB；${SourceDrive}: 剩余可分配上限 ${maxStoragePrompt} GB"
        if ($wantLineage) {
            $storageHint += "`n[提示] 若 LineageOS 也要放在 ${SourceDrive}:，请为 Android 预留至少 12 GB+ 空间。"
        }
        $StorageSizeGB = Read-SizeGBChoice "请设置存储分区 LE_STORAGE (ext4，存放插件/海报墙缓存/配置) 的大小：" $storageHint 16 4 $maxStoragePrompt
    }
} elseif (-not $needStorage -and -not $Yes -and -not $PSBoundParameters.ContainsKey("BootSizeGB")) {
    # 纯 LineageOS / Debian 模式保持默认 1 GB（如有需要仍可在命令行传 -BootSizeGB）
    $BootSizeGB = 1
}

if ($BootSizeGB -lt $minBootGB) { Fail-Exit "当前系统组合 BootSizeGB 至少需要 ${minBootGB} GB。" }
if ($BootSizeGB -gt 32) { Fail-Exit "Windows FAT32 格式化限制 BootSizeGB 最大为 32 GB。" }
if ($needStorage -and $StorageSizeGB -lt 4) { Fail-Exit "StorageSizeGB 至少需要 4 GB。" }

$debianOpt = $null
$debReserveGB = 0
if ($wantDebian) {
    $maxDebReserve = $maxShrinkGB - $BootSizeGB - $(if ($needStorage) { $StorageSizeGB } else { 0 })
    if ($maxDebReserve -lt 12) {
        Fail-Exit "${SourceDrive}: 在扣减 LE_BOOT(${BootSizeGB}GB) 后剩余可缩容空间仅 ${maxDebReserve} GB，不足 Debian 最小需求 12 GB。"
    }
    $debianOpt = Prompt-DebianOptions $false $null $maxDebReserve
    $debReserveGB = $debianOpt.ReserveGB
}

$shrinkGB = $BootSizeGB + $(if ($needStorage) { $StorageSizeGB } else { 0 }) + $debReserveGB
$needTotalBytes = [int64]$shrinkGB * 1GB
$newSrcSize = [int64]([math]::Floor(($srcPart.Size - $needTotalBytes - $alignMarginBytes) / 1MB) * 1MB)
if ($newSrcSize -lt $sup.SizeMin) {
    Fail-Exit "${SourceDrive}: 可安全压缩空间不足！需要约 $([math]::Round(($needTotalBytes + $alignMarginBytes)/1GB,2)) GB，当前可压缩 $([math]::Round($shrinkableBytes/1GB,1)) GB。"
}
$estRemainingFree = $srcVol.SizeRemaining - ($srcPart.Size - $newSrcSize)
if ($estRemainingFree -lt $minKeepBytes) {
    Fail-Exit "${SourceDrive}: 压缩后剩余可用空间将低于安全下限 ($([math]::Round($minKeepBytes/1GB,0)) GB)，已拒绝操作。"
}

$lineageOpt = $null
if ($wantLineage) {
    $lineageOpt = Prompt-LineageOptions $SourceDrive $false $null
    $lVol = Get-Volume -DriveLetter $lineageOpt.DriveLetter
    $lFreeAfterShrink = if ($lineageOpt.DriveLetter -eq $SourceDrive) {
        $lVol.SizeRemaining - ($srcPart.Size - $newSrcSize)
    } else {
        $lVol.SizeRemaining
    }
    if ($lFreeAfterShrink -lt [int64]12GB) {
        Fail-Exit "$($lineageOpt.DriveLetter): 剩余可用空间不足 ($([math]::Round($lFreeAfterShrink/1GB,1)) GB)！存放 LineageOS 至少需要预留 12 GB。"
    }
    if ($lFreeAfterShrink -lt ([int64](6 + $lineageOpt.DataSizeGB) * 1GB)) {
        Write-Warn "$($lineageOpt.DriveLetter): 剩余可用空间 ($([math]::Round($lFreeAfterShrink/1GB,1)) GB) 小于 system.img + 满额 data.img ($($lineageOpt.DataSizeGB) GB)，稀疏镜像日常可正常使用，请避免装满该磁盘。"
    }
}

if ($debianOpt -and -not ($lineageOpt -and $lineageOpt.DriveLetter -eq $osLetter)) {
    Test-WindowsFastStartup $osLetter (-not $Yes) "快速启动可能使部分双系统无线网卡 (如 MediaTek MT7921e) 固件状态残留导致 Debian 识别异常，建议关闭以保证 WiFi 稳定。"
}

if (-not $Yes) {
    Write-Host ""
    $layoutParts = @("LE_BOOT(${BootSizeGB}GB)")
    if ($needStorage) { $layoutParts += "LE_STORAGE(${StorageSizeGB}GB)" }
    if ($debianOpt) { $layoutParts += "Debian未分配空间($($debianOpt.ReserveGB)GB)" }
    Write-Host "即将从 ${SourceDrive}: 末尾无损压缩 ${shrinkGB} GB，分配为: $($layoutParts -join ' + ')，" -ForegroundColor Yellow
    Write-Host "并部署以下系统: $($selected -join ', ')。" -ForegroundColor Yellow
    if ($lineageOpt) {
        Write-Host "LineageOS PC ($($lineageOpt.Flavor)) 将存放于 $($lineageOpt.DriveLetter):\$($lineageOpt.Folder) (data.img 稀疏容量 $($lineageOpt.DataSizeGB) GB)。" -ForegroundColor Yellow
    }
    if ($debianOpt) {
        $fwPlan = if ($debianOpt.FirmwarePackages.Count -gt 0) { " | 无线固件: $($debianOpt.FirmwarePackages -join ', ')" } else { "" }
        Write-Host "Debian $($debianOpt.VersionNum) ($($debianOpt.Suite)) 安装源为 $($debianOpt.MirrorHost)${fwPlan}，末尾将保留 $($debianOpt.ReserveGB) GB 连续未分配空间。" -ForegroundColor Yellow
    }
    Write-Host "原 Windows 数据不会清除，但强烈建议重要数据先备份。" -ForegroundColor Yellow
    $ans = Read-Host "请输入 YES 确认开始"
    if ($ans -ne "YES") { Fail-Exit "用户取消。" }
}

# 1. 先拉取并校验 LibreELEC .tar、Debian 安装器与 grubx64.efi（避免修改分区后因网络失败）
$tempDlFiles = @()
$readyTars = @{}
$installedVers = @{}
$grubTemp = Join-Path $env:TEMP ("le-win-grubx64-" + [guid]::NewGuid().ToString("N") + ".efi")
$shaTemp = Join-Path $env:TEMP ("le-win-sha-" + [guid]::NewGuid().ToString("N") + ".txt")
$bootPart = $null
$bootLetter = ""
$bootLetterAssigned = $false
$lineageStage = $null
$debianStage = $null

try {
    foreach ($v in $selectedLe) {
        if ($tarMap[$v]) {
            if (-not (Test-Path $tarMap[$v])) { Fail-Exit "离线包不存在: $($tarMap[$v])" }
            $readyTars[$v] = $tarMap[$v]
            $installedVers[$v] = "local:$(Split-Path -Leaf $tarMap[$v])"
        } else {
            $rel = Resolve-ReleaseAsset $v
            $installedVers[$v] = $rel.Tag
            $dlPath = Join-Path $env:TEMP "le-$v-$($rel.Tag).tar"
            Download-WithFallback $rel.Url $dlPath -MultiThread
            $tempDlFiles += $dlPath
            $readyTars[$v] = $dlPath
        }
        Extract-And-VerifyTar $v $readyTars[$v] $installedVers[$v] ""
    }

    if ($debianOpt) {
        $debianStage = Stage-DebianInstaller $debianOpt
    }

    if ($GrubEfi) {
        if (-not (Test-Path $GrubEfi)) { Fail-Exit "指定的 -GrubEfi 不存在: $GrubEfi" }
        Copy-Item -Force $GrubEfi $grubTemp
    } else {
        $grubUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/grubx64.efi"
        Download-WithFallback $grubUrl $grubTemp -MultiThread
        $shaUrl = "https://github.com/$SelfRepo/releases/download/multiboot-tools/SHA256SUMS.txt"
        try {
            Download-WithFallback $shaUrl $shaTemp
            $shaLine = Get-Content $shaTemp | Where-Object { $_ -match '^[0-9a-fA-F]{64}\s+\*?grubx64\.efi$' } | Select-Object -First 1
            if ($shaLine) {
                $expSha = ($shaLine -split '\s+')[0].ToLowerInvariant()
                $actSha = (Get-FileHash -Algorithm SHA256 -Path $grubTemp).Hash.ToLowerInvariant()
                if ($expSha -ne $actSha) {
                    Fail-Exit "grubx64.efi SHA256 校验失败: 期望 $expSha 实际 $actSha"
                }
                Write-Info "grubx64.efi SHA256 校验通过 ($actSha)"
            }
        } catch {
            if ($_.Exception.Message -like "*SHA256 校验失败*") { throw }
            Write-Warn "未能获取 SHA256SUMS.txt，仅执行 PE32+ EFI 头校验。"
        }
    }
    if (-not (Test-ValidEfiBinary $grubTemp)) {
        Fail-Exit "grubx64.efi 不是有效的 x86_64 EFI 可执行文件（可能下载到了错误页面），已中止！"
    }

    # 若 LineageOS 放在其他 NTFS 盘 (非 $SourceDrive)，提前拉取校验以防改完分区后网络失败
    if ($lineageOpt -and $lineageOpt.DriveLetter -ne $SourceDrive) {
        $lineageStage = Stage-LineageArtifacts $lineageOpt $shaTemp
    }

    # 2. 压缩 NTFS 分区并创建 LE_BOOT (+ 可选 LE_STORAGE；Debian 预留空间保留为末尾未分配区域)
    Write-Info "正在无损压缩 ${SourceDrive}: ..."
    Resize-Partition -DiskNumber $srcPart.DiskNumber -PartitionNumber $srcPart.PartitionNumber -Size $newSrcSize

    $bootLetter = Get-UnusedDriveLetter
    Write-Info "创建 FAT32 引导分区 LE_BOOT (${BootSizeGB} GB, 临时盘符 ${bootLetter}:)..."
    $bootPart = New-Partition -DiskNumber $srcPart.DiskNumber -Size ([int64]$BootSizeGB * 1GB) -DriveLetter $bootLetter
    $bootLetterAssigned = $true
    Format-Volume -DriveLetter $bootLetter -FileSystem FAT32 -NewFileSystemLabel "LE_BOOT" -Confirm:$false | Out-Null
    $bootUuid = Get-FatVolumeUuid $bootLetter

    $storagePartUuid = ""
    if ($needStorage) {
        Write-Info "创建 Linux 数据分区 LE_STORAGE (${StorageSizeGB} GB, GPT Linux Data)..."
        $storagePart = New-Partition -DiskNumber $srcPart.DiskNumber -Size ([int64]$StorageSizeGB * 1GB) -GptType '{0fc63daf-8483-4772-8e79-3d69d8477de4}'
        $storagePartUuid = ($storagePart.Guid -replace '[{}]', '').ToLowerInvariant()
    }
    if ($debianOpt) {
        Write-Info "已在磁盘末尾完整保留 $($debianOpt.ReserveGB) GB 连续未分配空间，供 Debian 图形安装器自动识别分区。"
    }

    # 3. 写入 LibreELEC 内核/SYSTEM、辅助脚本与初始 grubenv
    $bootRoot = "${bootLetter}:"
    foreach ($v in $selectedLe) {
        Extract-And-VerifyTar $v $readyTars[$v] $installedVers[$v] $bootRoot
    }
    if ($needStorage) {
        Write-Utf8LfFile "$bootRoot\mount-storage.sh" (Get-MountStorageScriptText)
    }
    Write-Utf8LfFile "$bootRoot\le-switch.sh" (Get-InLeSwitchScriptText)
    $defGrubId = switch ($DefaultVariant) {
        "windows" { "windows" }
        "lineage" { "lineage" }
        "debian"  { "debian" }
        default   { "le-$DefaultVariant" }
    }
    Write-InitialGrubEnv "$bootRoot\boot\grub\grubenv" $defGrubId

    # 4. 备份 BCD，复制 grubx64.efi 到 Windows ESP 并注册 UEFI 启动项
    New-Item -ItemType Directory -Path $SwitchInstallDir -Force | Out-Null
    $bcdBak = Join-Path $SwitchInstallDir ("bcd-backup-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".bak")
    $bakOut = (bcdedit /export "$bcdBak" 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { Fail-Exit "导出 BCD 备份失败，中止修改 UEFI 启动项: $bakOut" }
    Write-Info "已备份当前 Windows BCD 至: $bcdBak"

    $esp = Get-EspPartition
    $espMount = Mount-EspTemporary $esp
    $espUuid = ""
    $bcdId = ""
    try {
        try { $espUuid = Get-FatVolumeUuid $espMount.Letter } catch { $espUuid = "" }
        $efiDestDir = "$($espMount.Letter):\EFI\libreelec"
        New-Item -ItemType Directory -Path $efiDestDir -Force | Out-Null
        Copy-Item -Force $grubTemp "$efiDestDir\grubx64.efi"

        $copyOut = (bcdedit /copy "{bootmgr}" /d "LibreELEC MultiBoot" 2>&1 | Out-String)
        $m = [regex]::Match($copyOut, '\{[0-9a-fA-F-]{36}\}')
        if ($LASTEXITCODE -ne 0 -or -not $m.Success) { Fail-Exit "bcdedit 注册 UEFI 启动项失败: $copyOut" }
        $bcdId = $m.Value
        try {
            $setOut = (bcdedit /set "$bcdId" path "\EFI\libreelec\grubx64.efi" 2>&1 | Out-String)
            if ($LASTEXITCODE -ne 0) { throw "bcdedit /set path 失败: $setOut" }
            $ordOut = (bcdedit /set "{fwbootmgr}" displayorder "$bcdId" /addfirst 2>&1 | Out-String)
            if ($LASTEXITCODE -ne 0) { throw "bcdedit /set displayorder 失败: $ordOut" }
        } catch {
            bcdedit /delete "$bcdId" /f 2>&1 | Out-Null
            throw
        }
    } finally {
        Dismount-EspTemporary $espMount
    }

    # 5. 部署 Debian 网络安装器与 preseed
    $debianCfg = $null
    if ($debianOpt) {
        $debianCfg = Apply-StagedDebianInstaller $debianOpt $debianStage $bootRoot $bootUuid
        $debianStage = $null
        if ($DefaultVariant -ne "debian" -and -not $RememberLast) {
            $setDebOnce = $false
            if ($Yes) {
                $setDebOnce = $true
            } else {
                $ansDebOnce = Read-Host "是否设置下次重启自动进入 Debian 安装界面（仅一次生效，不影响默认项 $DefaultVariant）？[Y/n]"
                if ([string]::IsNullOrWhiteSpace($ansDebOnce) -or $ansDebOnce -match '^(y|Y|yes|YES)$') {
                    $setDebOnce = $true
                }
            }
            if ($setDebOnce) {
                Write-GrubEnv1024 "$bootRoot\boot\grub\grubenv" "set" "next_entry" "debian"
                Write-Info "已设定下次开机单次直达 Debian 安装界面。"
            }
        }
    }

    # 6. 若选择安装 LineageOS，且此前因同盘压缩延后拉取，则先保存基础元数据与 grub.cfg，再部署 LineageOS
    $lineageCfg = $null
    if ($lineageOpt) {
        if (-not $lineageStage) {
            $earlyMeta = @{
                BootUuid        = $bootUuid
                StoragePartUuid = $storagePartUuid
                EspUuid         = $espUuid
                BcdId           = $bcdId
                SourceDrive     = $SourceDrive
                RememberLast    = [bool]$RememberLast
                Lineage         = $null
                Debian          = $debianCfg
            } | ConvertTo-Json -Depth 4
            Write-Utf8LfFile "$bootRoot\win-multiboot-meta.json" $earlyMeta
            Write-Utf8LfFile "$SwitchInstallDir\win-multiboot-meta.json" $earlyMeta
            Write-Utf8LfFile "$bootRoot\boot\grub\grub.cfg" (Build-GrubCfg $bootUuid $storagePartUuid $DefaultVariant $installedVers $espUuid ([bool]$RememberLast) $null $debianCfg)
            Sync-HadesGrubMirror $bootRoot $bootUuid $storagePartUuid $installedVers

            $lineageStage = Stage-LineageArtifacts $lineageOpt $shaTemp
        }
        $lineageCfg = Apply-StagedLineage $lineageOpt $lineageStage $bootRoot
    }

    Write-Utf8LfFile "$bootRoot\boot\grub\grub.cfg" (Build-GrubCfg $bootUuid $storagePartUuid $DefaultVariant $installedVers $espUuid ([bool]$RememberLast) $lineageCfg $debianCfg)
    Sync-HadesGrubMirror $bootRoot $bootUuid $storagePartUuid $installedVers

    # 7. 保存元数据与本地 le-switch.ps1
    $metaJson = @{
        BootUuid        = $bootUuid
        StoragePartUuid = $storagePartUuid
        EspUuid         = $espUuid
        BcdId           = $bcdId
        SourceDrive     = $SourceDrive
        RememberLast    = [bool]$RememberLast
        Lineage         = $lineageCfg
        Debian          = $debianCfg
    } | ConvertTo-Json -Depth 4
    Write-Utf8LfFile "$bootRoot\win-multiboot-meta.json" $metaJson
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
    $bootLetterAssigned = $false

    Write-Host ""
    Write-Host "==================== Windows UEFI 共存安装完成 ====================" -ForegroundColor Green
    Write-Host "  已部署系统    : $($selected -join ', ')"
    Write-Host "  LE_BOOT UUID  : $bootUuid"
    if ($storagePartUuid) {
        Write-Host "  LE_STORAGE ID : PARTUUID=$storagePartUuid (首次进 LibreELEC 自动初始化 ext4)"
    }
    if ($lineageCfg -and $lineageCfg.Installed) {
        Write-Host "  LineageOS PC  : $($lineageCfg.Flavor) $($lineageCfg.Version) -> $($lineageCfg.DriveLetter):\$($lineageCfg.Folder) (data.img $($lineageCfg.DataSizeGB) GB)"
    }
    if ($debianCfg -and $debianCfg.Installed) {
        Write-Host "  Debian 安装器 : Debian $($debianCfg.VersionNum) ($($debianCfg.Suite)) | 镜像源 $($debianCfg.MirrorHost)"
        if ($debianCfg.HasFirmware -and $debianCfg.FirmwarePackages.Count -gt 0) {
            Write-Host "  Debian 固件   : 已自动注入无线/网卡固件 ($($debianCfg.FirmwarePackages -join ', '))"
        }
        if ($debianCfg.ReserveGB -gt 0) {
            Write-Host "  Debian 空间   : 已预留 $($debianCfg.ReserveGB) GB 连续未分配空间"
        }
        Write-Host "  [Debian 装机提示]" -ForegroundColor Cyan
        Write-Host "    1) 重启后在 GRUB 菜单选 Debian 即进入官方图形安装界面 (支持有线/WiFi)"
        Write-Host "    2) 到『磁盘分区』步骤请选: 『向导 - 使用最大的连续空闲空间』，切勿选整块磁盘!"
        Write-Host "    3) 装完重启仍会自动回到 MultiBoot 菜单，此后选 Debian 直接进系统 (可用 sudo le-switch 切换系统)"
    }
    $swChoices = @("windows") + $selected
    Write-Host "  快速切换命令  : $SwitchInstallDir\le-switch.ps1 <$($swChoices -join '|')>"
    if ($needStorage) {
        Write-Host "  LibreELEC 内切: sh /flash/le-switch.sh <$($swChoices -join '|')>"
    }
    Write-Host "  提醒          : 请确保主板 BIOS 已关闭 Secure Boot！"
    Write-Host "==================================================================="
} finally {
    if ($bootLetterAssigned -and $bootPart -and $bootLetter) {
        $bootPart | Remove-PartitionAccessPath -AccessPath "${bootLetter}:\" -ErrorAction SilentlyContinue
    }
    if ($debianStage -and $debianStage.StageDir) {
        Remove-Item -Recurse -Force $debianStage.StageDir -ErrorAction SilentlyContinue
    }
    foreach ($f in $tempDlFiles) { Remove-Item -Force $f -ErrorAction SilentlyContinue }
    Remove-Item -Force $grubTemp -ErrorAction SilentlyContinue
    Remove-Item -Force $shaTemp -ErrorAction SilentlyContinue
    if ($script:CachedShaSumsPath) { Remove-Item -Force $script:CachedShaSumsPath -ErrorAction SilentlyContinue }
}
