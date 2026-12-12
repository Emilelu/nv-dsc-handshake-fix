# Driver signing: what we learned the hard way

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
| 577.00 (32.0.15.7700) installed via `pnputil`, then `nvlddmkm.sys` replaced, `testsigning=off`, `nointegritychecks=off` | **loads, no watermark** |

## 4. Why 577.00 loads a modified SYS without testsigning

The likely explanation, consistent with the two-check model:

1. `pnputil /add-driver nvlti.inf /install` installs the **complete original package**,
   including NVIDIA's WHQL-signed `nvlti.cat`. Check 1 passes at install time.
2. Only afterwards is `nvlddmkm.sys` replaced.
3. On subsequent boots, Check 1 is not repeated (the package is already installed), and
   the KMCS check does not appear to re-hash the replaced file — Code Integrity logged
   **no events at all** (`Microsoft-Windows-CodeIntegrity/Operational` empty over the
   period), and the device reports `CM_PROB_NONE`.

**This is incidental behaviour, not a supported deployment path.** It is not that the
self-signed binary was accepted; it is that the file-level check did not run.

### When it will break

Any of these will re-run the full validation and bring back Code 52:

- Windows Update refreshing the driver package
- Reinstalling the same INF with `pnputil`
- An integrity scan (`sfc`, DISM) touching the driver store
- A Windows feature update rebuilding the driver database

## 5. The switches, and what they actually do

| Switch | Effect | Watermark |
|---|---|---|
| `bcdedit /set testsigning on` | Allows test-signed / self-signed kernel drivers to load | **Yes** ("Test Mode") |
| `bcdedit /set nointegritychecks on` | Disables integrity checks on boot. Does **not** bypass driver signature verification on Win11 25H2 (tested: Code 52 persists) | No |
| `bcdedit /set loadoptions DISABLE_INTEGRITY_CHECKS` | Kernel equivalent of the F7 boot option. **Ineffective on 25H2** (tested: Code 52 persists) | No |
| F7 at Startup Settings | Disables driver signature enforcement for **one boot only** | No (but must be repeated every boot) |
| SSDE / CustomKernelSigners | Registers a custom signer in the CI policy; requires Secure Boot with platform-key ownership | No |

## 6. Practical recommendation

- If the vendor driver already supports your mode (e.g. 577.00 for 4K 152 Hz), **do not
  patch it at all** — no signing problem exists.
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
