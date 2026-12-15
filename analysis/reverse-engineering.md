# Reverse engineering notes

Driver: `nvlddmkm.sys` build `32.0.16.1088` (GeForce 580.88 branch)
Size: 120,332,520 bytes — MD5 `412cb552e064341dc5f43b2772563b89`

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

## Exhaustive check: DPCD 0x160 (DSC_ENABLE)

A full-binary scan for every instruction that loads the constant `0x160` into a
register (`B8/B9/BA/BE/BF 60 01 00 00`) found exactly **one** site that performs a
write to `DPCD 0x160`:

```
0x565FD   mov edx, 0x160            ; DSC_ENABLE
0x56609   call [vtable+0x1b0]       ; AUX write
0x5660F   test eax, eax
0x56611   je  0x566A4               ; success
0x56617   ... log ...
0x56675   xor al, al                ; failure -> return false
```

The other hit at `0x51E81` is `getDscEnable` — a **read**, not a write:

```
0x51E81   mov edx, 0x160
0x51E8D   call [vtable+0x1b0]       ; AUX read
0x51E93   test eax, eax
0x51E95   je  0x51EE3               ; success -> al = value & 1
```

`setDscEnable` (`0x564f0`) has exactly two direct callers, both inside
`setDeviceDscState` (`0x44fb0`):

```
0x44FFF   call setDscEnable(1)      ; enable path - only taken when r8b != 0
0x4515D   call setDscEnable(0)      ; disable path
```

All four direct call sites of `setDeviceDscState` pass `xor r8d, r8d`, i.e. the
disable path. The enable path has no discoverable caller: it is absent from every
`.rdata`/`.data` function-pointer table (searched for both 8-byte VA and 4-byte RVA
forms), which means it is either dead code in this build or reached through a
runtime-constructed dispatch structure that static analysis cannot resolve.

## Why no retry can be injected

`setDscEnable` frame: `sub rsp, 0xD0`, SEH cookie at `[rbp+0x2F]`, and the entire
tail of the function (`0x566BF`–`0x568AD`) is version-string formatting
(divide-by-10 via `0xCCCCCCCD` at `0x5670C`, `0x56722`, `0x567BC`, `0x567D2`).
There is no code cave, no unused branch, and no room to add a loop without
displacing existing code or corrupting the exception unwind data.

`setDeviceDscState` receives `al = 0` from `setDscEnable` at `0x45004`, calls
`0x140071B30` (a logging/assert helper that is a no-op in release builds), then
returns false at `0x4500D`. No retry path exists above it either.

## Conclusion

The remaining cold-boot failure rate (~25% in v2 samples) is an AUX transaction
failure: the sink does not acknowledge the `DPCD 0x160` write while it is still
powering up or before link training settles. This is a hardware timing condition.
The driver reports it faithfully and gives up. There is no software branch to patch.

## Follow-up: occasional flicker (screen blanks < 1 s)

This is a separate symptom from the cold-boot handshake failure. Investigation log:

| Candidate path | Function / range | Finding |
|---|---|---|
| HPD short-pulse handler | `ConnectorImpl::notifyShortPulse` `0x40FFC–0x419E2` | The only "re-analyse link" branch (`0x4122B`) is gated on `"Change in downstream sink count"` — MST/multi-sink only. A single-sink SST setup should not reach it. |
| Post-LT adjustment | `postLTAdjustment` `0x42900–0x42EF4` | Called only from the inline block at `0x45F65`, guarded by a status flag; not periodic. |
| FEC error count query | `_QueryFecErrorCount` `0x513B1` | Pure logging wrapper — prints `"Error querying FEC error count!"` and returns error code 2. No threshold logic. |
| FEC transaction | `fecTransaction` `0x50F23` | Fills buffers with `0xBADF` sentinel values — error-injection / test path, not a periodic check. |

No periodic "link health poll" or "FEC error counter threshold" branch was found. The remaining plausible mechanism is the sink itself signalling an error (HPD short pulse or FEC/CRC error reported over AUX) in response to genuine bit errors at 4K152 12 bpc, where DSC compression is ~2.2:1 and the DP 1.4 HBR3 payload margin is thin.

**Conclusion:** unlike the cold-boot issue, the flicker has no identifiable software branch to NOP. It is either a genuine signal-integrity problem (cable / connector / DSC margin) or an NVIDIA driver regression in the 580.xx–621.xx branches that NVIDIA has not fixed. Recommended mitigations: certified short DP cable, lower refresh rate, or a driver version that happens to show less flicker (no version is known to be immune to the cold-boot bug).

## 577.00 build (32.0.15.7700) — function map

Binary: 111,672,040 bytes, MD5 `09697fb0771782e7eab71a05c460dc0a`
`.text`: VA `0x1000`, raw `0x800`

The 577 build differs substantially from 580.88 in vtable offsets and control flow.
`DisplayPort::ConnectorImpl::trainLinkOptimized` lives at **`[0x424A1, 0x43A01)`**
(size 0x1560, vs 0x15C8 in 580.88).

### Skip block

```
0x430A9  call 0x1400D6E20        ; log helper
0x430AE  lea rax, [rip+0xDE0E13]
0x430B5  mov [r14+0x40], rax
0x430B9  mov [r14+0x48], rax
0x430BD  mov [r14+0x80], rax
0x430C4  mov al, 1               ; report success
0x430C6  jmp 0x1400439F9         ; to epilogue
```

Same shape as 580.88's `0x4729D (mov al,1) / 0x472B5 (jmp 0x47861)`.

### Two entries into the skip block

```
0x43022  test r13b, r13b
0x43025  jne  0x4308E            ; entry 1  (bytes 75 67)
...
0x4303B  test al, al
0x4303D  jne  0x4308E            ; entry 2  (bytes 75 4F)
```

These are the two RVA/file-offset pairs in the 577 v1 patch set:
`0x43025` (`0x42825`) and `0x4303D` (`0x4283D`).

### vtable offsets used inside trainLinkOptimized (577)

`0x10`, `0x90`, `0x168`, `0x278`, `0x288`, `0x338`, `0x3C8`, `0x3D8`, `0x400`, `0x440`

48 indirect calls in total. `0x3C8` appears 15 times, `0x3D8` 4 times. **`0x3F0` — the
580.88 `enableFlush` slot — does not exist in this build.** Its functional equivalent has
not yet been identified; the 580.88 v3 patch (`0x46F0E`) therefore has no direct 577
counterpart.

### Status

- 577.00 reproduces the same cold-boot DSC failure. One boot of 577.00 stock showed
  152 Hz; that is a single sample and says nothing about the next boot.
- The v1 patch set exists for 577.00 but has only one cold-boot sample so far.
- v2/v3-equivalent sites for 577 remain unmapped; they matter only if repeated testing
  shows v1 is insufficient.

## Why G-Sync fixes the DSC handshake — VRR retry chain

Static patching of `trainLinkOptimized` (580.88) and its 577 counterpart never
reproduced a working 152 Hz. The reason is that the missing retry does not live in
the training function at all — it lives in the VRR (G-Sync) layer above it.

577 string evidence:

```
DisplayPort::VrrEnablement::start: **** VRR Enablement Started ****
DisplayPort::VrrEnablement::vrrEnableMonitor: ** VRR_MON_ENABLE starts **
DisplayPort::VrrEnablement::vrrEnableMonitor: ** VRR_MON_ENABLE ends **
DisplayPort::VrrEnablement::vrrEnableDriver: ** VRR_DRV_ENABLE starts **
DisplayPort::VrrEnablement::vrrEnableDriver: ** VRR_DRV_ENABLE ends **
DisplayPort::ConnectorImpl::notifyShortPulse: DP> VRR enablement state is not synced. Re-enable it.
DisplayPort::ConnectorImpl::notifyShortPulse: DP> VRR enablement failed on multiple retries.
DisplayPort::ConnectorImpl::notifyLongPulseInternal: DP> Re-enabling previously enabled zombie VRR monitor
```

Behaviour:

- VRR enablement is re-checked on HPD short pulses; if the state is not synced the
  driver re-enables VRR.
- Long pulses can re-enable a "zombie" VRR monitor (previously enabled but no longer
  active).
- Each re-enable re-runs link configuration, which includes the DSC handshake.

Result on the test machine: stock 577.00 with G-Sync off = black at 152 Hz; G-Sync on
= 152 Hz works, no patch, no testsigning.

This is consistent with the earlier finding that `trainLinkOptimized` and
`EvoMainLink2x::train` have no retry loop and no code cave to inject one — the only
retry mechanism in the driver is the VRR path.

Full notes: [`docs/G-SYNC.md`](docs/G-SYNC.md).

## The working fix: code cave with delayed retry (v10)

### Why the earlier patch line failed

Every earlier attempt either modified existing branches (v1–v8) or injected a
**single, immediate** retry (v9). Two facts were established the hard way:

| Attempt | Outcome | Lesson |
|---|---|---|
| v7 / v8 — raise VRR retry count, ignore VRR error codes | DSC mode enumeration collapsed (only 50/59/60 left) | Forcing success on a link that is not ready is worse than failing |
| v9 — one retry, no delay | 152 Hz appeared but only after many manual switches | One retry is not enough, and back-to-back AUX writes arrive before the sink is ready |

### What v10 does

`setDscEnable` (`0x4F810`) is called from two places in `setDeviceDscState`
(`0x411FF`, `0x4135D`). Both check the return value and, on failure, take the
original abort path. The injection redirects the **first** failure handler into a
49-byte stub placed in unused `int3` padding:

```
0x140CEEF83  push rdi
0x140CEEF84  mov  edi, 8                 ; 8 attempts
0x140CEEF89  mov  ecx, 1000              ; 1000 us = 1 ms
0x140CEEF8E  call [0x140E03008]          ; KeStallExecutionProcessor
0x140CEEF94  mov  rcx, rsi               ; restore device pointer
0x140CEEF97  mov  dl, 1                  ; enable
0x140CEEF99  call 0x14004F810            ; setDscEnable
0x140CEEF9E  test al, al
0x140CEEFA0  jne  0x140CEEFAE            ; success
0x140CEEFA2  dec  edi
0x140CEEFA4  jne  0x140CEEF89            ; retry loop
0x140CEEFA6  xor  al, al
0x140CEEFA8  pop  rdi
0x140CEEFA9  jmp  0x14004140F            ; original failure path
0x140CEEFAE  pop  rdi
0x140CEEFAF  jmp  0x140041214            ; original success path
```

Call-site change (`0x41208`): `call 0x140069F70` → `jmp 0x140CEEF83`.
The `jne` at `0x41206` is left intact, so a first-attempt success never enters the cave.

### Why the delay matters

`KeStallExecutionProcessor` is a HAL routine that busy-waits at any IRQL, so it is safe
here. 1 ms between AUX writes gives the sink time to settle after a failed
`DPCD 0x160` transaction. Without it, all retries land in the same failing window.

### Constraints

- The cave must fit in the `int3` padding. Available runs in this build:
  `0x140CEEDCE` (50 B), `0x140CEEF07` (57 B), `0x140CEEF83` (61 B), `0x140CEEFE6` (26 B).
  v10 uses 49 of the 61 bytes at `0x140CEEF83`.
- `rdi` is pushed/popped; `rsi` is the device pointer and is restored before each call.
- The file is self-signed → `testsigning` is required (Test Mode watermark).

## Correction: the cold-boot gate is getDSCSupport, not setDscEnable

v10 (code cave, 8x delayed retry of `setDscEnable`) was tested on a cold boot and
**failed**: 152 Hz was not enumerated at all — only `50, 59, 60` were offered. It also
introduced flicker on the normal path. Reverted.

The reason is that the cold-boot failure happens **earlier** in the chain:

```
getDSCSupport (0x4AF40..)
  0x4AE35  call 0x14005B820        ; AUX read of DSC capabilities
  ...
  0x4AE7A  mov eax, 0x40000001     ; "DSC not supported" status
  0x4AE7F  jmp 0x14004AF21         ; return it
```

When the AUX capability read fails, the driver concludes the sink has no DSC and simply
never offers the high-refresh modes. `setDscEnable` is never reached, so a retry there
cannot help on a cold boot.

Correct target for a future patch: the AUX read at `0x4AE35` (and its sibling at
`0x4BF41`), retried with a delay — the same shape as the v10 cave but placed on the
capability probe instead of the enable write. Cave space available:
`0x140CEEDCE` (50 B), `0x140CEEF07` (57 B), `0x140CEEFE6` (26 B).

Open question that still needs kernel debugging: *why* the AUX read fails on a cold
boot. Without that answer, retrying the probe is a guess, and v7/v8 already showed that
guessing with retries can make things worse.
