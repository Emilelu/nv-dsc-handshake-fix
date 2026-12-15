$out = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\soft-replug2.txt'
$l = @()
$mon = Get-PnpDevice -Class Monitor -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'G28XR' } | Select-Object -First 1
if (-not $mon) { $l += 'G28XR not found'; $l | Set-Content $out -Encoding UTF8; exit 1 }
$l += ('monitor: ' + $mon.InstanceId + ' status=' + $mon.Status)
$l += (& pnputil.exe /disable-device "$($mon.InstanceId)" 2>&1 | Out-String)
Start-Sleep -Seconds 3
$l += (& pnputil.exe /enable-device "$($mon.InstanceId)" 2>&1 | Out-String)
Start-Sleep -Seconds 4
$l += (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\force-mode.ps1' -List 2>&1 | Out-String)
$l | Set-Content $out -Encoding UTF8
