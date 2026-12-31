# Reverse engineering notes

Driver: `nvlddmkm.sys` build `32.0.16.1088` (GeForce 610.88 branch)
Size: 120,332,520 bytes — MD5 `412cb552e064341dc5f43b2772563b89`

> **Status (2026-12-21 18:06).** Installed: **v15 candidate** = v9 + HBR2 cap (4 edits), awaiting the
> cold-boot test. Last version that ever reached 152 on a cold boot: **v9, 7/9** (not 100% — the
> 6/6 streak was luck; 23:08:12 lost 152 again, 16:21:34 had 152 set but the screen black until
> Win+P). v10–v14 all failed and were reverted (v14 hard-froze at apply; v12/v13 lost 152 at
> cold boot). Sections below are chronological research notes; **later sections supersede earlier
> ones** — in particular the early "152 filter" claim (line ~551) was withdrawn (see the
> correction notes at rounds 16/22), and the v7/v8/v9 section at the end is the only current
> account of the capability path.

All symbols listed below are C++ decorated strings present in the binary's `.text`
section, which makes function identification straightforward.

## Key functions

| Symbol | Range | Size |
|---|---|---|
| `DisplayPort::ConnectorImpl::trainLinkOptimized` | `0x462a1 - 0x47869` | 0x15C8 |
| `DisplayPort::ConnectorImpl::setDeviceDscState` | `0x44fb0 - 0x45229` | 0x279 |
| `DisplayPort::ConnectorImpl2x::enableFlush` | `0x4a6d1 - 0x4a729` | 0x58 |
| `DisplayPort::EvoMainLink2x::setFlushMode` | `0x60920 - 0x60a31` | 0x111 |
| `DisplayPort::DeviceImpl::setDscEnable` | `0x564f0 - 0x56cb3` | 0x7C3 |
| `DisplayPort::ConnectorImpl::notifyAttachEnd` | `0x3e100 - 0x3e4ce` | 0x3CE |
| `DisplayPort::ConnectorImpl2x::notifyAttachEnd` (wrapper) | `0x4c7d0 - 0x4c809` | 0x39 |

Function boundaries are from the `.pdata` exception table (79,616 entries).

## The silent-failure chain

```
trainLinkOptimized()
  ├─ 0x46e42  call [vtable]                 ; "is this training redundant?"
  ├─ 0x46e4a  jne 0x46e97                   ; yes -> skip
  │            0x46e97  print "Skipping redundant LT."
  │            0x46eb7  jmp 0x4729d         ; bypass training
  │            0x4729d  mov al, 1           ; report SUCCESS
  │
  ├─ 0x46f02  call enableFlush (vtable+0x3f0)
  ├─ 0x46f0e  jne 0x47072                   ; success -> straight to completion
  │            ...                          ; failure -> 0x46f14 retry path (2 rounds max)
  │
  └─ 0x47576  mov ecx, [rbx+0x388]          ; head/stream count
     0x4757e  jne 0x475f1                   ; non-zero -> skip forceTrain fallback
```

When training is skipped, `bLinkTrainingStatus` remains false, so
`setDeviceDscState(dev, true)` is never reached and `DPCD 0x160 (DSC_ENABLE)` is never
written. The mode list then contains only non-DSC modes (50/59/60 Hz at 4K).

## DSC enable path

`DeviceImpl::setDscEnable` (`0x564f0`):

```
0x565fd  mov edx, 0x160          ; DPCD address = DSC_ENABLE
0x56609  call [vtable+0x1b0]     ; AUX write
0x5660f  test eax, eax
0x56611  je 0x1400566a4          ; success -> continue
0x56617  ... log "setDscEnable" ...
0x56675  xor al, al              ; failure -> return false, NO RETRY
```

There is no retry loop and no space to inject one: the function frame is 0xD0 bytes,
contains SEH setup, and every byte is occupied by the version-string formatting code
(the `0xcccccccd` magic constants at `0x5670c`, `0x56722`, `0x567bc`, `0x567d2` are
divide-by-10 sequences).

The four call sites of `setDeviceDscState` (`0x3de15`, `0x3ea69`, `0x4c415`, `0x4cf39`)
all pass `r8d = 0` — they are the *disable* path only.

## Why 25% still fails

`DPCD 0x160` is an AUX transaction to the sink. It fails when the sink is not yet
ready (monitor still powering up, AUX channel not settled) or when link training has
not completed. That is a hardware timing problem, not a branch that can be NOPed.

`setFlushMode` (`0x60920`) is likewise a GPU register command
(`NVC370_CTRL_CMD_SET_SOR_FLUSH_MODE`, `edx=0xc3700401` at `0x609cd`); on failure it
returns `al=0` and the caller prints `Set flush mode phase 1 failed`.

## Verification method

`boot-history.log` records, per boot:

```
timestamp | uptime | current=<mode> | 4K=[rates] | 152=YES/NO | drv=<md5>
```

Grouping by `drv` separates stock / v1 / v2 / v3 samples. Success is defined as
`152=YES` on a cold boot with no user intervention.

## References

- NVIDIA/open-gpu-kernel-modules issue #1405 — same `dpPreModeset()` /
  `trainLinkOptimized()` silent-skip mechanism on the Linux driver.
- CU official DSC support note: Turing (RTX 20 / GTX 16) supports DSC over DP 1.4;
  when the pixel rate exceeds the single-head limit the GPU may use two internal
  heads. GTX 1600-series single-head limit: 1330 MHz.

## Exhaustive check: DPCD 0x160 (DSC_ENABLE) — 610.88

A full-binary scan for every instruction that loads `0x160` into a register
(`B8/B9/BA/BE/BF 60 01 00 00`) finds exactly **one** site that writes `DPCD 0x160`:

```
0x565FD   mov edx, 0x160            ; DSC_ENABLE
0x56609   call [vtable+0x1b0]       ; AUX write
0x5660F   test eax, eax
0x56611   je  0x566A4               ; success
0x56675   xor al, al                ; failure -> return false, no retry
```

The other hit at `0x51E81` is `getDscEnable` — a read, not a write.

`setDscEnable` (`0x564F0`) has exactly two direct callers, both inside
`setDeviceDscState` (`0x44FB0`): `0x44FFF` (enable) and `0x4515D` (disable). All four
direct call sites of `setDeviceDscState` pass `xor r8d, r8d`, i.e. the disable path.

No retry can be injected into `setDscEnable` itself: frame `sub rsp, 0xD0`, SEH cookie at
`[rbp+0x2F]`, and the tail (`0x566BF`–`0x568AD`) is version-string formatting
(divide-by-10 via `0xCCCCCCCD`). There is no code cave inside the function.

## Flicker investigation

This is a separate symptom from the cold-boot failure. Candidate paths and findings:

| Candidate | Range | Finding |
|---|---|---|
| HPD short-pulse handler | `ConnectorImpl::notifyShortPulse` `0x40FFC–0x419E2` | the only "re-analyse link" branch (`0x4122B`) is gated on `"Change in downstream sink count"` — MST/multi-sink only, unreachable with a single SST display |
| Post-LT adjustment | `postLTAdjustment` `0x42900–0x42EF4` | called only from `0x45F65`, guarded by a status flag; not periodic |
| FEC error count query | `_QueryFecErrorCount` `0x513B1` | pure logging wrapper, no threshold logic |
| FEC transaction | `fecTransaction` `0x50F23` | fills buffers with `0xBADF` sentinels — error-injection / test path |

No periodic link-health poll or FEC-threshold retrain exists in the driver. Remaining
explanations are genuine signal-integrity margin at 2.2:1 DSC, or an NVIDIA regression.
Note that a **retry loop added by patching** (v10 on 577) *did* introduce flicker, which
shows the normal path is sensitive to extra AUX traffic.

## 577.00 build (`32.0.15.7700`) — why every patch failed

Function `trainLinkOptimized` at `[0x424A1, 0x43A01)` (0x1560 bytes, vs 0x15C8 in 610.88).

Skip block ends at `0x430C4 (mov al,1)` / `0x430C6 (jmp epilogue)`, entered from
`0x43025 (test r13b,r13b)` and `0x4303D (test al,al)`.

Ten patch sets were applied and tested. Results:

- **v1–v5** (progressive NOP of skip and return-false paths): 152 Hz stayed black.
- **v6** (+ `EvoMainLink2x::train` fallback at `0x59D1A`): black, and 152 Hz disappeared
  from the mode list entirely.
- **v7–v8** (raise the VRR outer retry count from 3 to 30; stop aborting on VRR error
  codes `0x80000001`/`0x80000002`): **DSC mode enumeration collapsed** to 50/59/60.
  Forcing success on a link that is not ready is worse than failing.
- **v9** (code cave at `0x140CEEF83`, one retry of `setDscEnable`, no delay): 152 Hz
  appeared, but only after many manual mode switches.
- **v10** (same cave, 8 retries with `KeStallExecutionProcessor(1000)` between them):
  works on hot mode switches, but **on a cold boot 152 Hz is not enumerated at all**, and
  it introduces flicker.

### The real cold-boot gate on 577 is the capability probe

```
getDSCSupport
  0x4AE35  call 0x14005B820        ; AUX read of DSC capabilities
  ...
  0x4AE7A  mov eax, 0x40000001     ; "DSC not supported"
  0x4AE7F  jmp 0x14004AF21         ; return it
```

When the AUX capability read fails, the driver concludes the sink has no DSC and never
offers the high-refresh modes. `setDscEnable` is not reached, so a retry there cannot help
on a cold boot — which is exactly what v9/v10 demonstrated.

A future attempt would have to retry the capability read at `0x4AE35` / `0x4BF41`.
Available `int3` cave space in this build: `0x140CEEDCE` (50 B), `0x140CEEF07` (57 B),
`0x140CEEFE6` (26 B). **Why** that AUX read fails on a cold boot is still unknown and
needs kernel debugging (kdnet) to answer; without it, adding retries is guessing, and
v7/v8 already showed guessing with retries can make things worse.

## G-Sync observation

On 577.00, enabling G-Sync made 152 Hz work without any patch. The driver contains a
VRR enablement path with its own retry logic:

```
DisplayPort::VrrEnablement::start / vrrEnableMonitor / vrrEnableDriver
notifyShortPulse: DP> VRR enablement state is not synced. Re-enable it.
notifyShortPulse: DP> VRR enablement failed on multiple retries.
notifyLongPulseInternal: DP> Re-enabling previously enabled zombie VRR monitor
```

Every VRR re-enablement reconfigures the DP link, including the DSC handshake — the retry
loop the plain DSC path lacks. It is not a complete fix: DSC modes can still disappear on
a cold boot and need a monitor power-cycle. Details: [`docs/G-SYNC.md`](docs/G-SYNC.md).

## v3 freeze: why forcing full training is dangerous

v3 NOPs three early-outs inside `trainLinkOptimized` so that every attach runs the full
training sequence. On the test machine this eventually produced a **hard hang** during a
display-mode switch:

```
19:03:50  nvlddmkm Error id=14  \Device\Video20
          CMDre 00000000 00000200 00000140 00000005 00000001
19:04:43  system unresponsive
19:05:35  Kernel-Power 41
```

No minidump, no `MEMORY.DMP`, no WHEA, no TDR (Display 4101) — the kernel never reached
`KeBugCheckEx`. That signature means the stall happened in the display driver's own
error path while it still held GPU engine state, i.e. inside the driver, not in the
scheduler.

Why the patched paths are the likely cause:

- `0x4664A` (`Skipping redundant LT.`) exists precisely to avoid retraining a link that is
  already good. Removing it makes every attach retrain.
- `0x46D7E` gates the `forceTrain` fallback on `[rbx+0x388]`. NOPing it changes which
  training variant runs.
- `0x4670E` lets `enableFlush()` success short-circuit to completion. NOPing it forces the
  long path even when the flush already succeeded.

At 152 Hz 12 bpc the link runs DSC at ≈2.2:1, so the AUX timing budget during training is
tight. If the sink's DSC decoder is mid-reset when a retrain starts, the AUX transaction
fails; the patched code has removed the cheap exits that would otherwise abandon the
attempt and fall back.

**Conclusion:** the early-outs are load-bearing for robustness, not just a fast path.
Any future patch must preserve a working failure path, and must be validated across
repeated mode switches — not only across cold boots. Cold-boot success alone (the v3
`1/1` sample) says nothing about switch stability.

## v4: the cold-boot gate is the DSC capability probe (610.88)

The cold-boot failure is not in link training and not in `setDscEnable`. It is in
`DisplayPort::DeviceImpl::getDSCSupport` (`0x51950`–`0x51AC6`), which reads
**DPCD 0x00060 `DSC_CAPABILITY`** exactly once:

```
0x5198E  mov edx, 0x60
0x51993  mov rax, [rax+0x1b0]     ; AUX read slot
0x519B9  call [AUX]
0x519BF  test eax, eax
0x519C1  jne  0x519E7             ; any error -> log "DSC Support AUX READ failed" and give up
```

Success path:

```
0x519C3  movzx eax, [rsp+0x40]    ; capability byte
0x519C8  test al, 1
0x519CC  mov  [rbx+0x409], 1      ; sink supports DSC
0x519D3  test al, 2
0x519DB  mov  [rbx+0x40C], 1      ; branch device / PCON supports DSC
```

Merge:

```
0x51A85  cmp byte [rbx+0x409], 0
0x51A8C  jne 0x51A97
0x51A8E  cmp byte [rbx+0x40C], 0
0x51A95  je  0x51A9E
0x51A97  mov byte [rbx+0x408], 1  ; DSC usable
0x51A9E  movzx eax, [rbx+0x408]   ; returned to callers
```

One failed AUX read leaves `[rbx+0x408]` at 0. Every mode-validity check that consults DSC
then rejects 100/120/152 Hz, so the high-refresh modes never reach the mode list — and
`setDscEnable` is never called, which is exactly why patching `setDscEnable` (the 577 v9/v10
attempts) could not fix a cold boot.

Note the contrast with 577: there, `getDSCSupport` returned a status code
(`0x40000001` = unsupported) instead of a bool, but the shape is the same — a single
un-retried AUX read decides whether DSC modes exist at all.

### v4 patch

`0x519E7` (`lea r9,[rbx+0x344]`, 7 bytes) is replaced by `jmp` + 2 nops, entering a
60-byte cave at `0x140CF3503` that retries the AUX read 8 times, 1 ms apart, then falls
through to a 17-byte stub at `0x140CF3487` which either restores the original
`lea r9,[rbx+0x344]` and continues at `0x519EE`, or jumps to the original success path at
`0x519C3`.

Constraints that matter:

- `rsp` is untouched (no `push`/`pop`) because `[rsp+0x20]`/`[rsp+0x28]` carry arg5/arg6
  for the AUX call. The counter uses the unused slot `[rsp+0x30]`.
- `rcx`, `rdx`, `r8`, `r9` are re-established before every retry.
- Failure still exits through the original path; success is never fabricated.

Measured: 6/6 rounds of 60↔152 mode switching with no hang. v3, by contrast, froze the
machine on the same operation. Cold-boot statistics are still being collected.

## v6 outcome: the AUX read is not failing

v6 (in-place retry of the `getDSCSupport` DPCD 0x60 AUX read, 8 attempts 1 ms apart) was
applied, and the machine was rebooted. Result: the mode list was still `50/59/60`, and
**no nvlddmkm event was logged at all**.

That absence is the important part. The retry only runs when the AUX call returns a
non-zero status. No event, no error status: `getDSCSupport` returned normally and the
capability byte's DSC bits (bit 0 / bit 1) were simply **0**.

So on a cold boot the sink answers the DSC capability read with "no DSC support", then
later (after a re-plug / power-cycle) answers "yes". The driver's single read is not a
missed-retry problem — retrying the same query returns the same 0 until the sink's state
changes. That state change is driven by HPD / monitor power, not by anything the driver
can wait out inside `getDSCSupport`.

v6 was rolled back to stock 610.88 (`412cb552…`), `testsigning` off.

(That conclusion was premature — v7/v8/v9 below found the gate upstream of
`getDSCSupport`.)

## v7 / v8 / v9 — the link-toggled gate, then the capability override

### The gate in assessLink

`getDSCSupport` has two direct callers: `assessLink` (0x140030cd0) and
`processNewDevice` (0x1400434d0). In `assessLink` the DSC-caps read sits behind a
"link state toggled" flag:

```
0x140030d12  mov byte [rsp+0x60], al       ; init 0 (al = xor eax,eax)
0x1400310b5  cmp byte [rbx+0x4f8], 0
0x1400310bc  je  0x140031168               ; no pending toggle -> skip
0x1400310c9  call 0x140061d40
0x1400310ce  test al, al
0x1400310d0  je  0x140031104
0x1400310f2  mov byte [rsp+0x60], 1        ; "toggled"
...
0x140031c91  cmp byte [rsp+0x60], 0
0x140031c96  je  0x140032104               ; <-- skip the DSC-caps read
0x140031c9c  lea rdx, "assessLink: DP> Link state toggled, reading DSC caps now"
0x140031ca8  call log
0x140031cbc  mov rcx, [rbx+0x30]
0x140031ce8  call [vtable+0xb0]            ; out bool at [rbp+0x30]
0x140031cee  cmp byte [rbp+0x30], 0
0x140031cf2  je  0x140032104               ; exits if that query says no
...
0x140031d18  call getDSCSupport            ; the actual DPCD 0x60 read
```

`[rbx+0x4f8]` is set to 1 in one place: `0x14003fc60`, inside the HPD long-pulse path
(`notifyLongPulseInternal`, next to the string `"CONN> Link Awaiting Transition."`).
A cable re-plug or monitor power cycle produces that pulse; a cold boot does not.

### v7

NOP the `je` at `0x140031c96` (6 bytes `0F 84 68 04 00 00` → six `90`), so the DSC-caps
block runs on every `assessLink` call. Cold-boot result: 1 / 2 (152, then 60) — not
enough on its own.

### v8

v7 plus one edit in `getDSCSupport`:

```
0x1400519c3  0F B6 44 24 40   movzx eax, byte [rsp+0x40]
          ->  B8 03 00 00 00   mov   eax, 3
```

`al = 3` → `test al,1` and `test al,2` both pass → `[dev+0x409]=1`, `[dev+0x40C]=1`,
`[dev+0x408]=1` → `getDSCSupport` returns true. Cold-boot result: 2 / 3 — 152 at
02:55:50 and 02:57:20, 60 at 12:49 after an overnight power-off (see v9).

### Observation from comparing the two states

The `DisplayDatabase` registry (including `DPDscCapsDataRegistryKey` and
`DpDscPpsOverrideDataRegistryKey`) was dumped in the failing 60 Hz state and again after
a GPU disable/enable (152 Hz state). The two dumps are byte-identical — the runtime DSC
capability flag lives in the device object (`[dev+0x408..0x40C]`), not in the registry.

## v9 — the AUX-failure hole left by v8

v8's forced `mov eax,3` sits at `0x519c3`, which is reached only when the DPCD 0x60 AUX
read **succeeds**:

```
0x519BF  test eax, eax
0x519C1  jne  0x519E7   ; read failure -> original failure path; [dev+0x408] stays 0
0x519C3  mov  eax, 3    ; v8's override is here
```

Cold boot on 2026-12-18 12:49 (after an overnight power-off): still 60 Hz. The monitor
was still waking → the AUX read failed → `jne 0x519E7` → override never ran.

v9 NOPs the `jne` (2 bytes `75 24` → `90 90`), so execution always falls through to the
forced `mov eax,3` whether the read succeeded or not.

Cold boot 13:45:09 (after shutdown): 152 Hz present, 378 modes, 4K modes 6. Boot 14:34:34: 152 again.
Further boots 12-18 17:21:41, 12-19 09:23:38, 12:23:59, 13:22:29, 16:21:34: 152 in list 6/6.
On 12-19 16:21:34 the external screen was black until Win+P was cycled several times —
the mode was set (current=152) but the display did not light. See docs/BOOT-HISTORY.md.

## v10 — retry the DPCD 0x160 DSC-enable AUX ops in setDscEnable

12-19 16:21:34 boot: 152 in the mode list, current=152, but the external screen was
black until Win+P. `setDscEnable` (0x1400564f0) does one DPCD 0x160 read (vtable+0x1b0)
and up to two writes (vtable+0x1b8); on failure it logs and returns false, and the
`setDeviceDscState` callers treat that as non-fatal (`call 0x140071b30`, continue).

v10 replaces the three failure-log blocks with in-place retry stubs (same length):

- 0x140056617 (47 B): retry the 0x160 read; retry jumps back to 0x1400565cd
- 0x140056aec (178 B): retry write #1; retry jumps back to 0x140056aa9
- 0x140056bea (176 B): retry write #2; retry jumps back to 0x140056ba7

Counter at [rbp-0x60] / [rbp-0x64] / [rbp-0x68] (sentinel 0x5A5A5A5A), 8 attempts,
KeStallExecutionProcessor(1000) between tries, then give up to the original continuation
(0x140056646 / 0x140056b9e / 0x140056c9a).

## v11 — bounded retry (v10 counter bug fix)

v10's stub: `mov eax,[rbp-0x60]; cmp eax,0x5A5A5A5A; jne init; dec eax; ...; init: mov [rbp-0x60],8`.
The sentinel 0x5A5A5A5A was never written, so every entry took `jne init` and reset the
counter to 8 — an infinite 1 ms retry loop if the AUX op keeps failing.

v11: `mov eax,[rbp-0x60]; cmp eax,8; ja init; dec eax; mov [rbp-0x60],eax; jnz delay;
jmp giveup; init: mov [rbp-0x60],8; delay: mov ecx,1000; call KeStallExecutionProcessor;
jmp retry`. Stack garbage > 8 → initialise to 8; then 8→7→…→1→0 → giveup.
Same three sites/lengths as v10 (0x140056617 47 B, 0x140056aec 178 B, 0x140056bea 176 B).

### v11 stub — unicorn emulation of the counters

The three stubs were emulated in isolation (unicorn 2.1.4, KeStall IAT slot and giveup/retry
targets patched to `ret`/hooks):

| fail_times | result |
|---|---|
| 1 | success after 1 retry |
| 2 | success after 2 retries |
| 8 | success after 8 retries |
| 9 / 50 | GIVEUP after 8 retries |

Counter garbage values 0 / 3 / 8 / 9 / 0xFFFFFFFF all behave (0x9/0xFFFFFFFF → `ja init` →
8; 0 → dec → -1 → next entry >8 → init). v10's stub would loop forever — that is the bug
v11 fixes.

## v12 — wider retry window (40 × 5 ms)

Same three stubs/sites as v11; only the counter and stall change: `cmp eax,40; ja init` /
`mov [rbp-…],40` / `KeStallExecutionProcessor(5000)` (5 ms) → up to 200 ms per AUX op.
Unicorn emulation: 40 failures → success after 40 retries; 41 → giveup after 40.

## DSC capability chain (610.88) — full map so far

- `DeviceImpl::getDSCSupport` 0x140051950-0x140051AC6:
  - clears `[dev+0x408]=0`; AUX read DPCD 0x60 (vtable+0x1b0) -> buf at [rsp+0x40]
  - success: bit0 -> `[dev+0x409]=1`, bit1 -> `[dev+0x40c]=1` (both sticky, never cleared)
  - tail: `[dev+0x408] = (0x409|0x40c)!=0`; returns `[dev+0x408]`
  - read-failure branch at 0x1400519e7 logs then falls into the same tail
- callers: assessLink 0x140031d18 (in the link-toggle branch) and processNewDevice 0x1400441dc
- after getDSCSupport==true in processNewDevice: vtable+0x1a8, +0x8, +0x10; 0x140055d40 reads
  DPCD 0xa0 (3 bytes) -> `[dev+0x44c..]` bpp limits; 0x140056360 sets `[dev+0x478]` (DSC device ptr)
  and `[dev+0x480]=1`
- DeviceImpl vtable (0x140e494f8): +0x140 -> 0x140054ab0 (`[dev+0x480]`), +0x148 -> 0x140054ac0
  (`[dev+0x408]`), +0x150 -> 0x140054a90 (`[dev+0x409]`), +0x158 -> 0x140054aa0 (`[dev+0x40c]`),
  +0x168 -> 0x140054ae0 (`[dev+0x40a]`)
- consumers of vtable+0x148 found (149 call sites total). Relevant DisplayPort ones:
  - `ConnectorImpl::fireEventsInternal` 0x1400392b2 (0x1400393eb) — emits the
    "New device %s | Native DSC Capability - Capable / Not capable" / "DSC Not Possible" events
    (strings 0x140cf60e0, 0x140cf6170, 0x140cf6200)
  - `ConnectorImpl::enableFlush` 0x140037a70 (0x140037b1c)
  - 0x14003b9f9, 0x14004b5ae (mode-validation helpers using [dev+0x150]/[dev+0x158] too)

### setDeviceDscState callers (all 4)

| caller func | call site | notes |
|---|---|---|
| `ConnectorImpl::notifyAttachBegin` 0x14003d520 | 0x14003de15 | per-device loop; if `[dev+0x16c]` != 0 → 0x140056cc0 (setDscEnableDPToHDMIPCON) else setDeviceDscState(connector, dev, on) |
| (helper) 0x14003e7eb | 0x14003ea69 | r8d=0 |
| `ConnectorImpl2x::notifyAttachBegin` 0x14004bd10 | 0x14004c415 | same loop pattern |
| (helper) 0x14004cd37 | 0x14004cf39 | r8d=0 |

After the call every caller does `test al,al; jne ok; call 0x140071b30` — false is only logged.
notifyAttachBegin logs "DSC Mode = DROP/SINGLE/DUAL" (strings 0x140cf6xxx series).

### [dev+0x4f8] link-toggle flag (assessLink gate source)

- `ConnectorImpl::notifyLongPulseInternal` 0x14003f54b-0x140040f4e (HPD long pulse handler):
  - 0x14003fc4b: `cmp edi,2; sete cl; cmp cl,al; je 0x14003fa21` -> if `(edi==2) == al` ->
    `0x14003fa21: mov [rbx+0x4f8], r13b` (r13=0 -> clears)
  - otherwise 0x14003fc60: `mov byte [rbx+0x4f8], 1` + log "CONN> Link Awaiting Transition."
    (string 0x140cf891b, log id 0x1f5f0000)
  - 0x14003fa21 (clear path) also sets `[rbx+0x4fc] = (al!=0)+1`
- `assessLink` 0x1400310b5: `cmp byte [rbx+0x4f8],0; je 0x140031168` -> only when set does it
  clear the flag (0x1400310e9), set `[rsp+0x60]=1`, and later reach 0x140031c91
  `cmp byte [rsp+0x60],0; je 0x140032104` -> the "Link state toggled, reading DSC caps now"
  block (v7 NOPs this je so it always runs).

### getDpcdData (vtable+0x1b0 = 0x140051c70) — the DPCD read helper

Calling convention from getDSCSupport: `(this=rcx, addr=edx, buf=r8, len=r9d, &arg5=[rsp+0x20], &arg6=[rsp+0x28])`.
Returns eax==0 on success (caller treats nonzero as failure).

- 0x140051c92: calls `vtable+0x208` (0x140054b10) — `isFakedDevice`:
  reads `[rcx+0x338]` -> ... -> reader `+0x80` (`isMuxToDgpu`-like) and `[rcx+0x46d] != 0`.
  If faked -> log "Device is faked, returning nack" (0x140cfb250) -> return eax=2.
- 0x140051cb9: `test rdi,rdi / test r8,r8` (buf/out null) -> *out=0 -> return 2.
- 0x140051ccb: `cmp byte [rbx+0x3a5],4; jne; cmp byte [rbx+0x3a6],0; jne normal`
  special-case: `*out = 4`; return 2.
- else: builds args for the actual AUX read via `[rcx+0x10]` vtable (`mov rax,[rcx]; call [rax]`) ->
  passes `r9d=ebp(addr)`, `[rsp+0x28]=esi(len)`, `[rsp+0x30]=r8`, `[rsp+0x38]=rdx`, `[rsp+0x40]=0`, `[rsp+0x48]=0`
  -> returns inner eax at 0x140051d49.

### isFakedDevice (0x140054b10, vtable+0x208) and the fields behind getDpcdData failures

- isFakedDevice: calls `[ [dev+0x338]+0x30 ]->vtable+0x80` and tests `byte [dev+0x46d] != 0`; both
  true -> faked -> getDpcdData logs "Device is faked, returning nack" and returns 2.
- `[dev+0x46d]` writers:
  - 0x1400369cd (constructor-like, no direct call — referenced from .xdata/unwind and a data table):
    builds a DeviceImpl via 0x14004f5c0 and sets `0x3ab=1, 0x3a9=1, word[0x46d]=1 (0x46d=1,0x46e=0),
    word[0x408]=0x101 (0x408=1 "DSC supported", 0x409=1), calls vtable+0x190, then 0x480=1 and 0x478=self`.
    => this constructs the synthetic/self DSC device object.
  - 0x14004410f in processNewDevice: if isFakedDevice -> `word [dev+0x46d]=0x100` (0x46d=0, 0x46e=1);
    else calls 0x140061c80.
  - 0x140043cfb/0x140043d1c: `[dev+0x3a5]=[r15+0x44]`, `[dev+0x3a6]=[r15+0x48]` — copied from the
    descriptor/EDID caps struct r15 (this is what getDpcdData's "0x3a5==4 && 0x3a6==0 -> *out=4 -> fail"
    special case reads).

### DeviceImpl construction sites (callers of ctor 0x14004f5c0)

Only two callers exist:
- 0x140043add in `processNewDevice` 0x1400434d0 — the normal per-device construction (after zeroing a
  buffer; stores the new device into an array at `[rbx+0x190+8*i]`), then fills the device fields
  including `0x3a5 = [r15+0x44]`, `0x3a6 = [r15+0x48]`.
- 0x140036a3c in the factory 0x1400369cd — the synthetic/self DSC device: sets
  `3ab=1, 3a9=1, word[0x46d]=1, word[0x408]=0x101, vtable+0x190 call, 0x480=1, 0x478=self`.
  No direct `call`/`jmp` reaches 0x1400369cd (only 32-bit RVAs in data/xdata tables) -> indirect use.

### Mode-limit computation (partially mapped)

- `sstReadDid2` 0x14004e28e-0x14004e607 — DisplayID 2.0 SST reader; logs on version mismatch
  (0x140cfac60), checksum failure (0x140cfacc0), buffer resize (0x140cfac90). No direct callers;
  reached via RVA data tables (4 refs at file 0x1029618 / 0x134aea4).
- Monitor EDID (UID4352, 384 bytes): base block has one DTD 3840x2160@60 (533.25 MHz, htotal 4000,
  vtotal 2222), CTA block (0x02), and a DisplayID block (0x70) holding the high-refresh timings.
- Helper 0x14003baf0: inserts a "limit" word into a small list struct (`[r10+8]` count,
  `[r10+0xa]` u16 array, max 14, insertion sorted). Only accepts a fixed set of values:
  0xa2(162), 0xd8(216)+0x36 range, 0x10e(270), 0x144(324), 0x1b0(432), 0x1f4(500), 0x21c(540),
  0x2a3(675), 0x32a(810), 0x3e8(1000), 0x546(1350), 0x7d0(2000) — a bandwidth/clock ceiling table.
- Called from the two helpers that read the DSC getters:
  0x14003b9f9.. (calls with 0xa2,0x10e,0x21c,0x32a) and 0x14004b5ae.. (0xa2,0xfa,0x10e,0x21c,0x32a,
  0x1f4). Both check `vtable+0x148` (DSC supported) and `vtable+0x150` (0x409) before feeding limits.
  => (SUPERSEDED, see round 22: this is the link-rate table — EvoMainLink::configureLinkRateTable
  and getMaxLinkRate — not the 152-mode filter. Kept only as history.)

### The two DSC-gated limit funclets (full disassembly read)

Both are funclet regions (own .pdata entries): 0x14003b9f9-0x14003ba94 (155 B) and
0x14004b5ae-0x14004b6bd (271 B).

Common shape (0x14003b9f9 block):
- 0x14003b9f9: `rcx=[rbp+0x28]; dl=1; call vtable+0x148` (DSC supported getter), then jmp 0x14003ba6d
- 0x14003ba11 (alt entry): `call vtable+0x150` (0x409 getter); if true -> `[rbp+0x30]->vtable+0x2d0(0,0)`
  -> `vtable+0x148(dl=0)` -> zero the out struct at rsi+8..+0x22
- 0x14003ba6d: `rcx=[rbp+0x30]; call vtable+0x118` -> eax = X
  - if X >= 0xa2(162) -> insert 0xa2; `>= 0x10e(270)` -> 0x10e; `>= 0x21c(540)` -> 0x21c;
    `>= 0x32a(810)` -> 0x32a   (each via 0x14003baf0(list, val))
0x14004b5ae block: same but with extra flag-gated inserts: `[rbp+0x750]!=0` -> 0xfa(250),
`[rbp+0x751]!=0` (with X<0x10e) -> 0x10e, `[rbp+0x752]!=0` -> 0x1f4(500).

So the 152 (4K 152) usability is decided by this limit list: it depends on the value returned by
`[rbp+0x30]->vtable+0x118` (X) and on the DSC getter results. To be continued: identify vtable+0x118
and what X is (candidate: max pixel clock / max link bandwidth in MHz).

### vtable+0x118 of DeviceImpl = 0x1400531d0 — a boolean, not a number

Disassembly (3 funclet chunks: 0x1400531d0/0x14005321d/0x140053390):
- calls vtable+0x208 (isFakedDevice) -> if true return 0
- reads `[dev+0x488]` state (2 = unknown, 1/0), calls vtable+0x50;
- reads DPCD 0x0e (1 byte) via getDpcdData: if byte & 0x80 set -> reads DPCD 0x2210 ->
  `eax = (byte>>3)&1` -> stored at [dev+0x488]; returns `[dev+0x488]==1`
- also has path to call `[rcx+0x118]` on another object (same method)
=> returns a BOOLEAN (al), not a kHz number.

That means the funclet's `[rbp+0x30]` object (whose vtable+0x118 gives X compared against
0xa2/0x10e/0x21c/0x32a) is NOT a DeviceImpl. Need to identify its class: the same object is also
called at vtable+0x2d0. (Open item for next round.)

### Funclet parent search (round 14)

pdata around the DSC-gated funclet 0x14003b9f9: a chain of small entries:
0x14003b9c2-0x14003b9f9 (55B), 0x14003b9f9-0x14003ba94 (155B), 0x14003ba94-0x14003bad8 (68B),
0x14003bad8-0x14003baee (22B) — typical MSVC C++ EH funclet chain (unwind flags=3 =
EHANDLER|UHANDLER, not chained). Same around 0x14004b5ae (0x14004b577-0x14004b5ae 55B,
0x14004b5ae-0x14004b6bd 271B, 0x14004b6bd-0x14004b6d4 23B, 0x14004b6d4-0x14004b6eb 23B).

Big neighbouring real functions: 0x14003a4d0-0x14003a9c3 (1267B) and
ConnectorImpl2x::notifyAttachBegin 0x14004bd10-0x14004c7c5 (2741B).
The exact parent function of the funclet chain is not resolved yet (MSVC funclets are reached via
the EH scope tables, not by direct calls).

### Funclet RVA references (round 15)

- 0x3b9f9 (funclet 1) 4-byte RVA appears at: 2 places in .pdata (its own RUNTIME_FUNCTION begin/end
  pair) + 1 in .text at 0x14035b46c (inside a code/data blob — to inspect).
- 0x4b5ae (funclet 2) appears only in .pdata (its own RUNTIME_FUNCTION entries).
- No UNWIND_INFO handler-data scope table references the funclet RVAs in a simple back-search
  (limited scan of 512-byte handler-data windows) — so the EH parent link is not via direct RVA.

### ConnectorImpl vtable slots (round 16)

ConnectorImpl vtable base ~0x140e48808 (walked back from notifyAttachBegin 0x14003d520 at 0xe45ea0).
Slots: +0x118 -> 0x140006180 (`mov al,1; ret`), +0x2d0 -> 0x140045ab0 (jmp [rcx+0x30]->vtable+0x220),
+0x148 -> 0x14003a2a0, +0x150 -> 0x140045310.

So the limit funclet's `[rbp+0x30]` object is a ConnectorImpl (vtable+0x118 returns 1 = true, the
constant). Then in the funclet `cmp eax,0xa2` uses eax=1 -> always below thresholds -> **no limit is
inserted when vtable+0x118 is the ConnectorImpl slot**... i.e. the X compared against 162/270/540/810
is NOT a clock — it is the boolean from ConnectorImpl::+0x118. Therefore those insert calls are
*conditional on the DSC-capability path* (they only run when the branch that reached the funclet was
taken) — the values inserted are fixed ceilings (162/270/540/810) that represent max pixel clock for
that connector's link budget.

### setDscEnable frame arithmetic (recheck)

push rbp,r12,r13,r14,r15 (5*8=0x28); `lea rbp,[rsp-0x37]`; `sub rsp,0xd0`.
=> rbp = rsp_entry-0x5f, frame bottom rsp_entry-0xf8, cookie at [rbp+0x2f].
`rbp-0x60` = rsp_entry-0xbf (inside frame, untouched: used slots are 0xd,0x11,0x15,0x17,0x18,0x19,0x59).

### Correction (round 16): the "ConnectorImpl vtable" walk was unreliable

`0x140006180` (`mov al,1; ret`) is a shared trivial stub present in ~300 vtable/data slots, so
walking back from the 0x14003d520 pointer to a "vtable base" (0x140e48808) crossed unrelated
tables. The slot mapping (+0x118 / +0x2d0 / +0x148 / +0x150) claimed in the round-16 entry above
is NOT confirmed and must not be used. What IS confirmed about the DSC path:

- getDSCSupport 0x140051950 reads DPCD 0x60 via vtable+0x1b0 (getDpcdData 0x140051c70), sets
  [dev+0x409]/[dev+0x40c] bits and [dev+0x408] = OR; failure path 0x1400519e7 logs then falls into
  the same tail.
- v9 = NOP the toggled gate (0x140031c96) + NOP the read-failure jne (0x1400519c1) + force the
  capability byte (0x1400519c3). 6/6 boots had 152 in the mode list; 1 boot (16:21:34) had the
  external screen black until Win+P.
- v10-v12 (setDscEnable retry stubs) failed: v12's cold boot 18:38:51 lost 152 and showed
  artifacts. Reverted to v9 at 18:45. No further driver change without a verified fix.
- Open items: the exact function that turns [dev+0x408] into the 152 mode entry, and the class of
  the object behind the DSC-gated limit funclets (0x14003b9f9 / 0x14004b5ae).

### DeviceImpl vtable +0x1a8 / +0x1b8 = DSC caps read + DPCD write (round 17)

- vtable+0x1a8 = 0x140055e80: reads DPCD 0x60 with length 0x10 into [dev+0x3f8] (16-byte DSC caps
  block) via vtable+0x1b0 (getDpcdData); on success calls 0x140055880 (parseDscCaps); returns al.
  This is what assessLink calls right after getDSCSupport returns true (0x140031d2e).
- 0x140055880 parseDscCaps(rcx=dev, rdx=capbuf, r8d=len):
  - requires len >= 0x10, else logs "DSC caps buffer must be greater than or equal to 16"
  - cap[0] bits: 2 -> [dev+0x40c]=1, 4 -> [dev+0x40a]=1, 8 -> [dev+0x40b]=1
  - [dev+0x410] = cap[1] & 0xf ; [dev+0x414] = cap[1] >> 4 ; [dev+0x418] = cap[2] & 3 ;
    [dev+0x41c] = cap[3] ; ...
- vtable+0x1b8 = 0x140056260: the DPCD **write** counterpart (setDpcdData): same isFakedDevice
  check (0x140056289) + same "0x3a5==4 && 0x3a6==0 -> *out=4" special case, then write via
  [rcx+0x10] vtable. This is what setDscEnable calls for the 0x160 writes.

### Round 18: vtable enumeration for slot +0x118

Scanned .rdata/.data for pointer runs (>=10 consec .text pointers): 643 runs, 221 with >= 0x120 bytes.
Looking for a slot+0x118 method that returns a number (the limit funclet compares `eax` with
0xa2/0x10e/0x21c/0x32a = 162/270/540/810, i.e. DP link rates in 10 MHz units: RBR/HBR/HBR2/HBR3;
0x144=324, 0x1b0=432, 0x2a3=675, 0x1f4=500, 0x3e8=1000, 0x546=1350, 0x7d0=2000 → DP2.x UHBR rates).
Only ONE simple getter found: vtable 0x140e56158 slot +0x118 = 0x1400c1a80 (`mov eax,[rcx+0x2c];ret`)
— but that vtable has only 41 entries (0x148 bytes) so it has no +0x2d0 slot (the funclet also calls
vtable+0x2d0) → not the class.
=> The funclet's object is not among the enumerated simple-getter vtables. Candidates where
slot+0x118 takes args / returns computed values: 0x1400dbb60 (jmp thunk), 0x1400177c0
(`lea eax,[rdx+rdx*2]; shl eax,8; add eax,0x480`), 0x1400177e0 (`shl edx,0xa; lea eax,[rdx+0x209c]`),
0x1400199c0 (`mov eax,0x33c`), 0x140019c20 (`mov eax,0x348`), 0x1400c58d0 (`mov eax,0x160`).
To resolve next: check which large vtable (size >= 0x2d8) has such a +0x118.

### Round 19: large vtables (>=0x2d8) enumerated — 41, none is an obvious link-rate getter

Filtered the 221 vtable-like runs down to 41 with >= 0x2d8 bytes (so they actually have a +0x2d0
slot the funclet calls). +0x118 slot targets fall into these groups:
- jmp thunks (0x1400dbb60): 0x140e29a10, 0x140e47030, 0x140e48148, 0x140e4a130
- edx-arg arithmetic: 0x1400177c0 `(edx*3)<<8 + 0x480` (0x140e2c6c0, 0x140e2dd60, 0x140e2f268,
  0x140e30770); 0x1400177e0 `(edx<<10)+0x209c` (0x140e31c78, 0x140e34c20, 0x140e37fa8, 0x140e3a150);
  0x1400177d0 `(edx<<11)+0x209c` (0x140e3bd40)
- constants: 0x1400199c0 0x33c (0x140e35528, 0x140e388f0), 0x140019c20 0x348 (0x140e3c9b0)
- boolean: 0x140006180 `mov al,1` (0x140e48808, 0x140e48d40), 0x140006170 `xor eax,eax`
  (0x140eaa430, 0x140edfff0, 0x140ee7640, 0x140fef920), 0x14000b3b0 xor al,al (0x140e4b468)
- DeviceImpl 0x140e494f8 +0x118 = 0x1400531d0 (boolean from DPCD 0x0e/0x2210 path)
- STL-like containers (0x140e68448 etc, `mov rax,[rcx+8]`)
- others: 0x140e47b80 (0x14002a850), 0x140e4a458 (0x14005d600), 0x140e4ab98 (0x14005feb0),
  0x140e60c18 (0x1401549d0), 0x140fd1270 (0x140c40040), 0x1411a39a0 (0x140d0b5d0),
  0x140eaac48 (0x1403c6d40), 0x140ee5b88 (0x140176e50), 0x140ee8e48, 0x140edc730, 0x1411a39a0 etc.

None returns a DP link rate (162/270/540/810). So the limit funclet's X is probably NOT fetched via a
"getMaxLinkRate" vtable method — re-check the funclet calling convention (maybe eax is set from
`vtable+0x118` of a *different* structure, or the compare is on a boolean and thresholds are
reachable only via the edx-arg arithmetic path).

### Round 20: the limit-funclet object is EvoMainLink; +0x118 = getMaxLinkRate (0x14005feb0)

- vtable 0x140e4ab98 (96 entries) = `DisplayPort::EvoMainLink` / `EvoMainLink2x` (strings in its
  methods: "EvoMainLink::dscCrcTransaction", "EvoMainLink2x::clearFlushMode", ...).
- Its slot +0x118 = 0x14005feb0 `getMaxLinkRate`:
  - `[rcx]->vtable+0xf8` returns al bitmask: bit2 -> 0x7d0 (2000 = UHBR20), bit1 -> 0x546 (1350 =
    UHBR13.5), bit0 -> 0x3e8 (1000 = UHBR10)
  - else: `min([rcx+0x14], [rcx+0x10])` (if [rcx+0x27] or [rcx+0x26] nonzero -> [rcx+0x14] else
    [rcx+0x10])
  - returns the max link rate in 10 MHz units.
- Its +0x2d0 = 0x14005f780 (still to read).
=> The funclet inserts into the list all standard link rates <= getMaxLinkRate(): 162/270/540/810 and
   1000/1350/2000 (and the flag-gated 250/500 extras) — it is the connector's supported link-rate
   list, not the 152-mode filter. So the 152 filter is still elsewhere.

### Round 21: vtable+0x160 = DSC caps struct copier; the validation block before the funclet

- DeviceImpl vtable+0x160 = 0x140051db0: copies the 0x50-byte DSC caps struct ([dev+0x408] via 4
  movups: 0x408-0x457) + dword [dev+0x458] into a caller buffer, returns rdx (the buffer).
- 170 call sites of `mov rax,[rax+0x160]; call`. DisplayPort-relevant ones: 0x14003b9cd (funclet 1),
  0x14004b582 (funclet 2 parent path), 0x14003ac3c, 0x14003acba, 0x140038778, 0x14003b927.
- The block 0x14004b4e6-0x14004b577 (most of the parent function body):
  - reads [connector+0x30]->vtable+0xf8 (bitmask) into ebx; [rbp+0x28]+0x18 -> vtable+0x10 -> eax;
    r14d = eax & ebx; r15b = (r14d>>1)&1; r12b = r14b&1; r14b = (r14d>>2)&1  (three capability bits)
  - `vtable+0x158` on [rbp+0x28] (DeviceImpl 0x409 getter) -> if false jump to 0x14004b5c6 (the funclet
    entry with the vtable+0x150 path)
  - if true: `[rbp+0x28]->vtable+0x160` (copy DSC caps struct) -> call `[rbp+0x30]->vtable+0x2d0`
    (rcx=object, rdx=caps struct, r8=rsi) — a DSC caps validation method on the [rbp+0x30] object;
    if returns false -> 0x14004b5c6 (fall into the funclet limit path)
- Also confirms [rbp+0x28] = DeviceImpl (vtable+0x148/0x150/0x158/0x160 all DSC getters),
  [rbp+0x30] = the object whose vtable+0x2d0 does DSC caps validation (EvoMainLink candidate).

### Round 22: EvoMainLink vtable+0x2d0 = EvoMainLink2x::configureLinkRateTable (0x14005f780)

Strings referenced: "DisplayPort::EvoMainLink2x::configureLinkRateTable" (0x140cfd7d0) and
"DP2xEVO> %s: Unsupported link rate received" (0x140cfd810).
Function reads [this+0xa9c], [this+0xa98], then calls a link-rate-table transaction (edx=0x731377,
len 0x2c) and walks the returned 16-bit rate list, accepting the same rate constants
(0xd8/0xf3/0x144/0x1b0/0x21c/0x2a3/0x32a/0x3e8/0x546/0x7d0...).

=> The whole funclet complex (0x14003b9f9 / 0x14004b5ae + EvoMainLink calls) is the LINK RATE TABLE
    / configured-link-rate machinery, NOT the 152-mode (DSC) filter. The earlier assumption that
    this was the "152 filter" is wrong. The 152 filter remains to be located elsewhere.

### Round 23: the log helper 0x141590530 is a no-op shim

0x141590530: `mov [rsp+0x18], r8; mov [rsp+0x20], r9; ret` — stores the varargs home slots and returns
immediately (no ETW/DbgPrint call). 0x141590540 does call 0x140df2060 (same arg-home setup).
=> The "DisplayPort::..." strings we've been reading are compiled-out log calls: the release build
   does not emit them anywhere we could capture without instrumenting the driver.
So runtime evidence for the cold-boot failure can only come from: a state read via a debugger /
another driver, or the observed behaviour (152 present/absent, Win+P) itself.

### Round 24: the DSC attach-query functions

- `0x140042640` copies the DSC caps fields (0x410, 0x414, 0x420/0x424/0x428/0x430/0x440/0x444/0x448,
  0x428..) into a caller struct; called by exactly 2 functions:
  - `ConnectorImpl::compoundQueryAttachMSTDsc` 0x140034160-0x140034a7a (2330 B)
  - `ConnectorImpl::compoundQueryAttachSSTDsc` 0x140035750-0x14003644a (3322 B)
  Both `[r13+0x478]` (the DSC device ptr set by 0x140056360) and call 0x140042640 -> then copy
  [rsi+0x10]/[rsi+0x20]/[rsi+0x24]/[rsi+0x34]/[rsi+0x48] (stream timing fields) into the same
  struct (DSC PPS/stream config construction).
- Also: `0x140045320` (checks [rbx+0x410]!=0 or [rbx+0x420]!=0 or [rbx+0x428]!=0 then calls
  0x140054b00) has no direct callers (funclet / vtable-only).
- vtable+0x148 (DSC-supported getter) call sites in the DP code range are only 5 functions:
  enableFlush, fireEventsInternal, the two link-rate funclets (0x14003b9f9 / 0x14004b5ae),
  0x140056360.

### Round 25: compoundQueryAttachSSTDsc — the DSC-available branch and the caps-detail dependency

0x140035750 prologue stores args (rsi=rdx stream timing, r15=r8, r14=r9, rdi=rcx), calls
`[rcx]->vtable+0x450` -> rax = something (rbx). Then:
- 0x140035800: `cmp dword [rdi+0x410], 0; jne 0x140035912` (if DSC caps detail present -> skip the
  check block)
- else `call 0x140054b00` (returns al); if false -> 0x140035912
- else (0x14003581d..): reads `[r15+0x60]` (link rate), validates against the known rate set
  (0xa2/0xd8../0x10e/0x21c/0x32a/0x144/0x1b0/0x2a3/0x1f4/0x3e8/0x546/0x7d0), sets `[r15+0x73]=1`,
  computes `[r15+0x68]` ...
- 0x140035912: zeroes 0x60-ish local structs, `r8=[rbx+0x478]`, `call 0x140042640` (DSC caps fields
  copy), then copies stream timing fields from [rsi+0x10..+0x48] into the DSC config struct.

Observation for the 16:21:34 black-screen case: getDSCSupport (v9 forced) sets only [0x408]/[0x409]/
[0x40c]. The 16-byte caps detail ([0x410]=cap[1]&0xf etc.) comes from the separate 16-byte DPCD 0x60
read in 0x140055e80 -> parseDscCaps 0x140055880. If THAT read fails, 0x410.. stay 0 and the
compoundQueryAttachSSTDsc takes the [0x410]==0 branch. Candidate root cause for the black screen.

### Round 26: compoundQueryAttachSSTDsc — the DSC config computation (0x140035a40-0x140035c80)

- 0x140035a68: checks `[rbp-0x40]==1 && [rbp-0x3c]==1 && eax==1` -> logs (0x140cfbc70 / 0x140cfbcc0 strings)
- 0x140035ab9: computes compressed bits:
  - rcx = [r15+0x68] (link rate/symbol); if [r15+0x76] != 0: rbx = rcx*0x258c / 2^? (use magic
    constant 0x346dc5d63886594b); else rbx = (rcx*8 / 8) ... then `and rbx, ~7`; `rbx *= [r15+0x50]`
- 0x140035b07-0x140035b46: calls [rdi+0x28]->vtable+0x3d8 and +0x3b8 (link/stream capability checks)
- 0x140035b70: `[r14+0x18]=0x80`; based on [r15+0x50] (lanes?): 4 -> *0x2277, 2 -> *0x1fc6, 1 -> *0x1acc,
  else log "unsupported" (0x140cfbd30 string) — this picks the DSC "compressed stream" constant per lane count
- 0x140035bf2 onwards: builds the DSC config struct: [rbp+0x10]=..., [rbp+0x30]=[r15+0x60],
  [rbp+0x46]=[r15+0x76], [rbp+0x47]=[rdi+0x679], [rbp+0x38]=[r15+0x50], [rbp+0x40]=..., [rbp+0x44],
  then calls [rdi+0x30]->vtable+0x58 and finally the function at rbp-0x60 (DSC PPS builder).
- The lanes constant 0x2277=8823 / 0x1fc6=8134 / 0x1acc=6860 -> the DSC throughput multipliers.

### Round 27: parseDscCaps full field map + the silent 16-byte read

`0x140055880 parseDscCaps(rcx=dev, rdx=16-byte caps block, r8d=len)` sets (dev = r9 = rcx):
- cap[0] bits 2/4/8 -> [0x40c]=1 / [0x40a]=1 / [0x40b]=1
- [0x410]=cap[1]&0xf (DSC version major), [0x414]=cap[1]>>4 (minor)
- [0x418]=cap[2]&3, [0x41c]=cap[3]
- [0x420]=DSC decoder version mapping from cap[0xd] bits: 4->0x18, 2->0x14, 1->0x10; else cap[4]
  bits: 0x80->0xc, 0x40->0xa, 0x20->0x8, 0x10->0x6, 0x08->0x4, 0x02->0x2, 0x01->0x1
- [0x424]=line buffer width: (cap[5]&0xf)==8->8, 0->9, 1->0xa ... 7->0x10
- [0x428]=cap[6]&1 (block prediction); [0x42c]=cap[7]|(cap[8]&3)<<8; [0x430]=cap[4]|cap[0xd]<<8
- [0x434..0x438]=cap[9] bits 0..4; [0x43c] |= cap[0xa] bits (8->4,4->2,2->1)
- [0x440]=cap[0xb]&0xf; [0x444]=cap[0xb]>>4; [0x448]=(cap[0xc]*5)<<6
- [0x458]=cap[0xf]&7 (0..4) -> returns al=1 always (even for >4)
- DOES NOT set [0x408]/[0x409] (those are getDSCSupport's).
Callers of the 16-byte read vtable+0x1a8 = 0x140055e80: 127 sites; the DP ones include assessLink
0x140031d2e and processNewDevice 0x1400441f2. In assessLink the call at 0x140031d2e is NOT checked
(next instr 0x140031d34 cmp [rdi+0x275],0) -> a failed 16-byte caps read is silently ignored, leaving
0x410.. = 0.
This is the strongest candidate for the 16:21:34 black screen: getDSCSupport forced OK (v9), so the
152 mode is offered; the 16-byte caps read fails -> parseDscCaps not run -> caps fields 0 -> the
attach query (compoundQueryAttachSSTDsc) builds a degenerate DSC config.

### Round 28: confirm the caps read return is ignored in processNewDevice too; other writers of 0x410

- processNewDevice 0x1400441f2 (vtable+0x1a8 call) -> next instr 0x1400441f8 loads vtable+8 and calls
  it: the return value of the 16-byte caps read is NOT checked (same as assessLink 0x140031d2e).
- Other writers of [dev+0x410]:
  - 0x14003f3c2 (func 0x14003f364): zero-initialiser (r13d=0) wipes 0x3d0..0x436 range
  - 0x140044c0d (func 0x140044be0): the same zero wipe (xor eax,eax)
  - 0x1400454ed (func 0x140045320): copies caps fields from a caller struct ([rsi+0x50].. -> 0x410..)
    -> i.e. a "set DSC caps from struct" setter, reached indirectly (funclet/vtable); not on the
    direct read path.
=> If the 16-byte DPCD 0x60 read fails, 0x410.. stays 0 until some other path (DSC caps setter) runs.
   The two direct call sites (assessLink, processNewDevice) both ignore the failure.

## v13 candidate — retry the 16-byte DSC caps read (0x140055eef, 158 B)

Block replaces 0x140055eef..0x140055f8d (the failure-log block after getDpcdData(0x60,16) fails):
```
  mov dword [rsp+0x30], 20
loop:
  mov rax,[rdi]; mov rax,[rax+0x1b0]
  lea rcx,[rsp+0x44]; mov [rsp+0x28],rcx
  lea rcx,[rsp+0x40]; mov [rsp+0x20],rcx
  mov dword [rsp+0x44],0 ; mov dword [rsp+0x40],0
  lea r8,[rdi+0x3f8]; mov r9d,0x10; mov edx,0x60; mov rcx,rdi
  call [0x140e09ab8]      ; same CFG thunk as original
  test eax,eax ; je succ
  mov ecx,10000 ; call [0x140e09000]   ; KeStallExecutionProcessor
  dec dword [rsp+0x30] ; jnz loop
  xor al,al ; jmp 0x140055fa2
succ: jmp 0x140055f8d
```
Unicorn emulation: 0 fails -> 1 read success; 1 fail -> 2 reads/1 stall -> success; 20 fails ->
20 reads / 20 stalls -> fail exit; 21/100 fails -> same (20 attempts).

### v13 result (21:16:43 cold boot): failed, reverted to v9

Record 21:17:50: current=3840x2160@60, 4K=[50,59,60], 152=NO, drv=11195906 → v13 did not fix;
same "152 gone" as v12. Reverted to v9 (21:18) → 152 back. The "16-byte caps read fails at cold boot"
theory is not confirmed. Note: v12/v13 both retry-stall patches; both failed; v9 remains the only
version with 6/6 list success.

### Round 30 — after v13 failed: what the record implies

boot-history: v9 6/6 (100%) -> v12 0/1 -> v13 0/1. Both retry-stall candidates produced the
identical "152 gone" record (4K=[50,59,60]) at first cold boot after install.
Since v12 (setDscEnable retry) and v13 (16-byte caps read retry) touch completely different
code paths, their only common trait is adding KeStallExecutionProcessor stall loops on paths that
DO execute at boot (the AUX read / DPCD 0x160 read/write failures are common at cold boot).
=> likely the stall itself is the problem: at cold boot these failure paths are hit repeatedly
(e.g. per device / per attempt), each retry adds 200ms -> blows a timing budget -> the display
enumeration comes out with only 50/59/60.
Conclusion: stop adding stalls; consider a stall-free (immediate, tiny) retry if any.

### Round 32 — proposal only (NOT applied): a stall-free micro-retry candidate

Given round 30's conclusion (the stalls, not the retry idea per se, may be what killed the
152 list), a minimal candidate would drop KeStall entirely:

- same block 0x140055eef (replaces the 16-byte caps read failure-log block, 158 B available);
- no KeStallExecutionProcessor; just redo the getDpcdData call a few times immediately
  (e.g. 4 attempts total, ~zero added latency);
- same success -> 0x140055f8d / exhausted -> xor al,al; jmp 0x140055fa2.
Risk: without a delay the sink likely isn't readier than on the first try (low expected value).
Not built, not applied — needs user approval first.

### v14 result (21:24-21:32): black-screen hard freeze -> forced reboot -> reverted

v14 = v9 + stall-free 4-attempt retry of the 16-byte caps read (same block 0x140055eef).
Apply -> black screen + system hang (nvlddmkm id=14 at 21:25:10; same signature as v3). User force-rebooted
21:28:24; the 21:29:34 boot record shows 152=YES (v14 boot after reboot), then reverted to v9 at 21:32.
=> retry-on-failure approach abandoned entirely (v12, v13, v14 all bad).

### Round 33 (23:08:12): v9 cold boot FAILED -> v9 7/8 (87.5%)

boot 23:08:12 with v9 (F09BFB16): record 23:09:19 = current 60, 4K=[50,59,60], 152=NO.
=> v9 is NOT a 100% fix: the 6/6 was luck. All earlier inferences that v12/v13/v14 "caused" the loss are
   suspect too (could be the same intermittent).
Tried to restore: GPU disable/enable (23:11) -> still 60; monitor PnP soft-replug (23:11:59) -> still 60;
user Win+P (23:12) -> force-mode still shows 3840x2160@60 / 375 modes / 4K [50,59,60].


### Round 34 — 12-28 19:56:29 失败现场：PnP 时间线（实测）

- 12-28 19:56:29 boot。19:56:40 内屏 SHP1574 的 DEVPKEY_Device_LastArrivalDate = 19:56:40（正常）。
- 19:57:11.767 `Microsoft-Windows-Kernel-PnP/Device Management` id=1010 唯一 display 事件：
  `Device DISPLAY\HKM2800\5&24484225&0&UID4352 has been surprise removed as it is reported as missing on the bus.`
  19:57:12 HKM2800 DEVPKEY_Device_LastArrivalDate = 19:57:12 → 19:57:11 用户电源循环显示器（HPD 掉→回）。
- 失败窗口 19:56:29–19:57:11（42 s）内无 Microsoft-Windows-Configuration-Change-Monitor 事件（好样本 12-27 23:41:09 有 id=1）→ 外屏没被配置。
- v16 12-23 02:22 失败窗口：02:22:13→02:23:38 共 16 条 HKM2800 1010 surprise removal，~4 s 一次（HPD 抖）。
- 其它渠道无料：DxgKrnl-Operational 窗口 0 条；DxgKrnl-Admin 空；setupapi.dev.log 无 HKM2800；LiveKernelReports 空。

### Round 35 — v17 cave 静态缺口：isDpcdOffline 早退绕过重试

- 0x1400313a0 循环头：call vtable+0x118 = hal->updateDPCDOffline()；0x140031501 call vtable+0x80 = hal->isDpcdOffline()；
  0x140031511 test al,al；0x140031513 `0F85 03020000` jne 0x14003171c。
- 0x14003171c 即 v17 cave 入口。此时 r13d 是本轮循环计数初值（0..3，未执行 0x14003170d 的 inc；初值 0 来源：0x140030d00 xor eax,eax → 0x140030d19 mov [rsp+0x70],eax → 0x140031097 mov r13d,[rsp+0x70]）
  → cave1 的 `cmp r13d,4; jb cave2` 直接去 0x140031741 → 0 次额外重试。
- v17 的 4×150ms 只覆盖「循环 4 次用尽后 r13d=4..7」的出口
  （0x14003170d: eax=r13d; inc r13d; cmp eax,3; jb 0x1400313a0 → 4 次后落 0x14003171c）。
- 第二缺口：0x1400316f4 `85c9` test ecx,ecx；0x1400316f6 `7449` je 0x140031741 ——
  ecx=activeLinkConfig.lanes==0 的完全失败，直接 0x140031741，不经 cave。
- ⇒ 冷启动时 AUX 未应答→dpcdOffline=true→第一轮 break，是 v17 cave 的盲区
  （v17 只加长了“训练过但没到 max”的循环）。最可能解释 12-28 的外屏完全无信号。

### Round 36 — v18 candidate（提案，未应用）

- A：0x140031513 jne 目标 0x14003171c → 0x1400316f8（正常“失败轮”入口：sleep40 → mov r15 → eax=r13d; inc; cmp; jb loop）。
  rva 0x31513，file 0x30D13，original `0F8503020000` → patched `0F85DF010000`（0x140031519+0x1DF=0x1400316F8）。
  效果：离线早退算一次失败轮 → 4×40ms 后 r13d=4 → v17 cave 4×150ms → 总预算 760ms，同 v17 满额。
- B（备用，未纳入）：0x1400316f6 `7449`→`7400`（落 0x1400316f8）把 lanes==0 完全失败也纳入重试。
- 均未构建、未应用；先静态复核再 unicorn。


### Round 37 — v18 candidate unicorn 流控验证

`worklog/tmp_v18_flow_test.py`（unicorn, 从 0x140031511 起, AL=1, r13d=0 模拟）:
- v17 原版: 0x140031513 jne 0x14003171c → cave1 0x140cf3503 → cmp r13d,4; jb → cave2 → jmp 0x140031741，r13d=0 —— 无重试确认。
- v18 candidate: 0x140031513 jne 0x1400316f8 → sleep40 → 0x140031709 mov r15 → 0x14003170d eax=r13d; inc r13d; cmp eax,3; jb 0x1400313a0（走完 11 步, r13d=1）→ 进入下一轮；4 轮后 r13d=4 落 0x14003171c 进 v17 cave 4×150ms。
- 补丁字节解码验证: `0x140031513 jne 0x1400316f8`（0F85DF010000）。


### Round 38 — 上游还有一道 isAtLeastVersion(1,0) 早退门（候选，未证）

- notifyLongPulseInternal 的 statusConnected 分支里、进入 populateAllDpConfigs 之前内联了 isAtLeastVersion(1,0)：
  0x14003f700 call [rax+0x98]（getRevisionMajor）→ 0x14003f70d cmp eax,1 → 0x14003f710 ja 0x14003f747（继续）；
  0x14003f722 call 再取 → 0x14003f728 cmp eax,1 → 0x14003f72b jb 0x140040e3b；
  0x14003f734 call [rax+0xa0]（getRevisionMinor）→ 0x14003f747 继续。
- 0x140040e3b 是 “completed” 尾部（经过 0x140040e3b→…→0x140040f19 直接收尾），绕过 populateAllDpConfigs / OUI /
  EDID / assessLink 全部。若冷启动第一次 hal->notifyHPD(true) 的 parseAndReadCaps 全失败 → caps.revision=0 →
  该门短路 → 无任何重试。notifyHPD 的 while(dpcdOffline && faultyRetries>0) 只 parseAndReadCaps 重试 3 次（无 sleep）。
- ⇒ 除 v18-A 的 assessLink 循环门之外还有这道更早的候选门。两者都归于「冷启动 AUX 未就绪 → 首个门短路 →
  无后续重试」的同一类；12-28 到底是哪道门，现有日志不能区分。
- 下一步：给这道门设计可覆盖的修法；并在两门间找可静态区分的证据（或做能让两门都恢复的兜底）。


### Round 39 — isAtLeastVersion 门的入口唯一性 & 触发条件（静态）

- 全 notifyLongPulseInternal 里到 “completed” 0x140040e3b 的**条件跳转只有一条**：0x14003f72b `jb 0x140040e3b`（isAtLeastVersion(1,0) 假）。
  另两条 0x140040096 / 0x140040c7f 是无条件块尾 jmp，不是门。
- 620 源：`DPCDHALImpl::parseAndReadCaps` 的 burst read 失败分支明写
  `caps.revisionMajor = 0; dpcdOffline = true; return;`（dp_configcaps.cpp 210-221 行）；
  于是 isAtLeastVersion(1,0)=false → goto completed → 完全跳过 populateAllDpConfigs / OUI / EDID / assessLink，
  一行 HPD 处理也不做。`DPCDHALImpl::notifyHPD` 的 `while (dpcdOffline && faultyRetries>0) parseAndReadCaps()`
  只补 3 次、无 sleep（620 源 1160-1170 行）。
- 触发条件 = 冷启动第一次 notifyHPD 的 DPCD 0x0 (REV) burst read 连续失败（AUX 未就绪）。
  与 Round 35 的 assessLink 门并列；在 610 里两者都是「首个门短路 → 无任何重试」。
- 修法候选（未定）: (A) 0x14003f72b 处改为跳 sleep-retry cave，重做 notifyHPD → 需保存状态/计数；
  (B) 把门改成 dpcdOffline 时继续（跳过 isAtLeastVersion）→ 后续流程自然会再读 EDID/assessLink，但无监控时有副作用风险。


### Round 40 — isAtLeastVersion 门的可修点记录（未实施）

- 门指令：0x14003f72b `0F82 0A170000` jb 0x140040e3b（6 B）。改这个 jcc 的 rel32 可转到新 cave。
- 设计路线 (A) sleep-retry：cave 里 `timer->sleep(150)` → 重新调 hal->notifyHPD(true,false)（重新 parseAndReadCaps）
  → 再判 getRevisionMajor()>=1 → 成功跳 0x14003f747，失败循环并计数（计数不能放 .text，需找可写 scratch）。
  依赖：需要定位 DPCDHALImpl::notifyHPD 的 vtable slot / 或 parseAndReadCaps 的直址。
- 设计路线 (B) 直接放行：把 0x14003f72b NOP（永不走）→ 默认 caps 全 0 也继续 populateAllDpConfigs / OUI / EDID / assessLink。
  风险：真断线时也进入；caps 全 0 的下游分支未逐一审计。
- 待办：找 610 里 DPCDHALImpl::notifyHPD / parseAndReadCaps 的实现（用 vtable 槽 0x98/0xa0 反推 vtable 表），
  评估 (A) 所需 scratch 与两门都可覆盖的最小补丁。


### Round 41 — DPCDHAL vtable 定位成功；notifyHPD 的 3 次重试环

- vtable 候选 0x140e47b80 验实：slot0x98→0x140026390 `mov eax,[rcx+0x1f0]; ret`(getRevisionMajor)、0xa0→0x1400263a0(getRevisionMinor)、
  0x80→0x140026980 `movzx eax,[rcx+0x50]`(isDpcdOffline)、0x118→0x14002a850(updateDPCDOffline)、0x48→0x140026ba0 (DPCDHALImpl::notifyHPD)。
- 0x140026ba0 notifyHPD 忠实复刻 620 源：status=false 读 DPCD_REV（16 retry）；status=true 且 !bSkipDPCDRead → call [vtable+0x488]=0x14002b350；
  之后 `cmp byte [rbx+0x50],0; mov edi,3; while(edi){ call [vtable+0x488]; dec edi; cmp ...; jne }` → 3 次 parseAndReadCaps 重试（无 sleep）。
  `mov edi,3` @0x140026c28 = bf 03 00 00 00（若做“加次数”旋钮，改这里）。
- 待：用 vtable 的 0x488 目标确认 parseAndReadCaps 里 revisionMajor=0 的失败块；gate 修法（A) 的 notifyHPD 调用点就在 0x140026ba0 可用。


### Round 42 — parseAndReadCaps 的 revision=0 失败块确认（gate 的上游）

- notifyHPD 的 [vtable+0x488] → 0x14002b350 → 首条 `call 0x140026cd0`（parseAndReadCaps 主体）。
- 0x140026cd0 里：先读 DPCD 0x0e（TRAINING_AUX_RD_INTERVAL，判 extendedRxCaps），0x140026d6e 选 0x2200 或 0x0 做 16-retry burst read；
  `0x140026d86 test eax,eax; 0x140026d88 je 0x140026d99`（成功继续）→ 失败块：
  `0x140026d8a mov dword [rbx+0x1f0], esi`（esi=0 → revisionMajor=0）、`0x140026d90 mov byte [rbx+0x50], 1`（dpcdOffline=1）、
  `0x140026d94 jmp 0x140027840`（epilogue）。
- 与 Round 38 的 gate 对上：读失败→revisionMajor=0→isAtLeastVersion(1,0) false→0x14003f72b jb 0x140040e3b。
- v18-B 可改点：0x140026d94 的 jmp（5B）或 0x140026d88 的 je；可做 retry cave（重试 0x140026d50 的读，或加 sleep），
  但这条比 assessLink 门更早、更靠底层。


### Round 43 — v18-B（isAtLeastVersion 门）修法草图

- 目标：把 0x14003f72b 的 `jb 0x140040e3b`（isAtLeastVersion(1,0) false）改成不直接落 completed。
- 空间：.text 里 CC run 只有 v17 已占的两段（0x140cf3487 57B、0x140cf3503 61B）；另有 0x140d312c5 起 315B 零填充可用作 cave。
- B1（sleep→重读 caps 再放行）：jcc rel32 → cave：
  `mov rcx,[rbx+0xa8]; mov edx,0x96; call 0x1400705b0`（timer->sleep 150，v17 同款）；
  `mov rcx,rdi; mov edx,1; xor r8d,r8d; mov rax,[rcx]; mov rax,[rax+0x48]; call [0x140e09ab8]`
  （hal->notifyHPD(true,false) 重读 caps；slot 0x48=0x140026ba0，thunk 0x140e09ab8）；
  再 `getRevisionMajor`（slot 0x98=0x140026390）≥1 → jmp 0x14003f747（通过门），否则有界回 cave 重试。
- B2（最短）：0x14003f72b → cave：sleep(150) → jmp 0x14003f747（不重读直接放行，靠下游再读）。
- 未构建；要建需：jcc 目标 rel32 计算 + cave 字节 + 与 v17 共存（v18 = v17 + B）。


### Round 44 — v18-B candidate 已构建 + unicorn 流控通过

- 文件 `worklog/2026-12-21-c-workspace/binaries-variants/610.v18b.unsigned.sys` = 610.v17.unsigned + gate patch（未装机）：
  - 0x14003f72b `0F820A170000` → `0F82941BCF00`（jb → cave 0x140d312c5）。
  - cave @0x140d312c5 198B：4 个展开块，每块
    `mov rcx,[rbx+0xa8]; mov edx,0x96; call 0x1400705b0; mov rcx,rdi; mov edx,1; xor r8d,r8d;
     call 0x140026ba0; mov rcx,rdi; call 0x140026390; cmp eax,1; jae pass`，
    末 `jmp 0x140040e3b`；pass: `jmp 0x14003f747`。
- unicorn（worklog/tmp_v18b_flow_test.py，stub sleep/notifyHPD/getRev）：
  第一发 getRev=1 → 直达 0x14003f747（sleep1/notify1）；fail twice→1 → 第3发成功（sleep3/notify3）；
  fail 全 4 → 0x140040e3b（原 completed）。流控通过。
- 备注：4 块展开=4×150ms 重读 caps（notifyHPD还会复用其内部 3 次 parse 重试）。仍未证明真实冷启动是否命中该 gate。


### Round 45 — 门清点 + 事件追踪渠道确认（缺口仍未闭合）

- 620 源 notifyLongPulseInternal 内到 completed 的 goto 只有一处（isAtLeastVersion，8378+72 行）；唯一 return 是 completed 之后的 unplug 分支。
  notifyLongPulseHotplugSST 内无 return/goto → 门后必到 assessLink。
- assessLink 另有若干早返回（bSkipAssessLinkForPCon、trainType==NO_LINK_TRAINING、main->getSorIndex()==DP_INVALID_SOR_INDEX 等），
  除已列两门外的条件是否能在冷启动成立，未判完。
- nvlddmkm ETW provider 存在但只有 System log 的 11 条（最新 12-19，无 12-28 事件；DP_PRINTF 是 no-op）→ 没有可用的运行时 trace。
- ⇒ 「12-28 实际走哪道门」仍只能靠下一轮冷启动实验，不能静态区分。


### Round 46 — v18-AB 风险清单与下一轮试验方案（仍不改 v17）

- v18-A 风险：把 isDpcdOffline 早退变 4×40ms+4×150ms 的重试轮 → 若长时间无 sink，最多 ~760ms 拖延；只在 assessLink 被调用（HPD long pulse）时。
- v18-B 风险：4×[sleep150 + notifyHPD(true,false) + getRevisionMajor] 重读 caps；若一直失败走原 0x140040e3b（同原行为）。
  调用 notifyHPD 会在 sub-frame 里再次 parseAndReadCaps（其自身 nativo 3 次 + 16 retry），时间会更长 ~数秒级（上限 4 次×150ms+ 内部）。
  需在用户批准前不动。两 patch 字节互不重叠。
- 试验方案（待用户点头才做）：
  1) 由 610.v17.unsigned 重建 v18-AB (md5 b03ca240…)，走既有 apply 流程（testsigning）。
  2) 下一冷启动看 152/378 + boot-history；若成功成立（但 n=1 不能当 100% 证明）。
  3) 若要区分门：只能靠行为——A 生效只在 assessLink 循环；B 生效在 HPD 早期。无 trace，不可静态区分。
- 当前仍保持 v17（未动）；本文件不是「100% 证明」，只是设计+风险记录。


### Round 47 — 全事件日志窗口扫描：无新增线索

- 12-28 19:56:00–19:58:30 扫描 147 个 enabled 日志（1776 条事件）；display/NVIDIA 相关命中仅 2 条：
  19:56:51.661 Microsoft-Windows-Store id=8002（无关） + 19:57:11.767 Kernel-PnP 1010 HKM2800 surprise removed（已知）。
- 无 nvlddmkm 事件、无 DXG 事件、无其它 driver trace → 冲突仍是「无法区分哪个 gate」。


### Round 48 — 阻塞点（静态证明的边界）

- 已完成：两道候选 gate（assessLink 0x140031513；isAtLeastVersion 0x14003f72b）＋上游失败块（0x140026d8a）＋v18-A/B/AB 候选文件＋unicorn 流控；
- 无法再推进的同一条件（已连续 ≥3 轮）：现有静态证据与全事件日志都无法区分 12-28 19:56:29 实际命中的是哪道 gate；
  唯一可行的区分手段是装 v18-AB 做一次冷启动实验，但用户约束「100% 成功前不改 v17 驱动」要求先有证明 → 闭环。
- 解锁条件：用户批准「装 610.v18ab.unsigned.sys（testsigning）做一次冷启动试验」，或提供带 DP trace 的启动日志。


### Round 49 — v18log 诊断版：用户授权「做」，已装机等冷启动

- 授权后构建并安装 610.v18log.sys（= 610.v17.unsigned + 两处“只记录”cave）:
  gateB 0x14003f72b jb → caveB 0x140d312c5; gateA 0x140031513 jne → caveA 0x140d31309;
  cave 调 RtlWriteRegistryValue(IAT 0x140e093e8) 写 HKLM\SOFTWARE\NvDscGateLog\GateB / GateA DWORD=1，然后原路 jmp。
  unsigned md5 a11d91abe5a849c5ae8884baad0b1c8d; signed c07db3c787d8118b35f18414b2e547cb（Valid）。
- 已 apply（apply-v18log.ps1, logs/apply-v18log.txt）：DriverStore 文件 md5 = C07D…（设备 Status OK）。
  registry 键已建 GateA=0 GateB=0；tools/record-boot.ps1 已加 gateA/gateB 读出。
- 读法：冷启动后看 boot-history 行尾 gateA= / gateB= 或读 HKLM\SOFTWARE\NvDscGateLog。
  1=命中该门；都 0=两门都不是。详见 analysis/v18log-diagnostic.md。回退：610.v17.sys 拷回。

### Round 50 — v18log 4 次冷启动全成功（gateA=0 gateB=0），仍无失败样本

- v18log 装机后 boot-history：00:06:00 / 00:33:00 / 03:07:29 / 21:07:18 四次全部 152=YES、gateA=0 gateB=0（v18log 4/4 成功）。
- 成功路径不走两道短路门 → gate=0 属预期，记录链路正常（无误报）。
- 失败率：v17 有效计数至 12-28 19:56 为 8 YES / 1 NO；12-28 22:40 成功 → 9 YES / 1 NO = 10 次 1 次失败（~10%）。
  若 p≈0.1：4 连成功概率 0.9^4≈66%（不奇怪），平均 ~10 次才中 1 次，95% 把握需 ~29 次。样本少、区间宽 → 被动等不可靠。
- 可选（未做）：(1) 主动造“AUX 未就绪”：冷启动前关显示器电源/拔 DP 线，Windows 起来 30–60s 后再开→看 GateA/GateB；
  (2) 给 v18log 加“近失”计数探针（isDpcdOffline 返回值 / getRevisionMajor 返回值 每次调用）；(3) 直接 v18-AB 两门都覆盖（需授权）。


### Round 51 — v18-AB+NM：用户授权「试都覆盖的+加近失计数的」→ 已装机

- 用户 2026-12-29 授权两件一起做：v18-AB 两门都覆盖 + 近失计数。构建文件 610.v18abnm.unsigned.sys（MD5 399768706344f22360ef818ba6ff4d0e）/ 610.v18abnm.sys（515674909E7AB612097F6FF796FF0FC0，121,371,880 B，LocalDSCFix Valid）。
- 在 v18-AB (b03ca24…) 上追加，全部新代码放 0x140d8b08b 的 373B 零填充的前 358B（0x140d8b08b–0x140d8b1f1，余15B NOP）：
  - GateA：0x140031513 的 jne 改到新 stub 0x140d8b0b9 → inc [0x14134ab04] 并 RtlWrite NmOff → 写 GateA → jmp 0x1400316f8（v18-A 原目标）。
  - GateB：0x140d312c5 原入口首指令改 jmp 0x140d8b08b → inc [0x14134ab00] 并 RtlWrite NmRev → 写 GateB → mov rcx,[rbx+0xa8] → jmp 0x140d312cc（接原 v18-B cave 余部）。
  - near-rev1：0x14003f70d 原 cmp eax,1; ja 0x14003f747（5B）→ jmp 0x140d8b0e0；stub: test eax,eax; jne; 若 eax==0 → inc [0x14134ab00]+RtlWrite NmRev → xor eax,eax → cmp eax,1; ja 0x14003f747 → jmp 0x14003f712。捕获第一次 getRevisionMajor 返回 0 但第二发救回（near-miss）。
  - 变量：NmRev=0x14134ab00（getRevisionMajor 返回 0 的检查点计数），NmOff=0x14134ab04（isDpcdOffline 返回 true 的检查点计数）。每次 inc 后 RtlWriteRegistryValue 写同值；registry 名 NmRev / NmOff。
- unicorn 流控（worklog/tmp_v18abnm_test.py）：GateB 首试成功 → 0x14003f747 (NmRev=1,GateB=1,sleep1,notify1)；两败后成 → sleep3；全败 → 0x140040e3b (sleep4)；gateA 分支 → NmOff=1,GateA=1→0x1400316f8→sleep→0x140031709；nearrev1 eax0 → NmRev=1→0x14003f715，eax1→0x715 无记录，eax2→0x14003f747。修了一个栈帧 overwrite 的 bug（sub 0x28→0x38）。
- 已 apply（scripts/apply-v18abnm.ps1, logs/apply-v18abnm.txt）：C07D… → 5156…，设备 Status OK/Running。registry GateA/GateB/NmRev/NmOff 全 0；record-boot 已读出 nmRev/nmOff。
- 判读：失败/成功后看 gateA/gateB 谁置一 + Nm 计数（NmRev>0 表示 getRevisionMajor 0 的 near miss 出现）；本轮同时覆盖两门，不再等自然失败来区分门。

### Round 51b — 发现并修掉 KASLR 绝对地址 bug；v18abnm 重建重签重装（当前生效）

- 装后查：EnumDeviceDrivers 得 nvlddmkm 实际加载基址 FFFFF800293A0000 ≠ 0x140000000。第一版 v18abnm（unsigned fbdbb3… / signed 0743…）里的 movabs 绝对地址（3 处 r10 变量地址 + 2 处 IAT 0x140e093e8）在加载偏移下全错且无 reloc → gate 一旦触发会写错/崩。已废弃（只装过几分钟，未重启）。
- 重建：改 RIP 相对 lea（Keystone 的 [0x14134ab00] 语法生成正确 RIP-rel）；blob 358B + 15B NOP = 373。新 unsigned 399768706344f22360ef818ba6ff4d0e / signed 515674909E7AB612097F6FF796FF0FC0（Valid）。地址随缩：gateA stub 0x140d8b0b9、nearrev1 0x140d8b0e0（gateB entry 仍 0x140d8b08b）。
- 重跑 unicorn 流控结果同前（gateB 三路 + gateA + nearrev1 eax0/1/2）。重签后重装：DriverStore md5=5156…，设备 Status OK/Running。

### Round 52 — 装机后状态：尚无新冷启动；复核 KASLR 基址

- 21:25 检查：LastBootUpTime=21:06:14（早于 21:20 装机）→ 还没有装 v18abnm 后的新 cold boot；boot-history 尾巴仍是 21:07:18（v18log）。
- DriverStore md5=515674909E7AB612097F6FF796FF0FC0，Status OK/Running；registry GateA/GateB/NmRev/NmOff=0。
- EnumDeviceDrivers 复测 nvlddmkm.sys base=FFFFF800293A0000（与重装前同）→ KASLR 确已偏移，v18abnm 的 RIP-relative 修正是必要的。等下一次冷启动读四值。

### Round 53 — 21:26 复查：仍无新冷启动，状态不变

- Get-Date 21:26:53；LastBoot 21:06:14 未变；GateA/GateB/NmRev/NmOff=0；DriverStore md5 5156…。等 next cold boot。

### Round 54 — v18-AB+NM 装机后首次冷启动（12-29 23:40:56）：成功，四值全 0

- 用户 23:53 报「冷启动了」。实测：LastBootUpTime 2026-12-29 23:40:56；boot-history 自动记录 23:42:07（uptime=71s）：current=3840x2160@152/32bpp | 4K=[50,59,60,100,120,152] | 152=YES | drv=515674909E7AB612097F6FF796FF0FC0 | gateA=0 gateB=0 nmRev=0 nmOff=0。
- DriverStore md5 仍 5156…（v18abnm），设备 Status OK；registry GateA/GateB/NmRev/NmOff 全 0。record-boot.ps1 新版（带 nmRev/nmOff 读出）已实际运行成功。
- 判读：这次成功 boot 没有走到 assessLink 的 isDpcdOffline 早退门（gateA=0），没有走到 isAtLeastVersion 门（gateB=0），getRevisionMajor 没有返回 0 的检查点（nmRev=0），isDpcdOffline 没有返回 true（nmOff=0）。成功路径本就绕开两门，四值全 0 属预期，也说明记录没有误报。
- 局限：只有成功样本，仍无法区分 12-28 失败命中的是哪道门；若下次仍失败且 gateA/gateB 均为 0，则两门都不是，需找第三处（或探针本身未覆盖到的路径）。v18abnm 现为现役，继续等失败样本或主动复现试验。

### Round 55 — 12-30 23:54:06 冷启动（用户先关外屏电源）：仍成功，四值全 0；外屏 23:54:49 才到达

- 实测：LastBootUpTime 2026-12-30 23:54:06；boot-history 23:55:09（uptime=63s）：current=3840x2160@152/32bpp | 4K=[50,59,60,100,120,152] | 152=YES | drv=515674909E7AB612097F6FF796FF0FC0 | gateA=0 gateB=0 nmRev=0 nmOff=0。registry 四值全 0。
- 用户：这次冷启动依旧成功，关外屏电源开的机，但好像还是识别到了外屏？
- PnP 实测：HKM2800 Status OK / Present；DEVPKEY_Device_LastArrivalDate=2026-12-30 23:54:49；内屏 SHP1574(UID4355) LastArrivalDate=23:54:15。
- Kernel-PnP/Device Management 日志：23:54:49.044 id=1010 `DISPLAY\HKM2800\5&24484225&0&UID4352 has been surprise removed as it is reported as missing on the bus`；23:54:49.046 同刻移除其 MMDEVAPI 音频端点；23:54:50.688/50.700 音频状态变化（重新枚举）。该日志里 HKM2800 只有两条 1010：23:54:49.044 与 21:52:01.869（上上次会话中）。
- 判读：外屏确实被识别了。1010 说明 23:54:49.044 该设备从总线上被 surprise remove，同一秒又到达（LastArrivalDate 23:54:49）——即 23:54:49 有一次掉线+重连，像是那时才把显示器开机/唤醒。不能确认开机瞬间（23:54:15–49）它是否已在总线上：若「关电源」只是待机（DP/AUX 仍带电），GPU 可能在开机时就已读到 EDID 并配置好，23:54:49 的 remove+arrive 是待机→唤醒的重枚举。无论哪种，这次都不是「开机时外屏缺席」的测试。
- 四值全 0：两门都没走到，getRevisionMajor 无返回 0、isDpcdOffline 无返回 true → 这次（含 23:54:49 的到达/重连）走的是正常路径，没有复现 12-28 的冷启动 AUX 未就绪。
- 下一步：要真正造「开机时外屏不可见」，需在开机全程让 HPD 无效（拔掉 DP 线，或把显示器彻底断电而不是待机），开机并等 record 跑完后再接上，读四值；或确认 23:54:49 是否用户手动开机。
### Round 55b — 用户确认 23:54:49 是手动开的外屏；外屏在开机时其实已被识别（待机）

- 用户确认：23:54:49 是手动打开外屏电源。
- 实测：23:54:49.046 被 surprise removed 的音频端点 {79318E83-F884-40BB-BB85-5BC9E1130464} = `G28XR (NVIDIA High Definition Audio)`（当前 OK），ContainerId 与 DISPLAY\HKM2800 相同（{B9C59FCF-C95A-537A-9702-7C931BE66156}）→ 是外屏的音频端点；23:54:50.688/50.700 音频状态变化=重新枚举。23:55:18.079 被移除的 {F3D1F560…} 是 AirPods，无关。
- 判读：外屏的显示 devnode 和音频端点一直存在到 23:54:49.044/.046，才在用户开机（按电源）瞬间被 surprise remove 并同秒重新到达 → 「关外屏电源」只让显示器进待机，DP 接收端仍带电、HPD 仍有效；开机时 Windows 已识别并配置外屏（面板只是没亮），23:54:49 手动开机引起一次短暂掉线+重连。因此这次不是「开机时外屏缺席」的试验，而是「待机→开机重枚举」的成功样本；四值全 0 符合正常路径。
- 下一步建议：(1) 若要「开机时外屏缺席」，需物理断开 HPD（拔 DP 线或断电插排），开机+record 跑完后再接上，读四值；但接回时 sink 已就绪，多半仍是正常路径。(2) 更贴近 12-28 的复现：让显示器与主机同时上电/在开机瞬间才给显示器上电（显示器待机→开机比 GPU 探测慢，HPD 已起但 AUX 未就绪）。

### Round 56 — 12-31 13:02:35 冷启动（进桌面后才插 DP）：成功；「同时上电」复现思路作废

- 实测：boot 13:02:35；内屏 SHP1574 LastArrivalDate 13:02:45；外屏 HKM2800 LastArrivalDate 13:03:28（用户进桌面一会儿后才插 DP，无 surprise-removal 记录，干净到达）；boot-history 13:03:41（uptime=66s）：current=3840x2160@152/32bpp，152=YES，drv=5156…，gateA=0 gateB=0 nmRev=0 nmOff=0。插上 DP 后约 13s 内即出 152。
- v18abnm 装机后（12-29 21:20 起）不同 boot 共 6 次：12-29 23:40:56、12-30 03:57:57、12-30 12:14:54、12-30 16:23:00（boot-history 有两条记录：16:24:05 uptime=65s 与 22:26:45 uptime=21825s 同属这次 boot）、12-30 23:54:06、12-31 13:02:35。全部 152=YES，四值全 0。
- 用户指出（推演采纳）：本机独显直连 + 不开 CSM，外接显示器要等进了系统加载 nvlddmkm 后才开始输出信号；开机时显示器早已上电就绪，所以「显示器与主机同时上电」并不能制造 12-28 那种 AUX 未就绪竞态 → 该复现思路作废。
- 新增认识：进桌面后热插 DP（13:02:35 boot → 13:03:28 插入 → 成功）与待机→开机重枚举（12-30 23:54）都走正常路径（四值 0）；说明这两类场景下 notifyLongPulse 第一次读 DPCD 就成功（isAtLeastVersion(1,0) 真、isDpcdOffline 假）。12-28 类失败更可能只在「nvlddmkm 初次探测外屏的那一刻 sink 的 DPCD/AUX 还没就绪」时发生，属低概率竞态（v17 观测 1/10，v18abnm 迄今 0/6 失败）。
- 计数覆盖范围提醒：NmRev 只记 0x14003f70d（notifyLongPulseInternal 第一次 getRevisionMajor 检查）；NmOff 只记 0x140031513 的 assessLink 门。getRevisionMajor 其它 19 处直调点与其它 isDpcdOffline 调用点未覆盖。
- 下一步：继续等自然失败样本（v18abnm 现役，失败即读四值可定门）；或试「外屏保持待机/关闭状态下冷启动，先不碰它、桌面起来后先读四值与 force-mode 列表，再开显示器」的样本。






