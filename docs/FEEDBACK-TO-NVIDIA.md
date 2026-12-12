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
- Driver: 32.0.16.1088 (GeForce 580.88 branch) **and** 32.0.15.7700 (GeForce 577.00)
  — both reproduce the cold-boot failure on 580.88; 577.00 currently works without
  patching, which suggests a regression introduced in the 580 branch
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

`DisplayPort::ConnectorImpl::trainLinkOptimized` (`0x462a1–0x47869`) contains three
early-out paths that skip link training while reporting success:

- `0x46E4A` — `jne` into the `"Skipping redundant LT."` branch, which ends with
  `mov al, 1` (returns success) without training
- `0x4757E` — `jne` over the `forceTrain` fallback when `[rbx+0x388] != 0`
- `0x46F0E` — `jne` straight to completion when `enableFlush()` reports success,
  without verification

Because `bLinkTrainingStatus` stays false, `setDeviceDscState(dev, true)` is skipped
and `DPCD 0x160 (DSC_ENABLE)` is never written. The sink then cannot decode the
DSC stream, or the DSC modes are never offered.

This matches the mechanism described in
https://github.com/NVIDIA/open-gpu-kernel-modules/issues/1405 for the Linux driver
(`dpPreModeset()` drops head detach; `trainLinkOptimized()` skips training and
`setDeviceDscState`).

**Suggested fix**

In `trainLinkOptimized`, do not treat a skipped/redundant training as success.
If `enableFlush()` fails, fall back to `notifyDetach` + full retrain. Ensure
`setDeviceDscState(dev, true)` is reached whenever DSC is negotiated. Log the
failure instead of returning silently.

**Workaround that works**

Patching the three branches above to `NOP` restores 4K 152 Hz on cold boot
(measured 6/8 with two branches, 1/1 so far with three). The remaining failures
trace to `DPCD 0x160` AUX writes that the sink does not acknowledge.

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
