# Installation


## Recommended first: G-Sync workaround (no patch, no testsigning)

On the test machine this is the only configuration that produced working
4K 152 Hz 12 bpc RGB on 577.00:

1. **NVIDIA Control Panel → Display → Set up G-SYNC**
   Select the G28XR and enable **G-SYNC, G-SYNC Compatible**. Apply.
2. Set the mode: 3840×2160, **152 Hz**, **12 bpc**, RGB.
3. Install the persistence helper:

   ```
   powershell -ExecutionPolicy Bypass -File tools\persist-152.ps1 -Install
   ```

   It runs at every logon, checks the DRS database against
   `D:\NV-DSC-Fix\drs-backup\`, and switches the external display back to 152 Hz
   if needed. Log: `persist-152.log`.

**Why it works:** see [`G-SYNC.md`](G-SYNC.md) — the VRR layer contains the retry
loop that the DSC path lacks.

**Only if G-Sync is not available** should you consider the driver patch flow below.

## Prerequisites

- Windows 11 x64
- A matching driver build and its `nvlddmkm.sys`:
  - 580.88 = `32.0.16.1088`, size 120,332,520, MD5 `412cb552e064341dc5f43b2772563b89`
  - 577.00 = `32.0.15.7700`, size 111,672,040, MD5 `09697fb0771782e7eab71a05c460dc0a`
- A self-signed code-signing certificate with the **Kernel Mode Code Signing** EKU
  (`1.3.6.1.4.1.311.61.1.1`)
- `signtool.exe` (Windows SDK build tools), with `/ph` for kernel drivers
- Secure Boot disabled **only** if you fall back to `testsigning` (see Step 4)

## Step 1 — locate the driver

```
C:\Windows\System32\DriverStore\FileRepository\<package>\nvlddmkm.sys
```

580.88 lives under `nvltsi.inf_amd64_*`; 577.00 under `nvlti.inf_amd64_*`.
Copy it to a writable directory and verify the MD5 against the table above.

## Step 2 — patch

```
python tools\apply_patch.py --input nvlddmkm.sys --output nvlddmkm.sys.patched --version v1
python tools\verify_patch.py --input nvlddmkm.sys.patched --version v1
```

Pick the build with `--version` (`v1`/`v2`/`v3` for 580.88, `v1` for 577.00). The script
refuses to patch if the input does not match the recorded build unless `--force` is given.

## Step 3 — sign

```powershell
# 1. create the certificate with the kernel-mode EKU
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=LocalDSCFix" `
  -KeyUsage DigitalSignature -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 `
  -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddYears(3) `
  -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3,1.3.6.1.4.1.311.61.1.1')

# 2. export and trust it at machine level, both stores
Export-Certificate -Cert $cert -FilePath LocalDSCFix.cer -Type CERT
certutil -addstore -f Root LocalDSCFix.cer
certutil -addstore -f TrustedPublisher LocalDSCFix.cer

# 3. sign with page hashes
signtool sign /fd sha256 /ph /s My /sha1 $cert.Thumbprint nvlddmkm.sys.patched
```

With the certificate in **both** stores and the kernel EKU, KMCS accepts the driver
directly — `testsigning` is **not** required. See
[`DRIVER-SIGNING.md`](DRIVER-SIGNING.md) for the full explanation.

## Step 4 — replace the driver

The file is locked while Windows is running. Two options:

**From Windows** (no PE needed):

```powershell
powershell -ExecutionPolicy Bypass -File tools\replace-driver.ps1 `
  -Source "<path>\nvlddmkm.sys.patched" -Apply
```

This stages a copy in `C:\Windows\Temp` and registers
`MoveFileEx(REPLACE_EXISTING | DELAY_UNTIL_REBOOT)`. Reboot to apply.

**From WinPE**:

1. Boot WinPE, mount the Windows volume
2. Run `deploy\apply-in-pe.bat`, confirm the printed source MD5
3. Reboot normally


## Step 4b — restore NVIDIA HDMI/DP audio (if needed)

Installing only `Display.Driver\nvlti.inf` leaves out the HDAudio component, and the
display's audio output disappears. Install it from the same extracted package:

```powershell
pnputil /add-driver "<extract>\HDAudio\nvhda.inf" /install
```

If the device then shows up as `MEDIA` with no driver bound (check
`Get-PnpDevice -Class AudioEndpoint`; `setupapi.dev.log` will say
`No better matching drivers found`), force a re-enumeration:

```powershell
pnputil /remove-device "HDAUDIO\FUNC_01&VEN_10DE&DEV_0094&SUBSYS_10DE10FA&REV_1001\5&172E5473&0&0001"
pnputil /scan-devices
```

The device should reappear as **NVIDIA High Definition Audio** with status OK, and the
monitor's audio endpoint (e.g. `G28XR (NVIDIA High Definition Audio)`) becomes active.

`pnputil /add-driver nvhda.inf /install` alone is not enough: Windows reports the package
as "up-to-date" while the device remains unbound.

## Step 5 — verify

```
powershell -ExecutionPolicy Bypass -File tools\force-mode.ps1 -List
```

The 4K row should list `50, 59, 60, 100, 120, 152` when the handshake succeeds.

**A single boot showing 152 Hz is not proof of a fix.** Run several cold boots and use
`tools/record-boot.ps1` to log each one.

## Fallback — if Code 52 appears

If the driver does not load (`CM_PROB_UNSIGNED_DRIVER`, Code 52), the certificate chain
is not being accepted. Enable test signing:

```
bcdedit /set testsigning on
bcdedit /set nointegritychecks on
```

Reboot. The desktop will show a "Test Mode" watermark — this is unavoidable on this path.

`nointegritychecks` and `loadoptions DISABLE_INTEGRITY_CHECKS` alone were both tested and
do **not** bypass driver signature verification on Windows 11 25H2.

## Rollback

From WinPE run `deploy\rollback.bat`, or from Windows restore the original `.sys` with
`tools\replace-driver.ps1`. Then:

```
bcdedit /set testsigning off
bcdedit /set nointegritychecks off
```

## Notes

- Patch offsets are build-specific. Any driver update invalidates them.
- If Windows Update replaces the driver, repeat from Step 2.
- 577.00 reproduces the cold-boot failure as well; there is no known immune version.
