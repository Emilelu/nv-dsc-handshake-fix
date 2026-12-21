# Installation

**Current configuration (2026-12-21 18:06): 610.88 + v15 candidate** (v9 + HBR2 cap, signed
`5E63CCF3…`), `testsigning = Yes`, Test Mode watermark. v15 is a candidate awaiting a cold-boot
test; v9 is the last version that ever reached 152 on a cold boot (7/9). v9 = v7 (NOP the "link
toggled" gate in `assessLink`, `0x140031c96`) + v8 (force the DSC capability byte, `mov eax,3`
at `0x1400519c3`) + one more NOP at `0x1400519c1` so the forced value is reached even when the
DPCD 0x60 AUX read fails.
Sample: v7 1/2, v8 2/3, v9 7/9; v10–v14 all failed and were reverted.

The alternate — stock 610.88 plus G-Sync, no patch, no watermark — is the fallback.
On stock the cold boot may lose the DSC modes (power-cycle the monitor restores them).

## Prerequisites

- Windows 11 x64, Secure Boot may stay enabled only if you do not need `testsigning`
  (the patched file is self-signed, so in practice `testsigning` is required)
- The matching driver package and its `nvlddmkm.sys`:

  | Build | `nvlddmkm.sys` size | MD5 |
  |---|---|---|
  | 610.88 = `32.0.16.1088` | 120,332,520 | `412cb552e064341dc5f43b2772563b89` |
  | 577.00 = `32.0.15.7700` | 111,672,040 | `09697fb0771782e7eab71a05c460dc0a` |

- A self-signed code-signing certificate with the **Kernel Mode Code Signing** EKU
  (`1.3.6.1.4.1.311.61.1.1`)
- `signtool.exe` from the Windows SDK build tools (use `/ph` for kernel drivers)

## Step 1 — install the driver package

Extract the NVIDIA installer (7-Zip handles the self-extracting exe) and install with
`pnputil`:

```powershell
pnputil /add-driver "<extract>\Display.Driver\nvltsi.inf" /install
```

- **Do not** run the installer with `/clean`: it uninstalls the existing driver first and
  can leave the machine without a display driver.
- 610.88 uses `nvltsi.inf`; 577.00 uses `nvlti.inf`.
- Both INFs cover laptop GTX 1650 (`PCI\VEN_10DE&DEV_1F99`).

Verify:

```powershell
Get-CimInstance Win32_VideoController | Select-Object DriverVersion
```

## Step 2 — restore HDAudio (if the monitor's audio disappeared)

Installing only the display INF leaves out the HDAudio component:

```powershell
pnputil /add-driver "<extract>\HDAudio\nvhda.inf" /install
```

If the device then shows as `MEDIA` with no driver bound (`setupapi.dev.log` says
`No better matching drivers found`), force a re-enumeration:

```powershell
pnputil /remove-device "HDAUDIO\FUNC_01&VEN_10DE&DEV_0094&SUBSYS_10DE10FA&REV_1001\5&172E5473&0&0001"
pnputil /scan-devices
```

The device reappears as **NVIDIA High Definition Audio** and the monitor endpoint
(e.g. `G28XR (NVIDIA High Definition Audio)`) becomes active. `pnputil /add-driver`
alone is not enough — Windows reports the package "up-to-date" while the device stays
unbound.

## Step 3 — install the control panel

The Control Panel is a separate Store app inside the package:

```powershell
Add-AppxPackage "<extract>\Display.Driver\NVCPL\*.appx"
```

`pnputil` does not install it, which is why the Control Panel "disappears" after a manual
driver install.

## Step 4 — patch

```
python tools\apply_patch.py --input nvlddmkm.sys --output nvlddmkm.sys.patched --version v15
python tools\verify_patch.py --input nvlddmkm.sys.patched --version v15
```

`--version` selects the patch set; `v1`–`v15` exist for 610.88. **Use `v15`** for the current
candidate — it is now the default of `apply_patch.py` (and `verify_patch.py`). **v3 is unsafe** — it hard-freezes on
a display-mode switch. **v14 is unsafe** — hard freeze at apply. v4/v5/v6/v10–v13 failed; v7 1/2,
v8 2/3, v9 7/9. The script refuses to patch when the input MD5 or any original byte does not
match, unless `--force` is given.

**Do not use any 577.00 patch set** — all ten failed; see the README table.

Expected hashes for 610.88 v9 (three edits: `0x31496` 6 NOPs, `0x511C1` 2 NOPs,
`0x511C3` `B8 03 00 00 00`) — the v15 candidate additionally carries the four HBR2-cap edits
listed in `patches/patch-definitions.json`:

```
original nvlddmkm.sys          412cb552e064341dc5f43b2772563b89
patched, unsigned (apply_patch) deec7a761d2f0132455abbecf4454499
patched, signed (LocalDSCFix)   f09bfb16cecc694f088610dd8dd0238f
```

v7: unsigned `ac6758df8410bcdace9e911f823e14f8` / signed `259595445244ba40ef5c5b71e4a305ab`.
v8: unsigned `e32bf41ed5e51b0ed6856350dc3510bf` / signed `8ba1784f4a6a8ae00ea92c32048d0ef8`.
v15: unsigned `a7c435a52371871da91c51f52423b27b` / signed `5e63ccf336d87410c68562a656ec73a1`.

Signing changes the file hash, so the last two differ by design.

## Step 5 — sign

```powershell
# 1. certificate with the kernel-mode EKU
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=LocalDSCFix" `
  -KeyUsage DigitalSignature -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 `
  -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddYears(3) `
  -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3,1.3.6.1.4.1.311.61.1.1')

# 2. trust it at machine level in both stores
Export-Certificate -Cert $cert -FilePath LocalDSCFix.cer -Type CERT
certutil -addstore -f Root LocalDSCFix.cer
certutil -addstore -f TrustedPublisher LocalDSCFix.cer

# 3. sign with page hashes
signtool sign /fd sha256 /ph /s My /sha1 $cert.Thumbprint nvlddmkm.sys.patched
```

## Step 6 — enable test signing

The patched binary is self-signed. On Windows 11 25H2 the only reliable way to load it is
test signing:

```
bcdedit /set testsigning on
```

The desktop will show a **Test Mode** watermark. `nointegritychecks` and
`loadoptions DISABLE_INTEGRITY_CHECKS` were both tested and do **not** bypass driver
signature verification on this build. Details:
[`DRIVER-SIGNING.md`](DRIVER-SIGNING.md).

## Step 7 — replace the driver file

The file is locked while the driver is loaded. The 610.88 package directory is owned by
`TrustedInstaller`, so a plain copy fails with *Access denied*; take ownership first.

**From Windows:**

```powershell
$dst = "C:\Windows\System32\DriverStore\FileRepository\nvltsi.inf_amd64_50df25cae2d5bc8c\nvlddmkm.sys"
pnputil /disable-device "PCI\VEN_10DE&DEV_1F99&SUBSYS_3A4317AA&REV_A1\4&2DE7D7FD&0&0009"
takeown /f "$dst"
icacls "$dst" /grant "*S-1-1-0:F"
Copy-Item "<path>\nvlddmkm.sys.patched" $dst -Force
pnputil /enable-device "PCI\VEN_10DE&DEV_1F99&SUBSYS_3A4317AA&REV_A1\4&2DE7D7FD&0&0009"
```

Alternatively `tools\replace-driver.ps1 -Source <patched> -Apply` stages the file and
registers `MoveFileEx(REPLACE_EXISTING | DELAY_UNTIL_REBOOT)`; that path is applied on the
next boot instead of immediately.

**From WinPE:** run `deploy\apply-in-pe.bat`, confirm the printed source MD5, reboot.

## Step 8 — verify

```powershell
powershell -ExecutionPolicy Bypass -File tools\force-mode.ps1 -List
```

The 4K row must list `50, 59, 60, 100, 120, 152`.

**One boot showing 152 Hz is not proof.** Run several cold boots; `tools/record-boot.ps1`
logs the driver hash and the result each time.

## Rollback

Restore the original `nvlddmkm.sys` (same takeown/icacls sequence as above, or
`deploy\rollback.bat` from WinPE), then:

```
bcdedit /set testsigning off
bcdedit /set nointegritychecks off
```

## Notes

- Offsets are build-specific; a driver update invalidates them.
- If Windows Update reinstalls the package, repeat from Step 4.
