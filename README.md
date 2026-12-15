# nv-dsc-handshake-fix

Workaround for NVIDIA DisplayPort **DSC handshake failure on cold boot**: the high
refresh modes (4K 100/120/152 Hz) disappear from the mode list, or the mode is set and
the monitor stays black because it cannot decode the DSC stream.

> Single-machine testing: Lenovo Legion R7000 2020 / GTX 1650 (TU117M) /
> HKC G28XR 4K 144 Hz / Windows 11 25H2 (26200).

## Driver versions

| Marketing | Internal | Notes |
|---|---|---|
| 610.88 | `32.0.16.1088` | `nvlddmkm.sys` 120,332,520 B, MD5 `412cb552…`; package dir `nvltsi.inf_amd64_*` |
| 577.00 | `32.0.15.7700` | `nvlddmkm.sys` 111,672,040 B, MD5 `09697fb0…`; package dir `nvlti.inf_amd64_*` |

Mapping rule: `32.0.16.1088` → concatenate `16` + `1088` = `161088` → last five digits
`61088` → **610.88**. (Earlier revisions of this repo mislabelled this build as 580.88;
corrected 2026-12-15.)

## Current configuration

```
Driver   610.88 (32.0.16.1088) + v3 patch
Display  3840x2160 @ 152 Hz, 12 bpc, RGB
Patch    v3 — three sites in trainLinkOptimized
Boot     testsigning = Yes  →  Test Mode watermark
```

**v3 on 610.88 is the only patch set that has ever produced a working 152 Hz.**
Measured cold-boot results: v1 `0/2`, v2 `6/8`, v3 `1/1` (link held ~5 h). A larger v3
sample is still being collected — one successful boot is not a stability proof.

## The problem

3840×2160 @ 152 Hz 12 bpc RGB needs ~56.6 Gbps of raw bandwidth
(pixel clock 1321.8 MHz, 8 MHz below the GTX 1600-series single-head limit of
1330 MHz). DP 1.4 HBR3 carries 25.92 Gbps, so DSC at roughly 2.2:1 is mandatory.
On a cold boot the driver frequently fails to negotiate DSC and the high-refresh modes
never appear. Re-plugging the cable or power-cycling the monitor forces a retrain and
usually restores them.

## Root cause (610.88)

`DisplayPort::ConnectorImpl::trainLinkOptimized` (`[0x462A1, 0x47869)`) contains early-out
paths that skip link training while still reporting success:

| RVA | Instruction | Effect |
|---|---|---|
| `0x46E4A` | `jne` → `0x46E97` | enters `Skipping redundant LT.`, which ends in `mov al,1` — success without training |
| `0x4757E` | `jne` → `0x475F1` | skips the `forceTrain` fallback when `[rbx+0x388] != 0` |
| `0x46F0E` | `jne` → `0x47072` | jumps straight to completion when `enableFlush()` reports success |

With `bLinkTrainingStatus` false, `setDeviceDscState(dev, true)` is never reached and
`DPCD 0x160 (DSC_ENABLE)` is never written.

## Patches

Definitions: [`patches/patch-definitions.json`](patches/patch-definitions.json).
Offsets are build-specific. `tools/apply_patch.py` verifies MD5 and every original byte
before writing.

### 610.88 — the working line

| Version | Sites patched | Cold-boot result |
|---|---|---|
| v1 | `0x46E4A` | 0 / 2 |
| v2 | v1 + `0x4757E` | 6 / 8 |
| **v3** | v2 + `0x46F0E` | **1 / 1, link held ~5 h** |

### 577.00 — every attempt failed

Ten patch sets were tried on this build. **None fixed 152 Hz**, and several made things
worse. They are retained in the definitions file for reference only.

| Version | Approach | Result |
|---|---|---|
| v1–v5 | progressive NOP of skip/return-false paths in `trainLinkOptimized` | black |
| v6 | + `EvoMainLink2x::train` fallback | black; **breaks 152 Hz entirely** |
| v7–v8 | raise VRR retry count / ignore VRR error codes | **destroys DSC mode enumeration** (only 50/59/60 left) |
| v9 | code cave, one retry of `setDscEnable`, no delay | 152 Hz appears but needs many manual switches |
| v10 | code cave, 8 retries of `setDscEnable`, 1 ms apart | works on hot switches, **but fails on cold boot and introduces flicker** |

**Do not apply any 577 patch set.** The cold-boot gate on 577 is not `setDscEnable`; see
[`analysis/reverse-engineering.md`](analysis/reverse-engineering.md).

## Install

Full steps: [`docs/INSTALL.md`](docs/INSTALL.md). Short form:

```
pnputil /add-driver "<extract>\Display.Driver\nvltsi.inf" /install   # 610.88
python tools\apply_patch.py --input nvlddmkm.sys --output patched.sys --version v3
signtool sign /fd sha256 /ph /s My /sha1 <thumbprint> patched.sys
```

Then replace the file (from Windows with `tools/replace-driver.ps1`, or from WinPE with
`deploy/apply-in-pe.bat`) and reboot.

- Do **not** run the NVIDIA installer with `/clean` — it removes the existing driver
  first and can leave the machine with no display driver.
- Installing only the display INF leaves out HDAudio; the monitor's audio disappears.
  `docs/INSTALL.md` Step 4b covers it.
- The patched file is self-signed, so `testsigning` must be on. See
  [`docs/DRIVER-SIGNING.md`](docs/DRIVER-SIGNING.md).

## Verification

```
powershell -ExecutionPolicy Bypass -File tools\force-mode.ps1 -List
```

The 4K row must list `50, 59, 60, 100, 120, 152`. `tools/record-boot.ps1` logs the driver
hash and whether 152 Hz was present, once per boot, so cold-boot statistics accumulate
by themselves.

## Known limitations

- **v3 sample size is small** (1 cold boot). Repeated boots are still being measured.
- **`testsigning` watermark** on the desktop — unavoidable while the driver is
  self-signed.
- **Occasional flicker** at 4K152 12 bpc has been reported on this hardware with other
  driver builds; not observed with v3 so far.
- **Offsets are build-specific.** Any driver change invalidates them.
- If Windows Update reinstalls the driver package, the patch is lost.

## Feedback to NVIDIA

Ready-to-post report: [`docs/FEEDBACK-TO-NVIDIA.md`](docs/FEEDBACK-TO-NVIDIA.md).
Upstream issue: `NVIDIA/open-gpu-kernel-modules#1667`.

## Tooling

| Script | Purpose |
|---|---|
| `tools/apply_patch.py` / `tools/verify_patch.py` | Byte-patch and verify `nvlddmkm.sys` |
| `tools/replace-driver.ps1` | Replace driver from Windows (`MoveFileEx` delayed replace); `-Clear` withdraws |
| `tools/record-boot.ps1` | Log driver hash and 152 Hz presence per boot |
| `tools/force-mode.ps1` | List modes, apply a refresh rate, optional `-Watch` |
| `tools/persist-152.ps1` | Logon check: 152 Hz enforcement + DRS drift detection |
| `tools/deploy-driver.ps1` | Full deploy flow (certificate, bcdedit, staged replace) |
| `deploy/apply-in-pe.bat` / `deploy/rollback.bat` | WinPE apply and rollback |

Scripts contain absolute paths from the test machine; adjust before use.

## License

MIT — see [LICENSE](LICENSE). No NVIDIA code or binaries are distributed here.

## Local archive layout

This checkout also carries the working binaries and machine state, kept out of git
because of size:

```
binaries/
  nvlddmkm.sys.610.88.orig       original 610.88, MD5 412cb552…
  nvlddmkm.sys.610.88.v2         patched + signed, MD5 0430c994… (6/8 cold boots)
  nvlddmkm.sys.610.88.v3         patched + signed, MD5 a519f91a… (the working set)
  LocalDSCFix.cer                the code-signing certificate
  577-reference/
    nvlddmkm.sys.577.00.orig     original 577.00, MD5 09697fb0… (reference only)
drs-backup/                      NVIDIA DRS database with G-Sync enabled
  nvdrsdb0.bin  nvdrsdb1.bin  nvdrssel.bin
tools/                           apply/verify + deploy + diagnostics
```

Driver installers are **not** stored here; they live in
`D:\Files\System\Windows\Drivers\` (610.88) and
`D:\Files\System\c-relocated\drv577\` (577.00).

Diagnostic helpers in `tools/` beyond the patch/deploy scripts:
`loop-test3.ps1` (60↔152 cycle test), `soft-replug2.ps1` (disable/enable the monitor
device to force re-enumeration), `read-display-info.ps1` (DisplayDatabase colour-depth
dump), `gsync-read.ps1` / `list-db-keys.ps1` (NVAPI G-Sync state), `check-sign.ps1`
(signature + testsigning state).
