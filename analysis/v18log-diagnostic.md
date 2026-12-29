# v18log 诊断版（只加记录，用户 2026-12-28 23:03 授权「做」）

**已安装，等待下一次冷启动读数。** 基于 v17（判定逻辑不变）。

## 做法

- 基件：610.v17.unsigned.sys（md5 bc7daf2089a81bc11fd4447ae8d39c7e）
- Gate B 记录点：0x14003f72b 的 `jb 0x140040e3b` → caveB 0x140d312c5；cave 先
  `RtlWriteRegistryValue(0, "\\Registry\\Machine\\SOFTWARE\\NvDscGateLog", "GateB", REG_DWORD, &1, 4)`
  （IAT 0x140e093e8），再 `jmp 0x140040e3b`。
- Gate A 记录点：0x140031513 的 `jne 0x14003171c` → caveA 0x140d31309；写 GateA，再 `jmp 0x14003171c`。
- 两处都是短路路径才会进；不命中时什么都不写（保持 0）。
- 读法：`HKLM\SOFTWARE\NvDscGateLog` DWORD GateA / GateB（已建，现为 0）。
  `tools/record-boot.ps1` 已加 `| gateA=... gateB=...` 到 boot-history 行尾。

## 文件

- `610.v18log.unsigned.sys` md5 a11d91abe5a849c5ae8884baad0b1c8d（120,332,520 B）
- `610.v18log.sys` md5 c07db3c787d8118b35f18414b2e547cb（121,371,880 B，LocalDSCFix 签名 Valid）
- 安装：worklog/.../scripts/apply-v18log.ps1 → log `logs/apply-v18log.txt`；设备 Status OK。

## 判读

- gateB=1 → 12-28 类失败命中的是 `isAtLeastVersion(1,0)` 门（0x14003f72b）。
- gateA=1 → 命中的是 assessLink `isDpcdOffline` 早退（0x140031513）。
- 都为 0 → 都不是（再查其他门）。
- 回退：把 610.v17.sys 拷回同一 DriverStore 路径（apply-v17 同款流程）。

## 读数记录（2026-12-29）

- v18log 装机后 4 次冷启动（00:06:00 / 00:33:00 / 03:07:29 / 21:07:18）全部 152=YES、gateA=0 gateB=0。
- 成功路径不走两道短路门 → gate=0 属预期；记录链路正常（无误报）。
- 仍无失败样本（v17 有效计数 9 YES / 1 NO，失败率 ~1/10；4 连成功概率 ~66%）。

