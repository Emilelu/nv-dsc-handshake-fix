param([int]$Cycles = 10)
$log = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\loop-test3.log'
$fm = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\force-mode.ps1'
"=== loop test3 start $(Get-Date -Format o) cycles=$Cycles ===" | Out-File $log -Encoding UTF8
function Get-ExtState {
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -List 2>&1 | Out-String
    $m = [regex]::Matches($out, 'DISPLAY\d+\s+current=\S+')
    $parts = @(); foreach ($x in $m) { $parts += $x.Value }
    return ($parts -join ' | ')
}
for ($i = 1; $i -le $Cycles; $i++) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -Apply -TargetHz 60 2>&1 | Out-Null
    Start-Sleep -Seconds 2
    $s60 = Get-ExtState
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -Apply -TargetHz 152 2>&1 | Out-Null
    Start-Sleep -Seconds 4
    $s152 = Get-ExtState
    $line = "cycle $i | 60: $s60 | 152: $s152"
    $line | Out-File $log -Append -Encoding UTF8
    Write-Output $line
}
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $fm -Apply -TargetHz 60 2>&1 | Out-Null
"=== end $(Get-Date -Format o) ===" | Out-File $log -Append -Encoding UTF8
