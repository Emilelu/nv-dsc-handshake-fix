param(
    [Parameter(Mandatory=$true)][string]$Source,
    [string]$Target = '',
    [switch]$Apply,
    [switch]$Clear
)

$out = Join-Path (Split-Path $PSScriptRoot -Parent) 'replace-state.txt'
if (-not $Target) { $Target = (Get-CimInstance Win32_SystemDriver -Filter "Name='nvlddmkm'" | Select-Object -First 1).PathName }
$lines = @()

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class K32 {
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool MoveFileEx(string lpExistingFileName, string lpNewFileName, uint dwFlags);
}
'@

$REPLACE = 0x1
$DELAY   = 0x4

$key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager'
$stage = 'C:\Windows\Temp\nvlddmkm.sys.stage'

if ($Clear) {
    $v = (Get-ItemProperty $key -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
    if ($v) {
        $kept = @()
        for ($i=0; $i -lt $v.Count; $i+=2) {
            if ($v[$i] -notlike '*nvlddmkm.sys.stage*') { $kept += $v[$i]; if ($i+1 -lt $v.Count) { $kept += $v[$i+1] } }
        }
        if ($kept.Count -gt 0) { Set-ItemProperty $key -Name PendingFileRenameOperations -Value ([string[]]$kept) -Type MultiString }
        else { Remove-ItemProperty $key -Name PendingFileRenameOperations -ErrorAction SilentlyContinue }
        $lines += 'cleared our pending entry'
    } else { $lines += 'nothing to clear' }
    Remove-Item $stage -Force -ErrorAction SilentlyContinue
    $lines | Set-Content $out -Encoding UTF8
    exit 0
}

$lines += "source : $Source"
$lines += "target : $Target"
if (-not (Test-Path $Source)) { $lines += 'ERROR: source missing'; $lines | Set-Content $out -Encoding UTF8; exit 1 }
$lines += ('source md5 : ' + (Get-FileHash $Source -Algorithm MD5).Hash)
$lines += ('target md5 : ' + (Get-FileHash $Target -Algorithm MD5).Hash)

if (-not $Apply) {
    $lines += 'DRY RUN (pass -Apply to register)'
    $lines | Set-Content $out -Encoding UTF8
    exit 0
}

# stage a copy in Temp (target dir is locked while driver runs)
Copy-Item $Source $stage -Force
$lines += ('staged md5 : ' + (Get-FileHash $stage -Algorithm MD5).Hash)

$ok = [K32]::MoveFileEx($stage, $Target, ($REPLACE -bor $DELAY))
$err = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
$lines += ('MoveFileEx(REPLACE|DELAY) => ' + $ok + '  lastError=' + $err)

$v = (Get-ItemProperty $key -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations
if ($v) {
    $lines += ('pending count=' + $v.Count)
    foreach ($e in $v) { $lines += ('  [' + $e + ']') }
} else { $lines += 'pending: <none>' }

$lines += 'Reboot to apply. Rollback: replace target with the original file (PE or safe mode).'
$lines | Set-Content $out -Encoding UTF8
