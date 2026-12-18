# Boot history (2026-12-18)

Boot events from the Windows System log (`Microsoft-Windows-Kernel-General`, id 12).
"152" = whether `3840x2160 Hz options` contained 100/120/152 after the boot (from
`tools/force-mode.ps1 -List`). Driver = the `nvlddmkm.sys` in effect for that boot.

| Boot (local) | Driver | 152 | Notes |
|---|---|---|---|
| 00:44:14 | v6 | no | cold boot after v6 was applied; modes 50/59/60 |
| 01:38:39 | stock 610.88 | yes | after v6 rollback; measured at 02:08 |
| 02:21:18 | v7 | yes | first boot after v7 applied |
| 02:42:46 | v7 | no | second boot on v7 — the "1 / 2" |
| 02:55:50 | v8 | yes | applied 02:54; GPU disable/enable had also made 152 appear |
| 02:57:20 | v8 | yes | |
| 12:49:06 | v8 | no | after an overnight power-off (cold boot, not a restart) |
| 13:45:09 | v9 | yes | applied 13:05; after a shutdown |
| 14:34:34 | v9 | yes | after a Start-menu restart at 14:21 (13 min gap) |

Counts:

| Version | Boots with 152 |
|---|---|
| v7 | 1 / 2 |
| v8 | 2 / 3 |
| v9 | 2 / 2 (so far) |

Why the 12:49 (v8) boot failed: v8's forced capability byte only ran when the DPCD 0x60
AUX read succeeded (`0x519c3` on the success path). After the overnight power-off the
AUX read failed while the monitor was still waking, the `jne 0x519e7` jumped to the
failure path and the override never ran — v9 NOPs that branch (`0x1400519c1`).
