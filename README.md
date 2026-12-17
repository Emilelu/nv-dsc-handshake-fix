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
Driver   610.88 (32.0.16.1088) + v8 patch (8BA1784F…)
Display  3840x2160 @ 152 Hz, 12 bpc, RGB
G-Sync   enabled
Boot     testsigning = Yes  →  Test Mode watermark
```

**v8 is the current patch** (applied 2026-12-18 02:54). It is the first set that produced
152 Hz on a cold boot twice in a row without a re-plug. It combines two edits:

1. **v7** — in `assessLink`, NOP the `je` that skips the DSC-caps read when no HPD
   long-pulse has set the "link state toggled" flag (`0x140031c96`).
2. **force the capability byte** — `getDSCSupport`'s `movzx eax,[rsp+0x40]` becomes
   `mov eax,3` (`0x1400519c3`), so both DSC bits read as set.

Sample so far: **v8 cold boots 2 / 2** (02:55:50, 02:57:20). **v7 alone was 1 / 2**
(152, then 60). Observation is continuing — treat v8 as a candidate, not a proof.

**Why the capability byte can be 0:** on a cold boot the sink sometimes answers DPCD
0x60 with the DSC bits clear. A re-plug (long HPD pulse) sets `[dev+0x4f8]=1` in
`notifyLongPulseInternal`, which makes `assessLink` re-read the caps — the log line is
`"Link state toggled, reading DSC caps now"`. Without that pulse the read is skipped
entirely (v7 unblocks that). When the read does run, the answer can still be 0, which is
what the v8 override covers.

## v4/v5/v6 — the getDSCSupport retry line (all failed)

`DisplayPort::DeviceImpl::getDSCSupport` (`0x51950`–`0x51AC6`) reads **DPCD 0x00060**
(`DSC_CAPABILITY`) exactly once:

```
0x5198E  mov edx, 0x60            ; DPCD 0x60
0x519B9  call [AUX read]
0x519BF  test eax, eax
0x519C1  jne  0x519E7             ; failure -> log and give up, no retry
```

On success it sets `[dev+0x409]` / `[dev+0x40C]` from bits 0 and 1 of the capability byte,
then `[dev+0x408] = OR of the two`, and returns that bool. On failure the flags stay 0, so
the driver concludes the sink has no DSC and **never enumerates 100/120/152 Hz**.
`setDscEnable` is never reached — which is why patching it (v9/v10 on 577) could not help
a cold boot.

v4 redirects the failure branch into a cave that retries the AUX read:

```
0x519E7  lea r9,[rbx+0x344]      ->  jmp 0x140CF3503 + nop nop

Cave @ 0x140CF3503 (60 of 61 bytes):
  mov byte [rsp+0x30], 8          ; counter, in an unused stack slot
loop:
  mov ecx, 1000
  call [KeStallExecutionProcessor]; 1 ms settle
  mov rcx, rbx                    ; device
  mov edx, 0x60                   ; DPCD DSC_CAPABILITY again
  lea r8, [rsp+0x48]
  mov r9d, 1
  call [AUX read]
  test al, al
  jnz ok
  dec byte [rsp+0x30]
  jnz loop
  jmp fail

Cave @ 0x140CF3487 (17 of 57 bytes):
fail: lea r9,[rbx+0x344]; jmp 0x519EE   ; original failure path
ok:   jmp 0x519C3                        ; original success path
```

Design constraints worth keeping if this is ever reworked:

- **No `push`/`pop`.** `rsp` must stay exactly as the function left it, because
  `[rsp+0x20]` and `[rsp+0x28]` hold argument 5 and argument 6 for the AUX call.
- **The counter lives in `[rsp+0x30]`**, an unused slot in the 0x90-byte frame.
- **Every retry re-establishes `rcx`, `rdx`, `r8`, `r9`** — the AUX call clobbers them.
- **Failure still takes the original path.** Success is never faked; that was the mistake
  behind the 577 v7/v8 attempts.

What went wrong afterwards: **v4** only changed the failure branch, but never reloaded
`rax` before the CFG thunk (`0x140cf32b0` is `jmp rax`) and pointed `r8` at the wrong
stack slot (`0x48` instead of `0x40`). **v5** retried from the two call sites instead —
rejected because the cave sits outside `.pdata` (no unwind info, and `getDSCSupport` has
an exception handler). **v6** went back inside the function, fixed `rax`/`r8`/buffer
zeroing, and retried the DPCD 0x60 AUX read 8×1 ms — applied, rebooted, **still 50/59/60
and no nvlddmkm event**, which means the AUX read succeeded and the sink reported DSC=0.

## v3 — why it was unsafe

v3 made 152 Hz available and passed an initial cold-boot sample (v1 `0/2`, v2 `6/8`,
v3 `1/1`, link held ~5 h). It was then reverted after this sequence, reproduced on the
test machine:

```
19:03:50  nvlddmkm  Error  id=14   \Device\Video20
          CMDre 00000000 00000200 00000140 00000005 00000001
19:04:43  system stops responding
19:05:35  Kernel-Power id=41 "rebooted without cleanly shutting down"
```

Supporting evidence that this was a **hard hang, not a bugcheck**:

| Signal | Result |
|---|---|
| Minidump directory | empty |
| `MEMORY.DMP` | absent |
| WHEA errors | none |
| TDR (`Display` id=4101) | none in 7 days |
| LiveKernelReports | empty |

So the kernel never reached `KeBugCheckEx` — the display driver stalled while holding GPU
engine state, during a mode switch.

**Mechanism.** All three v3 sites sit inside `trainLinkOptimized` and NOP out early-outs
that skip training. With them patched, every attach runs the full training sequence. At
152 Hz 12 bpc the link needs DSC ≈ 2.2:1, i.e. almost no margin; if the sink's DSC
decoder is not ready yet, the AUX transactions inside training fail and the driver hangs
on the error path.

**Do not apply v3 if you switch display modes frequently.** Stock 610.88 plus G-Sync
does not exhibit this.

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

### 610.88 — patch history

| Version | What it did | Result | Verdict |
|---|---|---|---|
| v1 | `0x46E4A` | 0 / 2 cold boots | ineffective |
| v2 | v1 + `0x4757E` | 6 / 8 cold boots | partial |
| v3 | v2 + `0x46F0E` | 1 / 1 cold boot, ~5 h | **unsafe — hard freeze on mode switch** |
| v4 | code cave around `getDSCSupport`'s AUX failure branch | — | **broken**: `rax` not reloaded; the CFG thunk is `jmp rax` |
| v5 | retry the whole `getDSCSupport` call from both call sites | — | **rejected**: cave is outside `.pdata`, no unwind info |
| v6 | in-place retry of the DPCD 0x60 AUX read (8 × 1 ms) | **cold boot still 50/59/60, no nvlddmkm error** | **failed** — the read succeeds, the sink reports DSC=0 |
| v7 | `assessLink`: NOP the "link toggled" gate (`0x140031c96`) | 1 / 2 cold boots (152, then 60) | insufficient alone |
| **v8** | v7 + force the capability byte (`0x1400519c3` → `mov eax,3`) | **2 / 2 cold boots so far** | **current candidate** |

**So the retry idea was wrong** — the read is not failing. The gate is upstream
(`assessLink`) and the capability value itself; that is what v7/v8 target.

## v7 / v8 — the link-toggled gate and the capability override

`getDSCSupport` is only reached from two callers: `assessLink` and `processNewDevice`.

`assessLink` (`0x140030cd0`) contains the log string
`"DisplayPort::ConnectorImpl::assessLink: DP> Link state toggled, reading DSC caps now"`,
at `0x140031c9c`:

```
0x140031c91  cmp byte [rsp+0x60], 0
0x140031c96  je  0x140032104         ; skip the DSC-caps read unless "toggled"
0x140031c9c  ... log ...
0x140031d18  call getDSCSupport      ; the only place the caps are read here
```

`[rsp+0x60]` is set to 1 only at `0x1400310f2`, and only when `[rbx+0x4f8]` is nonzero.
`[rbx+0x4f8]` is set to 1 at `0x14003fc60` inside `notifyLongPulseInternal`, next to the
string `"CONN> Link Awaiting Transition."` — i.e. only an HPD long pulse (cable re-plug,
monitor power cycle) sets it.

**v7** NOPs the `je` at `0x140031c96` (6 bytes) so the DSC-caps block runs on every
`assessLink` call regardless of the toggle flag. Cold-boot result: 1 / 2 (first boot
152, second boot 60) — not enough on its own.

**v8** keeps the v7 NOP and adds one more edit in `getDSCSupport`:

```
0x1400519c3  0F B6 44 24 40   movzx eax, byte [rsp+0x40]
          ->  B8 03 00 00 00   mov   eax, 3
```

`al = 3` sets bit0 and bit1, so the two `test al,1` / `test al,2` checks both pass,
`[dev+0x409]` / `[dev+0x40C]` are set and `[dev+0x408] = 1` → `getDSCSupport` returns
true. Cold-boot result: 2 / 2 (02:55:50, 02:57:20).

**Risk:** this is a forced capability claim. If a sink really cannot do DSC, the driver
will still take the DSC path for it. On this machine the monitor does support DSC
(152 Hz works after a re-plug), so the override matches reality. It is not a root-cause
proof — it is an override that made the cold boot work in the sample so far.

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

## Install (610.88 + v8)

Full steps: [`docs/INSTALL.md`](docs/INSTALL.md). Short form:

```
pnputil /add-driver "<extract>\Display.Driver\nvltsi.inf" /install   # 610.88
pnputil /add-driver "<extract>\HDAudio\nvhda.inf" /install           # monitor audio
Add-AppxPackage "<extract>\Display.Driver\NVCPL\*.appx"            # control panel
# then the v8 patch: sign + replace the .sys (see docs/INSTALL.md steps 4-7)
```

Then enable G-Sync in NVIDIA Control Panel and set 3840×2160 @ 152 Hz, 12 bpc, RGB.
The compile-time file `binaries/nvlddmkm.sys.610.88.v8` is the signed, ready-to-use
patch; `patches/patch-definitions.json` describes the two edits.

**Fallback (no patch):** stock 610.88 + G-Sync. 152 Hz works after a re-plug /
power-cycle; the cold boot may lose the DSC modes. No `testsigning`, no watermark.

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

- **v8 sample is small** — 2 / 2 cold boots at the time of writing. Longer observation
  is still running.
- **v8 forces the DSC capability bits to "supported"** (`mov eax,3`). It does not prove
  the sink reported DSC; it overrides what it reported.
- **`testsigning` watermark** on the desktop — the patched file is self-signed.
- **v3 hard-freezes the system on display-mode switches** (nvlddmkm id=14 → no bugcheck,
  no dump). Do not use it.
- **Cold boot loses the DSC modes** on **stock** 610.88; power-cycling the monitor (or
  re-plugging the DP cable) restores 152 Hz.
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
  nvlddmkm.sys.610.88.orig       original 610.88, MD5 412cb552… — stock / rollback source
  nvlddmkm.sys.610.88.v7         signed v7 (link-toggled gate NOP only), MD5 25959544…
  nvlddmkm.sys.610.88.v8         signed v8 (v7 + forced DSC capability), MD5 8ba1784f…
  LocalDSCFix.cer                the code-signing certificate
  577-reference/
    nvlddmkm.sys.577.00.orig     original 577.00, MD5 09697fb0… (reference only)
drs-backup/                      NVIDIA DRS database with G-Sync enabled
  nvdrsdb0.bin  nvdrsdb1.bin  nvdrssel.bin
tools/                           apply/verify + deploy + diagnostics
```

The 610.88 installer is **not** stored here; it lives in
`D:\Files\System\Windows\Drivers\610.88-notebook-win10-win11-64bit-international-nsd-dch-whql.exe`.
(The 577.00 installer was removed in the 2026-12-15 cleanup.)

Diagnostic helpers in `tools/` beyond the patch/deploy scripts:
`loop-test3.ps1` (60↔152 cycle test), `soft-replug2.ps1` (disable/enable the monitor
device to force re-enumeration), `read-display-info.ps1` (DisplayDatabase colour-depth
dump), `gsync-read.ps1` / `list-db-keys.ps1` (NVAPI G-Sync state), `check-sign.ps1`
(signature + testsigning state).
