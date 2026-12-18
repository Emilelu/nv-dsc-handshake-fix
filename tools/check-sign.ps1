$out = Join-Path (Split-Path $PSScriptRoot -Parent) 'sign-state.txt'
$l = @()
$l += '=== bcd ==='
$l += (& bcdedit /enum '{current}' 2>&1 | Out-String)
$l += '=== driver signature ==='
try {
  $drvPath = (Get-CimInstance Win32_SystemDriver -Filter "Name='nvlddmkm'" | Select-Object -First 1).PathName
  $s = Get-AuthenticodeSignature $drvPath
  $l += ('Driver: ' + $drvPath)
  $l += ('Status: ' + $s.Status)
  $l += ('Signer: ' + $s.SignerCertificate.Subject)
} catch { $l += ('error: ' + $_.Exception.Message) }
$l | Set-Content $out -Encoding UTF8
