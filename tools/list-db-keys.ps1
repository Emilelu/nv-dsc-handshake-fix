$out = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\db-keys.txt'
$l = @()
$root = 'HKLM:\SYSTEM\CurrentControlSet\Services\nvlddmkm\State\DisplayDatabase'
Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
  $l += ('=== ' + $_.PSChildName + ' ===')
  $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
  if ($p) { $p.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object { $l += ('  ' + $_.Name) } }
  Get-ChildItem $_.PSPath -ErrorAction SilentlyContinue | ForEach-Object {
    $l += ('  [sub] ' + $_.PSChildName)
    $q = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
    if ($q) { $q.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object { $l += ('    ' + $_.Name) } }
  }
}
$l | Set-Content $out -Encoding UTF8
