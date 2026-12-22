# macOS port findings (2026-12-21) → Windows implications

Source: repo commits 92a9bf3 / 2c2c960 (README + docs/FEEDBACK-TO-NVIDIA.md), PR
Emilelu/nvidia-macos-driver #804
("TU117 (R7000): DSC handshake + HBR2 cap for 4K 152 Hz, and RM vblank fallback for Turing"),
docs/R7000-TU117-4K152-DSC-VBLANK.md. macOS 26.7.4, open-gpu-kernel-modules 620.70.06.

## What the macOS port found

1. DPCD 0x60 really reads 0 on a cold boot (caps come back after a re-assess: ver 1.1,
   sliceMask 0xb, maxSlices 4, rcSz 118). Reading the caps on every assessLink() and forcing
   DSC decompression support when the 0x60 read fails/returns 0 (= v7+v8+v9 equivalent) made
   3840x2160@152 validate again. → independent confirmation of the Windows v7-v9 line.
2. **HBR3 x4 channel equalization fails on this sink** under the macOS port:
   `Link training failed ... err=0x80000620` = LINK_TRAINING_ERR + CHANNEL_EQUALIZATION_ERR,
   EQ_DONE_LANE 0. Capping the external (non-eDP) link at **HBR2 (540)** lets the DSC
   calculation pick **199 bpp (12.44 bpp)** instead of 256 (16.06 bpp) and 152 Hz trains and
   holds, including 12 bpc (`nvmaxbpc=12`).
3. RM-level vblank fallback (Turing nvEvoC5 has no RG-semaphore vblank interrupt) — NVKMS
   specific, unrelated to DSC. No Windows meaning.

## Windows mapping of finding 2 (candidate idea, not built)

Windows has the same rate quanta in several places:
- `EvoMainLink::getMaxLinkRate` 0x14005feb0 (vtable 0x140e4ab98 +0x118) returns 0x7d0/0x546/0x3e8
  for UHBR flags, else min([+0x14],[+0x10]).
- the two rate-list funclets 0x14003b9f9 / 0x14004b5ae compare `getMaxLinkRate()` against
  0xa2/0x10e/0x21c/0x32a and insert 162/270/540/810 (10 MHz units) into a u16 list (0x14003baf0).
- assessLink has a DPCD 0x001 MAX_LINK_RATE decode at 0x140031edd: value 6→0xa2, 0xa→0x10e,
  0x14→0x21c, 0x1e→0x32a; then compares vs [rbx+0x310]/[rbx+0x300].
A Windows counterpart of the macOS fix = clamp external link to HBR2 (0x21c): e.g. make the
0x1e→0x32a branch land on 0x21c, or clamp getMaxLinkRate's return.
This is a candidate for the unresolved 16:21:34 symptom: "152 in list, current=152, screen
black until Win+P" = enumeration passed, link training failed. (Hypothesis; no Windows log yet.)

## Follow-up (2026-12-22): read PR #804 diff for the exact HBR2 cap

The macOS patch (620-dsc-handshake-workaround.patch) caps ONLY a local in assessLink():
    LinkConfiguration _maxLinkConfig = getMaxLinkConfig();
    if (!main->isEDP() && _maxLinkConfig.peakRate > dp2LinkRate_5_40Gbps) {
        _maxLinkConfig.peakRate = dp2LinkRate_5_40Gbps;
        if (_maxLinkConfig.peakRatePossible > dp2LinkRate_5_40Gbps)
            _maxLinkConfig.peakRatePossible = dp2LinkRate_5_40Gbps;
    }
i.e. it changes the assessLink-local max-link-config result (peakRate + peakRatePossible), NOT the
global rate tables. It also adds 3x150ms retries at max link config in assessLink, and removes the
NLT/FLT pre-try in train().
=> Windows v15 (4 edits: 2 funclet skips + 2 decode rewrites) was far broader than the macOS cap
   and killed all 4K modes on cold boot (270 modes). Next candidate (v16, not built): take v9 +
   ONLY the assessLink decode edit P3 (0x140031f19: 0x1e -> 0x21c) — the closest mirror.
