# nv-dsc-handshake-fix

Workaround for NVIDIA DisplayPort **DSC handshake failure on cold boot**: the high
refresh modes (4K 144/152 Hz) disappear or the screen stays black until the cable is
re-plugged or the monitor is power-cycled.

> **Status: experimental, single-machine testing.**
> Lenovo Legion R7000 2020 / GTX 1650 (TU117M) / HKC G28XR 4K 144 Hz /
> Windows 11 25H2 (26200).

## Driver versions used in this document

| Reported version | Internal version | Notes |
|---|---|---|
| 610.88 | `32.0.16.1088` | the newer build that was installed first; exhibits the cold-boot DSC failure |
| 577.00 | `32.0.15.7700` | older build; also exhibits the cold-boot failure |

Mapping rule: for `32.0.16.1088`, take the last five digits of the concatenated
`16` + `1088` → `161088` → `61088` → **610.88**. (An earlier revision of this repo
incorrectly called this build 580.88; corrected 2026-12-15.)

## TL;DR — what actually worked, and what did not

**Working (partial): G-Sync.** Enabling **G-Sync** on the monitor with the **stock
577.00 driver** produces 4K 152 Hz 12 bpc RGB with no patching, no `testsigning` and no
watermark. It is not perfect: DSC modes still occasionally disappear on a cold boot and
need a monitor power-cycle (or a few mode switches) to come back. See
[`docs/G-SYNC.md`](docs/G-SYNC.md).

**Not working: every driver patch tried.** The closest attempt (v10) injects a 49-byte
code cave that retries `setDscEnable` 8 times, 1 ms apart. It does make 152 Hz work on
hot mode switches, but:

- **on a cold boot 152 Hz is not enumerated at all** — the failure happens earlier, in
  `getDSCSupport` (`0x4AE7A` returns `0x40000001`), before `setDscEnable` is ever called;
- it introduces **flicker** on the normal path.

So v10 is a dead end. The real cold-boot gate is the DSC capability probe, not the
enable write. See `analysis/reverse-engineering.md` for the full chain.

**Current recommendation:** stock 577.00 + G-Sync, no patch, no `testsigning`.

## The problem

On this hardware, 3840x2160 @ 152 Hz 12 bpc RGB requires DSC compression of roughly
2.2:1 (pixel clock 1321.8 MHz, 8 MHz below the GTX 1600-series single-head limit of
1330 MHz). On a cold boot the driver frequently fails to negotiate DSC: either the
high-refresh modes never appear, or the mode is set and the monitor stays black
because it cannot decode the DSC stream. Re-plugging / power-cycling the monitor
eventually works — a real HPD forces the retraining.

## Root cause (reverse engineered)

`DisplayPort::ConnectorImpl::trainLinkOptimized` contains early-out paths that skip
link training while still reporting success. When training is skipped,
`bLinkTrainingStatus` stays false, `setDeviceDscState(dev, true)` is never reached,
and `DPCD 0x160 (DSC_ENABLE)` is never written.

610.88 (`32.0.16.1088`, `.text` VA `0x1000` raw `0x800`):

| RVA | Instruction | Effect |
|---|---|---|
| `0x46E4A` | `jne` → `0x46E97` | `Skipping redundant LT.` branch — `mov al,1` without training |
| `0x4757E` | `jne` → `0x475F1` | skips the `forceTrain` fallback when `[rbx+0x388] != 0` |
| `0x46F0E` | `jne` → `0x47072` | jumps to completion when `enableFlush()` reports success |

577.00 (`32.0.15.7700`), `trainLinkOptimized` at `[0x424A1, 0x43A01)`:

| RVA | Instruction | Effect |
|---|---|---|
| `0x43025` | `jne` → `0x4308E` | skip-block entry 1 (`test r13b,r13b`) |
| `0x4303D` | `jne` → `0x4308E` | skip-block entry 2 (`test al,al`) |

The skip block ends at `0x430C4 (mov al,1)` / `0x430C6 (jmp epilogue)`.

## Patches

Definitions in [`patches/patch-definitions.json`](patches/patch-definitions.json).
Offsets are build-specific; `tools/apply_patch.py` verifies MD5 and all original bytes.

### 610.88 — partially effective

| Version | Sites | Cold-boot result |
|---|---|---|
| v1 | `0x46E4A` | 0 / 2 |
| v2 | v1 + `0x4757E` | 6 / 8 |
| v3 | v2 + `0x46F0E` | 1 / 1, link held ~5 h |

### 577.00 — retry-injection line

| Version | What it does | Result |
|---|---|---|
| v1 | skip-block entries | black |
| v2 | + `0x431D0` train-success gate | black |
| v3 | + `0x4311D` flush fast path | black |
| v4 | + `0x430F4` `0x43243` | black |
| v5 | + `0x42CBE` `0x4314A` | black |
| v6 | + `0x59D1A` EvoMainLink fallback | black, **and breaks 152 Hz entirely** |
| v7 | VRR outer retry 3 → 30 | breaks DSC enumeration |
| v8 | v7 + VRR error codes no longer abort | breaks DSC enumeration |
| v9 | code cave, **one** retry of `setDscEnable`, no delay | 152 Hz lights up but still needs many manual switches |
| **v10** | code cave, **8** retries of `setDscEnable`, 1 ms apart | **152 Hz stable across repeated switches** |

**Use v10. Do not use v1–v8.**

## G-Sync workaround (recommended)

1. Open NVIDIA Control Panel → **Set up G-SYNC** → enable **G-SYNC, G-SYNC Compatible**
   for the G28XR.
2. Set 3840x2160 @ 152 Hz, 12 bpc, RGB.
3. The monitor now decodes the DSC stream. Verify with `tools/force-mode.ps1 -List`.
4. Install the persistence script (checks DRS config and refresh rate at every logon):

   ```
   powershell -ExecutionPolicy Bypass -File tools\persist-152.ps1 -Install
   ```

**G-Sync settings live in the DRS database** (`C:\ProgramData\NVIDIA Corporation\Drs\nvdrsdb0.bin`).
Back it up; the persistence script restores it if it changes.

## Why G-Sync works

`nvlddmkm.sys` 577 contains:

```
DisplayPort::VrrEnablement::start: **** VRR Enablement Started ****
DisplayPort::VrrEnablement::vrrEnableMonitor: ** VRR_MON_ENABLE starts **
DisplayPort::VrrEnablement::vrrEnableDriver: ** VRR_DRV_ENABLE starts **
notifyShortPulse: DP> VRR enablement state is not synced. Re-enable it.
notifyShortPulse: DP> VRR enablement failed on multiple retries.
notifyLongPulseInternal: DP> Re-enabling previously enabled zombie VRR monitor
```

Every VRR re-enablement reconfigures the DP link — including the DSC handshake.
That is the automatic retry loop the plain DSC path lacks, and it is why the
static patches could never reproduce it. Full write-up: [`docs/G-SYNC.md`](docs/G-SYNC.md).

## Known limitations

- **G-Sync persistence across reboots is not yet verified on this machine.** The
  persistence script mitigates DRS drift but cannot force a driver re-read without
  a GPU restart (which has caused BSODs on this machine before).
- **577.00 reproduces the cold-boot failure without G-Sync.** No driver version is
  known to be immune without the G-Sync workaround.
- **Occasional flicker** at 4K152 12 bpc remains possible (VRR reduces but does not
  eliminate DSC bit errors).
- Offsets are build-specific; any driver change requires re-analysis.
- **Current signing state: stock WHQL driver, `testsigning = No`, `nointegritychecks = No`,**
  no watermark. Signature mechanics (for the patch route only):
  [`docs/DRIVER-SIGNING.md`](docs/DRIVER-SIGNING.md).

## Feedback to NVIDIA

A ready-to-post report is in [`docs/FEEDBACK-TO-NVIDIA.md`](docs/FEEDBACK-TO-NVIDIA.md).
Issue #1667 tracks it upstream.

## Tooling

| Script | Purpose |
|---|---|
| `tools/apply_patch.py` / `tools/verify_patch.py` | Byte-patch and verify `nvlddmkm.sys` |
| `tools/replace-driver.ps1` | Replace driver from Windows (`MoveFileEx` delayed replace); `-Clear` withdraws |
| `tools/record-boot.ps1` | Log driver version and 152 Hz presence per boot |
| `tools/force-mode.ps1` | List modes, apply a refresh rate, optional `-Watch` |
| `tools/persist-152.ps1` | Logon persistence: DRS check + 152 Hz enforcement (`-Install` / `-Check` / `-Apply`) |
| `tools/deploy-driver.ps1` | Full deploy flow (certificate, bcdedit, staged replace) — earlier path |
| `deploy/apply-in-pe.bat` / `deploy/rollback.bat` | WinPE apply and rollback |

Scripts contain example absolute paths from the test machine; adjust before use.

## License

MIT — see [LICENSE](LICENSE). No NVIDIA code or binaries are distributed here.
