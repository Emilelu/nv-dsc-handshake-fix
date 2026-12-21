# Driver signing notes

Current configuration (2026-12-21 18:06): **610.88 + v15 candidate (self-signed),
`testsigning = Yes`, Test Mode watermark.** The stock WHQL configuration (610.88 unpatched,
`testsigning = No`, no watermark) is the fallback if the patch is removed. On 2026-12-19
23:44 a boot with `testsigning` missing from BCD refused the v9 file with Kernel-PnP 219
`0xC0000428` / code 52 — see `BOOT-HISTORY.md`. Nothing in this document removes the Test
Mode watermark; it explains the mechanics and what was measured.

## Two different signature checks

From OSR's *A Primer on Signature Checks in Windows*:

**Check 1 — trusted vendor check, install time only.** Runs when a driver package is
copied into the Driver Store or when a new device needs the INF. Only the catalog
(`.cat`) is examined. Once it passes, re-plugging or enabling/disabling the device does
not repeat it.

**Check 2 — KMCS, every load.** Kernel Mode Code Signing runs on each driver load. The
signature may be embedded in the SYS or supplied by the CAT. If only the CAT is signed,
replacing the SYS breaks the match because the CAT contains the original file's hash.

## Code 52 has more than one cause

**(a) Signature chain invalid or untrusted** — the usual case for a modified binary.

**(b) Hash algorithm mismatch.** Documented by the
[SynAmps2 Code 52 fix](https://github.com/Dalu9801/synamps2-win11-driver-fix): a catalog
containing only SHA-1 hashes is not found when Code Integrity looks the file up by
SHA-256, so CI reports the file as unsigned even though the catalog signature is valid.

## Measured on this machine (Windows 11 25H2, build 26200)

| Configuration | Result |
|---|---|
| 610.88 + modified `nvlddmkm.sys`, `testsigning=off`, `nointegritychecks=off` | **Code 52** |
| + `bcdedit /set nointegritychecks on` | still Code 52 |
| + `bcdedit /set loadoptions DISABLE_INTEGRITY_CHECKS` | still Code 52 |
| + `bcdedit /set testsigning on` | **loads**, Test Mode watermark |
| 577.00 installed via `pnputil`, then `nvlddmkm.sys` replaced, both switches off | loaded once without a watermark, then failed with Code 52 on a later boot — unreliable, do not rely on it |

The last row is why this repository no longer claims that a self-signed kernel driver can
be loaded without test signing. It happened once and then stopped happening.

## Why the certificate-in-both-stores trick is not enough

Adding a self-signed certificate to `LocalMachine\Root` **and**
`LocalMachine\TrustedPublisher` with the Kernel Mode Code Signing EKU does establish
package (catalog) trust for PnP installation, and it does let `pnputil` accept a patched
package. It does **not** reliably satisfy KMCS for the modified binary itself on current
Windows builds. See the StackOverflow discussion
[Can I install self-signed drivers without test mode?](https://stackoverflow.com/questions/27720613/can-i-install-self-signed-drivers-on-64-bit-windows-without-test-mode-if-the-sel)
— the answer is no, a self-created CA is not trusted by the Windows cross-signing chain.

## The switches

| Switch | Effect | Watermark |
|---|---|---|
| `bcdedit /set testsigning on` | allows test-signed / self-signed kernel drivers | **Yes** ("Test Mode") |
| `bcdedit /set nointegritychecks on` | disables boot integrity checks; does **not** bypass driver signature verification on 25H2 (measured: Code 52 persists) | No |
| `bcdedit /set loadoptions DISABLE_INTEGRITY_CHECKS` | kernel equivalent of the F7 option; **ineffective on 25H2** (measured) | No |
| F7 at Startup Settings | disables driver signature enforcement for **one boot** | No |
| SSDE / CustomKernelSigners | registers a custom signer via a System Integrity policy; requires Secure Boot with platform-key ownership | No |

## Removing the watermark: what would be required

Only two options exist, both with real cost:

1. **SSDE / Licensed Driver Signing** — needs Secure Boot enabled and control of the
   platform key to sign a System Integrity policy. Not attempted here; on a dual-boot
   Hackintosh setup the risk to the boot configuration is significant.
2. **A WHQL-signed binary** — requires NVIDIA to ship the fix, or a Microsoft attestation
   signature for a modified driver, which is not obtainable for a patched binary.

## Practical guidance

- Patch the driver only if you accept the watermark.
- Keep the original `nvlddmkm.sys` and be ready to restore it from WinPE.
- `testsigning` is the only reliable fallback, and it always costs the watermark.
