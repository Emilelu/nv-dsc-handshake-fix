# v18 候选设计（2026-12-28）— 未应用

状态：**候选设计与候选文件**，未改当前 v17 驱动；未装机。

## 失败现场（实测）

- v17 第一次失败 2026-12-28 19:56:29：外屏完全无信号，重开显示器才亮。
- PnP：19:57:11.767 `DISPLAY\HKM2800\...UID4352` surprise removed（reported missing on the bus）→ 19:57:12 LastArrivalDate。
  19:56:29–19:57:11 无 Configuration-Change-Monitor 事件 → 外屏没被配置。
- 同类的 v16 12-23 02:22 窗口：16 条 HKM2800 1010，~4s 一次。

## 已定位的两道候选门（静态）

### v18-A — assessLink 的 isDpcdOffline 早退（0x140031513）

- `0x140031511 test al,al; 0x140031513 0F85 03020000 jne 0x14003171c`：`hal->isDpcdOffline()` true 时直接跳 0x14003171c。
- 此时 r13d=0..3（循环计数初值）→ v17 cave1 `cmp r13d,4; jb` → cave2 → 0x140031741 → 0 次额外重试。
- v17 的 4×150ms 只覆盖「循环 4 次用尽后 r13d=4..7」的出口；0x1400316f6 lanes==0 出口也绕 cave。
- patch：rva 0x31513 / file 0x30D13 / `0F8503020000` → `0F85DF010000`（jne → 0x1400316f8 正常失败轮：
  sleep40 → r15 装载 → eax=r13d; inc r13d; cmp eax,3; jb 0x1400313a0）。
- 文件：`610.v18candidate.unsigned.sys`（= v17 + A），md5 db0943966b15edfb14930562b87c6d73。

### v18-B — isAtLeastVersion(1,0) 早退门（0x14003f72b）

- `0x14003f72b 0F82 0A170000 jb 0x140040e3b`（到 completed 的唯一条件跳转）。
- 上游：0x140026cd0 parseAndReadCaps 的 0x0/0x2200 burst read 失败块：0x140026d8a `mov [rbx+0x1f0],0`
  → revisionMajor=0；0x140026d90 `mov [rbx+0x50],1` dpcdOffline=1。→ isAtLeastVersion false → 直落 completed。
- patch：0x14003f72b → cave 0x140d312c5（`0F82 941BCF00`），cave 198B = 4 个展开块：
  sleep(150) → hal->notifyHPD(true,false)[0x140026ba0] → getRevisionMajor[0x140026390] → cmp eax,1 → jae 0x14003f747；
  全失败 → 0x140040e3b。文件：`610.v18b.unsigned.sys`，md5 0930f8a783e88921a8678f1119c3c431。

### 组合

- `610.v18ab.unsigned.sys` = v17 + A + B，md5 b03ca24024ab8940837395a76ed9e5c6（120,332,520 B）
- 两 patch 互不重叠（A @0x31513，B @0x3F72B + cave @0xD312C5）。
- unicorn 流控：v18-A / v18-B 各自的 path 测试通过（worklog/tmp_v18_flow_test.py, tmp_v18b_flow_test.py）。

## 证明状态（不宣称 100%）

- 静态已证：两条候选门都真实存在且都会在「DPCD/AUX 未就绪→首次读失败」时短路；v17 的既有 retry 不覆盖。
- 未证：12-28 实际走的是哪道门（DP 日志编译为 no-op，无 trace）；其余门未穷尽。
- 结论：候选 ≠ 100% 成功证明；按用户要求，当前 v17 保持不动。
