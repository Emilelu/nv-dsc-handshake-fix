# Installation

## Prerequisites

- Windows 11 x64, Secure Boot **disabled** (required for test signing)
- The exact driver build: `nvlddmkm.sys` 32.0.16.1088, MD5 `412cb552e064341dc5f43b2772563b89`
- A self-signed code-signing certificate with the **kernel-mode EKU**
  (`1.3.6.1.4.1.311.61.1.1`)
- `signtool.exe` (Windows SDK build tools)

## Step 1 — locate the driver

```
C:\Windows\System32\DriverStore\FileRepository\nvltsi.inf_amd64_<hash>\nvlddmkm.sys
```

Copy it somewhere writable and verify:

```
certutil -hashfile nvlddmkm.sys MD5
```

## Step 2 — patch

```
python tools\apply_patch.py --input nvlddmkm.sys --output nvlddmkm.sys.patched --version v3
python tools\verify_patch.py --input nvlddmkm.sys.patched --version v3
```

## Step 3 — sign

Create a certificate (admin PowerShell):

```powershell
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=LocalDSCFix" `
  -KeyUsage DigitalSignature -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 `
  -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddYears(3) `
  -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3,1.3.6.1.4.1.311.61.1.1')
$cert.Thumbprint
Export-Certificate -Cert $cert -FilePath LocalDSCFix.cer -Type CERT
```

Sign:

```
signtool sign /fd sha256 /s My /sha1 <thumbprint> nvlddmkm.sys.patched
```

Trust the certificate:

```
certutil -addstore -f Root LocalDSCFix.cer
certutil -addstore -f TrustedPublisher LocalDSCFix.cer
```

## Step 4 — replace from WinPE

Boot into WinPE (the driver file is locked while Windows is running):

1. Mount the Windows volume (usually `C:` or `D:` in PE)
2. Double-click `deploy\apply-in-pe.bat`
3. Confirm the printed source MD5 matches the patched file
4. Reboot normally

## Step 5 — enable test signing

Self-signed kernel drivers are rejected without it (Code 52
`CM_PROB_UNSIGNED_DRIVER`). `nointegritychecks` and
`loadoptions DISABLE_INTEGRITY_CHECKS` were both tested and do **not** work on
Windows 11 25H2.

```
bcdedit /set testsigning on
bcdedit /set nointegritychecks on
```

Reboot. The desktop will show a "Test Mode" watermark — this is unavoidable.

## Step 6 — verify

```
force-mode.ps1 -List
```

The 4K row should list `50, 59, 60, 100, 120, 152`.


## Alternative: install 577.00 and skip patching entirely

On the test machine, GeForce 577.00 (`32.0.15.7700`) exposes 4K 152 Hz natively.
No patch, no `testsigning`, no watermark.

1. Download `577.00-desktop-win10-win11-64bit-international-dch-whql.exe` from
   `https://us.download.nvidia.com/Windows/577.00/`
2. Extract with 7-Zip (it is a self-extracting archive)
3. Install with `pnputil` (elevated):
   ```
   pnputil /add-driver "<extract>\Display.Driver\nvlti.inf" /install
   ```
   **Do not run the installer with `/clean`** — it removes the existing driver first and
   can leave the machine with no display driver if the install then fails.
4. Install the control panel appx if desired:
   `Add-AppxPackage "<extract>\Display.Driver\NVCPL\*.appx"`
5. Reboot.

If 152 Hz is still hidden after this, apply the `32.0.15.7700` v1 patch set from
`patches/patch-definitions.json` using `tools/apply_patch.py`, sign it, and replace
`nvlddmkm.sys` (see the main flow above; `MoveFileEx` with `REPLACE_EXISTING` or WinPE
both work).

## Rollback

Boot into PE and run `deploy\rollback.bat`, then:

```
bcdedit /set testsigning off
bcdedit /set nointegritychecks off
```

## Notes

- The patch is build-specific. Any driver update invalidates the offsets.
- If Windows Update replaces the driver, repeat from step 4.
