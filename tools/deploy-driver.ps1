param(
    [string]$Patched = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\nvdriver\nvlddmkm.sys.patched',
    [string]$Orig    = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\nvdriver\nvlddmkm.sys.orig',
    [string]$Target  = 'C:\Windows\System32\DriverStore\FileRepository\nvltsi.inf_amd64_50df25cae2d5bc8c\nvlddmkm.sys',
    [string]$Cer     = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\nvdriver\LocalDSCFix.cer',
    [switch]$Apply,
    [switch]$Rollback
)

$ErrorActionPreference = 'Stop'
Start-Transcript -Path 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\deploy-log.txt' -Force | Out-Null
function Log($m) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host 'ERROR: run elevated'; exit 1 }

if (-not (Test-Path $Cer)) {
    $cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert | Where-Object { $_.Subject -eq 'CN=LocalDSCFix' } | Select-Object -First 1
    if ($cert) { Export-Certificate -Cert $cert -FilePath $Cer -Type CERT | Out-Null; Log "exported cert to $Cer" }
    else { Write-Host "ERROR: cert not found"; exit 1 }
}

if ($Rollback) {
    Log 'ROLLBACK: restoring original driver'
    if (-not (Test-Path $Orig)) { Write-Host 'ERROR: orig backup missing'; exit 1 }
    takeown /f "$Target" | Out-Null
    icacls "$Target" /grant "Administrators:F" | Out-Null
    Copy-Item $Orig $Target -Force
    Log 'original driver restored'
    bcdedit /set testsigning off | Out-Null
    bcdedit /set nointegritychecks off | Out-Null
    Log 'bcdedit flags cleared'
    Log 'reboot to take effect'
    exit 0
}

if (-not $Apply) {
    Log 'DRY RUN - nothing changed'
    Log "cert:    $Cer"
    Log "patched: $Patched"
    Log "target:  $Target"
    if (Test-Path $Patched) { Log ("patched size " + (Get-Item $Patched).Length + "  md5 " + (Get-FileHash $Patched -Algorithm MD5).Hash) }
    if (Test-Path $Target)  { Log ("target  size " + (Get-Item $Target).Length) }
    Log 'run with -Apply to deploy, -Rollback to restore'
    exit 0
}

Log 'step 1/6: trusting certificate'
Import-Certificate -FilePath $Cer -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
Import-Certificate -FilePath $Cer -CertStoreLocation 'Cert:\LocalMachine\TrustedPublisher' | Out-Null
Log '  cert installed into LocalMachine\Root and TrustedPublisher'

Log 'step 2/6: enabling test signing / disabling integrity checks'
bcdedit /set testsigning on | Out-Null
bcdedit /set nointegritychecks on | Out-Null
Log '  bcdedit updated'

Log 'step 3/6: backing up current driver from DriverStore'
$bak = 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\nvdriver\nvlddmkm.sys.driverstore.bak'
if (-not (Test-Path $bak)) { Copy-Item $Target $bak -Force; Log "  saved $bak" } else { Log "  backup already exists $bak" }

Log 'step 4/6: taking ownership'
takeown /f "$Target" | Out-Null
icacls "$Target" /grant "Administrators:F" | Out-Null
Log '  acl updated'

Log 'step 5/6: copying patched driver'
Copy-Item $Patched $Target -Force
$h = (Get-FileHash $Target -Algorithm MD5).Hash
Log "  target md5 now $h"
if ($h -ne '1AA4852050C58AFA9E00992B8BF611F7') { Write-Host 'ERROR: post-copy hash mismatch'; exit 2 }

Log 'step 6/6: sig check'
$sig = Get-AuthenticodeSignature -FilePath $Target
Log ("  status: " + $sig.Status)

Log 'DONE. Reboot required.'
Log 'If it boots to a black screen: PE or safe mode -> run this script with -Rollback'
'DEPLOY_OK' | Set-Content 'C:\Users\Emilelu\Documents\deepseek-harness\default-workspace\deploy-result.txt'
