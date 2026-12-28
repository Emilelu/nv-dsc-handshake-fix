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
Driver   610.88 (32.0.16.1088) + v16 candidate (v9 + only assessLink 0x140031f19 0x1e→0x21c, signed 9F7B1DA6…)
         installed 2026-12-22 15:33, awaiting cold-boot test (378 modes / 4K 6 / 152)
Display  3840x2160 @ 152 Hz, 32 bpp (378 modes, 4K 6 options) — after the 03:14 device re-enable
G-Sync   enabled (DRS database)
Boot     testsigning = Yes (re-set 2026-12-19 23:50; effective since the next boot)
```

**Latest state (2026-12-28 20:01):** v17 cold boots 8 YES / 1 NO valid. First v17 failure 2026-12-28 19:56:29: screen dark until monitor power cycle. Prior 8 OK (12-24 17:49:43 .. 12-27 23:58:04).
nv-dsc-boot-record task was disabled -> re-enabled 20:02.
v17 = v16 + assessLink extra-retry code cave (4 extra 150 ms reassess passes; port of macOS PR #804's 3×150 ms max-link retry).
More cold boots needed.

**v9 history: 7 / 9** (was 7/8 at 12-19 23:08; the 23:45 boot was the testsigning-off
incident). v9 is the last version that ever reached 152 on a cold boot; v10–v14 all failed
and were reverted. **v9 is not 100% either** — one boot left the screen black until Win+P,
and the 23:08:12 boot lost 152 again. v9 = v7 + v8 + one more NOP.

1. **v7** — in `assessLink`, NOP the `je` that skips the DSC-caps read when no HPD
   long-pulse has set the "link state toggled" flag (`0x140031c96`).
2. **v8** — `getDSCSupport`'s `movzx eax,[rsp+0x40]` becomes `mov eax,3`
   (`0x1400519c3`), so both DSC bits read as set.
3. **v9** — NOP the `jne 0x519E7` at `0x1400519c1`, so the forced `mov eax,3` is reached
   even when the AUX read failed.

Cold-boot history on this line (152 Hz present after power-on, no cable re-plug):

| Version | Cold boots |
|---|---|
| v7 | 1 / 2 |
| v8 | 2 / 3 (failed at 12:49 after an overnight power-off) |
| **v9** | **7 / 9** — 152 in the mode list; 12-19 16:21:34: screen black until Win+P; 23:08:12: lost 152 |
| stock | 1 / 2 (12-21 17:26 YES; 12-22 15:01 lost 152, re-enable restored) |

**The samples are small.** Treat v9 as a candidate, not as proof of 100%.

**Why the capability byte can be 0:** on a cold boot the sink sometimes answers DPCD
0x60 with the DSC bits clear — or the read itself fails while the monitor is waking. A
re-plug (long HPD pulse) sets `[dev+0x4f8]=1` in `notifyLongPulseInternal`, which makes
`assessLink` re-read the caps — the log line is
`"Link state toggled, reading DSC caps now"`. v7 removes that gate; v8/v9 remove the
capability answer from the decision entirely.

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

## Early-out paths in trainLinkOptimized (the v1–v3 target — not the final root cause)

`DisplayPort::ConnectorImpl::trainLinkOptimized` (`[0x462A1, 0x47869)`) contains early-out
paths that skip link training while still reporting success:

| RVA | Instruction | Effect |
|---|---|---|
| `0x46E4A` | `jne` → `0x46E97` | enters `Skipping redundant LT.`, which ends in `mov al,1` — success without training |
| `0x4757E` | `jne` → `0x475F1` | skips the `forceTrain` fallback when `[rbx+0x388] != 0` |
| `0x46F0E` | `jne` → `0x47072` | jumps straight to completion when `enableFlush()` reports success |

v1–v3 NOPed these (v2 6/8 cold boots, v3 1/1 then the hard freeze). **They are not what
the current patch targets**: cold-boot failures continued after them (v7 1/2, v8 2/3).
The current patch (v9) works upstream — see the v7 / v8 / v9 section below:
`assessLink`'s "link state toggled" gate and `getDSCSupport`'s DPCD 0x60 capability read.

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
| v8 | v7 + force the capability byte (`0x1400519c3` → `mov eax,3`) | 2 / 3 cold boots (failed 12:49 after overnight power-off) | closes the success path only — AUX-read failure still bails |
| **v9** | v8 + NOP the AUX-failure branch (`0x1400519c1` `jne`) | 7 / 9 boots — 152 in mode list (1 boot: black until Win+P; 23:08:12 lost 152; 23:45 testsigning-off) | **last version that ever reached 152 on a cold boot; not 100%** |
| v10 | v9 + 3 retry stubs (buggy counter → infinite loop) | applied 17:02, replaced 17:09 | superseded |
| v11 | v9 + 3 bounded retry stubs (8×1 ms) | applied 17:09, replaced 17:19 | superseded |
| v12 | v9 + 3 bounded retry stubs in `setDscEnable` (DPCD 0x160 read + writes, 40×5 ms) | **0/1 — 18:38 cold boot lost 152 + 花屏** | reverted |
| v13 | v9 + 16-byte DSC caps read retry (0x140055eef, 20×10 ms) | **0/1 — 21:16:43 cold boot lost 152** | reverted |
| v14 | v9 + stall-free 4-attempt retry of the same block | **hard freeze at apply** (nvlddmkm id=14 21:25:10) | reverted; do not use |
| v15 | v9 + HBR2 cap (4 edits: 2× skip 0x32a in rate-list funclets, 2× decode 0x1e→0x21c) | **1/2 — 17:42 apply broke list (270 modes), 18:05 re-apply OK, 12-22 03:12:13 cold boot 270 modes / no 4K** | **failed; reverted to stock** |

**So the retry idea was wrong** — the read is not failing. The gate is upstream
(`assessLink`) and the capability value itself; that is what v7/v8/v9 target.

## v7 / v8 / v9 — the link-toggled gate and the capability override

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
true. Cold-boot result: 2 / 3 — 152 at 02:55:50 and 02:57:20, but 60 at 12:49
(after an overnight power-off; the AUX read failed while the monitor was waking — see v9).

**Risk:** this is a forced capability claim. If a sink really cannot do DSC, the driver
will still take the DSC path for it. On this machine the monitor does support DSC
(152 Hz works after a re-plug), so the override matches reality. It is not a root-cause
proof — it is an override that made the cold boot work in the sample so far.

**Scope note:** the override is per `DeviceImpl` object — every DisplayPort device that
calls `getDSCSupport` gets "supported", including the internal eDP panel if it is
attached. It is not limited to the external monitor, and that has not been tested.

### v9 — the AUX-failure hole in v8

v8's `mov eax,3` sits at `0x519c3`, which is only reached when the AUX read **succeeds**:

```
0x519BF  test eax, eax
0x519C1  jne  0x519E7        ; read failed -> original failure path, [dev+0x408] stays 0
0x519C3  mov  eax, 3         ; v8's override is here
```

On the 12:49 cold boot (after an overnight power-off) the monitor was still waking, the
AUX read failed, the `jne` jumped to the failure path and the v8 override never ran.
**v9 NOPs that `jne`** (`0x1400519c1`: `75 24` → `90 90`), so execution always falls
through to the forced `mov eax,3` regardless of the read result.

Cold boot at 13:45:09 (after a shutdown) with v9: 152 Hz present, 378 modes, 4K modes 6.
Second boot at 14:34:34 (after a Start-menu restart at 14:21): 152 Hz present again.

### v10–v12 — retry the DPCD 0x160 DSC-enable AUX ops (all reverted)

The 12-19 16:21:34 boot had 152 in the mode list and `current=152`, but the external
screen stayed black until Win+P was cycled. Reading: the first DSC enable at boot can
fail silently (`setDscEnable` → DPCD 0x160 via AUX; on failure the callers only log).

v12 replaces the three failure-log blocks inside `setDscEnable` (`0x1400564f0`) with
in-place retry stubs (same length, no cave):

| Region | RVA | Bytes | What it retries |
|---|---|---|---|
| `setDscEnable_retry_read` | 0x56617 | 47 | the DPCD 0x160 **read** (getDscEnable) |
| `setDscEnable_retry_write1` | 0x56aec | 178 | write #1 of 0x160 (before `r13d`) |
| `setDscEnable_retry_write2` | 0x56bea | 176 | write #2 of 0x160 (before `r12d`) |

Each stub: counter in `[rbp-0x60]` / `[rbp-0x64]` / `[rbp-0x68]` — `cmp eax,40; ja init`
(any garbage > 40 is initialised to 40), `dec eax; jz giveup`, else 5 ms
`KeStallExecutionProcessor(5000)` and jump back to the AUX call setup. On success it
continues where the original success branch went; after 40 failed tries it jumps to the
original continuation (log blocks removed). The counter was verified by emulating the
stub in unicorn: 1/40 failures → success after that many retries; 41+ → giveup after 40.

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

## Install (610.88 + v9)

Full steps: [`docs/INSTALL.md`](docs/INSTALL.md). Short form:

```
pnputil /add-driver "<extract>\Display.Driver\nvltsi.inf" /install   # 610.88
pnputil /add-driver "<extract>\HDAudio\nvhda.inf" /install           # monitor audio
Add-AppxPackage "<extract>\Display.Driver\NVCPL\*.appx"            # control panel
# then the v9 patch: sign + replace the .sys (see docs/INSTALL.md steps 4-7)
```

Then enable G-Sync in NVIDIA Control Panel and set 3840×2160 @ 152 Hz, 12 bpc, RGB.
The compiled binary `binaries/nvlddmkm.sys.610.88.v9` is the signed, ready-to-use
patch; `patches/patch-definitions.json` describes the three edits.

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

On a good boot the 4K row lists `50, 59, 60, 100, 120, 152`; on a failed cold boot it is only
`50, 59, 60` (and the whole mode table shrinks to 375). Boot-by-boot results:
[`docs/BOOT-HISTORY.md`](docs/BOOT-HISTORY.md).

`tools/record-boot.ps1` logs the driver
hash and whether 152 Hz was present into `boot-history.log` (repo root, gitignored). It is
not registered by the repo itself. On the test machine the task `nv-dsc-boot-record`
is registered: **AtLogOn**, user `EMILELU\Emilelu`, LogonType Interactive, RunLevel
Highest — a SYSTEM/AtStartup task cannot enumerate display modes (session 0). To
re-create it:

```
schtasks /create /tn "nv-dsc-boot-record" /sc onstart /ru SYSTEM /rl highest ^
  /tr "powershell -NoProfile -ExecutionPolicy Bypass -File <repo>\tools\record-boot.ps1"
```

## Known limitations

- **v9: 7 / 9 boots had 152 in the mode list** (the 6/6 was luck — 23:08:12 failed), and the
  12-19 16:21:34 boot left the external screen black until Win+P was cycled several times —
  forcing the capability moves the failure from "152 missing" to "152 set but the screen is
  dark".
- **v15 breaks the mode list (270 modes, no 4K)** — reproduced at apply 17:42 and at the 12-22 03:12:13 cold boot.
- **v9 forces the DSC capability bits to "supported"** (`mov eax,3`) and skips the
  AUX-failure branch. It does not prove the sink reported DSC; it overrides what it
  reported.
- **`testsigning` watermark** on the desktop — the patched file is self-signed.
- **v3 hard-freezes the system on display-mode switches** (nvlddmkm id=14 → no bugcheck,
  no dump). Do not use it.
- **Cold boot loses the DSC modes** on **stock** 610.88 (and v9 also fails sometimes);
  power-cycling the monitor (or re-plugging the DP cable) restores 152 Hz.
- **Offsets are build-specific.** Any driver change invalidates them.
- If Windows Update reinstalls the driver package, the patch is lost.

## Feedback to NVIDIA

Ready-to-post report: [`docs/FEEDBACK-TO-NVIDIA.md`](docs/FEEDBACK-TO-NVIDIA.md).
Upstream issue: `NVIDIA/open-gpu-kernel-modules#1667`.

## macOS port: same root cause, plus two more findings (2026-12-21)

The same cold-boot DSC failure was fixed on the macOS port of 620.70.06 (same R7000 / TU117 /
HKC G28XR), which confirms the root cause above and adds two pieces of data for the Windows side:

- **DPCD 0x60 really reads 0 on a cold boot.** After a re-assess the macOS log shows the parsed
  caps (ver 1.1, sliceMask 0xb, maxSlices 4, rcSz 118). Reading the caps on every `assessLink()`
  and forcing DSC decompression support when the 0x60 read fails/returns 0 (the equivalent of
  v7 + v8 + v9) made 3840x2160@152 validate again.
- **HBR3 x4 channel equalization fails on this sink** under the macOS port
  (`Link training failed ... err=0x80000620` = LINK_TRAINING_ERR + CHANNEL_EQUALIZATION_ERR,
  EQ_DONE_LANE 0). Capping the external link at HBR2 x4 lets the DSC calculation pick 199 bpp
  (12.44 bpp) instead of 256 (16.06 bpp), and 152 Hz trains and holds, including 12 bpc with
  `nvmaxbpc=12`. Worth trying on Windows if a boot ever gets past enumeration but fails at link
  training.
- The macOS port also needed an RM-level vblank fallback for Turing (no RG-semaphore vblank
  interrupt in `nvEvoC5`); that took Chrome rAF on the external 4K@152 display from 76 to
  ~151 fps. Unrelated to DSC, but it is what made the 152 Hz result verifiable.

Patches and measurements: `nullmoth/nvidia-macos-driver` PR #804 and
`docs/R7000-TU117-4K152-DSC-VBLANK.md` in the driver repo.
Windows follow-up: v15 (HBR2 cap) is the candidate for the second finding — see
`analysis/macos-port-2026-12-21.md` and `analysis/v15-isolation-2026-12-21.md`.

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

Scripts resolve paths from `$PSScriptRoot` (repo root); the driver path is looked up from
the loaded `nvlddmkm` service, not hard-coded.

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
  nvlddmkm.sys.610.88.v9         signed v9 (v8 + AUX-failure branch NOP), MD5 f09bfb16…
  nvlddmkm.sys.610.88.v10..v14   failed candidates, kept for reference (v14 = hard freeze, do not use)
  nvlddmkm.sys.610.88.v15        signed v15 (v9 + HBR2 cap), MD5 5e63ccf3… — current candidate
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

## Verification tooling

`tools/emulate_stub.py` emulates the three retry stubs in unicorn (`pip install unicorn`);
it asserts the bounded counter (N failures → success after ≤ N retries, then GIVEUP)
and the KeStallExecutionProcessor argument:

    python tools/emulate_stub.py binaries/nvlddmkm.sys.610.88.v12 --all

## v13 — candidate: retry the 16-byte DSC caps read (2026-12-19 19:48, user-approved cold-boot test)

v13 = v9 + one in-place stub at 0x140055eef (158 B, replaces the failure-log block of the 16-byte
DPCD 0x60 DSC caps read helper 0x140055e80): on `getDpcdData(0x60, 16)` failure, retry up to 20
times with KeStallExecutionProcessor(10000) = 10 ms (counter at [rsp+0x30]), re-setting
rcx/rdx/r8/r9 and the two stack args each time; success -> 0x140055f8d (parseDscCaps), exhausted ->
xor al,al; jmp 0x140055fa2.
Rationale: v9 forces getDSCSupport true (152 in list) but the caps detail 0x410.. (from this
16-byte read -> parseDscCaps 0x140055880) stays 0 if the read fails; both call sites (assessLink
0x140031d2e, processNewDevice 0x1400441f2) ignore the return -> degenerate DSC config -> black
screen until Win+P (16:21:34). Unverified; one cold boot test; revert to v9 on failure.
Unsigned MD5 9120f3e07eef01588c869e0ac890bfba, signed 111959062befdc0eaed049a5c417be47.

v13 candidate result (2026-12-19 21:16:43 cold boot): FAILED — 4K=[50,59,60], 152=NO → reverted to v9 at 21:18.

v14 candidate (stall-free 4-attempt retry, 21:24): black-screen hard freeze at apply (nvlddmkm id=14 21:25:10) -> forced reboot -> reverted to v9 21:32.

2026-12-19 23:08:12: v9 cold boot FAILED (152 gone) → v9 7/8 (87.5%). The 6/6 was luck — v9 is not a 100% fix.

2026-12-19 23:44:17: testsigning went missing from BCD -> v9 refused (Kernel-PnP 219 0xC0000428, CM_PROB_UNSIGNED_DRIVER 52).
Recovered 23:50: bcdedit /set testsigning on (Yes; next boot), restored original 610.88 (412CB552…) to DriverStore ->
device Status OK. (Superseded: v15 was installed 2026-12-21 18:05 — see Current configuration.)

2026-12-21 17:42 v15 candidate (v9 + HBR2 cap, 4 edits): after install the mode list fell to 270 modes / no 4K,
display 2560x1440@60 -> reverted to stock 610.88 at 17:44. Re-tested 18:00–18:05 (all subsets + full re-apply OK),
v15 re-installed 18:05 (5E63CCF3…), awaiting the cold-boot test — see Current configuration.
