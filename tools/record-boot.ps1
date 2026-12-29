param(
    [string]$LogPath = '',
    [int]$WaitSec = 45
)

# Defaults are repo-relative so the script survives a moved checkout.
if (-not $LogPath) { $LogPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'boot-history.log' }
$fm = Join-Path $PSScriptRoot 'force-mode.ps1'

Start-Sleep -Seconds $WaitSec

$ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
$uptime = [int]((Get-Date) - $boot).TotalSeconds

$rates = 'n/a'
$cur = 'n/a'
$driverHash = 'n/a'
try {
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -List 2>&1 | Out-String
    $m = [regex]::Match($out, '3840x2160 Hz options:\s*([0-9,\s]+)')
    if ($m.Success) { $rates = ($m.Groups[1].Value -replace '\s','') }
    $c = [regex]::Match($out, 'current=([0-9x@/a-z]+)')
    if ($c.Success) { $cur = $c.Groups[1].Value }
} catch { }

# Hash the *loaded* driver file: DriverVersion is identical across patch sets,
# and a stale 577 nvlti directory can still sit next to the active 610 nvltsi one.
$drvPath = $null
try {
    $drvPath = (Get-CimInstance Win32_SystemDriver -Filter "Name='nvlddmkm'" -ErrorAction Stop | Select-Object -First 1).PathName
} catch { }
if (-not $drvPath) {
    try { $drvPath = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\nvlddmkm' -Name ImagePath -ErrorAction Stop).ImagePath } catch { }
}
if ($drvPath) {
    $drvPath = $drvPath -replace '^\\SystemRoot\\', ($env:SystemRoot + '\')
    try { $driverHash = (Get-FileHash $drvPath -Algorithm MD5 -ErrorAction Stop).Hash } catch { }
}
if ($driverHash -eq 'n/a') {
    foreach ($cand in @(
        'C:\Windows\System32\DriverStore\FileRepository\nvltsi.inf_amd64_50df25cae2d5bc8c\nvlddmkm.sys',
        'C:\Windows\System32\DriverStore\FileRepository\nvlti.inf_amd64_b0e356f93f34af8d\nvlddmkm.sys'
    )) {
        try { $driverHash = (Get-FileHash $cand -Algorithm MD5 -ErrorAction Stop).Hash; break } catch { }
    }
}
if ($driverHash -eq 'n/a') {
    try {
        $vc = Get-CimInstance Win32_VideoController | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -First 1
        if ($vc) { $driverHash = 'VER_' + $vc.DriverVersion }
    } catch { }
}

$has152 = if ($rates -match '(^|,)152(,|$)') { 'YES' } else { 'NO' }
$gate = ''
try { $g = Get-ItemProperty 'HKLM:\SOFTWARE\NvDscGateLog' -ErrorAction Stop; $gate = " | gateA=$($g.GateA) gateB=$($g.GateB) nmRev=$($g.NmRev) nmOff=$($g.NmOff)" } catch { }
$line = "$ts | uptime=${uptime}s | current=$cur | 4K=[$rates] | 152=$has152 | drv=$driverHash$gate"

Add-Content -Path $LogPath -Value $line -Encoding UTF8

# summary grouped by driver hash so v1/v2/stock are not mixed
$all = Get-Content $LogPath -ErrorAction SilentlyContinue | Where-Object { $_ -match 'drv=' }
$groups = @{}
foreach ($line in $all) {
    $mh = [regex]::Match($line, 'drv=([0-9A-F]+)')
    if (-not $mh.Success) { continue }
    $h = $mh.Groups[1].Value
    if (-not $groups.ContainsKey($h)) { $groups[$h] = @{ yes = 0; no = 0 } }
    if ($line -match '152=YES') { $groups[$h].yes++ } elseif ($line -match '152=NO') { $groups[$h].no++ }
}
$labels = @{
    '412CB552E064341DC5F43B2772563B89' = 'stock'
    '567EEE8F2B139735D8ADFA47A01AB6A9' = 'v1'
    '0430C9941059A1DF6C07679E6D59392C' = 'v2'
    'A519F91A4DA9ABF8C5F8794BB4300C4A' = 'v3'
    'VER_32.0.15.7700' = '577+v1'
    '259595445244BA40EF5C5B71E4A305AB' = 'v7'
    '8BA1784F4A6A8AE00EA92C32048D0EF8' = 'v8'
    'F09BFB16CECC694F088610DD8DD0238F' = 'v9'
    'DE4F9401848E42CED25A118AE920DD8B' = 'v10'
    '9E65B787BA8F51BCAB8B10939648E236' = 'v11'
    '573457274431BE2A2C56B7B5078A329E' = 'v12'
    '111959062BEFDC0EAED049A5C417BE47' = 'v13'
    'DBA96CA2A99531B788CC6D1E537B49E2' = 'v14'
    '5E63CCF336D87410C68562A656EC73A1' = 'v15'
    '73C3DF5CAD31F14D5D80FC0564EEED91' = 'v17'
}
$sum = '  --- summary by driver ---'
foreach ($h in $groups.Keys) {
    $lab = if ($labels.ContainsKey($h)) { $labels[$h] } else { $h.Substring(0,8) }
    $g = $groups[$h]
    $tot = $g.yes + $g.no
    $p = if ($tot -gt 0) { [math]::Round($g.yes * 100.0 / $tot, 1) } else { 0 }
    $sum += "`n    $lab ($($h.Substring(0,8))) : $($g.yes)/$tot  ($p%)"
}
Add-Content -Path $LogPath -Value $sum -Encoding UTF8
