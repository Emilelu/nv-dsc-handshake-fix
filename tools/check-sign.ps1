$out = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\sign-state.txt'
$l = @()
$l += '=== bcd ==='
$l += (& bcdedit /enum '{current}' 2>&1 | Out-String)
$l += '=== driver signature ==='
try {
  $s = Get-AuthenticodeSignature 'C:\Windows\System32\DriverStore\FileRepository\nvlti.inf_amd64_b0e356f93f34af8d\nvlddmkm.sys'
  $l += ('Status: ' + $s.Status)
  $l += ('Signer: ' + $s.SignerCertificate.Subject)
} catch { $l += ('error: ' + $_.Exception.Message) }
$l | Set-Content $out -Encoding UTF8
