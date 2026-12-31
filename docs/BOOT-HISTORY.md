# Boot history (2026-12-18 → 2026-12-21)

Boot events from the Windows System log (`Microsoft-Windows-Kernel-General`, id 12).
"152" = whether `3840x2160 Hz options` contained 100/120/152 after the boot (from
`tools/force-mode.ps1 -List`). Driver = the `nvlddmkm.sys` in effect for that boot.

| Boot (local) | Driver | 152 in mode list | Notes |
|---|---|---|---|
| 12-18 00:44:14 | v6 | no | cold boot after v6 was applied; modes 50/59/60 |
| 12-18 01:38:39 | stock 610.88 | yes | after v6 rollback; measured at 02:08 |
| 12-18 02:21:18 | v7 | yes | first boot after v7 applied |
| 12-18 02:42:46 | v7 | no | second boot on v7 — the "1 / 2" |
| 12-18 02:55:50 | v8 | yes | applied 02:54; GPU disable/enable had also made 152 appear |
| 12-18 02:57:20 | v8 | yes | |
| 12-18 12:49:06 | v8 | no | after an overnight power-off (cold boot, not a restart) |
| 12-18 13:45:09 | v9 | yes | applied 13:05; after a shutdown |
| 12-18 14:34:34 | v9 | yes | after a Start-menu restart at 14:21 (13 min gap) |
| 12-18 17:21:41 | v9 | yes | shutdown.exe at 17:14 → power on |
| 12-19 09:23:38 | v9 | yes | Explorer restart 09:19 |
| 12-19 12:23:59 | v9 | yes | after power-off 09:58 → power on |
| 12-19 13:22:29 | v9 | yes | Explorer restart 13:16 |
| 12-19 16:21:34 | v9 | yes | 152 in list and current=152 at 16:22:49 — but the **external screen was black** until Win+P was cycled several times |

Counts:

| Version | Boots with 152 |
|---|---|
| v7 | 1 / 2 |
| v8 | 2 / 3 |
| v9 | 7 / 9 — mode list only; see the 12-19 16:21:34 black-screen note and the 23:08:12 failure below |

Why the 12:49 (v8) boot failed: v8's forced capability byte only ran when the DPCD 0x60
AUX read succeeded (`0x519c3` on the success path). After the overnight power-off the
AUX read failed while the monitor was still waking, the `jne 0x519e7` jumped to the
failure path and the override never ran — v9 NOPs that branch (`0x1400519c1`).

## 2026-12-19 16:21:34 — black screen after boot (new failure mode)

- boot 16:21:34 (Explorer restart at 16:19:53); at 16:22:49 `boot-history.log` says
  `current=3840x2160@152/32bpp | 4K=[50,59,60,100,120,152] | 152=YES | drv=F09BFB16…`.
- User: the **external screen was black**; pressing **Win+P** (projection mode) several
  times made it light. After that, 152 Hz works normally (current=152).
- No nvlddmkm event, no DxgKrnl operational event in that window.
- Reading: with v9 forcing the DSC capability, the 152 mode is offered and *set*, but the
  first mode set at boot can leave the sink dark. Candidate mechanism: the DSC enable
  write (DPCD 0x160 in `setDscEnable`, `0x1400564f0`) fails because the sink is not ready
  yet. `setDeviceDscState` callers treat a false return as non-fatal — after the call they
  only `call 0x140071b30` and continue (`0x14003de1a`, `0x14003ea6e`, `0x14004c41a`,
  `0x14004cf3e`).
- (At the time this looked like the second half of the problem; the 23:08:12 boot later showed the
  mode-list gate was not fixed either — v9 is 7/9.)

## 2026-12-19 17:02 — v10 applied

- v10 = v9 + three in-place retry stubs in `setDscEnable` (DPCD 0x160 read + two writes,
  8 tries × 1 ms) — see README "v10" section.
- After `pnputil /disable-device` + `/enable-device` the mode list showed 152 again
  (378 modes, 4K modes 6) with driver MD5 `DE4F9401…`.
- No boot sample yet — next cold boot will tell whether the black-screen mode is gone.

## 2026-12-19 17:09 — v10 replaced by v11 (counter bug)

- v10 applied 17:02; disassembly review found the counter never decremented
  (`cmp eax,0x5A5A5A5A; jne init` with no sentinel write) → infinite 1 ms retry loop on
  persistent AUX failure. No boot happened with v10.
- v11 = same three stub sites, bounded counter (`cmp eax,8; ja init; dec eax; jz giveup`),
  8 tries × 1 ms. Signed MD5 `9E65B787…`, applied 17:09; mode list 378 / 152 OK.
- No boot sample yet.

## 2026-12-19 17:19 — v11 replaced by v12 (40×5 ms window)

- v11 verified by unicorn emulation (8 retries then giveup) — no boot sample yet.
- v12 widens the window to 40 tries × 5 ms = up to 200 ms per AUX op, for a cold monitor
  that takes longer than 8 ms to answer. Signed MD5 `57345727…`, applied 17:19; mode list
  378 / 152 OK. No boot sample yet.

## 2026-12-19 18:38:51 — v12 cold boot FAILED (152 gone), occasional artifacts; reverted to v9

- boot 18:38:51, record at 18:39:57: `current=3840x2160@60/32bpp | 4K=[50,59,60] | 152=NO | drv=57345727` (v12) — the mode list lost 152 again (the pre-v9 failure mode).
- Also seen: two active displays (DISPLAY3/4) because the user plugged an HDMI cable into another port of the same monitor. DISPLAY3 (DP) showed 4K=[50,59,60], DISPLAY4 (HDMI) 4K=12 modes up to 120 (no 152).
- User reported occasional screen corruption (花屏) and asked for a revert.
- 18:45: device re-enable with signed v9 (F09BFB16) → 378 modes, 4K=[50,59,60,100,120,152], current=152.
- Conclusion: the v10-v12 retry stubs did NOT help (v12 0/1); reverted to v9. (Whether v12 caused the loss
  or it was the same intermittent as v9's 23:08:12 failure is not settled.)

### 18:46 — HDMI unplugged + monitor power cycle (same boot 18:38:51, v9 after revert)

- User unplugged the HDMI cable and restarted the monitor.
- `force-mode -List`: 1 active display (DISPLAY7), current=3840x2160@152, total modes=378, 4K=[50,59,60,100,120,152].
- Note: the 18:39:57 "152=NO" record was taken while the monitor had a second HDMI connection active; the
  HDMI input disappeared from the topology after unplug. So the 152 loss might have been caused by the
  dual-input (DP+HDMI) state rather than v12 alone — recorded as inconclusive.

### Postscript — attribution for the 18:38:51 花屏/丢 152

Three things changed between the failure and the recovery:
1. driver v12 -> v9 (18:45, device re-enable, no reboot)
2. HDMI cable unplugged (18:46)
3. monitor power-cycled (18:46)

Cannot attribute. Note the 18:39:57 record (152=NO) was taken with HDMI attached
(DP + HDMI both on the same monitor); the pre-v9 failure mode may have been triggered by
that dual-input state rather than by v12's retry stubs. User confirmed no artifacts after
the revert + HDMI unplug + monitor restart.
To isolate: (a) on v9, plug HDMI back -> see if 152 disappears / artifacts return;
(b) with HDMI unplugged, reinstall v12 and cold boot once.

### 18:50 — HDMI plugged back in with v9: DP 152 still present → HDMI dual-input ruled out

- v9 + HDMI reconnected: DISPLAY7 (DP) 378 modes, 4K=[50,59,60,100,120,152], current=152;
  DISPLAY8 (HDMI) 4K up to 120. No artifacts so far (user report).
- So the HDMI dual-input state did not by itself lose 152. Attribution of the 18:38:51 loss is
  NOT settled: v9 failed the same way at 23:08:12, so v12's retry stubs may not be the cause.

## 2026-12-19 19:48 — v13 candidate applied (user approved one cold-boot test)

- v13 = v9 + retry on the 16-byte DSC caps read failure (0x140055eef, 20×10ms). Signed MD5 11195906….
- Applied via disable/enable device: 152 list present (DISPLAY11 378 modes; HDMI DISPLAY12 60).
- Waiting for the user's cold boot: pass -> keep; fail/regress -> revert to v9 (apply-revert-v9.ps1).

## 2026-12-19 21:16:43 — v13 cold boot FAILED (152 gone), reverted to v9

- boot 21:16:43, record 21:17:50: `current=3840x2160@60/32bpp | 4K=[50,59,60] | 152=NO | drv=11195906…` (v13) — same as v12's failure: the mode list lost 152 again.
- 21:18: device re-enable with signed v9 (F09BFB16) -> 378 modes, 4K=[50,59,60,100,120,152], current=152.
- v13 (16-byte caps read retry, 20×10ms) did not fix it; together with v12 this is the second retry-patch failure.
- Conclusion: retry-in-failure-block approach failed again; back to v9. No more driver changes without a user-approved plan.

## 2026-12-19 21:24–21:32 — v14 candidate (stall-free retry): 黑屏卡死 → 强制重启 → 回退 v9

- 21:24 左右应用 v14（= v9 + 16 字节 caps 读的「无 stall」4 次重试，DBA96CA2…）。
- **21:25:10 nvlddmkm id=14 (Error)**：用户报「直接黑屏卡死」→ 强制重启。
- 21:28:24 强制重启；21:29:34 boot record：`current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=DBA96CA2`（重启后 v14 这一次 boot 是 152）。
- 21:32 回退 v9（F09BFB16）→ 152 正常。
- 结论：v14 在应用（disable/enable）时引起硬死机（与 v3 同级的 nvlddmkm id=14 签名）→ 这条「失败块重试」线彻底放弃。当前 v9。

## 2026-12-19 23:08:12 — v9 cold boot FAILED too (152 gone) → v9 7/8

- boot 23:08:12, record 23:09:19: `current=3840x2160@60 | 4K=[50,59,60] | 152=NO | drv=F09BFB16` (v9).
- **v9 7/8 (87.5%)** — the 6/6 streak was luck; v9 is not a 100% fix.
- Tried to restore: pnputil GPU disable/enable 23:11 → still 60; monitor PnP soft-replug 23:11:59 → still 60;
  user did Win+P (~23:12) — force-mode -List still shows 3840x2160@60, 375 modes, 4K [50,59,60].
- Implication: all previous "v9 = fixed" conclusions are invalid; v12–v14 failures may equally be this
  same intermittent rather than caused by the patches.
- 23:14 显示器断电重启 → 恢复：DISPLAY6 current=3840x2160@152，378 modes，4K=[50,59,60,100,120,152]。

## 2026-12-19 23:44–23:50 — 事故：testsigning 掉了 → v9 驱动被拒 (0xC0000428)，已恢复原版驱动

- 23:44:17 启动后，NVIDIA 设备 CM_PROB_UNSIGNED_DRIVER (code 52)；Kernel-PnP 219: "\Driver\nvlddmkm failed to load ... Status: 0xC0000428" (STATUS_INVALID_IMAGE_HASH) —— BCD 里 testsigning 项消失（off）。
- 处理：bcdedit /set testsigning on（已设，Yes，下次启动生效）；
  把 DriverStore 的 nvlddmkm.sys 换回原版 610.88（MD5 412CB552…，signtool verify OK）并 disable/enable GPU →
  Device Status OK；显示恢复 3840x2160@60、375 modes（原版驱动，无 152，属正常）。
- 当前：原版驱动状态正常，testsigning=Yes（待下次重启生效）。
- 追查 testsigning 为何消失：Setup/servicing 日志 23:40–23:45 无更新记录；Service Control Manager 23:44:30 有 "luafv ... This driver has been blocked from loading"；无明确来源。已重新设 testsigning=Yes（bcdedit 确认）。

## 2026-12-21 17:42–17:44 — v15 candidate (v9 + HBR2 cap): 装完显示掉到 2560x1440@60、4K 模式全没 → 立刻回退原版

- 17:42 应用 v15（5E63CCF3…）= v9 + 4 处 HBR2 cap 编辑（两段 rate-list funclet 的 0x32a 插入用
  cmp 0x7fffffff 跳过；assessLink 0x140031f19 与 0x14002d9be 的 0x1e→0x32a 改成 →0x21c）。
- disable/enable 后：`DISPLAY6 current=3840x2160@60 | total modes=270 | 4K modes=0`，
  Win32_VideoController 显示 2560x1440@60 —— 模式表从 378 掉到 270，4K 模式消失。
- 17:44 立刻回退原版 610.88（412CB552…）→ `DISPLAY11 current=3840x2160@152 | 378 modes | 4K 6 options`，
  WMI 显示 3840x2160@152。恢复。
- 备注：17:27:45 那次启动（原版 412CB552）记录是 `152=YES、4K=[50,59,60,100,120,152]`（stock 1/1）——
  说明显示器"热"的时候原版也能列 152。
- 结论：这组 HBR2 cap 改法过头，把模式枚举弄坏了；v15 作废。

## 2026-12-21 18:00–18:06 — v15 isolation tests: no subset reproduces the 270-mode break; v15 re-applied

- 18:00 v15a (v9+P1+P2), 18:01 v15b (v9+P3), 18:01 v15c (v9+P4), 18:02 v15d (P12+P3), 18:02 v15e (P12+P4),
  18:02 v15f (P3+P4) — every one applied cleanly: 378 modes / 4K 6 / 152.
- 18:05 full v15 re-applied (5E63CCF3) → 378 modes / 4K 6 / 152 — the 17:43 270-mode break did NOT reproduce.
- Status: v15 installed again for the cold-boot test.

## 2026-12-22 03:12:13 — v15 cold boot FAILED: 270 modes, no 4K (no 3840x2160 at all) → reverted to stock

- boot 03:12:13 (v15 5E63CCF3…), record 03:13:25: `current=3840x2160@60/32bpp | total modes=270 | 4K modes=0 | 152=NO`.
- This is the SAME state seen at v15's first apply (17:42 on 12-21): 270 modes, 4K list empty, display 60.
  So the 17:42 break was not a transient — the HBR2 cap makes a cold-boot enumeration drop all 4K modes.
- 03:14 revert to stock 610.88 (412CB552…) via device disable/enable -> `DISPLAY6 current=3840x2160@152 | 378 modes | 4K 6 options`; recovered.
- v15 = 1/2 (the 18:05 in-place apply was OK; the first cold boot failed). v15 discarded.

## 2026-12-22 15:01:22 — stock 610.88 cold boot loses 152 too (stock 1/2) → re-enable restores

- boot 15:01:22 on stock 412CB552 (after the 03:14 revert): record 15:02:33 `current=3840x2160@60 | 4K=[50,59,60] | 152=NO`.
- 15:14 device disable/enable (same stock file) -> `DISPLAY6 current=3840x2160@152 | 378 modes | 4K 6` (restored).
- Stock sample now 1/2 — the original cold-boot failure is also just intermittent on stock.

## 2026-12-22 15:15 — v9 reinstalled at user request ("在v9基础上继续研究")

- After the 15:01 stock fail + 15:14 re-enable (152 back), applied v9 (F09BFB16…) via D path.
- After disable/enable: `total modes=279 | 4K modes=3 | Hz 50,59,60` — 152 did NOT come back on this cycle
  (two attempts + monitor PnP soft-replug). State is a degraded enum, not the usual 378/6.
- v9 is in place (md5 F09BFB16…) — a cold boot is needed to see if v9's 7/9 behaviour returns 152.

## 2026-12-22 15:15–15:31 — after v9 re-install: external screen black, Win+P several times lit it, 279-mode list persists

- After the 15:15 v9 re-install + dis/enable the list was 279 modes/4K3; external screen was black; the user pressed Win+P several times -> lit.
- 15:31 state: 2 displays — DISPLAY16 internal 2560x1440@165, DISPLAY17 external 3840x2160@60, 279 modes, 4K3, 152=NO.
- Same "black until Win+P" pattern as the 12-19 16:21:34 boot (v9 known symptom). 152 still not in the list in this state.

## 2026-12-22 15:32–15:33 — monitor power cycle restored 152 (v9); v16 candidate installed

- 15:32 after monitor power cycle: DISPLAY17 external 3840x2160@152 / 378 modes / 4K 6 (internal DISPLAY16 2560x1440@165 also on after Win+P).
- 15:33 installed v16 (signed 9F7B1DA6… = v9 + ONLY assessLink 0x140031f19 0x1e→0x21c; same bytes as v15b)
  -> after disable/enable: 378 modes / 4K 6 / 152 YES (DISPLAY26). Awaiting cold boot.

## 2026-12-22 16:35:34 — 不是 v16 的失败：testsigning 又掉了 (0xC0000428)，驱动没加载

- boot 16:34:27; Kernel-PnP 219 at 16:34:35: `\Driver\nvlddmkm failed to load ... Status: 0xC0000428`;
  record 16:35:34 `current=2560x1440@64 | 4K=[n/a] | 152=NO | drv=9F7B1DA6` — driver never loaded (only internal panel).
- Same testsigning-missing incident as 12-19 23:44. testsigning is Yes again now.
- (18:58 boot that follows: see next)

## 2026-12-22 18:58:28 — v16 cold boot SUCCESS (first valid sample): 152, 378 modes, screen normal

- boot 18:58:28; record 18:59:36: `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=9F7B1DA6` (v16).
- user: "这次启动正常". v16 = 1/1 valid cold boot so far (16:35 boot invalid: driver not loaded).

## 2026-12-22 19:45 – 2026-12-23 01:01 — v16: three more cold boots OK

- 19:45:35 YES (152, 378), 00:25:19 YES, 01:01:56 YES — records all `current=3840x2160@152 | 4K=[50,59,60,100,120,152]`.
- (User did not report anything special for these.)

## 2026-12-23 02:21:28 — v16 cold boot lost the external display at boot; monitor power cycle restored 152

- boot 02:21:28; record 02:22:40: `current=2560x1440@165 | 4K=[n/a] | 152=NO | drv=9F7B1DA6` — only the internal panel was active
  (external not enumerated). User: 刚开机 60, 重开显示器才 152.
- 02:24:40 after monitor power cycle: `DISPLAY1 current=3840x2160@152 | 378 modes | 4K 6` — restored.
- v16 tally: valid boots 4 YES / 1 NO (18:59, 19:45, 00:25, 01:01 YES; 02:22 NO); the 16:35 record is invalid
  (testsigning off, driver not loaded). Not 100% — same class of failure as v9's 23:08:12.

## 2026-12-23 13:47:34 — v16 cold boot OK again (152)

- record: `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=9F7B1DA6` (uptime value negative: system clock was re-synced after boot).
- user: 这次开机没丢.
- v16 valid tally: 5 YES / 1 NO (18:59, 19:45, 00:25, 01:01, 13:47 YES; 02:22 NO). 16:35 invalid (testsigning off). = 83%.

## 2026-12-23 14:03 — v17 installed: v16 + assessLink extra-retry code cave (macOS PR804 port)

- v17 = v16 + cave at 0x14003171c (loop exit) -> cave1 0x140cf3503 / cave2 0x140cf3487 (the two old CC runs).
- Cave: if r13d (reassess loop counter) is 4..7 -> timer->sleep(150) (0x1400705b0, rcx=[rbx+0xa8], edx=150) then re-enter the loop at 0x1400313a0
  with r13d unchanged -> 4 extra attempts; otherwise reload r11/rdi/r14/r15/r12 from the frame and continue at 0x140031741.
- After install (disable/enable): 378 modes / 4K 6 / 152 OK. Awaiting cold boot.

## 2026-12-24 17:48:33 — v17 cold boot OK (first valid sample): 152, 378 modes

- boot 17:48:33; record 17:49:43: `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=73C3DF5C` (v17).
- user: 这次开机152还在. v17 valid tally: 1 YES / 0 NO. More boots needed.

## 2026-12-25 13:59:36 — v17 cold boot OK (2nd sample): 152, 378 modes

- boot 13:59:36; record 14:00:52: `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=73C3DF5C` (v17).
- user: 这次开机152也还在. v17 valid tally: 2 YES / 0 NO.

## 2026-12-27 01:09:07 — v17 cold boot OK (3rd sample): 152, 378 modes

- boot 01:09:07; record 01:10:19: `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=73C3DF5C` (v17).
- user: 这次152也在. v17 valid tally: 3 YES / 0 NO.

## 2026-12-27 17:23 / 17:39 — v17 two more cold boots OK (samples 4 & 5): 152, 378 modes

- record 17:25:57 (uptime=166s, boot ~17:23:11): `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=73C3DF5C`.
- boot 17:39:41; record 17:40:45: `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=73C3DF5C`.
- user: 这次也过了. v17 valid tally: 5 YES / 0 NO (12-24 17:49:43, 12-25 14:00:52, 12-27 01:10:19, 17:25:57, 17:40:45).

## 2026-12-27 21:34 / 23:41 — v17 two more restarts OK (samples 6 & 7): 152, 378 modes

- record 21:34:07 (uptime=76s): `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=73C3DF5C`.
- record 23:41:51 (uptime=68s; boot 23:40:43): same.
- user: 这几个小时内又重启了两次，还在. v17 valid tally: 7 YES / 0 NO.

## 2026-12-27 23:58:04 — v17 cold boot OK (8th sample, auto record)

- record 23:58:04 (uptime=65s): `current=3840x2160@152 | 4K=[50,59,60,100,120,152] | 152=YES | drv=73C3DF5C`.
- v17 valid tally: 8 YES / 0 NO.

## 2026-12-28 19:56:29 — v17 cold boot FAILED: screen dark until monitor power cycle (first v17 failure)

- boot 19:56:29; user: 这次冷启动重开显示器屏幕才亮（补充：黑的时候是**外屏完全无信号**）。(No boot-history record: the nv-dsc-boot-record task was found DISABLED, last run 12-27 23:57:16 — re-enabled 20:02.)
- After monitor power cycle: `DISPLAY1 current=3840x2160@152 | 378 modes | 4K 6` (20:01:18).
- v17 valid tally now **8 YES / 1 NO** (first failure). Same class as v9's 16:21:34 black-screen-until-Win+P / v16's 02:22.
- PnP (12-28): 19:57:11.767 Kernel-PnP/Device Management 1010 `DISPLAY\HKM2800\...UID4352` surprise removed (reported missing on the bus); DEVPKEY LastArrivalDate 19:57:12 -> user monitor power-cycle at ~19:57:11. No Configuration-Change-Monitor event during 19:56:29-19:57:11 (good 12-27 23:41:09 has one) -> external display never configured at boot. v16 02:22 had 16 HKM2800 removals 02:22:13-02:23:38 (~4s cadence).

## 2026-12-29 — v18log 诊断版 4 次冷启动全成功（gateA=0 gateB=0）

- 00:06:00 / 00:33:00 / 03:07:29 / 21:07:18 四条记录：152=YES，drv=C07DB3C7…，gateA=0 gateB=0。
- 成功路径不走两道短路门，gate=0 属预期；v18log 4/4 成功。v17 有效计数（含 12-28 22:40 成功）9 YES / 1 NO。
- 仍无失败样本：v17 的 1/10 失败率下 4 连成功概率 0.9^4≈66%（不奇怪），但被动等不可靠。

## 2026-12-29 21:20 — 用户授权 v18-AB+NM（两门都覆盖+近失计数）已装机

- 610.v18abnm.sys md5 515674909E7AB612097F6FF796FF0FC0（signed valid），设备 Status OK；registry GateA/GateB/NmRev/NmOff=0。
- 说明见 analysis/v18abnm-diagnostic.md；等下一次冷启动读 gateA/gateB/nmRev/nmOff。

## 2026-12-29 23:40:56 — v18-AB+NM 装机后首次冷启动：成功，四值全 0

- boot-history 23:42:07（uptime=71s）：current=3840x2160@152/32bpp | 4K=[50,59,60,100,120,152] | 152=YES | drv=515674909E7AB612097F6FF796FF0FC0 | gateA=0 gateB=0 nmRev=0 nmOff=0。
- 判读：本次成功 boot 未走两道早退门，getRevisionMajor 无返回 0、isDpcdOffline 无返回 true 的检查点。仍无失败样本，两门谁是真凶未定。

## 2026-12-30 23:54:06 — v18-AB+NM 冷启动（用户先关外屏电源）：仍成功，四值全 0

- boot-history 23:55:09（uptime=63s）：current=3840x2160@152/32bpp | 4K=[50,59,60,100,120,152] | 152=YES | drv=515674909E7AB612097F6FF796FF0FC0 | gateA=0 gateB=0 nmRev=0 nmOff=0。
- 外屏 HKM2800 Present/OK，LastArrivalDate 23:54:49；内屏 SHP1574 23:54:15；Kernel-PnP 1010 在 23:54:49.044 把 HKM2800 surprise removed，同秒重新到达（audio 端点同时移除后重新枚举）。
- 判读：外屏被识别；23:54:49 有一次掉线+重连（像开机/唤醒）。「关电源」可能只是待机，DP 仍带电，所以开机时系统可能已经看到它 → 这次不算「开机时外屏缺席」的测试。两门未走到（四值 0），未复现 12-28。
- 补充（用户确认）：23:54:49 是用户手动打开外屏。被同时 surprise removed 的音频端点 {79318E83…} 是 G28XR (NVIDIA High Definition Audio)（与 HKM2800 同 ContainerId），23:54:50.7 重新枚举 → 外屏在开机时一直以「待机」形态在线（显示+音频 devnode 都在），23:54:49 按电源引起短暂掉线+重连。故本次是待机→开机重枚举的成功样本，不是「开机时外屏缺席」试验。


## 2026-12-31 13:02:35 — 冷启动后进桌面才插 DP：成功（v18abnm 第 6 次不同 boot）

- 内屏到达 13:02:45；外屏 HKM2800 到达 13:03:28（用户进桌面一会儿才插 DP，无 surprise removal）；记录 13:03:41：152=YES，drv=5156…，gateA=0 gateB=0 nmRev=0 nmOff=0；插入后约 13s 即 152。
- 用户指出本机独显直连+关 CSM，外接显示要等系统加载驱动后才输出 → 「同时上电」复现思路作废（显示器早已就绪）。
- v18abnm 迄今 6 次不同 boot 全成功、四值全 0（其中 12-30 22:26:45 那条是 16:23:00 启动的重复记录）。


