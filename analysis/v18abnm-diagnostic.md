# v18-AB+NM（两门都覆盖 + 近失计数）诊断/试机版

**已装机（2026-12-29 21:20 左右）**。用户授权「试都覆盖的+加近失计数的」。

## 是什么

- 基底：610.v17.unsigned → + v18-A（assessLink isDpcdOffline 早退门）+ v18-B（isAtLeastVersion 门 retry cave）→ + v18log 的 GateA/GateB 击中标志 → + 近失计数。
- 文件：610.v18abnm.unsigned.sys md5 399768706344f22360ef818ba6ff4d0e（120,332,520 B）
  610.v18abnm.sys md5 515674909E7AB612097F6FF796FF0FC0（121,371,880 B，LocalDSCFix 签名 Valid）
- 安装：worklog/.../scripts/apply-v18abnm.ps1 → logs/apply-v18abnm.txt；设备 Status OK。

## 改了什么（相对 v18-AB）

- 0x140031513 的 jne 改到 0x140d8b0b9（新 stub）：inc [0x14134ab04]（NmOff）→ 写 registry NmOff → 写 GateA → jmp 0x1400316f8。
- 0x140d312c5 入口改 jmp 0x140d8b08b：inc [0x14134ab00]（NmRev）→ 写 registry NmRev → 写 GateB → 恢复 mov rcx,[rbx+0xa8] → jmp 0x140d312cc。
- 0x14003f70d 的 cmp eax,1; ja 0x14003f747 改 jmp 0x140d8b0e0（near-rev1 stub）：
  test eax,eax; jne; inc [0x14134ab00]; 写 NmRev; xor eax,eax; cmp eax,1; ja 0x14003f747; jmp 0x14003f712。
  命中含义：第一次 getRevisionMajor 返回 0（第二发可能救回）的「近失」计数。
- 新代码 358 B 在 0x140d8b08b–0x140d8b1f1（_DDTEXT 零填充尾，余 15 B NOP）；计数器在 0x14134ab00 / 0x14134ab04（.data 零填充尾）。
- 每条计数：先 inc 内存 DWORD，再 RtlWriteRegistryValue 把该 DWORD 写到 HKLM\SOFTWARE\NvDscGateLog 的 NmRev / NmOff。

## 怎么读（下次冷启动）

- gateA=1 → assessLink isDpcdOffline 早退门这次被走到（v18-A 已接回重试轮）。
- gateB=1 → isAtLeastVersion 门被走到（v18-B 已重试 cave）。
- nmRev>0 → getRevisionMajor 返回 0 的检查点出现过（含被第二发救回的 near-miss）。
- nmOff>0 → isDpcdOffline 返回 true 的检查点出现过。
- 四值全 0 → 这次成功 boot 这两门都没走到（记录链路正常）。
- 回退：610.v17.sys 拷回 DriverStore（apply-v17 同款）。
