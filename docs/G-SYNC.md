# G-Sync and the DSC handshake (577.00 observation)

> **Not part of the current configuration.** The recommended setup is 610.88 + v3
> (see README). This page records what was observed on **577.00**, where no patch worked
> and G-Sync was the only way to get 152 Hz at all. It is kept because it explains the
> mechanism — the VRR layer contains the retry loop the DSC path lacks — and because it is
> a fallback if the patched 610.88 route ever becomes unusable.

## Observation (577.00)

| Configuration | 4K 152 Hz 12 bpc |
|---|---|
| Stock 577.00, G-Sync off | black screen |
| Stock 577.00, **G-Sync on** | works, but DSC modes still disappear on some cold boots and need a monitor power-cycle |
| Any 577 patch set, G-Sync off | black, or DSC enumeration destroyed |

Enabling G-Sync was the only thing that produced a picture on 577 without patching.

## Mechanism

`nvlddmkm.sys` 577 contains a dedicated VRR (G-Sync) enablement path:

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

Key points:

1. **VRR enablement is stateful and self-healing.** Short HPD pulses trigger a
   "VRR enablement state is not synced. Re-enable it." path; long pulses can
   "re-enable a previously enabled zombie VRR monitor". Both re-run link
   configuration.
2. **Re-running link configuration also re-runs the DSC handshake** — DSC and VRR
   share the same link training and stream configuration.
3. **The plain DSC path has no such retry.** `trainLinkOptimized` / `EvoMainLink2x::train`
   attempt once and return on failure (confirmed by disassembly: no retry loop, no
   code cave to inject one).
4. Therefore G-Sync supplies, indirectly, the exact retry loop the DSC path lacks.

This also explains why static patches on `trainLinkOptimized` never worked: the
retry is not in that function — it is in the VRR layer above it.

## Configuration

1. NVIDIA Control Panel → **Display → Set up G-SYNC**
2. Select the G28XR, choose **G-SYNC, G-SYNC Compatible**, apply.
3. Set the mode: 3840x2160, 152 Hz, 12 bpc, RGB.
4. Verify: `tools\force-mode.ps1 -List` → the 4K row must list `152`.

## Persistence

G-Sync settings are stored in the NVIDIA DRS database:

```
C:\ProgramData\NVIDIA Corporation\Drs\nvdrsdb0.bin
C:\ProgramData\NVIDIA Corporation\Drs\nvdrsdb1.bin
C:\ProgramData\NVIDIA Corporation\Drs\nvdrssel.bin
```

Back these up. `tools\persist-152.ps1` (installed by `-Install` into the user's
Startup folder) checks at every logon:

- whether the DRS files still match the backup (restores if not);
- whether the external display is at 152 Hz (switches if not).

Limitation: if the DRS database is restored, the driver must re-read it. The script
does not force a GPU restart (that has caused BSODs on this machine); it logs the
condition instead, and a normal reboot applies the restored configuration.

## Risks

- G-Sync + DSC at 2.2:1 compression keeps the link near its bandwidth limit.
  Occasional flicker is still possible.
- Forcing a GPU device restart to apply DRS changes is known to risk a BSOD on this
  hardware. Do not automate it.
