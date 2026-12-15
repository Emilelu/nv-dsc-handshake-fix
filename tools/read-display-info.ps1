$out = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\display-info.txt'
$l = @()
$l += '=== DisplayDatabase keys ==='
try {
  Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services\nvlddmkm\State\DisplayDatabase' -ErrorAction Stop | ForEach-Object {
    $l += ('--- ' + $_.PSChildName + ' ---')
    $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
    if ($p) { $p.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object { $l += ('  ' + $_.Name + ' = ' + $_.Value) } }
    Get-ChildItem $_.PSPath -ErrorAction SilentlyContinue | ForEach-Object {
      $l += ('  sub: ' + $_.PSChildName)
      $q = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
      if ($q) { $q.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object { $l += ('    ' + $_.Name + ' = ' + $_.Value) } }
    }
  }
} catch { $l += ('error: ' + $_.Exception.Message) }
$l += '=== G-Sync related strings in DRS ==='
$bytes = [System.IO.File]::ReadAllBytes('C:\ProgramData\NVIDIA Corporation\Drs\nvdrsdb0.bin')
$text = [System.Text.Encoding]::ASCII.GetString($bytes)
foreach ($kw in @('GSYNC','GSync','G-SYNC','VRR','gsync')) {
  $idx = $text.IndexOf($kw)
  if ($idx -ge 0) { $l += ("found '$kw' at offset $idx") }
}
$l | Set-Content $out -Encoding UTF8
