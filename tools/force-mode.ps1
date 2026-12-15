<#
  force-mode.ps1  v4
  -------------------
  Three escalation levels, safest first:
    L0 forced re-enumeration (-ForceEnum)
       SetDisplayConfig(SDC_FORCE_MODE_ENUMERATION): no device removal, no topology change.
       NOTE: returns 87 (ERROR_INVALID_PARAMETER) on this NVIDIA driver; kept for diagnostics only.
 
    L1 soft retrain (-Apply default): drop to a low mode, then switch back to the target.
       Uses only ChangeDisplaySettingsEx; worst case is a brief flicker.
    L2 hard re-enumeration (-Hard / -ExtendReplug): pnputil /restart-device on the monitor PnP node.
       Closest software equivalent of a physical replug. Requires >= 2 active screens.

  Usage:
    powershell -ExecutionPolicy Bypass -File force-mode.ps1 -List
    powershell -ExecutionPolicy Bypass -File force-mode.ps1 -ForceEnum
    powershell -ExecutionPolicy Bypass -File force-mode.ps1 -Apply -TargetHz 152
    powershell -ExecutionPolicy Bypass -File force-mode.ps1 -Apply -Hard -TargetHz 152
    powershell -ExecutionPolicy Bypass -File force-mode.ps1 -Restore

  Exit: 0 ok / 1 target never enumerated / 2 rounds exhausted / 3 needs admin / 4 unsafe single screen
#>
param(
    [switch]$List,
    [switch]$Apply,
    [switch]$Restore,
    [switch]$ForceEnum,
    [switch]$Hard,
    [switch]$DryRun,
    [switch]$SelfTest,
    [switch]$ExtendReplug,
    [switch]$Watch,
    [int]$WatchMinutes = 120,
    [int]$Width      = 3840,
    [int]$Height     = 2160,
    [int]$TargetHz   = 0,
    [int]$Bpp        = 0,
    [int]$Rounds     = 15,
    [int]$SettleMs   = 2000,
    [int]$WaitSec    = 0,
    [string]$MonitorMatch = 'G28XR|HKM2800',
    [string]$LogPath  = ''
)

$bppValue = if ($Bpp -gt 0) { $Bpp } else { 32 }
$ErrorActionPreference = 'Stop'
if (-not $LogPath) { $LogPath = Join-Path $PSScriptRoot 'force-mode.log' }

function Write-Log([string]$msg) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $msg
    Write-Host $line
    try { Add-Content -Path $LogPath -Value $line -Encoding UTF8 } catch { }
}

$cs = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class Disp
{
    public const int ENUM_CURRENT_SETTINGS = -1;
    public const int DM_BITSPERPEL       = 0x00040000;
    public const int DM_PELSWIDTH        = 0x00080000;
    public const int DM_PELSHEIGHT       = 0x00100000;
    public const int DM_DISPLAYFREQUENCY = 0x00400000;
    public const int CDS_UPDATEREGISTRY  = 0x00000001;

    public const uint QDC_ALL_PATHS = 0x00000001;
    public const uint SDC_USE_SUPPLIED_DISPLAY_CONFIG = 0x00000020;
    public const uint SDC_APPLY                       = 0x00000080;
    public const uint SDC_ALLOW_CHANGES               = 0x00000400;
    public const uint SDC_FORCE_MODE_ENUMERATION      = 0x00001000;

    public static string LastDiag = "";

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    public struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion;
        public short dmDriverVersion;
        public short dmSize;
        public short dmDriverExtra;
        public int   dmFields;
        public int   dmPositionX;
        public int   dmPositionY;
        public int   dmDisplayOrientation;
        public int   dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int   dmBitsPerPel;
        public int   dmPelsWidth;
        public int   dmPelsHeight;
        public int   dmDisplayFlags;
        public int   dmDisplayFrequency;
        public int   dmICMMethod;
        public int   dmICMIntent;
        public int   dmMediaType;
        public int   dmDitherType;
        public int   dmReserved1;
        public int   dmReserved2;
        public int   dmPanningWidth;
        public int   dmPanningHeight;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    public struct DISPLAY_DEVICE
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]  public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct LUID { public uint LowPart; public int HighPart; }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_RATIONAL { public uint Numerator; public uint Denominator; }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_2DREGION { public uint cx; public uint cy; }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_PATH_SOURCE_INFO
    {
        public LUID adapterId;
        public uint id;
        public uint modeInfoIdx;
        public uint statusFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_PATH_TARGET_INFO
    {
        public LUID adapterId;
        public uint id;
        public uint modeInfoIdx;
        public uint outputTechnology;
        public uint rotation;
        public uint scaling;
        public DISPLAYCONFIG_RATIONAL refreshRate;
        public uint scanLineOrdering;
        public int  targetAvailable;
        public uint statusFlags;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_PATH_INFO
    {
        public DISPLAYCONFIG_PATH_SOURCE_INFO sourceInfo;
        public DISPLAYCONFIG_PATH_TARGET_INFO targetInfo;
        public uint flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_VIDEO_SIGNAL_INFO
    {
        public ulong pixelRate;
        public DISPLAYCONFIG_RATIONAL hSyncFreq;
        public DISPLAYCONFIG_RATIONAL vSyncFreq;
        public DISPLAYCONFIG_2DREGION activeSize;
        public DISPLAYCONFIG_2DREGION totalSize;
        public uint videoStandard;
        public uint scanLineOrdering;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_TARGET_MODE
    {
        public DISPLAYCONFIG_VIDEO_SIGNAL_INFO targetVideoSignalInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct DISPLAYCONFIG_MODE_INFO
    {
        public uint infoType;
        public uint id;
        public LUID adapterId;
        public DISPLAYCONFIG_TARGET_MODE targetMode;
    }

    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    public static extern bool EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);

    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    public static extern int ChangeDisplaySettingsEx(string dev, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr lparam);

    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    public static extern bool EnumDisplayDevices(string dev, uint i, ref DISPLAY_DEVICE dd, uint flags);

    [DllImport("user32.dll")]
    public static extern int GetDisplayConfigBufferSizes(uint flags, out uint numPath, out uint numMode);

    [DllImport("user32.dll")]
    public static extern int QueryDisplayConfig(uint flags, ref uint numPath, IntPtr paths,
                                                ref uint numMode, IntPtr modes, out uint topologyId);

    [DllImport("user32.dll")]
    public static extern int SetDisplayConfig(uint numPath, IntPtr paths,
                                              uint numMode, IntPtr modes, uint flags);

    public static DEVMODE[] Modes(string dev)
    {
        var list = new List<DEVMODE>();
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        for (int i = 0; EnumDisplaySettings(dev, i, ref dm); i++)
        {
            list.Add(dm);
            dm = new DEVMODE();
            dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        }
        return list.ToArray();
    }

    public static string[] Devices()
    {
        var res = new List<string>();
        DISPLAY_DEVICE dd = new DISPLAY_DEVICE();
        dd.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
        for (uint i = 0; EnumDisplayDevices(null, i, ref dd, 0); i++)
        {
            if ((dd.StateFlags & 0x1) != 0) res.Add(dd.DeviceName);
            dd = new DISPLAY_DEVICE();
            dd.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
        }
        return res.ToArray();
    }

    public static int CurrentHz(string dev)
    {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(dev, ENUM_CURRENT_SETTINGS, ref dm)) return -1;
        return dm.dmDisplayFrequency;
    }

    public static string Current(string dev)
    {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(dev, ENUM_CURRENT_SETTINGS, ref dm)) return "?";
        return dm.dmPelsWidth + "x" + dm.dmPelsHeight + "@" + dm.dmDisplayFrequency + "/" + dm.dmBitsPerPel + "bpp";
    }

    public static int[] HzList(string dev, int w, int h)
    {
        var set = new List<int>();
        foreach (var m in Modes(dev))
        {
            if (m.dmPelsWidth == w && m.dmPelsHeight == h && !set.Contains(m.dmDisplayFrequency))
                set.Add(m.dmDisplayFrequency);
        }
        set.Sort();
        return set.ToArray();
    }

    public static int Apply(string dev, int w, int h, int hz, int bpp, int flags)
    {
        foreach (var m in Modes(dev))
        {
            if (m.dmPelsWidth != w || m.dmPelsHeight != h) continue;
            if (hz  > 0 && m.dmDisplayFrequency != hz)  continue;
            if (bpp > 0 && m.dmBitsPerPel      != bpp) continue;
            DEVMODE dm = m;
            dm.dmFields = dm.dmFields | DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
            if (bpp > 0) dm.dmFields = dm.dmFields | DM_BITSPERPEL;
            return ChangeDisplaySettingsEx(dev, ref dm, IntPtr.Zero, flags, IntPtr.Zero);
        }
        return -100;
    }

    // L0: force the display stack to re-enumerate capabilities and modes.
    // No device removal, no topology change.
    public static string StructSizes()
    {
        return "DEVMODE=" + Marshal.SizeOf(typeof(DEVMODE))
             + "  PATH_INFO=" + Marshal.SizeOf(typeof(DISPLAYCONFIG_PATH_INFO))
             + "  MODE_INFO=" + Marshal.SizeOf(typeof(DISPLAYCONFIG_MODE_INFO));
    }

    public static int ForceModeEnumeration()
    {
        LastDiag = "";
        uint pathCount = 0, modeCount = 0;
        int err = GetDisplayConfigBufferSizes(QDC_ALL_PATHS, out pathCount, out modeCount);
        if (err != 0)
        {
            LastDiag = "GetDisplayConfigBufferSizes rc=" + err;
            return err;
        }
        if (pathCount == 0 || modeCount == 0)
        {
            LastDiag = "GetDisplayConfigBufferSizes returned empty (paths=" + pathCount + " modes=" + modeCount + ")";
            return -1;
        }

        int pathSize = Marshal.SizeOf(typeof(DISPLAYCONFIG_PATH_INFO));
        int modeSize = Marshal.SizeOf(typeof(DISPLAYCONFIG_MODE_INFO));
        IntPtr pPaths = IntPtr.Zero;
        IntPtr pModes = IntPtr.Zero;
        try
        {
            pPaths = Marshal.AllocHGlobal((int)pathCount * pathSize);
            pModes = Marshal.AllocHGlobal((int)modeCount * modeSize);

            uint pc = pathCount, mc = modeCount; uint topo;
            err = QueryDisplayConfig(QDC_ALL_PATHS, ref pc, pPaths, ref mc, pModes, out topo);
            if (err != 0)
            {
                LastDiag = "QueryDisplayConfig rc=" + err + " (bufsizes paths=" + pathCount + " modes=" + modeCount
                         + ", sizes " + pathSize + "/" + modeSize + ")";
                return err;
            }

            uint flags = SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES | SDC_FORCE_MODE_ENUMERATION;
            int rc = SetDisplayConfig(pc, pPaths, mc, pModes, flags);
            LastDiag = "paths=" + pc + " modes=" + mc + " topo=" + topo + " SetDisplayConfig rc=" + rc;
            return rc;
        }
        finally
        {
            if (pPaths != IntPtr.Zero) Marshal.FreeHGlobal(pPaths);
            if (pModes != IntPtr.Zero) Marshal.FreeHGlobal(pModes);
        }
    }
}
'@

Add-Type -TypeDefinition $cs

if ($SelfTest) {
    Write-Log ('struct sizes: ' + [Disp]::StructSizes())
    exit 0
}

if ($WaitSec -gt 0 -and -not $List -and -not $DryRun) {
    Write-Log ('waiting ' + $WaitSec + 's for the sink to be ready')
    Start-Sleep -Seconds $WaitSec
}

function Get-ActiveScreenCount {
    $n = 0
    $devs = [Disp]::Devices()
    foreach ($d in $devs) { if ([Disp]::CurrentHz($d) -gt 0) { $n = $n + 1 } }
    return $n
}

function Show-All {
    $devs = [Disp]::Devices()
    Write-Log ('active display devices: ' + $devs.Count + ' -> ' + ($devs -join ', '))
    foreach ($dev in $devs) {
        $cur = [Disp]::Current($dev)
        $all = [Disp]::Modes($dev)
        $n4k = 0
        foreach ($m in $all) {
            if ($m.dmPelsWidth -eq $Width -and $m.dmPelsHeight -eq $Height) { $n4k = $n4k + 1 }
        }
        Write-Log ('  ' + $dev + '  current=' + $cur + '  total modes=' + $all.Count + '  4K modes=' + $n4k)
        $hz = [Disp]::HzList($dev, $Width, $Height)
        if ($hz.Count -gt 0) {
            Write-Log ('      ' + $Width + 'x' + $Height + ' Hz options: ' + ($hz -join ', '))
        } else {
            Write-Log ('      no ' + $Width + 'x' + $Height + ' mode')
        }
    }
}

function Find-TargetDevice {
    $devs = [Disp]::Devices()
    foreach ($dev in $devs) {
        $hz = [Disp]::HzList($dev, $Width, $Height)
        if ($hz.Count -gt 0) {
            $o = New-Object PSObject
            $o | Add-Member -MemberType NoteProperty -Name Device -Value $dev
            $o | Add-Member -MemberType NoteProperty -Name HzList -Value $hz
            return $o
        }
    }
    return $null
}

function Invoke-SoftReplug([string]$dev, [int]$hz) {
    [void][Disp]::Apply($dev, 1024, 768, 60, 32, [Disp]::CDS_UPDATEREGISTRY)
    Start-Sleep -Milliseconds 700
    $rc = [Disp]::Apply($dev, $Width, $Height, $hz, $bppValue, [Disp]::CDS_UPDATEREGISTRY)
    Start-Sleep -Milliseconds $SettleMs
    $o = New-Object PSObject
    $o | Add-Member -MemberType NoteProperty -Name Rc -Value $rc
    $o | Add-Member -MemberType NoteProperty -Name Now -Value ([Disp]::Current($dev))
    $o | Add-Member -MemberType NoteProperty -Name Hz -Value ([Disp]::CurrentHz($dev))
    return $o
}

function Invoke-HardReplug {
    $mon = Get-PnpDevice -Class Monitor -ErrorAction SilentlyContinue |
           Where-Object { $_.FriendlyName -match $MonitorMatch -and $_.Status -eq 'OK' } |
           Select-Object -First 1
    if (-not $mon) { Write-Log '  hard: target monitor PnP node not found'; return $false }
    Write-Log ('  hard: restarting PnP node ' + $mon.InstanceId)
    $ok = $false
    try {
        $null = & pnputil.exe /restart-device ($mon.InstanceId) 2>&1
        if ($LASTEXITCODE -eq 0) { $ok = $true } else { Write-Log '  hard: pnputil failed, will fall back' }
    } catch { }
    if (-not $ok) {
        try {
            Disable-PnpDevice -InstanceId $mon.InstanceId -Confirm:$false -ErrorAction Stop
            Start-Sleep -Seconds 3
            Enable-PnpDevice  -InstanceId $mon.InstanceId -Confirm:$false -ErrorAction Stop
            $ok = $true
        } catch {
            Write-Log ('  hard: disable/enable failed: ' + $_.Exception.Message)
        }
    }
    Start-Sleep -Milliseconds ($SettleMs + 2000)
    return $ok
}

# ---------------- entry ----------------

# HARD BLOCK: pnputil /restart-device, Disable/Enable-PnpDevice and DDC/CI power cycling
# have each caused a BSOD on this machine (NVIDIA Turing cannot survive a hot display
# disconnect while DSC is active). Only -List / -Apply / -Watch / -Restore are allowed.
if ($Hard -or $ExtendReplug) {
    Write-Log 'HARD DISABLED: this machine BSODs when the display link is torn down.'
    Write-Log 'Allowed modes: -List, -Apply (only acts if the target mode already exists), -Watch, -Restore.'
    exit 9
}

if ($List -or (-not $Apply -and -not $Restore -and -not $ForceEnum -and -not $Watch)) {
    Show-All
    exit 0
}

# Watch mode: changes nothing, only watches the mode list.
# As soon as the target rate appears (physical replug / PnP restart), apply and hold it.
# Re-apply if it drops back. Apply only: no resolution drop, no topology change, no driver restart.
if ($Watch) {
    $deadline = if ($WatchMinutes -gt 0) { (Get-Date).AddMinutes($WatchMinutes) } else { (Get-Date).AddYears(10) }
    Write-Log ('watch mode: waiting for ' + $TargetHz + 'Hz to appear (limit ' + $WatchMinutes + ' min)')
    $lastState = ''
    while ((Get-Date) -lt $deadline) {
        $cur = Find-TargetDevice
        if ($null -eq $cur) {
            Start-Sleep -Seconds 5
            continue
        }
        $target = $cur.Device
        $hzNow  = $cur.HzList
        $nowHz  = [Disp]::CurrentHz($target)
        $state  = ([string]$nowHz) + '/' + ($hzNow -join ',')

        if (($hzNow -contains $TargetHz) -and ($nowHz -ne $TargetHz)) {
            $rc = [Disp]::Apply($target, $Width, $Height, $TargetHz, $bppValue, [Disp]::CDS_UPDATEREGISTRY)
            Start-Sleep -Milliseconds 1500
            $after = [Disp]::CurrentHz($target)
            if ($after -eq $TargetHz) {
                Write-Log ('APPLIED  ' + $target + ' -> ' + [Disp]::Current($target) + '  (was ' + $nowHz + 'Hz)')
            } else {
                Write-Log ('  mode appeared but apply failed rc=' + $rc + ' now=' + $after + 'Hz')
            }
            $lastState = ''
        } elseif ($state -ne $lastState) {
            Write-Log ('  watching: now=' + $nowHz + 'Hz  available=[' + ($hzNow -join ',') + ']')
            $lastState = $state
        }
        Start-Sleep -Seconds 5
    }
    Write-Log 'watch mode: time limit reached, exiting'
    exit 0
}

if ($ForceEnum) {
    Write-Log 'L0: forcing mode enumeration (no device removal, no topology change)'
    $t0 = [Disp]::Current([Disp]::Devices()[0])
    $rc = [Disp]::ForceModeEnumeration()
    Write-Log ('  ' + [Disp]::LastDiag)
    Start-Sleep -Milliseconds 1500
    Write-Log ('  before: ' + $t0)
    Write-Log ('  after : ' + [Disp]::Current([Disp]::Devices()[0]))
    Show-All
    if ($rc -eq 0) { exit 0 } else { exit 1 }
}

$found = Find-TargetDevice
if ($null -eq $found) {
    Write-Log ('no display advertises ' + $Width + 'x' + $Height)
    exit 1
}
$target = $found.Device
$hzList = $found.HzList
$maxHz  = $hzList[$hzList.Count - 1]
if ($TargetHz -le 0) { $TargetHz = $maxHz }

if ($Restore) {
    if ($DryRun) { Write-Log ('dryrun: would set ' + $target + ' to ' + $Width + 'x' + $Height + '@60'); exit 0 }
    $rc = [Disp]::Apply($target, $Width, $Height, 60, 32, [Disp]::CDS_UPDATEREGISTRY)
    Start-Sleep -Milliseconds 1500
    Write-Log ('restore rc=' + $rc + ' now=' + [Disp]::Current($target))
    exit 0
}

$screens = Get-ActiveScreenCount
Write-Log ('target=' + $target + '  wanted=' + $TargetHz + 'Hz  current=' + [Disp]::Current($target) + '  active screens=' + $screens)

if ($Hard -and -not $ExtendReplug) {
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { Write-Log 'hard mode needs an elevated shell'; exit 3 }
    if ($screens -lt 2) {
        Write-Log ('hard mode refused: only ' + $screens + ' active screen(s) - restarting the PnP node would leave you blind')
        Write-Log 'either open the lid / Win+P > Extend and retry, or use -ExtendReplug to let the script do it'
        exit 4
    }
}
if ($ExtendReplug) {
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { Write-Log 'extend-replug needs an elevated shell (PnP restart)'; exit 3 }
}

if ($DryRun) {
    Write-Log ('dryrun: L0 force-enum each round, then L1 soft replug, hard=' + $Hard + ', rounds=' + $Rounds)
    exit 0
}

$round = 1
while ($round -le $Rounds) {
    $cur = Find-TargetDevice
    if ($null -eq $cur) {
        Write-Log 'target device disappeared, retrying'
        Start-Sleep -Seconds 2
        $round = $round + 1
        continue
    }
    $target = $cur.Device
    $hzNow  = $cur.HzList

    if (([Disp]::CurrentHz($target)) -eq $TargetHz) {
        Write-Log ('SUCCESS  ' + $target + ' already at ' + $TargetHz + 'Hz')
        exit 0
    }

    # When the target mode is not enumerated, the only safe action is to try to make it appear.
    # Never drop the resolution first: that just strands the user at 1024x768.
    if (-not ($hzNow -contains $TargetHz)) {
        if (-not $ExtendReplug) {
            Write-Log ('STOP: ' + $TargetHz + 'Hz is not enumerated and -ExtendReplug was not requested')
            Write-Log ('      existing rates: ' + ($hzNow -join ', '))
            Write-Log '      Nothing safe to do. Use -ExtendReplug (admin) or replug the cable.'
            exit 1
        }
        $n0 = Get-ActiveScreenCount
        if ($n0 -lt 2) {
            Write-Log ('  round ' + $round + ' extend from screens=' + $n0)
            & "$env:WINDIR\System32\DisplaySwitch.exe" /extend 2>&1 | Out-Null
            Start-Sleep -Seconds 5
        }
        $n1 = Get-ActiveScreenCount
        Write-Log ('  round ' + $round + ' screens after extend=' + $n1)
        if ($n1 -ge 2) {
            [void](Invoke-HardReplug)
            Start-Sleep -Milliseconds 1500
        } else {
            Write-Log '  extend produced no second head, skipping PnP restart'
        }
        $cur = Find-TargetDevice
        if ($null -ne $cur) { $target = $cur.Device; $hzNow = $cur.HzList }
        Write-Log ('  round ' + $round + ' rates=[' + ($hzNow -join ',') + ']')
        if (-not ($hzNow -contains $TargetHz)) {
            $round = $round + 1
            continue
        }
    }

    # Target mode is enumerated: apply it directly.
    $rc1 = [Disp]::Apply($target, $Width, $Height, $TargetHz, $bppValue, [Disp]::CDS_UPDATEREGISTRY)
    Start-Sleep -Milliseconds $SettleMs
    Write-Log ('  round ' + $round + ' apply ' + $TargetHz + 'Hz rc=' + $rc1 + ' now=' + [Disp]::Current($target))
    if (([Disp]::CurrentHz($target)) -eq $TargetHz) {
        Start-Sleep -Milliseconds 1500
        if (([Disp]::CurrentHz($target)) -eq $TargetHz) {
            Write-Log ('SUCCESS  ' + $target + ' -> ' + [Disp]::Current($target) + ' (held)')
            exit 0
        }
        Write-Log '  held check failed'
    }

    # Not yet: soft retrain, but only while the target is still enumerated.
    $cur = Find-TargetDevice
    if ($null -ne $cur) { $target = $cur.Device; $hzNow = $cur.HzList }
    if ($hzNow -contains $TargetHz) {
        $res = Invoke-SoftReplug $target $TargetHz
        Write-Log ('  round ' + $round + ' soft rc=' + $res.Rc + ' now=' + $res.Now)
        if ($res.Hz -eq $TargetHz) {
            Start-Sleep -Milliseconds 1500
            if (([Disp]::CurrentHz($target)) -eq $TargetHz) {
                Write-Log ('SUCCESS  ' + $target + ' -> ' + [Disp]::Current($target) + ' (soft, held)')
                exit 0
            }
        }
    }

    if ($Hard -and $ExtendReplug) {
        [void](Invoke-HardReplug)
        Write-Log ('  round ' + $round + ' hard now=' + [Disp]::Current($target))
        if (([Disp]::CurrentHz($target)) -eq $TargetHz) {
            Start-Sleep -Milliseconds 1500
            if (([Disp]::CurrentHz($target)) -eq $TargetHz) {
                Write-Log ('SUCCESS  ' + $target + ' -> ' + [Disp]::Current($target) + ' (hard, held)')
                exit 0
            }
        }
    }

    $round = $round + 1
}

$cur = Find-TargetDevice
if ($null -ne $cur) {
    $rc = [Disp]::Apply($cur.Device, $Width, $Height, 60, 32, [Disp]::CDS_UPDATEREGISTRY)
    Start-Sleep -Milliseconds 1500
    Write-Log ('FAILED after ' + $Rounds + ' rounds; fell back to 4K60 rc=' + $rc + ' now=' + [Disp]::Current($cur.Device))
} else {
    Write-Log ('FAILED after ' + $Rounds + ' rounds; target device not present')
}
if ($ExtendReplug -and $screens -lt 2) {
    Write-Log 'restoring topology to external-only'
    & "$env:WINDIR\System32\DisplaySwitch.exe" /external 2>&1 | Out-Null
    Start-Sleep -Seconds 3
}

exit 2
