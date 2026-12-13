# Driver signing: what we learned the hard way

> **Current status (2026-12-14): the working configuration uses the stock,
> WHQL-signed 577.00 driver plus G-Sync — no driver patching, no `testsigning`,
> no watermark.** Everything below is reference material for the *patch* route
> (which is not recommended for 577.00; see README). The machine is currently on
> `testsigning = No`, `nointegritychecks = No`, with a `Valid` Microsoft WHQL
> signature on `nvlddmkm.sys`.

This document records the signature-related facts and experiments behind this repo.
Everything below was either observed on the test machine or taken from the references at
the bottom.

## 1. Windows performs two different signature checks

From OSR's "A Primer on Signature Checks in Windows":

**Check 1 — Trusted vendor check (install time only)**

- Happens when a driver package is copied into the Driver Store, or when a new device is
  detected that requires the INF to run.
- **Only the catalog (`.cat`) file is examined.**
- Once it passes, disabling/enabling the device or re-plugging does not repeat it.
- If the catalog is absent or unsigned: the "unsigned driver" warning.
- If signed by a non-WHQL certificate: the "do you trust this publisher" prompt.

**Check 2 — KMCS (every load)**

- Kernel Mode Code Signing runs on every driver load.
- The signature may live in the **SYS file** (embedded) or in the **CAT file**.
- If only the CAT is signed, replacing the SYS breaks the match — the CAT contains a
  hash of the original SYS.

## 2. Code 52 has more than one cause

Device Manager Code 52 (`CM_PROB_UNSIGNED_DRIVER`) means "Windows cannot verify the
digital signature for the drivers required for this device". Two distinct causes were
found in the wild:

**(a) Signature chain invalid / untrusted**
The usual case: self-signed or modified binary, certificate not in the trusted chain.

**(b) Hash algorithm mismatch**
Documented by the [SynAmps2 Code 52 fix](https://github.com/Dalu9801/synamps2-win11-driver-fix):
the driver's catalog contained only **SHA-1** hashes, while Windows 11 Code Integrity
looks up the file by **SHA-256**. The hash is simply "not present in the catalog", so
CI reports the file as unsigned — even though the catalog signature itself is valid.

This matters because it means "the .cat is signed" is not sufficient. The catalog must
contain a hash of the exact file you are loading, computed with the algorithm CI uses.

## 3. What we measured on this machine

Windows 11 25H2 build 26200, Secure Boot disabled, HVCI disabled.

| Configuration | Result |
|---|---|
| 580.88 (32.0.16.1088) with modified `nvlddmkm.sys`, `testsigning=off`, `nointegritychecks=off` | **Code 52** |
| 580.88 + `bcdedit /set nointegritychecks on` | still Code 52 |
| 580.88 + `bcdedit /set loadoptions DISABLE_INTEGRITY_CHECKS` | still Code 52 |
| 580.88 + `bcdedit /set testsigning on` | **loads**, desktop shows "Test Mode" watermark |
| 577.00 (32.0.15.7700) installed via `pnputil`, then `nvlddmkm.sys` replaced, `testsigning=off`, `nointegritychecks=off` | **loads, no watermark** (one observation; see README on why this is not a stability claim) |

## 4. Why a self-signed driver can load without testsigning

This is **not** a caching quirk — it is the documented KMCS trust path. Windows accepts a
kernel driver signed by a **self-signed certificate** provided all of the following hold:

1. The driver binary carries an **embedded signature** (not just a catalog entry).
2. The signing certificate chains to a root that is present in
   **`Cert:\LocalMachine\Root`**.
3. The signing certificate itself is present in
   **`Cert:\LocalMachine\TrustedPublisher`**.
4. The certificate's EKU includes **Kernel Mode Code Signing**
   (`1.3.6.1.4.1.311.61.1.1`).

`testsigning` is only required when the certificate is *not* trusted this way — i.e. a
plain "test certificate" that lives only in the user's `My` store. Once the certificate
is installed into Root + TrustedPublisher with the kernel-mode EKU, KMCS accepts the
driver directly and no test mode (and no watermark) is involved.

### Verified on this machine

```
Root (LocalMachine)      CN=LocalDSCFix  53ECC597EFF8710338FEE9F1A1C40DF99F2464A8
TrustedPublisher (LM)    CN=LocalDSCFix  53ECC597EFF8710338FEE9F1A1C40DF99F2464A8
EKU                      Code Signing (1.3.6.1.5.5.7.3.3)
                         Kernel Mode Code Signing (1.3.6.1.4.1.311.61.1.1)
Driver signature         Status = Valid, Signer = CN=LocalDSCFix
testsigning              No
nointegritychecks        No
Device status            CM_PROB_NONE
```

### Why the 580.88 attempts failed earlier

The 580.88 experiments ran before the certificate was present in **both** stores with
the kernel-mode EKU, and some of the early signatures were produced without page hashes
(`/ph`). Those builds therefore fell back to Code 52 and had to be loaded under
`testsigning`. The 577.00 build was signed after the certificate had been installed
correctly, which is why it loads cleanly.

### Reproducing it

```powershell
# 1. create the certificate with the kernel-mode EKU
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=LocalDSCFix" `
  -KeyUsage DigitalSignature -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 `
  -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddYears(3) `
  -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3,1.3.6.1.4.1.311.61.1.1')

# 2. trust it for both machine stores
Export-Certificate -Cert $cert -FilePath LocalDSCFix.cer -Type CERT
certutil -addstore -f Root LocalDSCFix.cer
certutil -addstore -f TrustedPublisher LocalDSCFix.cer

# 3. sign with page hashes (required for kernel drivers)
signtool sign /fd sha256 /ph /s My /sha1 $cert.Thumbprint nvlddmkm.sys.patched
```

With that in place the driver loads with `testsigning=off` and `nointegritychecks=off`.

## 5. The switches, and what they actually do

| Switch | Effect | Watermark |
|---|---|---|
| `bcdedit /set testsigning on` | Allows test-signed / self-signed kernel drivers to load | **Yes** ("Test Mode") |
| `bcdedit /set nointegritychecks on` | Disables integrity checks on boot. Does **not** bypass driver signature verification on Win11 25H2 (tested: Code 52 persists) | No |
| `bcdedit /set loadoptions DISABLE_INTEGRITY_CHECKS` | Kernel equivalent of the F7 boot option. **Ineffective on 25H2** (tested: Code 52 persists) | No |
| F7 at Startup Settings | Disables driver signature enforcement for **one boot only** | No (but must be repeated every boot) |
| SSDE / CustomKernelSigners | Registers a custom signer in the CI policy; requires Secure Boot with platform-key ownership | No |

## 6. Practical recommendation

- Signing and the DSC bug are independent problems. A driver version that exposes 152 Hz
  on one boot is not immune — the same version can hide it on the next cold boot. Patch
  only after measuring repeated boots, not after a single success.
- If you must patch: install the complete original package first with `pnputil`, then
  replace only the `.sys`. This keeps the original catalog in place and — on this build —
  avoids the need for `testsigning`.
- Treat that as fragile. Keep a copy of the original `.sys` and be ready to restore it
  from WinPE.
- `testsigning` is the only reliable fallback, and it always costs the watermark.

## References

- OSR, *A Primer on Signature Checks in Windows*:
  https://www.osr.com/nt-insider/2010-issue2/primer-signature-checks-windows/
- Microsoft Learn, *Catalog Files and Digital Signatures*:
  https://learn.microsoft.com/en-us/windows-hardware/drivers/install/catalog-files
- Microsoft Learn, *Kernel-Mode Code Signing Requirements*:
  https://learn.microsoft.com/en-us/windows-hardware/drivers/install/kernel-mode-code-signing-requirements--windows-vista-and-later-
- Dalu9801, *SynAmps2 Code 52 fix* (SHA-1 vs SHA-256 catalog mismatch):
  https://github.com/Dalu9801/synamps2-win11-driver-fix
- woshub, *Permanently Disable Driver Signature Enforcement on Windows 11*:
  https://woshub.com/disable-driver-signature-enforcement-windows/
