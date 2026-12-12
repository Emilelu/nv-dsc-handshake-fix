# nv-dsc-handshake-fix

Workaround for NVIDIA DisplayPort **DSC handshake failures on cold boot** — high refresh
modes (4K 144/152 Hz) disappear from the mode list and the display falls back to 60 Hz
until the cable is physically re-plugged.

This repository documents the reverse-engineered root cause and provides byte-level
patches for `nvlddmkm.sys` (Windows kernel display driver).

> **Status: experimental.** Tested on one machine only:
> Lenovo Legion R7000 2020 / GTX 1650 (TU117M) / HKC G28XR 4K 144 Hz,
> driver `32.0.16.1088` (GeForce 580.88 branch), Windows 11 25H2 (26200).

## The problem

On this hardware, 3840x2160 @ 152 Hz 12 bpc RGB requires DSC compression of roughly
2.2:1 (`pixel clock 1321.8 MHz`, just 8 MHz below the GTX 1600-series single-head
limit of 1330 MHz). On a cold boot the driver often fails to negotiate DSC and simply
never enumerates the high-refresh modes — only `50/59/60 Hz` remain available.

Re-plugging the cable several times eventually works, because a real HPD (hot-plug
detect) forces the driver to redo link training and DSC enable.

## Root cause (reverse engineered)

`DisplayPort::ConnectorImpl::trainLinkOptimized` (`[0x462a1, 0x47869)` in this build)
contains several early-out paths that skip link training while still reporting success:

| Site | Logic |
|---|---|
| `0x46E4A` | `jne` into the `Skipping redundant LT.` branch — returns `al = 1` without training |
| `0x4757E` | `jne` over the `forceTrain` fallback when `[rbx+0x388] != 0` |
| `0x46F0E` | `jne` straight to completion when `enableFlush()` reports success — no verification/retry |

Because `bLinkTrainingStatus` stays false, `setDeviceDscState(dev, true)` is skipped and
`DPCD 0x160 (DSC_ENABLE)` is never written. The sink receives a DSC stream it cannot
decode, or the high-refresh modes are never offered at all.

This matches [NVIDIA/open-gpu-kernel-modules issue #1405](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1405)
for the Linux driver, which describes the same `dpPreModeset()` / `trainLinkOptimized()`
silent-failure mechanism.

## Patches

See [`patches/patch-definitions.json`](patches/patch-definitions.json).

| Version | Changes | Measured cold-boot success |
|---|---|---|
| v1 | `0x46E4A` only | 0/2 (0%) |
| v2 | `0x46E4A` + `0x4757E` | 6/8 (75%) |
| **v3** | `0x46E4A` + `0x4757E` + `0x46F0E` | 1/1 (100%), 5 h stable |

## Usage

You must supply your own `nvlddmkm.sys` — this repository contains no NVIDIA binaries.

1. Locate your driver:
   `C:\Windows\System32\DriverStore\FileRepository\<package>\nvlddmkm.sys`
2. Verify its MD5 equals `412cb552e064341dc5f43b2772563b89` (build 32.0.16.1088).
3. Apply a patch:

   ```
   python tools/apply_patch.py --input nvlddmkm.sys --output nvlddmkm.sys.patched --version v3
   ```
4. Sign the result with a self-signed code-signing certificate (kernel-mode EKU).
5. Replace the file from WinPE (`deploy/apply-in-pe.bat`).
6. Enable `testsigning` — self-signed kernel drivers are rejected otherwise (Code 52).

Full steps: [`docs/INSTALL.md`](docs/INSTALL.md).

## Known limitations

- **`testsigning` watermark** on the desktop — unavoidable for self-signed kernel drivers.
- **~25% cold-boot failure rate remains** in v2 samples; v3 has too few samples yet.
  Failures trace to `DPCD 0x160` writes that the sink does not acknowledge — a hardware
  timing issue, not a software branch.
- **Occasional flicker** (screen blanks < 1 s) on 4K152 12 bpc. NVIDIA has shipped
  flicker regressions in 580.xx/581.xx and later branches; no official fix exists as of
  621.47 (2026-12-01).
- Offsets are **build-specific**. A different driver version needs re-analysis.

## Feedback to NVIDIA

A ready-to-post report is in [`docs/FEEDBACK-TO-NVIDIA.md`](docs/FEEDBACK-TO-NVIDIA.md).
Post it to the GeForce driver feedback forum and/or open an issue at
`NVIDIA/open-gpu-kernel-modules`.


## Status as of 2026-12-13

Two working configurations are documented here.

### Recommended: 577.00, no patch needed

On this hardware **GeForce 577.00 (`32.0.15.7700`, 2025-07-14) exposes 4K 152 Hz natively** —
no patching, no `testsigning`, no watermark. It also does not show the intermittent
flicker that 580.xx/581.xx/61x/62x branches exhibit.

Install via the extracted package with `pnputil` (do **not** use the installer's `/clean`
flag — it uninstalls the old driver first and can leave the machine with no display driver):

```
pnputil /add-driver "<extract>\Display.Driver\nvlti.inf" /install
```

`nvlti.inf` covers laptop GTX 1650 (Section159 = `PCI\VEN_10DE&DEV_1F99&SUBSYS_3A4317AA`).

### Optional: 577.00 + v1 patch

If a particular 577 installation still hides 152 Hz, `patches/patch-definitions.json`
now contains a `32.0.15.7700` build with one patch set:

| Name | RVA | File offset | Original → Patched |
|---|---|---|---|
| `skip_redundant_lt_r13` | `0x43025` | `0x42825` | `75 67` → `90 90` |
| `skip_redundant_lt_al` | `0x4303D` | `0x4283D` | `75 4F` → `90 90` |

Both guard the same skip block in `trainLinkOptimized` `[0x424a1, 0x43a01)`, which ends
at `0x430C4 (mov al,1)` / `0x430C6 (jmp epilogue)`.

### Why the 577 build can load a modified .sys without testsigning

The driver package installed by `pnputil` keeps NVIDIA's original WHQL catalog
(`nvlti.cat`). Windows validates the catalog **once, at install time**, then treats the
package as signed on subsequent loads. Replacing only `nvlddmkm.sys` therefore does not
trigger a re-check. This is incidental behaviour, not a supported path: reinstalling the
package, a Windows Update driver refresh, or an integrity scan will surface Code 52 and
require `testsigning` (with watermark).

### 580.88 build (older work)

Kept for reference: `patches/patch-definitions.json` `32.0.16.1088` contains v1/v2/v3.
Measured cold-boot 152 Hz: v1 0/2, v2 6/8, v3 1/1. That build requires `testsigning`
and shows the Test Mode watermark.


## Tooling

`tools/` contains:

| Script | Purpose |
|---|---|
| `apply_patch.py` / `verify_patch.py` | Byte-patch and verify `nvlddmkm.sys` |
| `replace-driver.ps1` | Replace the driver from Windows (MoveFileEx REPLACE_EXISTING + DELAY_UNTIL_REBOOT); supports `-Clear` to withdraw |
| `record-boot.ps1` | Logs driver version and whether 152 Hz is present on each boot |
| `force-mode.ps1` | Lists modes, applies a target refresh rate, optional `-Watch` loop |
| `deploy-driver.ps1` | Full deploy flow (certificate, testsigning, staged replace) — older path, superseded by `replace-driver.ps1` |

Scripts contain example absolute paths for the test machine; adjust before use.

## License

MIT — see [LICENSE](LICENSE). No NVIDIA code or binaries are distributed here.
