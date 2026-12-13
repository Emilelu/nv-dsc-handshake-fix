# Persist 4K152 + G-Sync across reboots
# Runs at logon via Startup folder
param([switch]$Check, [switch]$Apply, [switch]$Install)
$log = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\persist-152.log'
$fm = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\force-mode.ps1'
$drsSrc = 'D:\NV-DSC-Fix\drs-backup'
$drsDst = 'C:\ProgramData\NVIDIA Corporation\Drs'

function Log($msg) { "$(Get-Date -Format o) $msg" | Out-File $log -Append -Encoding UTF8 }

if ($Install) {
    $startup = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup"
    $cmd = Join-Path $startup '4K152-Persist.cmd'
    @"
@echo off
powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\persist-152.ps1" -Apply
"@ | Out-File $cmd -Encoding ASCII
    Log "installed startup: $cmd"
    Write-Output "installed"
    exit 0
}

if ($Check) {
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -List 2>&1 | Out-String
    $m = [regex]::Match($out, 'DISPLAY\d+\s+current=(\d+)x(\d+)@(\d+)')
    Log "check: $($m.Value)"
    Write-Output $m.Value
    exit 0
}

if ($Apply) {
    Log '=== apply start ==='
    # 1. restore DRS if missing or different
    if (Test-Path $drsSrc) {
        $need = $false
        foreach ($f in 'nvdrsdb0.bin','nvdrsdb1.bin','nvdrssel.bin') {
            $s = Join-Path $drsSrc $f
            $d = Join-Path $drsDst $f
            if ((Test-Path $s) -and (Test-Path $d)) {
                $hs = (Get-FileHash $s -Algorithm MD5).Hash
                $hd = (Get-FileHash $d -Algorithm MD5).Hash
                if ($hs -ne $hd) { $need = $true; Log "drs differs: $f" }
            }
        }
        if ($need) {
            foreach ($f in 'nvdrsdb0.bin','nvdrsdb1.bin','nvdrssel.bin') {
                Copy-Item (Join-Path $drsSrc $f) (Join-Path $drsDst $f) -Force -ErrorAction SilentlyContinue
            }
            Log 'drs restored from backup'
        } else { Log 'drs matches backup' }
    }
    # 2. ensure 152Hz on external
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -List 2>&1 | Out-String
    $m = [regex]::Match($out, 'DISPLAY(\d+)\s+current=3840x2160@(\d+)')
    if ($m.Success -and $m.Groups[2].Value -ne '152') {
        Log 'switching to 152'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -Apply -TargetHz 152 2>&1 | Out-Null
    } else { Log ('already: ' + $m.Value) }
    Log '=== apply end ==='
    exit 0
}

Write-Output 'usage: -Check | -Apply | -Install'
