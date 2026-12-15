# Reverse engineering notes

Driver: `nvlddmkm.sys` build `32.0.16.1088` (GeForce 610.88 branch)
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
