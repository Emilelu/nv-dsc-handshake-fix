# Report template for NVIDIA

Copy-paste this into:
- [GeForce driver feedback forum](https://www.nvidia.com/en-us/geforce/forums/game-ready-drivers/13/590045/nvidia-geforce-driver-feedback-displayport-dsc-/) (the existing DP/DSC cold-boot thread)
- [NVIDIA/open-gpu-kernel-modules issues](https://github.com/NVIDIA/open-gpu-kernel-modules/issues) (if you also run Linux)
- NVIDIA App → Feedback

---

**Title:** DisplayPort DSC handshake fails on cold boot — high refresh modes disappear until cable re-plug (GTX 1650 / 4K 152 Hz 12 bpc)

**Summary**

On a cold boot the driver frequently fails to negotiate DSC. All high-refresh modes
(`3840x2160 @ 100/120/152 Hz`) disappear from the mode list and only `50/59/60 Hz`
remain. Re-plugging the DP cable several times eventually restores 152 Hz; once the
handshake succeeds the link stays stable for hours.

This is not a cable or monitor issue: the same machine and cable reach 4K 152 Hz
12 bpc reliably under Linux, and the monitor's EDID advertises V rate 48–152 Hz with
max pixel clock 1400 MHz.

**Environment**

- GPU: NVIDIA GeForce GTX 1650 (TU117M), VBIOS as shipped by Lenovo
- Driver: 32.0.16.1088 (GeForce 610.88 branch) and 32.0.15.7700 (GeForce 577.00)
  — **both reproduce the cold-boot DSC failure.** The bug has never been fixed in any
  Windows driver tested; a single boot that succeeds proves nothing.
- OS: Windows 11 25H2, build 26200
- Display: HKC G28XR (HKM2800), 3840x2160, DP 1.4, DSC required
- Connection: USB-C DP Alt Mode, 4-lane HBR3
- Pixel clock at 152 Hz: 1321.8 MHz — just below the GTX 1600-series single-head
  limit of 1330 MHz

**Steps to reproduce**

1. Boot Windows cold (full power-off, not reboot)
2. Open Display settings → Advanced display
3. The refresh-rate list contains only 50/59/60 Hz
4. Re-plug the DP cable 1–5 times; 152 Hz appears and remains stable

**Expected**

4K 152 Hz available and selected on every boot, as it is under Linux with the same
hardware.

**Root cause (reverse engineered from nvlddmkm.sys 32.0.16.1088)**

The DSC capability decision is gated twice in the 610.88 driver:

1. `DisplayPort::ConnectorImpl::assessLink` (`0x140030cd0`) reads the sink's DSC caps
   (DPCD 0x00060) only after an HPD long pulse has set a "link state toggled" flag
   (`[dev+0x4f8]`, set in `notifyLongPulseInternal`, log line
   `"Link state toggled, reading DSC caps now"`). A cold boot produces no such pulse,
   so the capability read is skipped.
2. `DisplayPort::DeviceImpl::getDSCSupport` (`0x140051950`) does the DPCD 0x60 AUX
   read once, with no retry (`0x519BF test eax,eax; 0x519C1 jne 0x519E7`). If the read
   fails while the monitor is still waking, or the capability byte has the DSC bits
   clear, the driver concludes "no DSC" and never offers 100/120/152 Hz.

Earlier the `trainLinkOptimized` early-outs (`0x46E4A`, `0x4757E`, `0x46F0E`) were
suspected; NOPing them did not fix cold boot reliably (v2 6/8, v3 1/1 then a hard
freeze on a mode switch) and they are not the current workaround.

**Suggested fix**

Do not gate the DPCD 0x60 DSC-capability read on an HPD long-pulse "toggled" flag, and
do not treat a single failed / zero AUX read as final: re-read the capability once the
link is up (or retry with a delay). Also log the failure instead of returning silently.

**Workaround that works (v9, 2026-12-18)**

Three byte edits on 610.88's `nvlddmkm.sys`:

- `0x140031c96` — NOP the `je` that skips the DSC-caps read when no link toggle happened
- `0x1400519c1` — NOP the `jne` to the failure path so the override below runs either way
- `0x1400519c3` — `mov eax, 3`: force the two DSC capability bits

Result: 4K 152 Hz on **7 / 8** cold boots (the 6 / 6 streak ended 2026-12-19 23:08:12; one
boot left the panel black until Win+P). Prior versions: v7 1 / 2, v8 2 / 3, v13 0 / 1, v14
froze the machine. The override forces the capability answer; it does not prove the sink
reported DSC.

The same root cause (DPCD 0x60 reading 0 on a cold boot, caps only read after an HPD long
pulse) and the v7+v8+v9 equivalent were independently confirmed on the macOS port; there a
HBR2 cap (DSC 199 bpp instead of 256) was additionally needed because HBR3 channel
equalization failed. See the README section "macOS port: same root cause, plus two more
findings" and nullmoth/nvidia-macos-driver PR #804.

**Attachments**

- Full analysis: `analysis/reverse-engineering.md` in this repository
- Boot-by-boot statistics available on request

---

## Where else to report

| Channel | Link |
|---|---|
| GeForce driver feedback (DP/DSC thread) | https://www.nvidia.com/en-us/geforce/forums/game-ready-drivers/13/590045/nvidia-geforce-driver-feedback-displayport-dsc-/ |
| NVIDIA Linux open driver issues | https://github.com/NVIDIA/open-gpu-kernel-modules/issues |
| NVIDIA support / chat | https://www.nvidia.com/en-us/support/ |
| NVIDIA App feedback | NVIDIA App → Settings → Feedback |
