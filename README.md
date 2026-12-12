# nv-dsc-handshake-fix

Workaround for NVIDIA DisplayPort **DSC handshake failure on cold boot**: the high
refresh modes (4K 144/152 Hz) disappear from the mode list and the display falls back to
60 Hz until the cable is physically re-plugged.

This repository documents the reverse-engineered root cause and provides byte-level
patches for `nvlddmkm.sys`, the Windows kernel display driver.

> **Status: experimental, single-machine testing.**
> Lenovo Legion R7000 2020 / GTX 1650 (TU117M) / HKC G28XR 4K 144 Hz /
> Windows 11 25H2 (26200).
>
> **NVIDIA has never fixed this bug.** It is present in the 580.xx branch and, as far as
> testing here shows, in 577.00 as well. No driver version is known to be immune.

## The problem

On this hardware, 3840x2160 @ 152 Hz 12 bpc RGB requires DSC compression of roughly 2.2:1
(pixel clock 1321.8 MHz, 8 MHz below the GTX 1600-series single-head limit of 1330 MHz).
On a cold boot the driver frequently fails to negotiate DSC and never enumerates the
high-refresh modes — only 50/59/60 Hz remain. Re-plugging the cable several times
eventually works because a real HPD forces link training and DSC enable to run again.

The failure is intermittent. A single boot that shows 152 Hz proves nothing about the
next boot; only repeated cold boots give a meaningful success rate.

## Root cause

`DisplayPort::ConnectorImpl::trainLinkOptimized` contains early-out paths that skip link
training while still returning success. When training is skipped,
`bLinkTrainingStatus` stays false, `setDeviceDscState(dev, true)` is never reached, and
`DPCD 0x160 (DSC_ENABLE)` is never written.

580.88 build (`32.0.16.1088`, `.text` VA `0x1000` raw `0x800`):

| RVA | Instruction | Effect |
|---|---|---|
| `0x46E4A` | `jne` → `0x46E97` | enters `Skipping redundant LT.` which ends in `mov al,1` — success without training |
| `0x4757E` | `jne` → `0x475F1` | skips the `forceTrain` fallback when `[rbx+0x388] != 0` |
| `0x46F0E` | `jne` → `0x47072` | jumps straight to completion when `enableFlush()` reports success |

577.00 build (`32.0.15.7700`, `.text` VA `0x1000` raw `0x800`), function
`[0x424A1, 0x43A01)`:

| RVA | Instruction | Effect |
|---|---|---|
| `0x43025` | `jne` → `0x4308E` | first entry into the skip block (`test r13b,r13b`) |
| `0x4303D` | `jne` → `0x4308E` | second entry (`test al,al`) |

The skip block ends at `0x430C4 (mov al,1)` / `0x430C6 (jmp epilogue)`, structurally the
same as 580.88's `0x4729D / 0x472B5`.

This matches [NVIDIA/open-gpu-kernel-modules issue #1405](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1405),
which describes the same silent-skip mechanism in the Linux driver.

## Patches

Definitions are in [`patches/patch-definitions.json`](patches/patch-definitions.json).
Offsets are build-specific; `tools/apply_patch.py` verifies MD5 and every original byte
before writing.

### 580.88 (`32.0.16.1088`)

| Version | Sites patched | Cold-boot result observed |
|---|---|---|
| v1 | `0x46E4A` | 0 / 2 boots showed 152 Hz |
| v2 | `0x46E4A` + `0x4757E` | 6 / 8 boots |
| v3 | v2 + `0x46F0E` | 1 / 1 boot, link held ~5 h |

### 577.00 (`32.0.15.7700`)

| Version | Sites patched | Cold-boot result observed |
|---|---|---|
| v1 | `0x43025` + `0x4303D` | 1 / 1 boot |

**The 577 sample is a single boot. It does not establish that 577 + v1 is stable.**
More cold boots are required before drawing any conclusion.

## Usage

This repository distributes no NVIDIA binaries. Supply your own `nvlddmkm.sys`.

1. Locate it under
   `C:\Windows\System32\DriverStore\FileRepository\<package>\nvlddmkm.sys`
2. Check its MD5 against the build entry in `patches/patch-definitions.json`
   (`412cb552…` for 580.88, `09697fb0…` for 577.00)
3. Patch:
   ```
   python tools/apply_patch.py --input nvlddmkm.sys --output nvlddmkm.sys.patched --version v1
   python tools/verify_patch.py --input nvlddmkm.sys.patched --version v1
   ```
4. Sign it (see `docs/DRIVER-SIGNING.md` — with the certificate in Root and
   TrustedPublisher, `testsigning` is not required)
5. Replace the file: `tools/replace-driver.ps1` from Windows, or
   `deploy/apply-in-pe.bat` from WinPE
6. Reboot and record the result (`tools/record-boot.ps1`)

Full steps: [`docs/INSTALL.md`](docs/INSTALL.md).

## Known limitations

- **The bug is not fully characterised.** The 580.88 v2/v3 samples still failed on some
  cold boots (25% in v2). Those failures trace to `DPCD 0x160` writes the sink does not
  acknowledge — a hardware timing condition, not a software branch.
- **Whether 577.00 + v1 improves on stock 577.00 is unknown.** One boot is not evidence.
- **Occasional flicker** (screen blanks under 1 s) at 4K152 12 bpc. Reported across
  580.xx/581.xx/61x/62x branches; no fix exists as of 621.47 (2026-12-01).
- **No version is known to be immune.** 577.00 reproduces the cold-boot failure too.
- **Offsets are build-specific.** Any driver change requires re-analysis.
- Driver-signature behaviour, Code 52 causes and the trust-store mechanism are documented
  in [`docs/DRIVER-SIGNING.md`](docs/DRIVER-SIGNING.md).

## Feedback to NVIDIA

A ready-to-post report is in [`docs/FEEDBACK-TO-NVIDIA.md`](docs/FEEDBACK-TO-NVIDIA.md).
Post it to the GeForce driver feedback forum and/or open an issue at
`NVIDIA/open-gpu-kernel-modules`. Issue #1667 is one such report.

## Tooling

| Script | Purpose |
|---|---|
| `tools/apply_patch.py` / `tools/verify_patch.py` | Byte-patch and verify `nvlddmkm.sys` |
| `tools/replace-driver.ps1` | Replace the driver from Windows (`MoveFileEx` with `REPLACE_EXISTING` + `DELAY_UNTIL_REBOOT`); `-Clear` withdraws the pending entry |
| `tools/record-boot.ps1` | Record driver version and whether 152 Hz is present, once per boot |
| `tools/force-mode.ps1` | List modes, apply a target refresh rate, optional `-Watch` loop |
| `tools/deploy-driver.ps1` | Full deploy flow (certificate, bcdedit, staged replace) — earlier path |
| `deploy/apply-in-pe.bat` / `deploy/rollback.bat` | WinPE apply and rollback |

Scripts contain example absolute paths from the test machine; adjust before use.

## License

MIT — see [LICENSE](LICENSE). No NVIDIA code or binaries are distributed here.
