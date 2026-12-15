$out = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\gsync-state.txt'
$l = @()
try {
  $asm = [System.Reflection.Assembly]::LoadFrom('C:\Program Files\LenovoLegionToolkit\NvAPIWrapper.dll')
  $l += '=== GSyncEnumSyncDevices ==='
  $devs = New-Object 'System.IntPtr[]' 16
  $count = [uint32]0
  try {
    [NvAPIWrapper.Native.GSyncApi]::GSyncEnumSyncDevices([ref]$devs, [ref]$count)
    $l += "count=$count"
    for ($i=0; $i -lt $count; $i++) { $l += ("dev[$i]=" + $devs[$i]) }
  } catch { $l += ('enum error: ' + $_.Exception.Message) }
  $l += '=== GSyncGetStatusParameters (first dev) ==='
  if ($count -gt 0) {
    $status = New-Object NvAPIWrapper.Native.GSync.Structures.GSyncStatusParametersV2
    try {
      [NvAPIWrapper.Native.GSyncApi]::GSyncGetStatusParameters($devs[0], [ref]$status)
      $status | Format-List | Out-String | ForEach-Object { $l += $_ }
    } catch { $l += ('status error: ' + $_.Exception.Message) }
  }
} catch { $l += ('load error: ' + $_.Exception.Message) }
$l | Set-Content $out -Encoding UTF8
