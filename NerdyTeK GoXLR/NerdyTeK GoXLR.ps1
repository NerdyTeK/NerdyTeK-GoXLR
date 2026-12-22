# NerdyTeK GoXLR - a cleaner control panel for the TC-Helicon GoXLR. Made by TeK.
#
# How it keeps your sound safe:
#   * PREVIEW (the default): it reads a COPY of your profile from the Preview folder next to this file and
#     shows it. Nothing in Preview can reach the GoXLR. Moving a slider here only moves it on screen.
#   * LIVE (off until you switch it on in Settings): it talks to GoXLR Utility, the free open-source GoXLR app,
#     at http://127.0.0.1:14564 on this PC, the same way GoXLR Utility's own window does. If GoXLR Utility
#     isn't running, Live simply waits and shows the preview.
#   * It never talks to the official GoXLR App, never touches drivers, and never edits Documents\GoXLR.
#
# How it gets on with your other audio apps (Discord, OBS, games, Apple Music, NerdyTeK Music...):
#   * The only Windows sound setting it can change is ONE program's volume or mute, on the Windows page, and
#     only when you move that slider or press that button. No default-device changes, no audio capture, no
#     exclusive mode. Your GoXLR's Windows devices (System, Game, Chat, Music, Sample, Chat Mic, Stream Mix)
#     stay exactly as they are, so every app keeps sending sound to the same place.
#   * Its hotkeys are OFF until you turn them on, and it tells you if another app already uses one.

$ErrorActionPreference = 'Stop'
$Version = '0.8.13'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem, System.Windows.Forms, System.Drawing

$Here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$DataDir = Join-Path $env:APPDATA 'NerdyTeK'
if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory -Path $DataDir | Out-Null }
$CfgPath = Join-Path $DataDir 'goxlr.json'
$LogPath = Join-Path $DataDir 'goxlr.log'
try { if ((Test-Path $LogPath) -and (Get-Item $LogPath).Length -gt 512KB) { Remove-Item $LogPath } } catch { }
function Log([string]$m) { try { Add-Content -Path $LogPath -Value ('{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $m) } catch { } }
Log "start $Version"

# one copy at a time: a named Mutex. Nothing else is ever closed. (A copy that crashed leaves the Mutex
# "abandoned": then this copy simply owns it.)
$Mutex = New-Object System.Threading.Mutex($false, 'NerdyTeK.GoXLR')
$got = $false
try { $got = $Mutex.WaitOne(1500) } catch [System.Threading.AbandonedMutexException] { $got = $true }
# a second start asks the open copy to come forward (a named signal: nothing is closed, nothing is forced)
$ShowSignal = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'NerdyTeK.GoXLR.Show')
if (-not $got) { Log 'already open: asked that copy to show its window'; $null = $ShowSignal.Set(); return }
# (0.8.9) "Switch to NerdyTeK GoXLR" / "Go back" ask an open copy to close itself (it saves and closes the normal
# way) before they change the Live setting, then start it fresh. A named signal: nothing is ever force-closed.
$CloseSignal = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'NerdyTeK.GoXLR.Close')
$null = $CloseSignal.Reset()      # a request left over from before this copy started is not for this copy

# --- the bits of Windows that PowerShell cannot reach on its own -------------------------------------------
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class NtGxWin {
    // (perf) hand back to Windows the memory this app is holding but not using. Windows does the same by itself
    // when a game needs memory; this just does it before anyone has to ask.
    [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    public static void Trim() { try { EmptyWorkingSet(GetCurrentProcess()); } catch { } }
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] static extern int SetWindowLong(IntPtr h, int i, int v);
    // a window the mouse goes straight through, that never takes focus and is not on the taskbar
    public static void ClickThrough(IntPtr h) {
        int ex = GetWindowLong(h, -20);
        SetWindowLong(h, -20, ex | 0x20 | 0x80 | 0x08000000 | 0x80000);
    }
    // clickable, but never takes focus from the game and is not on the taskbar
    public static void NoActivate(IntPtr h) {
        int ex = GetWindowLong(h, -20);
        SetWindowLong(h, -20, ex | 0x80 | 0x08000000);
    }
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    // (0.8.6) is this window still "always on top"? If Windows took that away, or force is set, put it back on top
    // (without moving it, resizing it or taking the keyboard). Returns true when it had been lost.
    public static bool KeepOnTop(IntPtr h, bool force) {
        bool lost = (GetWindowLong(h, -20) & 0x8) == 0;
        if (lost || force) SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
        return lost;
    }
}

// global hotkeys: a hidden window that hears WM_HOTKEY, on the same thread as the main window
public class NtGxHotkeys : NativeWindow, IDisposable {
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mod, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    public Action<int> OnPress;
    int count = 0;
    public NtGxHotkeys() { CreateHandle(new CreateParams()); }
    public bool Add(int id, uint mod, uint vk) { count = Math.Max(count, id); return RegisterHotKey(Handle, id, mod | 0x4000, vk); }
    public void Clear() { for (int i = 1; i <= count; i++) UnregisterHotKey(Handle, i); count = 0; }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x0312 && OnPress != null) { try { OnPress(m.WParam.ToInt32()); } catch { } }
        base.WndProc(ref m);
    }
    public void Dispose() { Clear(); DestroyHandle(); }
}
'@

# --- (0.7) the Windows page: what Windows itself is doing with sound --------------------------------------
# Read-only except for one program's volume and mute, and only when you move that slider or press that button.
# If this part fails to load, the rest of the app carries on and the page says so.
$SoundCs = @'
// What Windows itself is doing with sound, for the "Windows" page. It reads the playback and recording devices and
// every program's volume. The ONLY things it can change are one program's volume and one program's mute (the same
// two things the Windows volume mixer changes), and only when you move that slider or press that button.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace NtGxSound {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumeratorCo { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out int state);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey { public Guid fmtid; public int pid; }

    // big enough for a PROPVARIANT on 32-bit and 64-bit Windows
    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant {
        [FieldOffset(0)] public short vt;
        [FieldOffset(8)] public IntPtr p;
        [FieldOffset(16)] public IntPtr pad;
    }

    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetAt(int index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
    }

    // only the two "read" methods are used; the ones before them are listed so the table lines up
    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume {
        [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int GetChannelCount(out uint count);
        [PreserveSig] int SetMasterVolumeLevel(float level, ref Guid context);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid context);
        [PreserveSig] int GetMasterVolumeLevel(out float level);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
        [PreserveSig] int SetChannelVolumeLevel(uint channel, float level, ref Guid context);
        [PreserveSig] int SetChannelVolumeLevelScalar(uint channel, float level, ref Guid context);
        [PreserveSig] int GetChannelVolumeLevel(uint channel, out float level);
        [PreserveSig] int GetChannelVolumeLevelScalar(uint channel, out float level);
        [PreserveSig] int SetMute(int mute, ref Guid context);
        [PreserveSig] int GetMute(out int mute);
    }

    [ComImport, Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioMeterInformation {
        [PreserveSig] int GetPeakValue(out float peak);
    }

    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionManager2 {
        [PreserveSig] int GetAudioSessionControl(IntPtr sessionGuid, int flags, out IntPtr control);
        [PreserveSig] int GetSimpleAudioVolume(IntPtr sessionGuid, int flags, out IntPtr volume);
        [PreserveSig] int GetSessionEnumerator(out IAudioSessionEnumerator sessions);
    }

    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionEnumerator {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetSession(int index, out IAudioSessionControl2 session);
    }

    [ComImport, Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionControl2 {
        [PreserveSig] int GetState(out int state);
        [PreserveSig] int GetDisplayName(out IntPtr name);
        [PreserveSig] int SetDisplayName(IntPtr name, IntPtr context);
        [PreserveSig] int GetIconPath(out IntPtr path);
        [PreserveSig] int SetIconPath(IntPtr path, IntPtr context);
        [PreserveSig] int GetGroupingParam(out Guid group);
        [PreserveSig] int SetGroupingParam(IntPtr group, IntPtr context);
        [PreserveSig] int RegisterAudioSessionNotification(IntPtr client);
        [PreserveSig] int UnregisterAudioSessionNotification(IntPtr client);
        [PreserveSig] int GetSessionIdentifier(out IntPtr id);
        [PreserveSig] int GetSessionInstanceIdentifier(out IntPtr id);
        [PreserveSig] int GetProcessId(out uint pid);
    }

    [ComImport, Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISimpleAudioVolume {
        [PreserveSig] int SetMasterVolume(float level, ref Guid context);
        [PreserveSig] int GetMasterVolume(out float level);
        [PreserveSig] int SetMute(int mute, ref Guid context);
        [PreserveSig] int GetMute(out int mute);
    }

    public class Dev {
        public string Id = ""; public string Name = "";
        public bool IsDefault; public bool IsComm;
        public int Volume = -1; public bool Muted;
    }
    public class App {
        public string DeviceId = ""; public string Device = ""; public string Name = ""; public string Exe = "";
        public int Pid; public int Volume; public bool Muted; public bool Playing;
    }

    public static class Sound {
        public static string Error = "";
        static Guid ctx = Guid.Empty;
        static Dictionary<int, string[]> names = new Dictionary<int, string[]>();
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant v);

        static string NameOf(IMMDevice d) {
            try {
                IPropertyStore ps;
                if (d.OpenPropertyStore(0, out ps) != 0 || ps == null) return "";
                PropertyKey key = new PropertyKey();
                key.fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"); key.pid = 14;      // the device's friendly name
                PropVariant v;
                if (ps.GetValue(ref key, out v) != 0) return "";
                try { return (v.vt == 31 && v.p != IntPtr.Zero) ? Marshal.PtrToStringUni(v.p) : ""; }
                finally { PropVariantClear(ref v); }
            } catch { return ""; }
        }
        static string IdOf(IMMDevice d) { string id; return (d != null && d.GetId(out id) == 0 && id != null) ? id : ""; }
        static string DefaultId(IMMDeviceEnumerator en, int flow, int role) {
            IMMDevice d;
            return (en.GetDefaultAudioEndpoint(flow, role, out d) == 0 && d != null) ? IdOf(d) : "";
        }

        // flow 0 = playback, 1 = recording. Read-only.
        public static List<Dev> Devices(int flow) {
            List<Dev> list = new List<Dev>();
            try {
                IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCo();
                string def = DefaultId(en, flow, 0), comm = DefaultId(en, flow, 2);
                IMMDeviceCollection all;
                if (en.EnumAudioEndpoints(flow, 1, out all) != 0 || all == null) return list;
                uint n; all.GetCount(out n);
                Guid iid = typeof(IAudioEndpointVolume).GUID;
                for (uint i = 0; i < n; i++) {
                    IMMDevice dev;
                    if (all.Item(i, out dev) != 0 || dev == null) continue;
                    Dev x = new Dev();
                    x.Id = IdOf(dev); x.Name = NameOf(dev);
                    if (x.Name == "") x.Name = "Device " + (i + 1);
                    x.IsDefault = x.Id != "" && x.Id == def; x.IsComm = x.Id != "" && x.Id == comm;
                    object o;
                    if (dev.Activate(ref iid, 23, IntPtr.Zero, out o) == 0 && o != null) {
                        IAudioEndpointVolume ev = (IAudioEndpointVolume)o;
                        float lv; if (ev.GetMasterVolumeLevelScalar(out lv) == 0) x.Volume = (int)Math.Round(lv * 100);
                        int m; if (ev.GetMute(out m) == 0) x.Muted = m != 0;
                    }
                    list.Add(x);
                }
                Error = "";
            } catch (Exception ex) { Error = ex.Message; }
            return list;
        }

        delegate void Each(IMMDevice dev, IAudioSessionControl2 ctl, uint pid);
        static void Walk(Each f) {
            IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCo();
            IMMDeviceCollection all;
            if (en.EnumAudioEndpoints(0, 1, out all) != 0 || all == null) return;
            uint n; all.GetCount(out n);
            Guid iid = typeof(IAudioSessionManager2).GUID;
            for (uint i = 0; i < n; i++) {
                IMMDevice dev;
                if (all.Item(i, out dev) != 0 || dev == null) continue;
                object o;
                if (dev.Activate(ref iid, 23, IntPtr.Zero, out o) != 0 || o == null) continue;
                IAudioSessionEnumerator sessions;
                if (((IAudioSessionManager2)o).GetSessionEnumerator(out sessions) != 0 || sessions == null) continue;
                int count; sessions.GetCount(out count);
                for (int s = 0; s < count; s++) {
                    IAudioSessionControl2 ctl;
                    if (sessions.GetSession(s, out ctl) != 0 || ctl == null) continue;
                    uint pid; if (ctl.GetProcessId(out pid) != 0) pid = 0;
                    f(dev, ctl, pid);
                }
            }
        }

        // every program that has a volume in Windows right now, one line per program per playback device
        public static List<App> Apps() {
            List<App> list = new List<App>();
            Dictionary<int, bool> seen = new Dictionary<int, bool>();
            try {
                Walk(delegate(IMMDevice dev, IAudioSessionControl2 ctl, uint pid) {
                    int state; if (ctl.GetState(out state) != 0) state = 0;
                    if (state == 2) return;                                   // that program has gone
                    ISimpleAudioVolume vol = ctl as ISimpleAudioVolume;
                    if (vol == null) return;
                    string id = IdOf(dev);
                    foreach (App a in list) { if (a.Pid == (int)pid && a.DeviceId == id) { if (state == 1) a.Playing = true; return; } }
                    App x = new App();
                    x.DeviceId = id; x.Device = NameOf(dev); x.Pid = (int)pid; x.Playing = state == 1;
                    if (pid == 0) x.Name = "System sounds";
                    else {
                        // (0.8.10) looked up once per program, then remembered: asking Windows for a program's name reads the whole
                        // process list, and doing it for every entry every 2 s froze the window for a moment each time
                        string[] nm;
                        if (!names.TryGetValue((int)pid, out nm)) {
                            nm = new string[] { "", "Program " + pid };
                            try {
                                Process pr = Process.GetProcessById((int)pid);
                                nm[0] = pr.ProcessName; nm[1] = pr.ProcessName;
                                // the program's proper name, when Windows lets us read it
                                try { string d = pr.MainModule.FileVersionInfo.FileDescription; if (d != null && d.Trim().Length > 1) nm[1] = d.Trim(); } catch { }
                            } catch { }
                            names[(int)pid] = nm;
                        }
                        seen[(int)pid] = true;
                        x.Exe = nm[0]; x.Name = nm[1];
                    }
                    float lv; if (vol.GetMasterVolume(out lv) == 0) x.Volume = (int)Math.Round(lv * 100);
                    int m; if (vol.GetMute(out m) == 0) x.Muted = m != 0;
                    list.Add(x);
                });
                // forget programs that have gone, so a new program that gets an old number is looked up again
                List<int> gone = new List<int>();
                foreach (int k in names.Keys) { if (!seen.ContainsKey(k)) gone.Add(k); }
                foreach (int k in gone) names.Remove(k);
                Error = "";
            } catch (Exception ex) { Error = ex.Message; }
            return list;
        }

        // how loud each program and each device is right now, 0 to 1. Read-only (the same meters Windows draws).
        // Keys: "a|<pid>|<device id>" for a program on a device, "d|<device id>" for a device.
        public static Dictionary<string, float> Levels() {
            Dictionary<string, float> lv = new Dictionary<string, float>();
            try {
                Walk(delegate(IMMDevice dev, IAudioSessionControl2 ctl, uint pid) {
                    IAudioMeterInformation m = ctl as IAudioMeterInformation;
                    float p;
                    if (m == null || m.GetPeakValue(out p) != 0) return;
                    string key = "a|" + pid + "|" + IdOf(dev);
                    float old;
                    if (!lv.TryGetValue(key, out old) || p > old) lv[key] = p;
                });
                IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCo();
                Guid iid = typeof(IAudioMeterInformation).GUID;
                for (int flow = 0; flow < 2; flow++) {
                    IMMDeviceCollection all;
                    if (en.EnumAudioEndpoints(flow, 1, out all) != 0 || all == null) continue;
                    uint n; all.GetCount(out n);
                    for (uint i = 0; i < n; i++) {
                        IMMDevice dev;
                        if (all.Item(i, out dev) != 0 || dev == null) continue;
                        object o;
                        if (dev.Activate(ref iid, 23, IntPtr.Zero, out o) != 0 || o == null) continue;
                        float p;
                        if (((IAudioMeterInformation)o).GetPeakValue(out p) == 0) lv["d|" + IdOf(dev)] = p;
                    }
                }
            } catch (Exception ex) { Error = ex.Message; }
            return lv;
        }

        // one program's volume on one device, 0 to 100. Returns how many entries were set.
        public static int SetVolume(string deviceId, int pid, int percent) {
            int done = 0;
            float level = Math.Max(0f, Math.Min(1f, percent / 100f));
            try {
                Walk(delegate(IMMDevice dev, IAudioSessionControl2 ctl, uint p) {
                    if ((int)p != pid || IdOf(dev) != deviceId) return;
                    ISimpleAudioVolume vol = ctl as ISimpleAudioVolume;
                    if (vol != null && vol.SetMasterVolume(level, ref ctx) == 0) done++;
                });
                Error = "";
            } catch (Exception ex) { Error = ex.Message; }
            return done;
        }
        public static int SetMute(string deviceId, int pid, bool mute) {
            int done = 0;
            try {
                Walk(delegate(IMMDevice dev, IAudioSessionControl2 ctl, uint p) {
                    if ((int)p != pid || IdOf(dev) != deviceId) return;
                    ISimpleAudioVolume vol = ctl as ISimpleAudioVolume;
                    if (vol != null && vol.SetMute(mute ? 1 : 0, ref ctx) == 0) done++;
                });
                Error = "";
            } catch (Exception ex) { Error = ex.Message; }
            return done;
        }
    }
}
'@
$script:SoundOk = $false
try { Add-Type -TypeDefinition $SoundCs -ErrorAction Stop; $script:SoundOk = $true } catch { Log "windows page not loaded: $($_.Exception.Message)" }

# --- (0.8) "Report a problem" and "How to use": the same helper file every NerdyTeK Windows app carries --------
$script:SharedOk = $false
try { . (Join-Path $Here 'NerdyTeK.Shared.ps1'); $script:SharedOk = $true } catch { Log "shared helpers not loaded: $($_.Exception.Message)" }
$ReportWhere = 'paste it into a new issue on GitHub (the button below opens that page)'
$ReportUrl = 'https://github.com/NerdyTeK/NerdyTeK-GoXLR/issues/new'

# --- settings ------------------------------------------------------------------------------------------
# Everything that does something by itself starts OFF.
$Cfg = [ordered]@{
    theme = 'horde'; uiVersion = 0; live = $false; port = 14564; onTop = $false; page = 'Mixer'; scenes = @(); mini = $false; miniX = -1; miniY = -1
    startSmall = $true; miniFade = $true; link = $true; winW = 0; winH = 0; winX = -1; winY = -1; tray = $true; closeToTray = $false; hotkeys = $false; overlay = $true; startup = $false; reactMute = $true; reactFader = $true
    autoScenes = $false; gameRules = @(); noGameScene = ''; looks = @()
}
# (0.8.9) Settings are written to a temp file first and then swapped in, so a crash or a full disk can never leave a
# half-written goxlr.json (your scenes, game rules and looks live in it). The swap is tried again if another
# program is reading the file at that moment.
function Write-SafeFile([string]$path, [string]$text) {
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, $text, (New-Object Text.UTF8Encoding($true)))
    for ($i = 0; $i -lt 10; $i++) {
        try {
            if ([IO.File]::Exists($path)) { [IO.File]::Replace($tmp, $path, [NullString]::Value) } else { [IO.File]::Move($tmp, $path) }
            return
        } catch { if ($i -eq 9) { throw }; Start-Sleep -Milliseconds 30 }
    }
}
# A settings file that cannot be read is kept as goxlr.json.bad-<date> before anything else is saved, so your
# scenes and looks are never lost to a damaged file: they can still be copied back by hand.
function Keep-BadFile([string]$path) {
    try { $bad = '{0}.bad-{1:yyyyMMdd-HHmmss}' -f $path, (Get-Date); Copy-Item -LiteralPath $path -Destination $bad; Log "kept the unreadable settings file as $bad" }
    catch { Log "could not keep the unreadable settings file: $_" }
}
if (Test-Path $CfgPath) {
    try {
        $j = Get-Content -Path $CfgPath -Raw | ConvertFrom-Json
        if ($null -eq $j -or $j -isnot [System.Management.Automation.PSCustomObject]) { throw 'the file is empty or not settings' }
        foreach ($p in $j.PSObject.Properties) { if ($Cfg.Contains($p.Name)) { $Cfg[$p.Name] = $p.Value } }
    } catch { Log "settings unreadable, using defaults: $_"; Keep-BadFile $CfgPath }
}
$Cfg.scenes = @($Cfg.scenes | Where-Object { $_ })
$Cfg.gameRules = @($Cfg.gameRules | Where-Object { $_ })
$Cfg.looks = @($Cfg.looks | Where-Object { $_ })
function Save-Cfg { try { Write-SafeFile $CfgPath ($Cfg | ConvertTo-Json -Depth 10) } catch { Log "settings not saved: $_" } }

# --- names ---------------------------------------------------------------------------------------------
# looks (0.4): soft glass colors
$Themes = [ordered]@{
    # (0.7) follows NerdyTeK Music's own settings
    music    = @{ name = 'Same as NerdyTeK Music'; bg = '#0F0D0D'; card = '#2A2223'; hover = '#662E2B'; accent = '#FF4D4D'; gold = '#FFD12E'; text = '#F5F0E6'; dim = '#B8ADA3' }
    # (0.5.2) the same eight looks as NerdyTeK Music
    horde    = @{ name = 'Horde';    bg = '#0F0D0D'; card = '#2A2223'; hover = '#662E2B'; accent = '#FF4D4D'; gold = '#FFD12E'; text = '#F5F0E6'; dim = '#B8ADA3' }
    alliance = @{ name = 'Alliance'; bg = '#0D0E13'; card = '#1F2433'; hover = '#334D80'; accent = '#5B9BFF'; gold = '#F5D166'; text = '#EDF2FC'; dim = '#ADB5C7' }
    forsaken = @{ name = 'Forsaken'; bg = '#0B0F0D'; card = '#1C2620'; hover = '#36613F'; accent = '#7AE06A'; gold = '#B8FF9E'; text = '#E6F7E6'; dim = '#A8C2AD' }
    goblin   = @{ name = 'Goblin';   bg = '#0F0E0A'; card = '#29251A'; hover = '#66591F'; accent = '#FFD633'; gold = '#FFD633'; text = '#FAF2D6'; dim = '#C7BD99' }
    void     = @{ name = 'Void';     bg = '#0F0B14'; card = '#241C30'; hover = '#5C388A'; accent = '#B37DFF'; gold = '#D6A8FF'; text = '#F2EBFC'; dim = '#BDADD1' }
    forest   = @{ name = 'Forest';   bg = '#0B110B'; card = '#1C281B'; hover = '#3D6B38'; accent = '#8FCB5A'; gold = '#DBEB73'; text = '#EDFAE0'; dim = '#B3C7A3' }
    frost    = @{ name = 'Frost';    bg = '#0B0F14'; card = '#1A2430'; hover = '#33638C'; accent = '#66C8FF'; gold = '#B3EBFF'; text = '#EDF7FF'; dim = '#ADC2D1' }
    graphite = @{ name = 'Graphite'; bg = '#121214'; card = '#25262B'; hover = '#575C6B'; accent = '#C8C8D2'; gold = '#E6E6F0'; text = '#F2F4FA'; dim = '#B3B5C2' }
    # (0.5.3) louder looks
    neon     = @{ name = 'Neon';       bg = '#07060B'; card = '#17131F'; hover = '#4A1D5C'; accent = '#FF2D95'; gold = '#00E5FF'; text = '#F6F0FF'; dim = '#A99CC2' }
    synth    = @{ name = 'Synthwave';  bg = '#120A1F'; card = '#24143A'; hover = '#5A2A8A'; accent = '#FF6AD5'; gold = '#FFD166'; text = '#F7EEFF'; dim = '#B7A3D6' }
    cyber    = @{ name = 'Cyber';      bg = '#0A0A08'; card = '#1C1C14'; hover = '#5C5A14'; accent = '#FCEE0A'; gold = '#00F0FF'; text = '#F5F5E6'; dim = '#B5B59A' }
    ocean    = @{ name = 'Deep Sea';   bg = '#06101A'; card = '#0F2233'; hover = '#1F5A7A'; accent = '#19D3DA'; gold = '#7CF7C9'; text = '#E8F7FF'; dim = '#9DB9C9' }
    ember    = @{ name = 'Ember';      bg = '#120906'; card = '#2A1610'; hover = '#7A2E12'; accent = '#FF6A1A'; gold = '#FFC247'; text = '#FFF1E6'; dim = '#C9A893' }
    toxic    = @{ name = 'Toxic';      bg = '#070B06'; card = '#142012'; hover = '#2F6B1A'; accent = '#39FF14'; gold = '#D4FF3A'; text = '#EEFFE8'; dim = '#A3C29A' }
    blood    = @{ name = 'Blood Moon'; bg = '#0C0507'; card = '#220E13'; hover = '#6B1524'; accent = '#E0113C'; gold = '#FF8FA3'; text = '#FFECEF'; dim = '#C79AA3'; ink = '#FFFFFF' }
    ice      = @{ name = 'Ice';        bg = '#0A0F14'; card = '#18222E'; hover = '#2E5C80'; accent = '#9BE7FF'; gold = '#FFFFFF'; text = '#F0FAFF'; dim = '#A9BECC' }
    royal    = @{ name = 'Royal';      bg = '#0B0914'; card = '#1B1733'; hover = '#3B2F8A'; accent = '#7C5CFF'; gold = '#FFD700'; text = '#F1EEFF'; dim = '#ABA4CC'; ink = '#FFFFFF' }
    # two looks that move: Rainbow slowly flows through every color; My GoXLR takes the color of your GoXLR's lights
    rainbow  = @{ name = 'Rainbow (flows)';        flow = $true;   bg = '#0B0B0E'; card = '#1D1D24'; hover = '#3A3A4A'; accent = '#FF4D4D'; gold = '#FFFFFF'; text = '#F5F5F7'; dim = '#A8A8B5' }
    goxlr    = @{ name = 'My GoXLR (its lights)';  follow = $true; bg = '#0C0C0F'; card = '#1E1E25'; hover = '#3C3C4C'; accent = '#00FFFF'; gold = '#FFFFFF'; text = '#F5F5F7'; dim = '#A8A8B5' }
    # the glass looks from 0.4 / 0.5
    glass    = @{ glass = $true; name = 'Glass';    bg = '#16171C'; card = '#23252D'; hover = '#33384A'; accent = '#0A84FF'; gold = '#64D2FF'; text = '#F5F5F7'; dim = '#A1A1AA'; ink = '#FFFFFF' }
    light    = @{ glass = $true; name = 'Light';    bg = '#F2F2F7'; card = '#FFFFFF'; hover = '#E1E7F2'; accent = '#007AFF'; gold = '#FF9500'; text = '#1C1C1E'; dim = '#6E6E73'; ink = '#FFFFFF'; light = $true }
    midnight = @{ glass = $true; name = 'Midnight'; bg = '#0B0D14'; card = '#161A26'; hover = '#262D45'; accent = '#5E5CE6'; gold = '#BF5AF2'; text = '#F2F2F7'; dim = '#9A9AB0'; ink = '#FFFFFF' }
    smoke    = @{ glass = $true; name = 'Smoke'; bg = '#1C1C1E'; card = '#2C2C2E'; hover = '#3A3A3C'; accent = '#AEAEB2'; gold = '#E5E5EA'; text = '#F2F2F7'; dim = '#AEAEB2' }
    mint     = @{ glass = $true; name = 'Mint';     bg = '#0E1614'; card = '#18241F'; hover = '#24403A'; accent = '#30D158'; gold = '#66D4CF'; text = '#F2FBF7'; dim = '#9FB8AF' }
    sunset   = @{ glass = $true; name = 'Sunset';   bg = '#17110F'; card = '#261B18'; hover = '#4A2C24'; accent = '#FF9F0A'; gold = '#FF6961'; text = '#FFF6F0'; dim = '#C2ADA3' }
}
if ([int]$Cfg.uiVersion -lt 52) { $Cfg.theme = 'horde'; $Cfg.uiVersion = 52 }      # once: start on the Music player's look
# once: match NerdyTeK Music, and no "MIC MUTED" tag on top of the screen (the small panel's mic button shows it)
if ([int]$Cfg.uiVersion -lt 70) { $Cfg.theme = 'music'; $Cfg.overlay = $false; $Cfg.uiVersion = 70 }
if (-not $Themes.Contains([string]$Cfg.theme)) { $Cfg.theme = 'music' }   # an old WoW theme name from 0.3
# GoXLR Utility's names (the keys) and what we call them on screen (the values)
$Channels = [ordered]@{ Mic = 'Mic'; Chat = 'Voice Chat'; Music = 'Music'; Game = 'Game'; Console = 'Console'; LineIn = 'Line In'
                        System = 'System'; Sample = 'Samples'; Headphones = 'Headphones'; LineOut = 'Line Out'; MicMonitor = 'Mic Monitor' }
$Inputs  = [ordered]@{ Microphone = 'Mic'; Chat = 'Voice Chat'; Music = 'Music'; Game = 'Game'; Console = 'Console'; LineIn = 'Line In'; System = 'System'; Samples = 'Samples' }
$Outputs = [ordered]@{ Headphones = 'Headphones'; BroadcastMix = 'Stream'; ChatMic = 'Voice Chat'; Sampler = 'Sampler'; LineOut = 'Line Out' }
$OutputWhy = @{ Headphones = 'you hear it in your headphones'; BroadcastMix = 'your stream and recordings hear it'
                ChatMic = 'people in your voice chat hear it'; Sampler = 'the sampler can record it'; LineOut = 'it plays out of the Line Out jack' }
$MuteOrder = @('All', 'ToStream', 'ToVoiceChat', 'ToPhones', 'ToLineOut', 'ToStream2', 'ToStreams')
$MuteWords = [ordered]@{ All = 'everything'; ToStream = 'stream only'; ToVoiceChat = 'voice chat only'; ToPhones = 'headphones only'
                         ToLineOut = 'line out only'; ToStream2 = 'stream 2 only'; ToStreams = 'both streams' }
$MuteChoices = [ordered]@{ All = 'Everything'; ToStream = 'Stream'; ToVoiceChat = 'Voice chat'; ToPhones = 'Headphones'; ToLineOut = 'Line out' }
$Letters = @('A', 'B', 'C', 'D')
$Pads    = [ordered]@{ TopLeft = 'Top left'; TopRight = 'Top right'; BottomLeft = 'Bottom left'; BottomRight = 'Bottom right' }
$PadModes = [ordered]@{ PlayNext = 'Play next'; PlayStop = 'Play / stop'; PlayFade = 'Play / fade out'; StopOnRelease = 'Hold to play' }
$EqBands = [ordered]@{ '31Hz' = 'Equalizer31Hz'; '63Hz' = 'Equalizer63Hz'; '125Hz' = 'Equalizer125Hz'; '250Hz' = 'Equalizer250Hz'; '500Hz' = 'Equalizer500Hz'
                       '1kHz' = 'Equalizer1KHz'; '2kHz' = 'Equalizer2KHz'; '4kHz' = 'Equalizer4KHz'; '8kHz' = 'Equalizer8KHz'; '16kHz' = 'Equalizer16KHz' }
$EqWords = @{ '31Hz' = 'deep rumble'; '63Hz' = 'bass'; '125Hz' = 'body / warmth'; '250Hz' = 'boom / mud'; '500Hz' = 'boxy sound'
              '1kHz' = 'nasal / honk'; '2kHz' = 'clarity'; '4kHz' = 'presence / bite'; '8kHz' = 'crisp S sounds'; '16kHz' = 'air / sparkle' }
$RatioNames = @('Ratio1_0', 'Ratio1_1', 'Ratio1_2', 'Ratio1_4', 'Ratio1_6', 'Ratio1_8', 'Ratio2_0', 'Ratio2_5', 'Ratio3_2', 'Ratio4_0', 'Ratio5_6', 'Ratio8_0', 'Ratio16_0', 'Ratio32_0')
$RatioChoices = [ordered]@{}; for ($i = 0; $i -lt $RatioNames.Count; $i++) { $RatioChoices["$i"] = (($RatioNames[$i] -replace '^Ratio', '' -replace '_0$', '' -replace '_', '.') + ':1') }
$ReverbStyles = [ordered]@{ Library = 'Library'; DarkBloom = 'Dark Bloom'; MusicClub = 'Music Club'; RealPlate = 'Real Plate'; Chapel = 'Chapel'; HockeyArena = 'Hockey Arena' }
$EchoStyles   = [ordered]@{ Quarter = 'Quarter'; Eighth = 'Eighth'; Triplet = 'Triplet'; PingPong = 'Ping Pong'; ClassicSlap = 'Classic Slap'; MultiTap = 'Multi Tap' }
$PitchStyles  = [ordered]@{ Narrow = 'Narrow'; Wide = 'Wide' }
$GenderStyles = [ordered]@{ Narrow = 'Narrow'; Medium = 'Medium'; Wide = 'Wide' }
$MegaStyles   = [ordered]@{ Megaphone = 'Megaphone'; Radio = 'Radio'; OnThePhone = 'On the phone'; Overdrive = 'Overdrive'; BuzzCutt = 'Buzz Cutt'; Tweed = 'Tweed' }
$RobotStyles  = [ordered]@{ Robot1 = 'Robot 1'; Robot2 = 'Robot 2'; Robot3 = 'Robot 3' }
$TuneStyles   = [ordered]@{ Natural = 'Natural'; Medium = 'Medium'; Hard = 'Hard' }
$TuneSources  = [ordered]@{ All = 'Everything'; Music = 'Music'; Game = 'Game'; LineIn = 'Line In'; System = 'System' }
$FaderStyles  = [ordered]@{ TwoColour = 'Two colors'; Gradient = 'Gradient'; Meter = 'Meter'; GradientMeter = 'Gradient + meter' }
$AnimModes   = [ordered]@{ None = 'No animation'; Simple = 'Simple'; Ripple = 'Ripple'; RetroRainbow = 'Retro rainbow'; RainbowDark = 'Rainbow (dark)'; RainbowBright = 'Rainbow (bright)' }
$AnimDirs    = [ordered]@{ Down = 'Down'; Up = 'Up'; Off = 'Still' }
$OffStyles   = [ordered]@{ Dimmed = 'Dim the on color'; Colour2 = 'Use the off color'; DimmedColour2 = 'Dim the off color' }
# the buttons whose lights you can set. The first three are groups (all the mute buttons, all six effect presets,
# the four effect buttons); the others are single buttons. The value is what we call it on screen.
$LightButtons = [ordered]@{ FaderMute = 'Fader mute buttons'; Cough = 'Cough button'; Bleep = 'Bleep button'
                            EffectSelector = 'Effect preset buttons (1-6)'; EffectTypes = 'Effect buttons (megaphone, robot, hard tune)'; EffectFx = 'FX button' }
$LightGroups = @('FaderMute', 'EffectSelector', 'EffectTypes')
$LightSimple = [ordered]@{ Accent = 'GoXLR logo'; Scribble1 = 'Screen A'; Scribble2 = 'Screen B'; Scribble3 = 'Screen C'; Scribble4 = 'Screen D' }
$Palette = @('#FF0000', '#FF4D4D', '#FF8A1F', '#FFD12E', '#5BE05B', '#008000', '#00FFFF', '#3FD6E0', '#5B9BFF', '#003FFA', '#B37DFF', '#B400FF', '#FF6FB5', '#FFFFFF', '#000000')

# --- the state everything on screen is drawn from (the same shape for Preview and Live) -------------------
function New-State {
    $st = @{
        source = 'preview'; profile = ''; mic_profile = ''; device = 'Full'; profiles = @(); when = ''
        volumes = [ordered]@{}; faders = @(); router = [ordered]@{}
        cough = @{ is_toggle = $true; mute_fn = 'All'; muted = $false }
        mic = @{ type = 'Dynamic'; gain = 0; eq = [ordered]@{}; gate = @{ enabled = $false; threshold = 0; atten = 0 }; comp = @{ threshold = 0; ratio = 0; makeup = 0 }; deess = 0 }
        effects = @{ known = $false; enabled = $false; active = 1; names = @('', '', '', '', '', '')
                     reverb = @{ style = 'Library'; amount = 0 }; echo = @{ style = 'Quarter'; amount = 0 }
                     pitch = @{ style = 'Narrow'; amount = 0 }; gender = @{ style = 'Narrow'; amount = 0 }
                     mega = @{ on = $false; style = 'Megaphone'; amount = 0 }; robot = @{ on = $false; style = 'Robot1' }
                     tune = @{ on = $false; style = 'Natural'; amount = 0; source = 'All' } }
        sampler = @{ known = $false; active = 'A'; banks = @{}; modes = @{} }
        lighting = @{ global = '#00FFFF'; faders = @{}
                      anim = @{ supported = $true; mode = 'None'; mod1 = 0; mod2 = 0; dir = 'Down' }
                      buttons = @{}; simple = @{} }
    }
    foreach ($c in $Channels.Keys) { $st.volumes[$c] = 0 }
    foreach ($l in $Letters) {
        $st.faders += @{ letter = $l; channel = 'Mic'; text = ''; colour = '#FFFFFF'; mute_fn = 'All'; muted = $false }
        $st.lighting.faders[$l] = @{ top = '#000000'; bottom = '#FFFFFF'; style = 'Gradient' }
    }
    foreach ($b in $LightButtons.Keys) { $st.lighting.buttons[$b] = @{ on = '#FF0000'; off = '#008000'; offstyle = 'Dimmed' } }
    foreach ($t in $LightSimple.Keys) { $st.lighting.simple[$t] = '#FFFFFF' }
    foreach ($i in $Inputs.Keys) { $st.router[$i] = [ordered]@{}; foreach ($o in $Outputs.Keys) { $st.router[$i][$o] = $false } }
    foreach ($b in 'A', 'B', 'C') { $st.sampler.banks[$b] = @{}; $st.sampler.modes[$b] = @{}; foreach ($p in $Pads.Keys) { $st.sampler.banks[$b][$p] = @(); $st.sampler.modes[$b][$p] = 'PlayNext' } }
    foreach ($k in $EqBands.Keys) { $st.mic.eq[$k] = 0 }
    return $st
}

# --- Preview: read the COPY of the profile in the Preview folder (read-only) ------------------------------
function A($node, [string]$name) { if ($null -eq $node) { return '' }; return [string]$node.GetAttribute($name) }
function Hex-Of([string]$argb) { if ($argb.Length -eq 8) { return '#' + $argb.Substring(2) }; if ($argb.Length -eq 6) { return '#' + $argb }; return '' }
function Num([string]$v, [double]$default = 0) { if ($v -match '^-?\d+(\.\d+)?$') { return [double]$v }; return $default }
function Pick($map, [string]$index, [string]$default) { $keys = @($map.Keys); if ($index -match '^\d+$' -and [int]$index -lt $keys.Count) { return [string]$keys[[int]$index] }; return $default }
function Mute-FromText([string]$t) {
    switch -Regex ($t) {
        'Streams'  { return 'ToStreams' }
        'Stream 2' { return 'ToStream2' }
        'Stream'   { return 'ToStream' }
        'Chat'     { return 'ToVoiceChat' }
        'Phones'   { return 'ToPhones' }
        'Line Out' { return 'ToLineOut' }
        default    { return 'All' }
    }
}

function Load-Preview {
    $st = New-State
    $dir = Join-Path $Here 'Preview'
    if (-not (Test-Path -LiteralPath $dir)) {
        Log 'no Preview folder'
        $st.profile = '(no profile copy)'; $st.problem = "The Preview folder is missing. Make a folder called Preview next to this app and put a COPY of your .goxlr profile in it (from Documents\GoXLR\Profiles)."
        return $st
    }
    $prof = Get-ChildItem -LiteralPath $dir -Filter '*.goxlr' -ErrorAction SilentlyContinue | Sort-Object { $_.Name -ne 'default.goxlr' }, Name | Select-Object -First 1
    if (-not $prof) {
        Log 'no profile in Preview'
        $st.profile = '(no profile copy)'; $st.problem = "No profile copy in the Preview folder. Copy your .goxlr profile from Documents\GoXLR\Profiles into $dir. Copy it: never move the original."
        return $st
    }
    $st.profile = [IO.Path]::GetFileNameWithoutExtension($prof.Name)
    $st.when = $prof.LastWriteTime.ToString('d MMM yyyy')
    $txt = $null
    try {
        $zip = [IO.Compression.ZipFile]::OpenRead($prof.FullName)
        try {
            $entry = $zip.GetEntry('profile.xml')
            if (-not $entry) { throw 'it has no profile.xml inside' }
            $sr = New-Object IO.StreamReader($entry.Open())
            $txt = $sr.ReadToEnd(); $sr.Dispose()
        } finally { $zip.Dispose() }
        $x = New-Object Xml.XmlDocument; $x.LoadXml($txt); $r = $x.DocumentElement
    } catch {
        Log "profile copy unreadable ($($prof.Name)): $_"
        $st.problem = "Couldn't read $($prof.Name) in the Preview folder ($($_.Exception.Message)). It may be damaged: copy it again from Documents\GoXLR\Profiles."
        return $st
    }
    $mt = $r.SelectSingleNode('mixerTree')

    $volKey = @{ Mic = 'micLevel'; Chat = 'chatLevel'; Music = 'musicLevel'; Game = 'gameLevel'; Console = 'consoleLevel'; LineIn = 'lineInLevel'
                 System = 'systemLevel'; Sample = 'sampleLevel'; Headphones = 'headphoneLevel'; LineOut = 'lineOutLevel'; MicMonitor = 'mic2headphoneSubLevel' }
    foreach ($c in $Channels.Keys) { $v = A $mt $volKey[$c]; if ($v -match '^\d+$') { $st.volumes[$c] = [int]$v } }

    # which channel each fader controls: the official app numbers them in this order
    $byIndex = @{ '0' = 'Mic'; '1' = 'Chat'; '2' = 'Music'; '3' = 'Game'; '4' = 'Console'; '5' = 'LineIn'; '6' = 'System'; '7' = 'Sample'; '8' = 'Headphones'; '9' = 'LineOut' }
    $styleOf = @{ TWO_COLOUR = 'TwoColour'; GRADIENT = 'Gradient'; METER = 'Meter'; GRADIENT_METER = 'GradientMeter' }
    for ($i = 0; $i -lt 4; $i++) {
        $f = $st.faders[$i]; $n = $i + 1; $l = $Letters[$i]
        $fm = $r.SelectSingleNode("FaderMeter$i"); $sc = $r.SelectSingleNode("scribble$n"); $mu = $r.SelectSingleNode("mute$n")
        $c = $byIndex[(A $fm "FaderMeter${i}listIndex")]; if ($c) { $f.channel = $c }
        $top = Hex-Of (A $fm "FaderMeter${i}colour0"); $bot = Hex-Of (A $fm "FaderMeter${i}colour1")
        if ($top) { $st.lighting.faders[$l].top = $top }
        if ($bot) { $st.lighting.faders[$l].bottom = $bot }
        $sty = $styleOf[(A $fm "FaderMeter${i}Display")]; if ($sty) { $st.lighting.faders[$l].style = $sty }
        $f.colour = $(if ($bot -and $bot -ne '#000000') { $bot } elseif ($top) { $top } else { '#FFFFFF' })
        $f.text = A $sc "scribble${n}string1"
        $f.mute_fn = Mute-FromText (A $mu "mute${n}Function")
        $f.muted = ((A $mu "mute${n}state") -notin @('', '0'))
    }
    $g = Hex-Of (A $r.SelectSingleNode('globalColour') 'globalColourcolour0'); if ($g) { $st.lighting.global = $g }
    # button lights: on color, off color and what the button shows when off
    $offOf = @{ DIMMED = 'Dimmed'; COLOUR2 = 'Colour2'; DIMMED_COLOUR2 = 'DimmedColour2' }
    $nodeOf = @{ FaderMute = 'mute1'; Cough = 'muteChat'; Bleep = 'swear'; EffectSelector = 'effects1'; EffectTypes = 'megaphoneEffect'; EffectFx = 'fxClear' }
    foreach ($b in $LightButtons.Keys) {
        $nn = $nodeOf[$b]; $node = $r.SelectSingleNode($nn); $lb = $st.lighting.buttons[$b]
        $c0 = Hex-Of (A $node "${nn}colour0"); if ($c0) { $lb.on = $c0 }
        $c1 = Hex-Of (A $node "${nn}colour1"); if ($c1) { $lb.off = $c1 }
        $os = $offOf[(A $node "${nn}offStyle")]; if ($os) { $lb.offstyle = $os }
    }
    $lg = Hex-Of (A $r.SelectSingleNode('logoX') 'logoXcolour0'); if ($lg) { $st.lighting.simple.Accent = $lg }
    for ($i = 1; $i -le 4; $i++) { $sc = Hex-Of (A $r.SelectSingleNode("scribble$i") "scribble${i}colour0"); if ($sc) { $st.lighting.simple["Scribble$i"] = $sc } }
    $am = A $r.SelectSingleNode('animationTree') 'animationMode'
    $amList = @('RetroRainbow', 'RainbowDark', 'RainbowBright', 'Simple', 'Ripple', 'None')
    if ($am -match '^\d+$' -and [int]$am -lt $amList.Count) { $st.lighting.anim.mode = $amList[[int]$am] }

    $inPre = @{ Microphone = 'mic'; Chat = 'chat'; Music = 'music'; Game = 'game'; Console = 'console'; LineIn = 'lineIn'; System = 'system'; Samples = 'sample' }
    $outSuf = @{ Headphones = 'HP'; BroadcastMix = 'Stream'; ChatMic = 'Chat'; Sampler = 'Sampler'; LineOut = 'LineOut' }
    foreach ($in in $Inputs.Keys) { foreach ($o in $Outputs.Keys) { $v = A $mt ($inPre[$in] + 'To' + $outSuf[$o]); $st.router[$in][$o] = ($v -ne '' -and $v -ne '0') } }

    $mc = $r.SelectSingleNode('muteChat')
    $st.cough.is_toggle = ((A $mc 'coughButtonToggleSetting') -ne '0')
    $src = A $mc 'coughButtonMuteSourceSelection'
    if ($src -match '^\d+$' -and [int]$src -lt $MuteOrder.Count) { $st.cough.mute_fn = $MuteOrder[[int]$src] }
    $st.cough.muted = ((A $mc 'muteChatstate') -notin @('', '0'))

    # effects: the names of the six presets, which one is active, and that preset's settings
    $fx = $st.effects; $fx.known = $true
    for ($i = 1; $i -le 6; $i++) {
        $e = $r.SelectSingleNode("effects$i")
        $fx.names[$i - 1] = A $e "effects${i}Name"
        if ((A $e "effects${i}state") -eq '1') { $fx.active = $i }
    }
    $n = $fx.active
    $fx.enabled = ((A $r.SelectSingleNode('fxClear') 'fxClearstate') -eq '1')
    $rv = $r.SelectSingleNode("reverbEncoder/reverbEncoderpreset$n")
    $fx.reverb.style = Pick $ReverbStyles (A $rv 'REVERB_STYLE') 'Library'
    $fx.reverb.amount = [int][Math]::Round((Num (A $rv 'REVERB_KNOB_POSITION')) / 24.0 * 100)
    $ec = $r.SelectSingleNode("echoEncoder/echoEncoderpreset$n")
    $fx.echo.style = Pick $EchoStyles (A $ec 'DELAY_STYLE') 'Quarter'
    $fx.echo.amount = [int][Math]::Round((Num (A $ec 'DELAY_KNOB_POSITION')) / 24.0 * 100)
    $pt = $r.SelectSingleNode("pitchEncoder/pitchEncoderpreset$n")
    $fx.pitch.style = Pick $PitchStyles (A $pt 'PITCH_STYLE') 'Narrow'
    $fx.pitch.amount = [int](Num (A $pt 'PITCH_KNOB_POSITION'))
    $gn = $r.SelectSingleNode("genderEncoder/genderEncoderpreset$n")
    $fx.gender.style = Pick $GenderStyles (A $gn 'GENDER_STYLE') 'Narrow'
    $gk = Num (A $gn 'GENDER_KNOB_POSITION')
    $fx.gender.amount = [int][Math]::Round($(switch ($fx.gender.style) { 'Narrow' { $gk / 2 } 'Medium' { $gk / 0.96 } default { $gk / 0.48 } }))
    $mg = $r.SelectSingleNode("megaphoneEffect/megaphoneEffectpreset$n")
    $fx.mega.on = ((A $r.SelectSingleNode('megaphoneEffect') 'megaphoneEffectstate') -eq '1')
    $fx.mega.style = Pick $MegaStyles (A $mg 'MEGAPHONE_STYLE') 'Megaphone'
    $fx.mega.amount = [int](Num (A $mg 'TRANS_DIST_AMT'))
    $rb = $r.SelectSingleNode("robotEffect/robotEffectpreset$n")
    $fx.robot.on = ((A $r.SelectSingleNode('robotEffect') 'robotEffectstate') -eq '1')
    $fx.robot.style = Pick $RobotStyles (A $rb 'ROBOT_STYLE') 'Robot1'
    $ht = $r.SelectSingleNode("hardtuneEffect/hardtuneEffectpreset$n")
    $fx.tune.on = ((A $r.SelectSingleNode('hardtuneEffect') 'hardtuneEffectstate') -eq '1')
    $fx.tune.style = Pick $TuneStyles (A $ht 'HARDTUNE_STYLE') 'Natural'
    $fx.tune.amount = [int](Num (A $ht 'HARDTUNE_AMOUNT'))
    $srcName = @{ ALL = 'All'; MUSIC = 'Music'; GAME = 'Game'; LINEIN = 'LineIn'; SYSTEM = 'System' }[(A $ht 'HARDTUNE_SOURCE')]
    if ($srcName) { $fx.tune.source = $srcName }

    $st.sampler.known = $true
    foreach ($b in 'A', 'B', 'C') { if ((A $r.SelectSingleNode("sampleBank$b") "sampleBank${b}state") -eq '1') { $st.sampler.active = $b } }
    foreach ($p in $Pads.Keys) {
        $pn = $r.SelectSingleNode("sample$p")
        foreach ($b in 'A', 'B', 'C') {
            $names = @()
            $stack = $(if ($pn) { $pn.SelectSingleNode("sampleStack$b") })
            if ($stack) {
                foreach ($at in $stack.Attributes) { if ($at.Name -match '^track_\d+$') { $names += [string]$at.Value } }
                $st.sampler.modes[$b][$p] = Pick $PadModes (A $stack 'playbackMode') 'PlayNext'
            }
            $st.sampler.banks[$b][$p] = $names
        }
    }

    $micFile = Get-ChildItem -Path $dir -Filter '*.goxlrMicProfile' -ErrorAction SilentlyContinue | Sort-Object { $_.Name -ne 'DEFAULT.goxlrMicProfile' }, Name | Select-Object -First 1
    if ($micFile) {
        $st.mic_profile = [IO.Path]::GetFileNameWithoutExtension($micFile.Name)
        $mx = New-Object Xml.XmlDocument; $mx.Load($micFile.FullName)
        $d = $mx.DocumentElement.SelectSingleNode('dspTreeMicProfile'); $su = $mx.DocumentElement.SelectSingleNode('setupTreeMicProfile')
        $t = A $su 'MIC_TYPE'; if ($t -match '^[0-2]$') { $st.mic.type = @('Dynamic', 'Condenser', 'Jack')[[int]$t] }
        $gk = @{ Dynamic = 'DYNAMIC_MIC_GAIN'; Condenser = 'CONDENSER_MIC_GAIN'; Jack = 'TRS_MIC_GAIN' }[$st.mic.type]
        $gv = A $su $gk; if ($gv -match '^\d+$') { $st.mic.gain = [int]([long]$gv / 65536) }
        $eqKey = @{ '31Hz' = 'MIC_EQ_31.5HZ_GAIN'; '63Hz' = 'MIC_EQ_63HZ_GAIN'; '125Hz' = 'MIC_EQ_125HZ_GAIN'; '250Hz' = 'MIC_EQ_250HZ_GAIN'; '500Hz' = 'MIC_EQ_500HZ_GAIN'
                    '1kHz' = 'MIC_EQ_1KHZ_GAIN'; '2kHz' = 'MIC_EQ_2KHZ_GAIN'; '4kHz' = 'MIC_EQ_4KHZ_GAIN'; '8kHz' = 'MIC_EQ_8KHZ_GAIN'; '16kHz' = 'MIC_EQ_16KHZ_GAIN' }
        foreach ($k in $EqBands.Keys) { $st.mic.eq[$k] = [int](Num (A $d $eqKey[$k])) }
        $st.mic.gate.enabled   = ((A $d 'MIC_GATE_ENABLE') -eq '1')
        $st.mic.gate.threshold = [int](Num (A $d 'MIC_GATE_THRESOLD'))
        $st.mic.gate.atten     = [int](Num (A $d 'MIC_GATE_ATTEN'))
        $st.mic.comp.threshold = [int](Num (A $d 'MIC_COMP_THRESHOLD'))
        $ri = [int](Num (A $d 'MIC_COMP_RATIO')); if ($ri -ge 0 -and $ri -lt $RatioNames.Count) { $st.mic.comp.ratio = $ri }
        $st.mic.comp.makeup    = [int](Num (A $d 'MIC_COMP_MAKEUPGAIN'))
        $st.mic.deess          = [int](Num (A $d 'MIC_DEESS_AMOUNT'))
    }
    Log "preview loaded: $($prof.Name)"
    return $st
}

# Preview, never closing the app: anything else that goes wrong reading the copy is said, not thrown
function Safe-Preview {
    try { return (Load-Preview) } catch {
        Log "preview: $_"
        $st = New-State; $st.profile = '(no profile copy)'
        $st.problem = "Couldn't show the profile copy in the Preview folder: $($_.Exception.Message)"
        return $st
    }
}

# --- Live: GoXLR Utility on this PC only ---------------------------------------------------------------
$script:Connected = $false
$script:Serial = ''
$script:SessionId = 0
$script:NextTry = [DateTime]::MinValue
$script:LastSig = ''
$script:LastVolSend = [DateTime]::MinValue
$script:LastRest = ''; $script:FullUntil = [DateTime]::MinValue; $script:LastFull = [DateTime]::MinValue
# (0.4) The window never waits for GoXLR Utility: a helper thread sends every request, one at a time and in
# order, each with a 1.5 second limit, and leaves the answers here. The window picks them up on its timer.
$Net = [hashtable]::Synchronized(@{
    stop = $false; live = [bool]$Cfg.live; port = [int]$Cfg.port; serial = ''
    sends = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    refused = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    wantStatus = $false; pack = $null; statusSeq = 0
    wantMic = $false; mic = -1.0; micSeq = 0; lost = ''
})
$NetScript = @'
$ErrorActionPreference = 'Stop'
function Post([string]$json) {
    $body = [Text.Encoding]::UTF8.GetBytes($json)
    $w = [Net.HttpWebRequest]::Create("http://127.0.0.1:$([int]$Net.port)/api/command")
    $w.Method = 'POST'; $w.ContentType = 'application/json'; $w.Timeout = 1500; $w.ReadWriteTimeout = 1500; $w.Proxy = $null
    $w.ContentLength = $body.Length
    $s = $w.GetRequestStream(); $s.Write($body, 0, $body.Length); $s.Close()
    $resp = $w.GetResponse()
    try { $sr = New-Object IO.StreamReader($resp.GetResponseStream()); $txt = $sr.ReadToEnd(); $sr.Dispose() } finally { $resp.Close() }
    return $txt
}
$lastTxt = ''; $lastObj = $null; $lastRest = ''
while (-not $Net.stop) {
    $did = $false
    $json = $null
    while ($Net.sends.TryDequeue([ref]$json)) {
        $did = $true
        if (-not $Net.live) { continue }          # Live was switched off: nothing still waiting is sent
        try {
            $r = (Post $json) | ConvertFrom-Json
            if ($r -isnot [string] -and $r.Error) { $Net.refused.Enqueue($json + ' => ' + [string]$r.Error) }
        } catch {
            $Net.lost = 'send failed: ' + $_.Exception.Message
            $j2 = $null; while ($Net.sends.TryDequeue([ref]$j2)) { }   # the rest would fail the same way
            break
        }
    }
    if ($Net.wantMic -and $Net.live -and $Net.serial) {
        $Net.wantMic = $false; $did = $true
        try { $Net.mic = [double]((Post ('{"GetMicLevel":"' + [string]$Net.serial + '"}')) | ConvertFrom-Json).MicLevel } catch { $Net.mic = -1.0 }
        $Net.micSeq = $Net.micSeq + 1
    }
    if ($Net.wantStatus -and $Net.live) {
        $Net.wantStatus = $false; $did = $true
        # (0.5.4) Only unpack the answer when it differs from the last one, and note whether anything except the
        # volumes changed ("rest"), so the window can do almost nothing for a plain volume move.
        try {
            $txt = Post '"GetStatus"'
            if ($txt -ne $lastTxt) {
                $lastObj = $txt | ConvertFrom-Json
                $lastRest = [regex]::Replace($txt, '"volumes":\{[^{}]*\}', '')
                $lastTxt = $txt
            }
            $Net.pack = @{ status = $lastObj; rest = $lastRest; err = '' }
        } catch { $lastTxt = ''; $Net.pack = @{ status = $null; rest = ''; err = $_.Exception.Message } }
        $Net.statusSeq = $Net.statusSeq + 1
    }
    if (-not $did) { Start-Sleep -Milliseconds 15 }
}
'@
function Start-Net {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'MTA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Net', $Net)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($NetScript)
    $script:NetPS = $ps
    $script:NetHandle = $ps.BeginInvoke()
}

# EVERY change goes through here, so Preview can never send anything. (The helper checks Live again before
# each send, and drops what is waiting when Live is switched off.)
function Can-SendLive {
    return ($Cfg.live -and $script:Connected -and $script:Serial -and $script:S.source -eq 'live')
}
function Send-Command($cmd) {
    if (-not (Can-SendLive)) { return }
    $Net.sends.Enqueue((@{ Command = @($script:Serial, $cmd) } | ConvertTo-Json -Depth 12 -Compress))
    $script:FastUntil = (Get-Date).AddSeconds(3)
    # anything that is not a plain volume move: check the GoXLR's full answer for the next few seconds
    if (-not ($cmd -is [hashtable] -and $cmd.ContainsKey('SetVolume'))) { $script:FullUntil = (Get-Date).AddSeconds(4) }
}
function Clear-Sends { $j = $null; while ($Net.sends.TryDequeue([ref]$j)) { } }

function Hex6([string]$c) { $c = ([string]$c).TrimStart('#'); if ($c -match '^[0-9A-Fa-f]{6}$') { return '#' + $c.ToUpper() }; return '' }
function Convert-Live($ms, $files) {
    $st = New-State
    $st.source = 'live'; $st.profile = [string]$ms.profile_name; $st.mic_profile = [string]$ms.mic_profile_name
    $st.device = [string]$ms.hardware.device_type
    if ($files -and $files.profiles) { $st.profiles = @($files.profiles | ForEach-Object { [string]$_ }) }
    foreach ($c in $Channels.Keys) { $v = $ms.levels.volumes.$c; if ($null -ne $v) { $st.volumes[$c] = [int]$v } }
    for ($i = 0; $i -lt 4; $i++) {
        $l = $Letters[$i]; $f = $st.faders[$i]; $fs = $ms.fader_status.$l
        if ($fs) {
            $f.channel = [string]$fs.channel; $f.mute_fn = [string]$fs.mute_type
            $f.mute_state = [string]$fs.mute_state
            $f.reported_target = $f.mute_fn
            $f.muted = ($f.mute_state -in @('MutedToX','MutedToAll'))
            if ($fs.scribble) { $f.text = [string]$fs.scribble.bottom_text }
        }
        $fl = $ms.lighting.faders.$l
        if ($fl) {
            $top = Hex6 $fl.colours.colour_one; $bot = Hex6 $fl.colours.colour_two
            if ($top) { $st.lighting.faders[$l].top = $top }
            if ($bot) { $st.lighting.faders[$l].bottom = $bot }
            if ($fl.style) { $st.lighting.faders[$l].style = [string]$fl.style }
            $f.colour = $(if ($bot -and $bot -ne '#000000') { $bot } elseif ($top) { $top } else { '#FFFFFF' })
        }
    }
    $g = Hex6 $ms.lighting.simple.Global.colour_one; if ($g) { $st.lighting.global = $g }
    $repOf = @{ FaderMute = 'Fader1Mute'; EffectSelector = 'EffectSelect1'; EffectTypes = 'EffectMegaphone' }
    foreach ($b in $LightButtons.Keys) {
        $bn = $(if ($repOf[$b]) { $repOf[$b] } else { $b }); $bl = $ms.lighting.buttons.$bn; $lb = $st.lighting.buttons[$b]
        if ($bl) {
            $c1 = Hex6 $bl.colours.colour_one; if ($c1) { $lb.on = $c1 }
            $c2 = Hex6 $bl.colours.colour_two; if ($c2) { $lb.off = $c2 }
            if ($bl.off_style) { $lb.offstyle = [string]$bl.off_style }
        }
    }
    foreach ($t in $LightSimple.Keys) { $c = Hex6 $ms.lighting.simple.$t.colour_one; if ($c) { $st.lighting.simple[$t] = $c } }
    $an = $ms.lighting.animation
    if ($an) {
        $st.lighting.anim.supported = [bool]$an.supported; $st.lighting.anim.mode = [string]$an.mode
        $st.lighting.anim.mod1 = [int]$an.mod1; $st.lighting.anim.mod2 = [int]$an.mod2; $st.lighting.anim.dir = [string]$an.waterfall_direction
    }
    foreach ($in in $Inputs.Keys) { foreach ($o in $Outputs.Keys) { $st.router[$in][$o] = [bool]$ms.router.$in.$o } }
    $cb = $ms.cough_button
    if ($cb) {
        $st.cough.is_toggle = [bool]$cb.is_toggle
        $st.cough.mute_fn = [string]$cb.mute_type
        $st.cough.reported_target = $st.cough.mute_fn
        $st.cough.mute_state = [string]$cb.state
        $st.cough.muted = ($st.cough.mute_state -in @('MutedToX','MutedToAll'))
    }
    $mic = $ms.mic_status
    if ($mic) {
        $st.mic.type = [string]$mic.mic_type
        $gv = $mic.mic_gains.($st.mic.type); if ($null -ne $gv) { $st.mic.gain = [int]$gv }
        foreach ($k in $EqBands.Keys) { $v = $mic.equaliser.gain.($EqBands[$k]); if ($null -ne $v) { $st.mic.eq[$k] = [int]$v } }
        $st.mic.gate.enabled = [bool]$mic.noise_gate.enabled; $st.mic.gate.threshold = [int]$mic.noise_gate.threshold; $st.mic.gate.atten = [int]$mic.noise_gate.attenuation
        $st.mic.comp.threshold = [int]$mic.compressor.threshold; $st.mic.comp.makeup = [int]$mic.compressor.makeup_gain
        $ri = [array]::IndexOf($RatioNames, [string]$mic.compressor.ratio); if ($ri -ge 0) { $st.mic.comp.ratio = $ri }
    }
    if ($null -ne $ms.levels.deess) { $st.mic.deess = [int]$ms.levels.deess }
    $fx = $ms.effects
    if ($fx) {
        $e = $st.effects; $e.known = $true; $e.enabled = [bool]$fx.is_enabled
        $ap = [string]$fx.active_preset -replace '\D', ''; if ($ap) { $e.active = [int]$ap }
        for ($i = 1; $i -le 6; $i++) { $e.names[$i - 1] = [string]$fx.preset_names.("Preset$i") }
        $c = $fx.current
        $e.reverb.style = [string]$c.reverb.style; $e.reverb.amount = [int]$c.reverb.amount
        $e.echo.style = [string]$c.echo.style;     $e.echo.amount = [int]$c.echo.amount
        $e.pitch.style = [string]$c.pitch.style;   $e.pitch.amount = [int]$c.pitch.amount
        $e.gender.style = [string]$c.gender.style; $e.gender.amount = [int]$c.gender.amount
        $e.mega.on = [bool]$c.megaphone.is_enabled; $e.mega.style = [string]$c.megaphone.style; $e.mega.amount = [int]$c.megaphone.amount
        $e.robot.on = [bool]$c.robot.is_enabled;    $e.robot.style = [string]$c.robot.style
        $e.tune.on = [bool]$c.hard_tune.is_enabled; $e.tune.style = [string]$c.hard_tune.style; $e.tune.amount = [int]$c.hard_tune.amount; $e.tune.source = [string]$c.hard_tune.source
    }
    $sm = $ms.sampler
    if ($sm) {
        $st.sampler.known = $true; $st.sampler.active = [string]$sm.active_bank
        foreach ($b in 'A', 'B', 'C') { foreach ($p in $Pads.Keys) {
            $btn = $sm.banks.$b.$p
            $st.sampler.banks[$b][$p] = $(if ($btn -and $btn.samples) { @($btn.samples | ForEach-Object { [string]$_.name }) } else { @() })
            if ($btn -and $btn.function) { $st.sampler.modes[$b][$p] = [string]$btn.function }
        } }
    }
    return $st
}

# a quick knock on the door first, so the window never hangs while GoXLR Utility isn't there
# ask for the GoXLR's state (the helper fetches it; Use-Status reads the answer)
function Poll-Live {
    if (-not $Cfg.live) { return }
    if (-not $script:Connected -and (Get-Date) -lt $script:NextTry) { return }
    $Net.port = [int]$Cfg.port
    $Net.wantStatus = $true
}
# every timer tick: what the helper heard back
$script:StatusSeq = 0; $script:MicSeq = 0; $script:LiveAsked = $false
function Read-Net {
    $m = $null
    while ($Net.refused.TryDequeue([ref]$m)) { Log "Utility refused $m"; Say "GoXLR Utility said no: $(($m -split ' => ')[-1])" }
    if ($Net.lost) {
        $why = [string]$Net.lost; $Net.lost = ''
        Log $why
        if ($script:Connected) { Say 'Lost GoXLR Utility. Showing your saved profile again.' }
        Drop-Live; $script:NextTry = (Get-Date).AddSeconds(3)
    }
    if ($Net.statusSeq -ne $script:StatusSeq) { $script:StatusSeq = $Net.statusSeq; $pk = $Net.pack; if ($pk) { Use-Status $pk.status ([string]$pk.err) ([string]$pk.rest) } }
    if ($Net.micSeq -ne $script:MicSeq) { $script:MicSeq = $Net.micSeq; Show-MicLevel ([double]$Net.mic) }
}
function Use-Status($r, [string]$err, [string]$rest = '') {
    if (-not $Cfg.live) { return }
    try {
        if ($err) { throw $err }
        if (-not $r) { throw 'no answer from GoXLR Utility' }
        $status = $r.Status
        $first = @($status.mixers.PSObject.Properties)[0]
        if (-not $first) { throw 'GoXLR Utility is running but no GoXLR is plugged in' }
        if ($script:Connected -and $script:Serial -ne $first.Name) { Drop-Live }
        if (-not $script:Connected) { Reset-LiveEdits }
        $script:Serial = $first.Name
        $Net.serial = $script:Serial
        # (0.5.4) the quick path: nothing but volumes changed since last time, and no setting of ours is still
        # on its way -> just move the sliders. No rebuilding the whole picture, no repainting eight pages.
        if ($script:Connected -and $script:S.source -eq 'live' -and $rest -and $rest -eq $script:LastRest -and -not $script:HoldMute.Count -and ((Get-Date) -gt $script:FullUntil -or ((Get-Date) - $script:LastFull).TotalMilliseconds -lt 600)) {
            $now = Get-Date; $moved = $false
            foreach ($c in $Channels.Keys) {
                if ($script:Hold.ContainsKey($c)) { if ($script:Hold[$c] -gt $now) { continue }; $script:Hold.Remove($c) }
                $v = $first.Value.levels.volumes.$c
                if ($null -ne $v -and [int]$v -ne $script:S.volumes[$c]) { $script:S.volumes[$c] = [int]$v; $moved = $true }
            }
            if ($moved) { Paint-Volumes }
            return
        }
        $restChanged = ($rest -ne $script:LastRest)
        $script:LastFull = Get-Date        # (0.7.2) the full check runs at most every 0.6 s when nothing but volumes moved
        $script:LastRest = $rest
        $new = Convert-Live $first.Value $status.files
        $was = $script:Connected
        $script:Connected = $true
        Keep-Held $new
        if ($was) {
            $ago = [long]((Get-Date) - $script:LastVolSend).TotalMilliseconds; if ($ago -gt 600000) { $ago = -1 }
            if ($new.cough.muted -ne $script:S.cough.muted) { Log "cough: GoXLR Utility now says '$([string]$first.Value.cough_button.state)' ($ago ms after the last volume send)" }
            for ($fi = 0; $fi -lt 4; $fi++) { if ($new.faders[$fi].muted -ne $script:S.faders[$fi].muted) { Log "fader $($Letters[$fi]) mute: now '$([string]$first.Value.fader_status.($Letters[$fi]).mute_state)' ($ago ms after the last volume send)" } }
        }
        # only redraw when something really changed, so hovering and tooltips stay put
        $script:S = $new
        if (-not $was) { $script:Opening = Snapshot 'How it was when I opened' }
        if ($restChanged -or -not $was) { $script:LastSig = ''; Paint-All }      # something real changed: draw it now
        else {
            $sig = $new | ConvertTo-Json -Depth 8 -Compress
            if ($sig -ne $script:LastSig) { $script:LastSig = $sig; Paint-All }
        }
        if (-not $was) { Log "live: connected to $($script:Serial) (Utility $($status.config.daemon_version))"; Say "Live: connected to your GoXLR through GoXLR Utility $($status.config.daemon_version)." }
    } catch {
        if ($script:Connected) { Log "live lost: $_"; Say 'Lost GoXLR Utility. Showing your saved profile again.' }
        elseif ($script:LiveAsked) { Say 'Live is on, but GoXLR Utility isn''t running, so nothing is being controlled.' }
        $script:LiveAsked = $false
        Drop-Live
        $script:NextTry = (Get-Date).AddSeconds(3)
    }
}
function Reset-LiveEdits {
    $script:PendingVol = @{}; $script:PendingEdit = @{}
    $script:Hold = @{}; $script:HoldEdit = @{}; $script:HoldMute = @{}
    $script:Undo = $null; $script:LightUndo = $null
    $script:LastRule = $null
    $script:SessionId++
}
function Drop-Live {
    $was = $script:Connected
    # (Dec 21) only a real lost connection starts a new session; a failed retry while Utility is closed must not
    # clear Undo or re-run the game scene every 3 seconds
    if ($was) { Reset-LiveEdits }
    $script:Connected = $false; $script:Serial = ''; $script:LastSig = ''; $script:LastRest = ''
    $Net.serial = ''; Clear-Sends
    if ($was -or $script:S.source -ne 'preview') {
        $script:S = Safe-Preview
        $script:Opening = Snapshot 'Preview'
        Paint-All
    }
}

# while you drag a slider, the GoXLR's own updates for it are ignored for a moment (the motor faders bounce)
$script:Hold = @{}
$script:HoldEdit = @{}
$script:HoldMute = @{}  # desired state held briefly until Utility confirms it
function Keep-Held($new) {
    $now = Get-Date
    foreach ($k in @($script:HoldMute.Keys)) {
        $pending = $script:HoldMute[$k]
        $nf = if ($k -eq 'cough') { $new.cough } else { Fader-Of $new $k }
        if (-not $nf -or $pending.until -le $now -or $nf.mute_state -eq $pending.state) {
            $script:HoldMute.Remove($k)
            $script:LastSig = ''
        } else {
            $nf.muted = ($pending.state -ne 'Unmuted')
        }
    }
    foreach ($c in @($script:Hold.Keys)) { if ($script:Hold[$c] -gt $now) { $new.volumes[$c] = $script:S.volumes[$c] } else { $script:Hold.Remove($c) } }
    foreach ($k in @($script:HoldEdit.Keys)) { if ($script:HoldEdit[$k] -gt $now) { Set-Value $new $k (Get-Value $script:S $k) } else { $script:HoldEdit.Remove($k) } }
}

# --- window --------------------------------------------------------------------------------------------
$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="NerdyTeK GoXLR" Width="1040" Height="720" MinWidth="880" MinHeight="560"
        WindowStartupLocation="CenterScreen" WindowStyle="None" ResizeMode="CanResize" AllowsTransparency="True"
        Background="Transparent" Foreground="{DynamicResource Text}" FontFamily="Segoe UI Variable Display, Segoe UI Variable Text, Segoe UI" FontSize="13"
        UseLayoutRounding="True" TextOptions.TextFormattingMode="Ideal">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="50" ResizeBorderThickness="6" GlassFrameThickness="0" CornerRadius="0" UseAeroCaptionButtons="False"/>
  </WindowChrome.WindowChrome>
  <Window.Resources>
    <!-- colors: Apply-Theme replaces all of these when the window opens -->
    <SolidColorBrush x:Key="Bg" Color="#16171C"/>
    <SolidColorBrush x:Key="Card" Color="#CC23252D"/>
    <SolidColorBrush x:Key="Card2" Color="#14FFFFFF"/>
    <SolidColorBrush x:Key="Solid" Color="#2E3038"/>
    <SolidColorBrush x:Key="Hover" Color="#29FFFFFF"/>
    <SolidColorBrush x:Key="Accent" Color="#0A84FF"/>
    <SolidColorBrush x:Key="Gold" Color="#64D2FF"/>
    <SolidColorBrush x:Key="Text" Color="#F5F5F7"/>
    <SolidColorBrush x:Key="Dim" Color="#A1A1AA"/>
    <SolidColorBrush x:Key="Line" Color="#26FFFFFF"/>
    <SolidColorBrush x:Key="Stroke" Color="#1FFFFFFF"/>
    <SolidColorBrush x:Key="Panel" Color="#16171C"/>
    <SolidColorBrush x:Key="Edge" Color="#1FFFFFFF"/>
    <SolidColorBrush x:Key="Ink" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="Warn" Color="#FF9F0A"/>
    <SolidColorBrush x:Key="Good" Color="#30D158"/>

    <Style TargetType="ToolTip">
      <Setter Property="Background" Value="{DynamicResource Solid}"/>
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Stroke}"/>
      <Setter Property="Padding" Value="12,8"/>
      <Setter Property="MaxWidth" Value="360"/>
      <Setter Property="ContentTemplate">
        <Setter.Value><DataTemplate><TextBlock Text="{Binding}" TextWrapping="Wrap"/></DataTemplate></Setter.Value>
      </Setter>
    </Style>

    <!-- the menu on the left: the page you are on is a filled pill -->
    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource Dim}"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="GroupName" Value="Nav"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="B" Background="Transparent" CornerRadius="12" Padding="12,10" Margin="0,2">
              <StackPanel Orientation="Horizontal">
                <TextBlock Text="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}" FontFamily="Segoe MDL2 Assets" FontSize="16" Width="30" VerticalAlignment="Center"/>
                <ContentPresenter VerticalAlignment="Center"/>
              </StackPanel>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="B" Property="Background" Value="{DynamicResource Card2}"/>
                <Setter Property="Foreground" Value="{DynamicResource Text}"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="B" Property="Background" Value="{DynamicResource Accent}"/>
                <Setter Property="Foreground" Value="{DynamicResource Ink}"/>
                <Setter Property="FontWeight" Value="SemiBold"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- every button: a soft rounded pill. Hovering lightens it (its own color, e.g. red for muted, stays). -->
    <Style x:Key="Btn" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Background" Value="{DynamicResource Card2}"/>
      <Setter Property="Padding" Value="16,9"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid x:Name="G" RenderTransformOrigin="0.5,0.5">
              <Border x:Name="B" Background="{TemplateBinding Background}" CornerRadius="14" BorderBrush="{DynamicResource Stroke}" BorderThickness="1"/>
              <Border x:Name="H" Background="{DynamicResource Text}" CornerRadius="14" Opacity="0"/>
              <ContentPresenter Margin="{TemplateBinding Padding}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="H" Property="Opacity" Value="0.09"/></Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="H" Property="Opacity" Value="0.18"/>
                <Setter TargetName="G" Property="RenderTransform">
                  <Setter.Value><ScaleTransform ScaleX="0.97" ScaleY="0.97"/></Setter.Value>
                </Setter>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="G" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Cap" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Dim}"/>
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="10"/>
      <Setter Property="Width" Value="40"/>
      <Setter Property="Height" Value="40"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="WindowChrome.IsHitTestVisibleInChrome" Value="True"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid Background="Transparent">
              <Border x:Name="B" Width="30" Height="30" CornerRadius="15" Background="Transparent"/>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/>
                <Setter Property="Foreground" Value="{DynamicResource Text}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- a routing square: filled with a tick = on -->
    <Style x:Key="Cell" TargetType="ToggleButton">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ToggleButton">
            <Border x:Name="B" CornerRadius="11" Background="{DynamicResource Card2}" Margin="3" Height="36" BorderThickness="1" BorderBrush="{DynamicResource Stroke}">
              <TextBlock x:Name="T" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="14" Foreground="{DynamicResource Ink}" Opacity="0"
                         HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="B" Property="Background" Value="{DynamicResource Accent}"/>
                <Setter TargetName="T" Property="Opacity" Value="1"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{DynamicResource Dim}"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- an on/off switch: green = on -->
    <Style x:Key="Switch" TargetType="CheckBox">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Background="Transparent">
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Border x:Name="Track" Width="46" Height="28" CornerRadius="14" Background="{DynamicResource Line}" VerticalAlignment="Center">
                <Ellipse x:Name="Knob" Width="24" Height="24" Fill="#FFFFFF" Stroke="#30000000" StrokeThickness="1" HorizontalAlignment="Left" Margin="2,0"/>
              </Border>
              <ContentPresenter Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="Track" Property="Background" Value="{DynamicResource Good}"/>
                <Setter TargetName="Knob" Property="HorizontalAlignment" Value="Right"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="FillH" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton">
        <Border Height="6" CornerRadius="3" Background="{DynamicResource Accent}" VerticalAlignment="Center"/>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <!-- the filled part of a big fader takes the fader's own color (the Slider's Foreground) -->
    <Style x:Key="FillV" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton">
        <Grid Background="Transparent">
          <Border Width="8" CornerRadius="4" HorizontalAlignment="Center" Margin="0,-6,0,0" Background="{Binding Foreground, RelativeSource={RelativeSource AncestorType={x:Type Slider}}}"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Empty" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton">
        <Border Background="Transparent"/>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="KnobH" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Ellipse Width="22" Height="22" Fill="#FFFFFF" Stroke="#40000000" StrokeThickness="1"/>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="KnobV" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Grid Height="28" Background="Transparent">
          <Ellipse Width="28" Height="28" Fill="#FFFFFF" Stroke="#40000000" StrokeThickness="1"/>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="HSlider" TargetType="Slider">
      <Setter Property="Minimum" Value="0"/>
      <Setter Property="Maximum" Value="100"/>
      <Setter Property="IsMoveToPointEnabled" Value="True"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid Height="28" Background="Transparent">
          <Border Height="6" CornerRadius="3" Background="{DynamicResource Line}" VerticalAlignment="Center"/>
          <Track x:Name="PART_Track">
            <Track.DecreaseRepeatButton><RepeatButton Command="Slider.DecreaseLarge" Style="{StaticResource FillH}"/></Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton><RepeatButton Command="Slider.IncreaseLarge" Style="{StaticResource Empty}"/></Track.IncreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource KnobH}"/></Track.Thumb>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <!-- a big fader: a thin track that fills in the fader's color from the bottom, with a round white knob -->
    <Style x:Key="VSlider" TargetType="Slider">
      <Setter Property="Minimum" Value="0"/>
      <Setter Property="Maximum" Value="100"/>
      <Setter Property="Orientation" Value="Vertical"/>
      <Setter Property="IsMoveToPointEnabled" Value="True"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Width" Value="64"/>
      <Setter Property="Height" Value="230"/>
      <Setter Property="Foreground" Value="{DynamicResource Accent}"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid Width="64" Height="230" Background="Transparent">
          <Border Width="8" CornerRadius="4" Background="{DynamicResource Line}" HorizontalAlignment="Center"/>
          <Track x:Name="PART_Track" Orientation="Vertical" IsDirectionReversed="False">
            <Track.DecreaseRepeatButton><RepeatButton Command="Slider.DecreaseLarge" Style="{StaticResource FillV}"/></Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton><RepeatButton Command="Slider.IncreaseLarge" Style="{StaticResource Empty}"/></Track.IncreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource KnobV}"/></Track.Thumb>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>

    <!-- thin scroll bars -->
    <Style x:Key="ScrollThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border Width="6" CornerRadius="3" Background="{DynamicResource Dim}" Opacity="0.45" HorizontalAlignment="Center"/>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="12"/>
      <Setter Property="MinWidth" Value="12"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
        <Grid Background="Transparent">
          <Track x:Name="PART_Track" IsDirectionReversed="True">
            <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Style="{StaticResource Empty}"/></Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Style="{StaticResource Empty}"/></Track.IncreaseRepeatButton>
            <Track.Thumb><Thumb Style="{StaticResource ScrollThumb}"/></Track.Thumb>
          </Track>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>

    <Style x:Key="Chip" TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="B" Background="{DynamicResource Card2}" CornerRadius="17" Padding="4,4,12,4" BorderBrush="{DynamicResource Stroke}" BorderThickness="1">
              <StackPanel Orientation="Horizontal">
                <Border Width="24" Height="24" CornerRadius="12" Background="{TemplateBinding Background}" BorderBrush="{DynamicResource Line}" BorderThickness="1"/>
                <ContentPresenter Margin="8,0,0,0" VerticalAlignment="Center"/>
              </StackPanel>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Hover}"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Dot" TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Width" Value="30"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Margin" Value="0,0,6,6"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="B" CornerRadius="15" Background="{TemplateBinding Background}" BorderBrush="{DynamicResource Line}" BorderThickness="2"/>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{DynamicResource Text}"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="Field" TargetType="TextBox">
      <Setter Property="Background" Value="{DynamicResource Card2}"/>
      <Setter Property="Foreground" Value="{DynamicResource Text}"/>
      <Setter Property="CaretBrush" Value="{DynamicResource Text}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="10,8"/>
      <Setter Property="FontSize" Value="13"/>
    </Style>
  </Window.Resources>

  <!-- (0.6) no window background: a top pill, the menu and the page float as three rounded panels -->
  <Border x:Name="Root" Background="Transparent">
    <Grid>
      <Grid.RowDefinitions>
        <RowDefinition Height="56"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="196"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>

      <!-- top pill -->
      <Border Grid.ColumnSpan="2" Margin="6,6,6,6" CornerRadius="18" Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Edge}" BorderThickness="1">
        <Grid>
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="16,0,0,0">
            <Image x:Name="Logo" Width="22" Height="22" Margin="0,0,10,0"/>
            <TextBlock Text="NerdyTeK GoXLR" FontSize="14" FontWeight="SemiBold" VerticalAlignment="Center"/>
            <Border CornerRadius="8" Padding="6,1,6,2" Margin="8,0,0,0" VerticalAlignment="Center" Background="{DynamicResource Card2}"
                    ToolTip="Still being built. If something goes wrong, Settings has a Report a problem button.">
              <TextBlock Text="beta" FontSize="10" FontWeight="SemiBold" Foreground="{DynamicResource Dim}"/>
            </Border>
            <Border x:Name="ModePill" CornerRadius="11" Padding="10,3" Margin="14,0,0,0" VerticalAlignment="Center" Background="{DynamicResource Warn}">
              <TextBlock x:Name="ModeText" Text="Preview" FontSize="11" FontWeight="SemiBold" Foreground="#0B0B0F"/>
            </Border>
            <TextBlock x:Name="ModeHint" Margin="10,0,0,0" FontSize="12" Foreground="{DynamicResource Dim}" VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,0,4,0">
            <Button x:Name="MicQuick" Style="{StaticResource Btn}" Margin="0,7,8,7" Padding="14,2" WindowChrome.IsHitTestVisibleInChrome="True"
                    ToolTip="Your mic: click to mute or unmute it (same as the cough button)."/>
            <Button x:Name="MiniBtn" Style="{StaticResource Btn}" Margin="0,7,8,7" Padding="14,2" Content="Small" WindowChrome.IsHitTestVisibleInChrome="True"
                    ToolTip="The small panel: your four faders and your mic in one little bar that stays on top. Click again to hide it."/>
            <Button x:Name="HelpBtn" Style="{StaticResource Cap}" FontSize="13" Content="&#xE897;" ToolTip="How to use this: what every button and icon does"/>
            <Button x:Name="MinBtn" Style="{StaticResource Cap}" Content="&#xE921;" ToolTip="Minimize"/>
            <Button x:Name="MaxBtn" Style="{StaticResource Cap}" Content="&#xE922;" ToolTip="Maximize"/>
            <Button x:Name="CloseBtn" Style="{StaticResource Cap}" Content="&#xE8BB;" ToolTip="Close this window. Your GoXLR keeps playing exactly as it is."/>
          </StackPanel>
        </Grid>
      </Border>

      <!-- menu -->
      <Border Grid.Row="1" Margin="6,0,4,6" Padding="8,8" CornerRadius="18" Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Edge}" BorderThickness="1">
        <StackPanel>
          <RadioButton x:Name="NavMixer"    Style="{StaticResource Nav}" Tag="&#xE767;" Content="Mixer"    ToolTip="Your four faders and every channel's volume"/>
          <RadioButton x:Name="NavRouting"  Style="{StaticResource Nav}" Tag="&#xE71B;" Content="Routing"  ToolTip="Who hears what: headphones, stream, voice chat"/>
          <RadioButton x:Name="NavMic"      Style="{StaticResource Nav}" Tag="&#xE720;" Content="Mic"      ToolTip="Your microphone: gain, noise gate, compressor and EQ"/>
          <RadioButton x:Name="NavEffects"  Style="{StaticResource Nav}" Tag="&#xE945;" Content="Effects"  ToolTip="Voice effects and the six effect presets"/>
          <RadioButton x:Name="NavLights"   Style="{StaticResource Nav}" Tag="&#xE706;" Content="Lights"   ToolTip="Every light on your GoXLR: faders, buttons, screens and animations"/>
          <RadioButton x:Name="NavSampler"  Style="{StaticResource Nav}" Tag="&#xE8D6;" Content="Sampler"  ToolTip="Your sample pads in banks A, B and C"/>
          <RadioButton x:Name="NavScenes"   Style="{StaticResource Nav}" Tag="&#xE8F1;" Content="Scenes"   ToolTip="Save your whole mix as a scene and switch with one click"/>
          <RadioButton x:Name="NavWindows"  Style="{StaticResource Nav}" Tag="&#xE7F5;" Content="Windows"  ToolTip="What Windows itself is doing with sound: every program's volume and your devices"/>
          <RadioButton x:Name="NavSettings" Style="{StaticResource Nav}" Tag="&#xE713;" Content="Settings" ToolTip="Looks, Live mode and window options"/>
        </StackPanel>
      </Border>

      <!-- the page -->
      <Border Grid.Row="1" Grid.Column="1" Margin="2,0,6,6" CornerRadius="18" Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Edge}" BorderThickness="1">
        <Grid>
          <Rectangle x:Name="Glow1" RadiusX="18" RadiusY="18" IsHitTestVisible="False"/>
          <Rectangle x:Name="Glow2" RadiusX="18" RadiusY="18" IsHitTestVisible="False"/>
          <Grid>
            <Grid.RowDefinitions>
              <RowDefinition Height="*"/>
              <RowDefinition Height="28"/>
            </Grid.RowDefinitions>
            <Grid Margin="16,12,6,2">
              <ScrollViewer x:Name="PgMixer"    VerticalScrollBarVisibility="Auto"><StackPanel x:Name="MixerHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgRouting"  VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="RoutingHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgMic"      VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="MicHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgEffects"  VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="EffectsHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgLights"   VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="LightsHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgSampler"  VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="SamplerHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgScenes"   VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="ScenesHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgWindows"  VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="WindowsHost" Margin="0,0,8,0"/></ScrollViewer>
              <ScrollViewer x:Name="PgSettings" VerticalScrollBarVisibility="Auto" Visibility="Collapsed"><StackPanel x:Name="SettingsHost" Margin="0,0,8,0"/></ScrollViewer>
            </Grid>
            <Grid Grid.Row="1" Margin="18,0,16,6">
              <TextBlock x:Name="Footer" VerticalAlignment="Center" FontSize="12" Foreground="{DynamicResource Dim}" TextTrimming="CharacterEllipsis" Margin="0,0,90,0"/>
              <TextBlock x:Name="VersionText" HorizontalAlignment="Right" VerticalAlignment="Center" FontSize="12" Foreground="{DynamicResource Dim}"/>
            </Grid>
          </Grid>
        </Grid>
      </Border>
    </Grid>
  </Border>
</Window>
'@


$Win = [Windows.Markup.XamlReader]::Parse($Xaml)
$el = @{}
$Pages = @('Mixer', 'Routing', 'Mic', 'Effects', 'Lights', 'Sampler', 'Scenes', 'Windows', 'Settings')
foreach ($n in @('Root', 'Glow1', 'Glow2', 'HelpBtn', 'Logo', 'ModePill', 'ModeText', 'ModeHint', 'MicQuick', 'MiniBtn', 'MinBtn', 'MaxBtn', 'CloseBtn', 'Footer', 'VersionText') +
               @($Pages | ForEach-Object { "Nav$_"; "Pg$_"; "$($_)Host" })) {
    $el[$n] = $Win.FindName($n)
}
$el.VersionText.Text = "v$Version"
$IcoPath = Join-Path $Here 'Media\tek.ico'
try {
    if (Test-Path -LiteralPath $IcoPath) { $Win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri $IcoPath)) }   # (0.8.13) its own icon; the logo in the window stays TeK's
    $png = Join-Path $Here 'Media\tek_icon.png'; if (Test-Path $png) { $el.Logo.Source = New-Object Windows.Media.Imaging.BitmapImage (New-Object Uri $png) }
} catch { Log "icon: $_" }

# --- little builders ------------------------------------------------------------------------------------
$BC = New-Object Windows.Media.BrushConverter
function Brush([string]$hex) { $BC.ConvertFromString($hex) }
function Th([double]$l, [double]$t, [double]$r, [double]$b) { New-Object Windows.Thickness($l, $t, $r, $b) }
function Res($element, $prop, [string]$key) { $element.SetResourceReference($prop, $key) }
$FG = [Windows.Controls.TextBlock]::ForegroundProperty
$BG = [Windows.Controls.Border]::BackgroundProperty
$CtlBG = [Windows.Controls.Control]::BackgroundProperty
$CtlFG = [Windows.Controls.Control]::ForegroundProperty

function New-Text([string]$t, [double]$size = 13, [string]$brush = 'Text', [string]$weight = '') {
    $tb = New-Object Windows.Controls.TextBlock
    $tb.Text = $t; $tb.FontSize = $size; $tb.TextWrapping = 'Wrap'
    Res $tb $FG $brush
    if ($weight) { $tb.FontWeight = [Windows.FontWeights]::$weight }
    return $tb
}
function New-Card([double]$pad = 18) {
    $b = New-Object Windows.Controls.Border
    $b.CornerRadius = New-Object Windows.CornerRadius 20
    $b.Padding = Th $pad $pad $pad $pad
    $b.Margin = Th 0 0 0 14
    $b.BorderThickness = Th 1 1 1 1
    Res $b $BG 'Card'
    Res $b ([Windows.Controls.Border]::BorderBrushProperty) 'Stroke'
    return $b
}
function New-Stack { New-Object Windows.Controls.StackPanel }
function Add($parent, $child) { $parent.Children.Add($child) | Out-Null; return $child }
function New-Btn([string]$content, [string]$tip = '') {
    $b = New-Object Windows.Controls.Button
    $b.Content = $content; $b.Style = $Win.FindResource('Btn')
    if ($tip) { $b.ToolTip = $tip }
    return $b
}
function New-Switch([string]$label, [string]$tip = '') {
    $c = New-Object Windows.Controls.CheckBox
    $c.Content = $label; $c.Style = $Win.FindResource('Switch'); $c.Margin = Th 0 6 0 6
    if ($tip) { $c.ToolTip = $tip }
    return $c
}
function New-Header([string]$title, [string]$sub) {
    $sp = New-Stack; $sp.Margin = Th 4 6 0 16
    Add $sp (New-Text $title 28 'Text' 'Bold') | Out-Null
    if ($sub) { $s = New-Text $sub 13 'Dim'; $s.Margin = Th 0 4 0 0; Add $sp $s | Out-Null }
    return $sp
}
function New-Title([string]$t, [string]$sub = '') {
    $sp = New-Stack; $sp.Margin = Th 0 0 0 10
    Add $sp (New-Text $t.ToUpper() 12 'Gold' 'SemiBold') | Out-Null
    if ($sub) { $s = New-Text $sub 12 'Dim'; $s.Margin = Th 0 2 0 0; Add $sp $s | Out-Null }
    return $sp
}
function New-Row([double[]]$widths) {
    $g = New-Object Windows.Controls.Grid
    foreach ($w in $widths) {
        $cd = New-Object Windows.Controls.ColumnDefinition
        $cd.Width = $(if ($w -lt 0) { New-Object Windows.GridLength(1, 'Star') } elseif ($w -eq 0) { [Windows.GridLength]::Auto } else { New-Object Windows.GridLength($w) })
        $g.ColumnDefinitions.Add($cd)
    }
    return $g
}
function Put($grid, $child, [int]$col) { [Windows.Controls.Grid]::SetColumn($child, $col); $grid.Children.Add($child) | Out-Null }
function New-Wrap { $w = New-Object Windows.Controls.WrapPanel; return $w }
function Pct([int]$v) { [int][Math]::Round($v / 255.0 * 100) }
function Say([string]$m) { $el.Footer.Text = $m }
function C6([string]$c) { return ([string]$c).TrimStart('#').ToUpper() }
function Is-Preview { return ($script:S.source -ne 'live') }
function Note-Preview([string]$what) { if (Is-Preview) { Say "Preview: $what on screen only. Your GoXLR isn't touched." } else { Say "$what." } }

# --- theme ---------------------------------------------------------------------------------------------
function Mix-Hex([string]$a, [string]$b, [double]$k) {
    $ca = [Windows.Media.ColorConverter]::ConvertFromString($a); $cb = [Windows.Media.ColorConverter]::ConvertFromString($b)
    $r = [int]($ca.R + ($cb.R - $ca.R) * $k); $g = [int]($ca.G + ($cb.G - $ca.G) * $k); $bl = [int]($ca.B + ($cb.B - $ca.B) * $k)
    return ('#{0:X2}{1:X2}{2:X2}' -f $r, $g, $bl)
}
# the look NerdyTeK Music is wearing right now: its look and, if you picked one there, your own color
$MusicCfgPath = Join-Path $DataDir 'music.json'
$script:MusicLook = $null; $script:MusicSig = ''; $script:MusicAt = [DateTime]::MinValue
function Read-MusicLook {
    $base = 'horde'; $acc = ''
    try {
        if (Test-Path $MusicCfgPath) {
            $m = Get-Content -Path $MusicCfgPath -Raw | ConvertFrom-Json
            $k = [string]$m.theme; if ($k -eq 'player') { $k = 'graphite' }
            if ($k -and $k -ne 'music' -and $Themes.Contains($k)) { $base = $k }
            if ([string]$m.accent -match '^#[0-9A-Fa-f]{6}$') { $acc = [string]$m.accent }
        }
    } catch { }
    $t = @{}; foreach ($k2 in @($Themes[$base].Keys)) { $t[$k2] = $Themes[$base][$k2] }
    $t.name = 'Same as NerdyTeK Music'
    if ($acc) { $t.accent = $acc; $t.gold = $acc }
    return $t
}
function Theme-Of {
    if ([string]$Cfg.theme -eq 'music') {
        if (-not $script:MusicLook) { $script:MusicLook = Read-MusicLook; $script:MusicSig = "$($script:MusicLook.bg)|$($script:MusicLook.accent)" }
        return $script:MusicLook
    }
    $t = $Themes[[string]$Cfg.theme]; if (-not $t) { $t = $Themes.horde }; return $t
}
# every few seconds: if NerdyTeK Music's look changed, change with it
function Sync-MusicLook {
    if ([string]$Cfg.theme -ne 'music') { return }
    $n = Read-MusicLook; $sig = "$($n.bg)|$($n.accent)"
    if ($sig -eq $script:MusicSig) { return }
    $script:MusicLook = $n; $script:MusicSig = $sig
    Apply-Theme; Paint-All
}
# a soft patch of color that fades to nothing (the glow behind the window)
function Glow-Brush([string]$hex, [double]$cx, [double]$cy, [int]$alpha) {
    $c = [Windows.Media.ColorConverter]::ConvertFromString($hex)
    $b = New-Object Windows.Media.RadialGradientBrush
    $pt = New-Object Windows.Point($cx, $cy)
    $b.Center = $pt; $b.GradientOrigin = $pt; $b.RadiusX = 0.8; $b.RadiusY = 0.8
    $c0 = [Windows.Media.Color]::FromArgb([byte]$alpha, $c.R, $c.G, $c.B)
    $c1 = [Windows.Media.Color]::FromArgb([byte]0, $c.R, $c.G, $c.B)
    $null = $b.GradientStops.Add((New-Object Windows.Media.GradientStop $c0, 0.0))
    $null = $b.GradientStops.Add((New-Object Windows.Media.GradientStop $c1, 1.0))
    return $b
}
function Apply-Theme {
    $t = Theme-Of
    $tx = $t.text.TrimStart('#')
    $Win.Resources['Bg'] = Brush $t.bg
    if ($t.glass) {
        # glass looks: cards let the glow behind them show through a little
        $Win.Resources['Card'] = Brush ($(if ($t.light) { '#E6' } else { '#C4' }) + $t.card.TrimStart('#'))
        $Win.Resources['Card2'] = Brush ('#14' + $tx)
        $Win.Resources['Hover'] = Brush ('#26' + $tx)
        $Win.Resources['Line'] = Brush ('#24' + $tx)
        $Win.Resources['Stroke'] = Brush ('#1A' + $tx)
    } else {
        # the Music player's looks: solid dark cards, solid buttons that light up in the look's hover color
        $Win.Resources['Card'] = Brush (Mix-Hex $t.bg $t.card 0.55)
        $Win.Resources['Card2'] = Brush $t.card
        $Win.Resources['Hover'] = Brush $t.hover
        $Win.Resources['Line'] = Brush (Mix-Hex $t.card $t.text 0.14)
        $Win.Resources['Stroke'] = Brush (Mix-Hex $t.card $t.text 0.06)
    }
    $Win.Resources['Solid'] = Brush (Mix-Hex $t.card $t.text 0.07)
    $Win.Resources['Panel'] = Brush $t.bg       # solid: nothing behind the window shows through the panels
    $script:AccNow = [Windows.Media.ColorConverter]::ConvertFromString($t.accent)
    # (0.5.6) made with Brush, like every other color here. A brush from New-Object arrives in the look's
    # table still inside PowerShell's wrapper, and the window then refuses it ("not a valid value").
    $script:AccBrush = Brush $t.accent
    $Win.Resources['Accent'] = Brush $t.accent
    $Win.Resources['Gold'] = Brush $t.gold
    $Win.Resources['Text'] = Brush $t.text
    $Win.Resources['Dim'] = Brush $t.dim
    $Win.Resources['Ink'] = Brush $(if ($t.ink) { $t.ink } else { Mix-Hex $t.bg '#000000' 0.3 })
    try {
        if ($t.glass) {
            $a = $(if ($t.light) { 40 } else { 70 })
            $el.Glow1.Fill = Glow-Brush $t.accent 0.12 0.0 $a
            $el.Glow2.Fill = Glow-Brush $t.gold 1.0 1.0 ([int]($a * 0.6))
        } else { $el.Glow1.Fill = $null; $el.Glow2.Fill = $null }
    } catch { Log "look: $_" }
    Paint-Edge
    Paint-Mini
}
# --- colors that react (0.5.3): screen only, nothing is sent to the GoXLR and no sound is listened to -------
$script:AccNow = $null; $script:AccBrush = $null; $script:Hue = 0.0; $script:FlowSkip = $false
$script:TouchColour = ''; $script:TouchUntil = [DateTime]::MinValue
function Bright-Enough([string]$hex) {
    try { $c = [Windows.Media.ColorConverter]::ConvertFromString($hex); return (($c.R + $c.G + $c.B) -ge 120) } catch { return $false }
}
# (0.6) the thin edge of the three panels: red while your mic is muted (if that reaction is on), else the
# look's own edge. The main color itself no longer turns red, so every look keeps its colors.
$script:EdgeIs = ''
function Paint-Edge {
    $t = Theme-Of
    $want = $(if ($Cfg.reactMute -and $script:S -and (Mic-Muted)) { '#FF453A' } elseif ($t.glass) { '#1A' + $t.text.TrimStart('#') } else { $t.accent })
    if ($want -eq $script:EdgeIs) { return }
    $script:EdgeIs = $want
    $Win.Resources['Edge'] = Brush $want
}
# what the main color should be right now
function Accent-Target {
    $t = Theme-Of
    if ($Cfg.reactFader -and (Get-Date) -lt $script:TouchUntil -and $script:TouchColour) { return $script:TouchColour }
    if ($t.flow) { $script:Hue = ($script:Hue + 2.0) % 360; return (Hsv-Hex $script:Hue 0.75 1.0) }
    if ($t.follow) { $g = [string]$script:S.lighting.global; if (Bright-Enough $g) { return $g } }
    return $t.accent
}
# every timer tick: glide a quarter of the way to that color
function Flow-Tick {
    if (-not $script:AccBrush -or -not $script:S) { return }
    if ($Win.WindowState -eq 'Minimized' -or -not $Win.IsVisible) { return }
    $script:FlowSkip = -not $script:FlowSkip; if ($script:FlowSkip) { return }
    $to = [Windows.Media.ColorConverter]::ConvertFromString((Accent-Target))
    $n = $script:AccNow
    if ([Math]::Abs($to.R - $n.R) + [Math]::Abs($to.G - $n.G) + [Math]::Abs($to.B - $n.B) -lt 3) { return }
    $r = [byte]($n.R + ($to.R - $n.R) * 0.4); $g = [byte]($n.G + ($to.G - $n.G) * 0.4); $b = [byte]($n.B + ($to.B - $n.B) * 0.4)
    if ($r -eq $n.R -and $g -eq $n.G -and $b -eq $n.B) { $r = $to.R; $g = $to.G; $b = $to.B }
    $script:AccNow = [Windows.Media.Color]::FromRgb($r, $g, $b)
    $Win.Resources['Accent'] = Brush ('#{0:X2}{1:X2}{2:X2}' -f [int]$r, [int]$g, [int]$b)
}
function Mark($btn, [bool]$on) {
    if ($on) { $btn.SetResourceReference($CtlBG, 'Accent'); $btn.SetResourceReference($CtlFG, 'Ink') }
    else { $btn.ClearValue($CtlBG); $btn.ClearValue($CtlFG) }
}

# --- the editing engine: every setting has a key, e.g. 'mic.gate.threshold' or 'light.A.top' -------------
# Get-Value / Set-Value read and write the state; Command-For turns a change into the GoXLR Utility command.
function Fader-Of($st, [string]$letter) { foreach ($f in $st.faders) { if ($f.letter -eq $letter) { return $f } }; return $null }
function Get-Value($st, [string]$key) {
    $p = $key.Split('.')
    switch ($p[0]) {
        'mic' {
            if ($p[1] -eq 'gain') { return $st.mic.gain }
            if ($p[1] -eq 'deess') { return $st.mic.deess }
            if ($p[1] -eq 'eq') { return $st.mic.eq[$p[2]] }
            if ($p[1] -eq 'gate') { if ($p[2] -eq 'on') { return $st.mic.gate.enabled }; return $st.mic.gate[$p[2]] }
            if ($p[1] -eq 'comp') { return $st.mic.comp[$p[2]] }
        }
        'fx' { if ($p[1] -eq 'on') { return $st.effects.enabled }; return $st.effects[$p[1]][$p[2]] }
        'light' {
            $L = $st.lighting
            if ($p[1] -eq 'global') { return $L.global }
            if ($p[1] -eq 'anim') { return $L.anim[$p[2]] }
            if ($p[1] -eq 'btn') { return $L.buttons[$p[2]][$p[3]] }
            if ($p[1] -eq 'simple') { return $L.simple[$p[2]] }
            return $L.faders[$p[1]][$p[2]]
        }
        'fader' { $f = Fader-Of $st $p[1]; if ($p[2] -eq 'mutefn') { return $f.mute_fn }; return $f[$p[2]] }
        'cough' { if ($p[1] -eq 'hold') { return (-not $st.cough.is_toggle) }; return $st.cough.mute_fn }
    }
    return $null
}
function Set-Value($st, [string]$key, $v) {
    $p = $key.Split('.')
    switch ($p[0]) {
        'mic' {
            if ($p[1] -eq 'gain') { $st.mic.gain = $v }
            elseif ($p[1] -eq 'deess') { $st.mic.deess = $v }
            elseif ($p[1] -eq 'eq') { $st.mic.eq[$p[2]] = $v }
            elseif ($p[1] -eq 'gate') { if ($p[2] -eq 'on') { $st.mic.gate.enabled = [bool]$v } else { $st.mic.gate[$p[2]] = $v } }
            elseif ($p[1] -eq 'comp') { $st.mic.comp[$p[2]] = $v }
        }
        'fx' { if ($p[1] -eq 'on') { $st.effects.enabled = [bool]$v } else { $st.effects[$p[1]][$p[2]] = $v } }
        'light' {
            $L = $st.lighting
            if ($p[1] -eq 'global') { $L.global = $v }
            elseif ($p[1] -eq 'anim') { $L.anim[$p[2]] = $v }
            elseif ($p[1] -eq 'btn') { $L.buttons[$p[2]][$p[3]] = $v }
            elseif ($p[1] -eq 'simple') { $L.simple[$p[2]] = $v }
            else {
                $L.faders[$p[1]][$p[2]] = $v
                $f = Fader-Of $st $p[1]; $lf = $L.faders[$p[1]]
                if ($f) { $f.colour = $(if ($lf.bottom -and $lf.bottom -ne '#000000') { $lf.bottom } else { $lf.top }) }
            }
        }
        'fader' {
            $f = Fader-Of $st $p[1]
            if ($p[2] -eq 'channel') {
                # a channel can only be on one fader: the fader that had it gets this fader's old channel (a swap)
                foreach ($o in $st.faders) { if ($o.letter -ne $f.letter -and $o.channel -eq $v) { $o.channel = $f.channel } }
                $f.channel = $v
            }
            elseif ($p[2] -eq 'mutefn') { $f.mute_fn = $v }
            else { $f[$p[2]] = $v }
        }
        'cough' { if ($p[1] -eq 'hold') { $st.cough.is_toggle = -not [bool]$v } else { $st.cough.mute_fn = $v } }
    }
}
function Command-For([string]$key, $v) {
    $p = $key.Split('.'); $st = $script:S
    switch -Regex ($key) {
        '^mic\.gain$'            { return @{ SetMicrophoneGain = @($st.mic.type, [int]$v) } }
        '^mic\.eq\.'             { return @{ SetEqGain = @($EqBands[$p[2]], [int]$v) } }
        '^mic\.gate\.on$'        { return @{ SetGateActive = [bool]$v } }
        '^mic\.gate\.threshold$' { return @{ SetGateThreshold = [int]$v } }
        '^mic\.gate\.atten$'     { return @{ SetGateAttenuation = [int]$v } }
        '^mic\.comp\.threshold$' { return @{ SetCompressorThreshold = [int]$v } }
        '^mic\.comp\.ratio$'     { return @{ SetCompressorRatio = $RatioNames[[int]$v] } }
        '^mic\.comp\.makeup$'    { return @{ SetCompressorMakeupGain = [int]$v } }
        '^mic\.deess$'           { return @{ SetDeeser = [int]$v } }
        '^fx\.on$'               { return @{ SetFXEnabled = [bool]$v } }
        '^fx\.reverb\.style$'    { return @{ SetReverbStyle = [string]$v } }
        '^fx\.reverb\.amount$'   { return @{ SetReverbAmount = [int]$v } }
        '^fx\.echo\.style$'      { return @{ SetEchoStyle = [string]$v } }
        '^fx\.echo\.amount$'     { return @{ SetEchoAmount = [int]$v } }
        '^fx\.pitch\.style$'     { return @{ SetPitchStyle = [string]$v } }
        '^fx\.pitch\.amount$'    { return @{ SetPitchAmount = [int]$v } }
        '^fx\.gender\.style$'    { return @{ SetGenderStyle = [string]$v } }
        '^fx\.gender\.amount$'   { return @{ SetGenderAmount = [int]$v } }
        '^fx\.mega\.on$'         { return @{ SetMegaphoneEnabled = [bool]$v } }
        '^fx\.mega\.style$'      { return @{ SetMegaphoneStyle = [string]$v } }
        '^fx\.mega\.amount$'     { return @{ SetMegaphoneAmount = [int]$v } }
        '^fx\.robot\.on$'        { return @{ SetRobotEnabled = [bool]$v } }
        '^fx\.robot\.style$'     { return @{ SetRobotStyle = [string]$v } }
        '^fx\.tune\.on$'         { return @{ SetHardTuneEnabled = [bool]$v } }
        '^fx\.tune\.style$'      { return @{ SetHardTuneStyle = [string]$v } }
        '^fx\.tune\.amount$'     { return @{ SetHardTuneAmount = [int]$v } }
        '^fx\.tune\.source$'     { return @{ SetHardTuneSource = [string]$v } }
        '^light\.global$'        { return @{ SetGlobalColour = (C6 $v) } }
        '^light\.anim\.mode$'    { return @{ SetAnimationMode = [string]$v } }
        '^light\.anim\.mod1$'    { return @{ SetAnimationMod1 = [int]$v } }
        '^light\.anim\.mod2$'    { return @{ SetAnimationMod2 = [int]$v } }
        '^light\.anim\.dir$'     { return @{ SetAnimationWaterfall = [string]$v } }
        '^light\.btn\.(FaderMute|EffectSelector|EffectTypes)\.(on|off)$' {
            $b = $st.lighting.buttons[$p[2]]; return @{ SetButtonGroupColours = @($p[2], (C6 $b.on), (C6 $b.off)) } }
        '^light\.btn\.(FaderMute|EffectSelector|EffectTypes)\.offstyle$' { return @{ SetButtonGroupOffStyle = @($p[2], [string]$v) } }
        '^light\.btn\.\w+\.(on|off)$' { $b = $st.lighting.buttons[$p[2]]; return @{ SetButtonColours = @($p[2], (C6 $b.on), (C6 $b.off)) } }
        '^light\.btn\.\w+\.offstyle$' { return @{ SetButtonOffStyle = @($p[2], [string]$v) } }
        '^light\.simple\.'       { return @{ SetSimpleColour = @($p[2], (C6 $v)) } }
        '^light\.[ABCD]\.(top|bottom)$' { $f = $st.lighting.faders[$p[1]]; return @{ SetFaderColours = @($p[1], (C6 $f.top), (C6 $f.bottom)) } }
        '^light\.[ABCD]\.style$' { return @{ SetFaderDisplayStyle = @($p[1], [string]$v) } }
        '^fader\.[ABCD]\.channel$' { return @{ SetFader = @($p[1], [string]$v) } }
        '^fader\.[ABCD]\.mutefn$'  { return @{ SetFaderMuteFunction = @($p[1], [string]$v) } }
        '^cough\.hold$'          { return @{ SetCoughIsHold = [bool]$v } }
        '^cough\.mutefn$'        { return @{ SetCoughMuteFunction = [string]$v } }
    }
    return $null
}
# one change: remember it, send it (Live only), redraw
function Set-Edit([string]$key, $v, [bool]$quiet = $false) {
    Set-Value $script:S $key $v
    $script:HoldEdit[$key] = (Get-Date).AddMilliseconds(1500)
    $cmd = Command-For $key $v
    if ($cmd) { Send-Command $cmd }
    if (-not $quiet) { Paint-Edits; if ($key -match '^(fader|cough|light\.[ABCD])') { Paint-Mixer } ; Paint-LightPreview }
}

$script:Edits = @{}
$script:PendingEdit = @{}
function Fmt([string]$key, $v) {
    $e = $script:Edits[$key]
    $n = [int]$v
    if ($e.signed -and $n -gt 0) { return "+$n$($e.unit)" }
    return "$n$($e.unit)"
}
function On-EditSlider($s) {
    if ($script:Painting) { return }
    $key = [string]$s.Tag; $v = [int][Math]::Round($s.Value)
    if ($v -eq (Get-Value $script:S $key)) { return }
    Set-Value $script:S $key $v
    $script:HoldEdit[$key] = (Get-Date).AddMilliseconds(1500)
    if (Can-SendLive) { $script:PendingEdit[$key] = $v }
    $script:Edits[$key].label.Text = Fmt $key $v
    if ($key -match '^mic\.eq') { Paint-EqCurve }
}
function New-SliderRow([string]$key, [string]$label, [double]$min, [double]$max, [string]$unit, [string]$tip, [bool]$signed = $false) {
    $row = New-Row @(170, -1, 74); $row.Margin = Th 0 4 0 4
    $l = New-Text $label 13; $l.VerticalAlignment = 'Center'; $l.ToolTip = $tip
    $sl = New-Object Windows.Controls.Slider; $sl.Style = $Win.FindResource('HSlider')
    $sl.Minimum = $min; $sl.Maximum = $max; $sl.SmallChange = 1; $sl.LargeChange = 1; $sl.IsSnapToTickEnabled = $true; $sl.TickFrequency = 1
    $sl.Tag = $key; $sl.ToolTip = $tip; $sl.VerticalAlignment = 'Center'
    $sl.Add_ValueChanged({ param($s, $e) On-EditSlider $s })
    $v = New-Text '' 13 'Gold' 'SemiBold'; $v.HorizontalAlignment = 'Right'; $v.VerticalAlignment = 'Center'
    Put $row $l 0; Put $row $sl 1; Put $row $v 2
    $script:Edits[$key] = @{ kind = 'slider'; ctl = $sl; label = $v; unit = $unit; signed = $signed }
    return $row
}
function New-Choice([string]$key, [string]$label, $options, [string]$tip) {
    $sp = New-Stack; $sp.Margin = Th 0 4 0 8
    if ($label) { $t = New-Text $label 13 'Dim'; $t.Margin = Th 0 0 0 6; Add $sp $t | Out-Null }
    $w = New-Wrap
    $btns = @{}
    foreach ($k in $options.Keys) {
        $b = New-Btn ([string]$options[$k]) $tip; $b.Padding = Th 12 6 12 6; $b.Margin = Th 0 0 6 6
        $b.Tag = "$key|$k"
        $b.Add_Click({ param($s, $e) $k2, $v2 = ([string]$s.Tag).Split('|', 2); Set-Edit $k2 $v2; Note-Preview 'Changed' })
        Add $w $b | Out-Null; $btns[[string]$k] = $b
    }
    Add $sp $w | Out-Null
    $script:Edits[$key] = @{ kind = 'choice'; buttons = $btns }
    return $sp
}
function New-EditSwitch([string]$key, [string]$label, [string]$tip) {
    $c = New-Switch $label $tip; $c.Tag = $key
    $c.Add_Click({ param($s, $e) Set-Edit ([string]$s.Tag) ([bool]$s.IsChecked); Note-Preview "$($s.Content) turned $(if ($s.IsChecked) { 'on' } else { 'off' })" })
    $script:Edits[$key] = @{ kind = 'switch'; ctl = $c }
    return $c
}
function New-ColourRow([string]$key, [string]$label, [string]$tip) {
    $row = New-Row @(230, -1); $row.Margin = Th 0 4 0 4
    $l = New-Text $label 13; $l.VerticalAlignment = 'Center'; $l.ToolTip = $tip
    $chip = New-Object Windows.Controls.Button; $chip.Style = $Win.FindResource('Chip'); $chip.Tag = $key; $chip.HorizontalAlignment = 'Left'
    $chip.ToolTip = "$tip Click to pick a color."
    $chip.Add_Click({ param($s, $e) Show-ColourPicker $s })
    Put $row $l 0; Put $row $chip 1
    $script:Edits[$key] = @{ kind = 'colour'; ctl = $chip }
    return $row
}
function Paint-Edits {
    $script:Painting = $true
    try {
        foreach ($key in @($script:Edits.Keys)) {
            $e = $script:Edits[$key]; $v = Get-Value $script:S $key
            switch ($e.kind) {
                'slider' {
                    $sl = $e.ctl
                    if ($key -eq 'fx.gender.amount') { $r = @{ Narrow = 12; Medium = 25; Wide = 50 }[[string]$script:S.effects.gender.style]; if (-not $r) { $r = 12 }; $sl.Minimum = -$r; $sl.Maximum = $r }
                    if ($key -eq 'fx.pitch.amount') { $r = $(if ($script:S.effects.tune.on) { $(if ($script:S.effects.pitch.style -eq 'Wide') { 2 } else { 1 }) } else { 24 }); $sl.Minimum = -$r; $sl.Maximum = $r }
                    if ($null -ne $v -and [Math]::Abs($sl.Value - [double]$v) -ge 0.5) { $sl.Value = [double]$v }
                    $e.label.Text = Fmt $key $v
                }
                'choice' { foreach ($k in $e.buttons.Keys) { Mark $e.buttons[$k] ([string]$k -eq [string]$v) } }
                'switch' { $e.ctl.IsChecked = [bool]$v }
                'colour' { $hex = [string]$v; try { $e.ctl.Background = Brush $hex } catch { }; $e.ctl.Content = $hex }
            }
        }
    } finally { $script:Painting = $false }
}

# --- color picker: one shared pop-up -----------------------------------------------------------------
function Hsv-Hex([double]$h, [double]$s, [double]$v) {
    $c = $v * $s; $x = $c * (1 - [Math]::Abs((($h / 60) % 2) - 1)); $m = $v - $c
    $r, $g, $b = switch ([int][Math]::Floor($h / 60) % 6) { 0 { $c, $x, 0 } 1 { $x, $c, 0 } 2 { 0, $c, $x } 3 { 0, $x, $c } 4 { $x, 0, $c } default { $c, 0, $x } }
    return ('#{0:X2}{1:X2}{2:X2}' -f [int](($r + $m) * 255), [int](($g + $m) * 255), [int](($b + $m) * 255))
}
$PickerColours = @()
foreach ($row in @(@(1, 1), @(0.6, 1), @(1, 0.6))) { for ($h = 0; $h -lt 360; $h += 30) { $PickerColours += Hsv-Hex $h $row[0] $row[1] } }
$PickerColours += @('#FFFFFF', '#C0C0C0', '#808080', '#404040', '#000000')
$script:Pop = $null
function Show-Pop($target, $content) {
    if ($script:Pop) { $script:Pop.IsOpen = $false }
    $pop = New-Object Windows.Controls.Primitives.Popup
    $pop.PlacementTarget = $target; $pop.Placement = 'Bottom'; $pop.StaysOpen = $false; $pop.AllowsTransparency = $true
    $pop.Resources = $Win.Resources
    $card = New-Card 16; $card.Margin = Th 0 6 0 0; Res $card $BG 'Solid'
    [Windows.Documents.TextElement]::SetFontFamily($card, $Win.FontFamily)
    $card.Child = $content; $pop.Child = $card
    $script:Pop = $pop; $pop.IsOpen = $true
}
function Close-Pop { if ($script:Pop) { $script:Pop.IsOpen = $false; $script:Pop = $null } }
$script:PickKey = ''
function Show-ColourPicker($chip) {
    $script:PickKey = [string]$chip.Tag
    $sp = New-Stack; $sp.Width = 300
    $grid = New-Object Windows.Controls.Primitives.UniformGrid; $grid.Columns = 8
    foreach ($c in $PickerColours) {
        $d = New-Object Windows.Controls.Button; $d.Style = $Win.FindResource('Dot'); $d.Background = Brush $c; $d.Tag = $c; $d.ToolTip = $c
        $d.Add_Click({ param($s, $e) Pick-Colour ([string]$s.Tag) })
        Add $grid $d | Out-Null
    }
    Add $sp $grid | Out-Null
    $t = Theme-Of
    $tw = New-Wrap; $tw.Margin = Th 0 4 0 8
    foreach ($pair in @(@('This app''s color', $t.accent), @('Its second color', $t.gold))) {
        $b = New-Btn $pair[0] "Use $($pair[1]) from this app's look."; $b.Tag = $pair[1]; $b.Margin = Th 0 0 6 0; $b.Padding = Th 10 5 10 5
        $b.Add_Click({ param($s, $e) Pick-Colour ([string]$s.Tag) })
        Add $tw $b | Out-Null
    }
    Add $sp $tw | Out-Null
    $r = New-Row @(-1, 0)
    $tb = New-Object Windows.Controls.TextBox; $tb.Style = $Win.FindResource('Field'); $tb.Text = [string](Get-Value $script:S $script:PickKey)
    $tb.ToolTip = 'Type any color as #RRGGBB, for example #B400FF.'
    $ok = New-Btn 'Use' 'Use the color typed on the left.'; $ok.Margin = Th 8 0 0 0; $ok.Tag = $tb
    $ok.Add_Click({ param($s, $e) $hx = ([string]$s.Tag.Text).Trim(); if (-not $hx.StartsWith('#')) { $hx = "#$hx" }; if ($hx -match '^#[0-9A-Fa-f]{6}$') { Pick-Colour $hx } else { Say 'That color needs 6 letters/numbers, like #B400FF.' } })
    Put $r $tb 0; Put $r $ok 1
    Add $sp $r | Out-Null
    Show-Pop $chip $sp
}
function Pick-Colour([string]$hex) {
    Close-Pop
    if (-not $script:PickKey) { return }
    Set-Edit $script:PickKey ($hex.ToUpper())
    Note-Preview 'Color changed'
}

# --- Mixer page ----------------------------------------------------------------------------------------
$script:Painting = $false
$script:FaderUI = @()
$script:ChanUI = @{}
$script:PendingVol = @{}

function On-Volume($s) {
    if ($script:Painting) { return }
    $c = [string]$s.Tag
    $v = [int][Math]::Round($s.Value / 100.0 * 255)
    if ($v -eq $script:S.volumes[$c]) { return }
    $script:S.volumes[$c] = $v
    $script:Hold[$c] = (Get-Date).AddMilliseconds(900)
    if (Can-SendLive) { $script:PendingVol[$c] = $v }
    foreach ($tf in $script:S.faders) { if ($tf.channel -eq $c -and (Bright-Enough ([string]$tf.colour))) { $script:TouchColour = [string]$tf.colour; $script:TouchUntil = (Get-Date).AddMilliseconds(1500) } }
    Paint-OneVolume $c
    if (Is-Preview) { Say "Preview: $($Channels[$c]) set to $(Pct $v)% on screen only. Your GoXLR isn't touched." }
}

function Build-Mixer {
    $h = $el.MixerHost; $h.Children.Clear()
    $top = New-Row @(-1, 0, 0)
    Add $top (New-Header 'Mixer' 'Your four faders, the cough button and every channel in one place. The gear on a fader changes what it does.') | Out-Null
    $script:ProfileBtn = New-Btn 'Profile' 'Your GoXLR profile. In Live you can switch profiles here.'
    $script:ProfileBtn.VerticalAlignment = 'Center'
    $script:ProfileBtn.Add_Click({ Show-ProfileMenu })
    $save = New-Btn 'Save to profile' 'Keeps every change you made in your profile, so it is still there next time. Live only.'
    $save.VerticalAlignment = 'Center'; $save.Margin = Th 8 0 0 0
    $save.Add_Click({ Save-Profile })
    Put $top $script:ProfileBtn 1; Put $top $save 2
    Add $h $top | Out-Null

    $wrap = New-Wrap
    $script:FaderUI = @()
    for ($i = 0; $i -lt 4; $i++) {
        $card = New-Card 18; $card.Width = 168; $card.Margin = Th 0 0 14 14
        $g = New-Object Windows.Controls.Grid
        foreach ($rh in '230', 'Auto', 'Auto', 'Auto', 'Auto') {
            $rd = New-Object Windows.Controls.RowDefinition
            $rd.Height = $(if ($rh -eq 'Auto') { [Windows.GridLength]::Auto } else { New-Object Windows.GridLength([double]$rh) })
            $g.RowDefinitions.Add($rd)
        }
        $bar = New-Object Windows.Controls.Border; $bar.Height = 6; $bar.CornerRadius = New-Object Windows.CornerRadius 3; $bar.Margin = Th 0 0 0 12
        $head = New-Row @(-1, 0)
        $name = New-Text '' 17 'Text' 'SemiBold'; $name.TextTrimming = 'CharacterEllipsis'; $name.TextWrapping = 'NoWrap'; $name.HorizontalAlignment = 'Center'; $name.Margin = Th 0 14 0 0
        $gear = New-Btn ([string][char]0xE713) 'Change what this fader does: its channel, what its mute button mutes, and its name.'
        $gear.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $gear.FontWeight = [Windows.FontWeights]::Normal; $gear.Padding = Th 8 7 8 7; $gear.Tag = $i
        $gear.Add_Click({ param($s, $e) Show-FaderSetup $s ([int]$s.Tag) })
        $sub = New-Text '' 12 'Dim'; $sub.Margin = Th 0 2 0 0; $sub.HorizontalAlignment = 'Center'
        $sl = New-Object Windows.Controls.Slider; $sl.Style = $Win.FindResource('VSlider'); $sl.HorizontalAlignment = 'Center'
        $sl.Add_ValueChanged({ param($s, $e) On-Volume $s })
        $pct = New-Text '' 22 'Gold' 'SemiBold'; $pct.HorizontalAlignment = 'Center'; $pct.Margin = Th 0 8 0 12
        $mute = New-Btn 'Mute'; $mute.Tag = $i; $mute.HorizontalAlignment = 'Stretch'
        $mute.Add_Click({ param($s, $e) Toggle-FaderMute ([int]$s.Tag) })
        $k = 0
        Put $head $mute 0; $gear.Margin = Th 8 0 0 0; Put $head $gear 1
        foreach ($c in $sl, $name, $sub, $pct, $head) { [Windows.Controls.Grid]::SetRow($c, $k); $g.Children.Add($c) | Out-Null; $k++ }
        $card.Child = $g
        Add $wrap $card | Out-Null
        $script:FaderUI += @{ bar = $bar; name = $name; sub = $sub; slider = $sl; pct = $pct; mute = $mute }
    }
    # the cough button
    $cc = New-Card 16; $cc.Width = 220; $cc.Margin = Th 0 0 14 14
    $csp = New-Stack
    $ch = New-Row @(-1, 0)
    $ct = New-Text 'Cough button' 17 'Text' 'SemiBold'; $ct.VerticalAlignment = 'Center'
    $cg = New-Btn ([string][char]0xE713) 'Change how the cough button works.'
    $cg.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $cg.FontWeight = [Windows.FontWeights]::Normal; $cg.Padding = Th 8 7 8 7
    $cg.Add_Click({ param($s, $e) Show-CoughSetup $s })
    Put $ch $ct 0; Put $ch $cg 1
    Add $csp $ch | Out-Null
    $script:CoughInfo = New-Text '' 12 'Dim'; $script:CoughInfo.Margin = Th 0 4 0 14
    Add $csp $script:CoughInfo | Out-Null
    $script:CoughBtn = New-Btn 'Cough'; $script:CoughBtn.Padding = Th 14 18 14 18
    $script:CoughBtn.Add_Click({ Toggle-Cough })
    Add $csp $script:CoughBtn | Out-Null
    $tip = New-Text 'The mute buttons here do the same as the buttons on your GoXLR.' 12 'Dim'; $tip.Margin = Th 0 14 0 0
    Add $csp $tip | Out-Null
    $cc.Child = $csp
    Add $wrap $cc | Out-Null
    Add $h $wrap | Out-Null

    # every channel
    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Every channel' 'Channels that are on a fader show which one. Headphones and Line Out are your output volumes.') | Out-Null
    $script:ChanUI = @{}
    foreach ($c in $Channels.Keys) {
        $row = New-Row @(130, -1, 56, 80); $row.Margin = Th 0 4 0 4
        $lbl = New-Text $Channels[$c] 14; $lbl.VerticalAlignment = 'Center'
        $sl = New-Object Windows.Controls.Slider; $sl.Style = $Win.FindResource('HSlider'); $sl.Tag = $c; $sl.VerticalAlignment = 'Center'
        $sl.ToolTip = "$($Channels[$c]) volume"
        $sl.Add_ValueChanged({ param($s, $e) On-Volume $s })
        $pct = New-Text '' 14 'Gold' 'SemiBold'; $pct.HorizontalAlignment = 'Right'; $pct.VerticalAlignment = 'Center'
        $tag = New-Text '' 11 'Dim'; $tag.HorizontalAlignment = 'Right'; $tag.VerticalAlignment = 'Center'
        Put $row $lbl 0; Put $row $sl 1; Put $row $pct 2; Put $row $tag 3
        Add $sp $row | Out-Null
        $script:ChanUI[$c] = @{ slider = $sl; pct = $pct; tag = $tag }
    }
    $card.Child = $sp
    Add $h $card | Out-Null
}

# while you drag: only the numbers and sliders of that one channel (the full repaint made dragging feel heavy)
function Paint-OneVolume([string]$c) {
    $script:Painting = $true
    try {
        $p = Pct $script:S.volumes[$c]
        for ($i = 0; $i -lt 4; $i++) {
            if ($script:S.faders[$i].channel -ne $c) { continue }
            $ui = $script:FaderUI[$i]
            if ([Math]::Abs($ui.slider.Value - $p) -ge 0.5) { $ui.slider.Value = $p }
            $ui.pct.Text = "$p%"
        }
        $ui = $script:ChanUI[$c]
        if ($ui) { if ([Math]::Abs($ui.slider.Value - $p) -ge 0.5) { $ui.slider.Value = $p }; $ui.pct.Text = "$p%" }
    } finally { $script:Painting = $false }
    Paint-Mini
}
function Paint-Volumes {
    $script:Painting = $true
    try {
        for ($i = 0; $i -lt 4; $i++) {
            $f = $script:S.faders[$i]; $ui = $script:FaderUI[$i]; $v = $script:S.volumes[$f.channel]
            $ui.slider.Tag = $f.channel
            $p = Pct $v
            if ([Math]::Abs($ui.slider.Value - $p) -ge 0.5) { $ui.slider.Value = $p }
            $ui.pct.Text = "$p%"
        }
        foreach ($c in $Channels.Keys) {
            $ui = $script:ChanUI[$c]; $p = Pct $script:S.volumes[$c]
            if ([Math]::Abs($ui.slider.Value - $p) -ge 0.5) { $ui.slider.Value = $p }
            $ui.pct.Text = "$p%"
        }
    } finally { $script:Painting = $false }
    Paint-Mini
}

function Paint-Mixer {
    $on = @{}
    for ($i = 0; $i -lt 4; $i++) {
        $f = $script:S.faders[$i]; $ui = $script:FaderUI[$i]
        $on[$f.channel] = $f.letter
        # the fat bar fills in the fader's own color (a color too dark to see falls back to the look's accent)
        try {
            $fc = [Windows.Media.ColorConverter]::ConvertFromString([string]$f.colour)
            if (($fc.R + $fc.G + $fc.B) -lt 120) { throw 'dark' }
            $ui.slider.Foreground = Brush $f.colour
        } catch { $ui.slider.SetResourceReference([Windows.Controls.Control]::ForegroundProperty, 'Accent') }
        $ui.slider.Opacity = $(if ($f.muted) { 0.4 } else { 1.0 })
        $ui.name.Text = $(if ($f.text) { $f.text } else { $Channels[$f.channel] })
        $ui.sub.Text = "Fader $($f.letter)  ·  $($Channels[$f.channel])"
        $ui.slider.ToolTip = "Fader $($f.letter): $($Channels[$f.channel]) volume. Drag, click anywhere on the bar, or scroll the mouse wheel over it. In Live the real fader on your GoXLR moves with it."
        $scope = Get-MuteScope $f
        $ui.mute.Content = $(switch ($scope) { 'Off' { 'Mute' } 'All' { 'Muted' } 'Pending' { 'Pending' } 'Unknown' { 'Check' } default { 'Partial' } })
        $ui.mute.ToolTip = $(if ($scope -eq 'All') { 'Muted to every output.' } else { "Mute target: $($MuteWords[$f.mute_fn])" })
        if ($scope -eq 'All') { $ui.mute.Background = Brush '#FF453A' }
        elseif ($scope -ne 'Off') { $ui.mute.Background = Brush '#A35A00' }
        else { $ui.mute.ClearValue($CtlBG) }
    }
    foreach ($c in $Channels.Keys) { $script:ChanUI[$c].tag.Text = $(if ($on[$c]) { "Fader $($on[$c])" } else { '' }) }
    $cb = $script:S.cough
    $script:CoughInfo.Text = "$(if ($cb.is_toggle) { 'Press to mute, press again to unmute' } else { 'Mutes while you hold it' }). Mutes your mic to $($MuteWords[$cb.mute_fn])."
    $scope = Get-MuteScope $cb
    $script:CoughBtn.Content = Mute-Text $scope
    if ($scope -eq 'All') { $script:CoughBtn.Background = Brush '#FF453A' }
    elseif ($scope -ne 'Off') { $script:CoughBtn.Background = Brush '#A35A00' }
    else { $script:CoughBtn.ClearValue($CtlBG) }
    $script:ProfileBtn.Content = "Profile: $($script:S.profile)  ▾"
    Paint-Volumes
    Paint-MicQuick
    Paint-Mini
}

function Show-FaderSetup($target, [int]$i) {
    $f = $script:S.faders[$i]; $l = $f.letter
    $sp = New-Stack; $sp.Width = 430
    Add $sp (New-Title "Fader $l" 'Changes show straight away. In Live they go to your GoXLR; press Save to profile to keep them.') | Out-Null
    $chOpts = [ordered]@{}; foreach ($c in $Channels.Keys) { $chOpts[$c] = $Channels[$c] }
    Add $sp (New-Choice "fader.$l.channel" 'What this fader controls' $chOpts 'If another fader already has it, the two swap.') | Out-Null
    Add $sp (New-Choice "fader.$l.mutefn" 'Its mute button mutes it to' $MuteChoices 'Everything = nobody hears it. The others mute it only there.') | Out-Null
    Add $sp (New-Text 'Name on its little screen' 13 'Dim') | Out-Null
    $r = New-Row @(-1, 0); $r.Margin = Th 0 6 0 0
    $tb = New-Object Windows.Controls.TextBox; $tb.Style = $Win.FindResource('Field'); $tb.Text = [string]$f.text; $tb.MaxLength = 12
    $tb.ToolTip = 'Up to 12 letters, shown on the screen above the fader.'
    $ok = New-Btn 'Set name' 'Put this name on the fader screen.'; $ok.Margin = Th 8 0 0 0; $ok.Tag = @($l, $tb)
    $ok.Add_Click({ param($s, $e) $L2 = $s.Tag[0]; $txt = ([string]$s.Tag[1].Text).Trim()
        (Fader-Of $script:S $L2).text = $txt; Send-Command @{ SetScribbleText = @($L2, $txt) }; Paint-Mixer; Note-Preview "Fader $L2 renamed to '$txt'" })
    Put $r $tb 0; Put $r $ok 1
    Add $sp $r | Out-Null
    Show-Pop $target $sp
    Paint-Edits
}
function Show-CoughSetup($target) {
    $sp = New-Stack; $sp.Width = 400
    Add $sp (New-Title 'Cough button' '') | Out-Null
    Add $sp (New-EditSwitch 'cough.hold' 'Hold to mute (off = press once to mute, again to unmute)' 'Hold mode mutes only while your finger is on the button.') | Out-Null
    Add $sp (New-Choice 'cough.mutefn' 'It mutes your mic to' $MuteChoices 'Everything = nobody hears you.') | Out-Null
    Show-Pop $target $sp
    Paint-Edits
}

# Only Utility-confirmed scopes may light the red "all outputs" indicators.
function Get-MuteState($control) {
    if (Is-Preview) {
        if ($control.mute_state -eq 'MutedToAll' -and $control.muted) { return 'MutedToAll' }
        if ($control.muted) { return 'MutedToX' }
        return 'Unmuted'
    }
    if ($control.mute_state -in @('Unmuted','MutedToX','MutedToAll')) { return $control.mute_state }
    return 'Unknown'
}
function Get-MuteTarget($control) {
    if (Is-Preview) { return $control.mute_fn }
    return [string]$control.reported_target
}
function Get-MuteScope($control) {
    $key = if ($control.letter) { [string]$control.letter } else { 'cough' }
    if ($script:HoldMute.ContainsKey($key)) { return 'Pending' }
    switch (Get-MuteState $control) {
        'MutedToAll' { return 'All' }
        'MutedToX' {
            $target = Get-MuteTarget $control
            if ($target -in $MuteOrder) { return $target }
        }
        'Unmuted' { return 'Off' }
    }
    return 'Unknown'
}
function Get-MicScope {
    $scope = Get-MuteScope $script:S.cough
    foreach ($f in $script:S.faders) {
        if ($f.channel -ne 'Mic') { continue }
        $part = Get-MuteScope $f
        if ($part -eq 'Off' -or $part -eq $scope) { continue }
        if ($scope -eq 'Off') { $scope = $part; continue }
        if ('Pending' -in @($scope,$part)) { $scope = 'Pending' }
        elseif ('All' -in @($scope,$part)) { $scope = 'All' }
        elseif ('Unknown' -in @($scope,$part)) { $scope = 'Unknown' }
        else { $scope = 'Multiple' }
    }
    return $scope
}
function Mute-Text([string]$scope) {
    switch ($scope) {
        'Off' { return 'Mic on' }
        'All' { return 'Mic muted' }
        'Pending' { return 'Mic pending' }
        'Unknown' { return 'Mic unverified' }
        'Multiple' { return 'Muted to multiple outputs. Check routing.' }
        default { return "Muted to $($MuteWords[$scope])" }
    }
}
function Mic-Muted { return ((Get-MicScope) -eq 'All' -and -not (Is-Preview)) }
function Request-Mute($control, [string]$state) {
    $control.muted = ($state -ne 'Unmuted')
    if (Is-Preview) { $control.mute_state = $state; return }
    $key = if ($control.letter) { [string]$control.letter } else { 'cough' }
    $script:HoldMute[$key] = @{ state = $state; until = (Get-Date).AddMilliseconds(1500) }
    if ($key -eq 'cough') { Send-Command @{ SetCoughMuteState = $state } }
    else { Send-Command @{ SetFaderMuteState = @($key, $state) } }
}
function Toggle-FaderMute([int]$i) {
    $f = $script:S.faders[$i]
    Request-Mute $f $(if ($f.muted) { 'Unmuted' } else { 'MutedToX' })
    Paint-Mixer; Paint-Overlay
    Note-Preview "Fader $($f.letter) mute change requested"
}
function Toggle-Cough {
    $cb = $script:S.cough
    Request-Mute $cb $(if ($cb.muted) { 'Unmuted' } else { 'MutedToX' })
    Paint-Mixer; Paint-Overlay
    Note-Preview 'Cough button change requested'
}
function Paint-MicQuick {
    $scope = Get-MicScope
    Paint-Edge
    $el.MicQuick.Content = $(if ($scope -in @('All','Off','Pending','Unknown')) { Mute-Text $scope } else { 'Partial mute' })
    $el.MicQuick.ToolTip = "$(Mute-Text $scope). Click toggles only the cough button."
    if (Mic-Muted) { $el.MicQuick.Background = Brush '#FF453A' }
    elseif ($scope -ne 'Off') { $el.MicQuick.Background = Brush '#A35A00' }
    else { $el.MicQuick.ClearValue($CtlBG) }
}

# profiles (Live only)
function Show-ProfileMenu {
    if (Is-Preview) { Say 'Switching profiles needs Live mode. In Preview you see your saved TeK profile.'; return }
    $sp = New-Stack; $sp.MinWidth = 220
    foreach ($p in $script:S.profiles) {
        $btn = New-Btn $p "Load the profile $p"; $btn.Tag = $p; $btn.Margin = Th 0 2 0 2
        if ($p -eq $script:S.profile) { $btn.Content = "$p  (on now)" }
        $btn.Add_Click({ param($s, $e) Close-Pop; Load-Profile ([string]$s.Tag) })
        Add $sp $btn | Out-Null
    }
    Show-Pop $script:ProfileBtn $sp
}
function Load-Profile([string]$name) {
    if (-not (Can-SendLive) -or $name -eq $script:S.profile) { return }
    $session = $script:SessionId
    $ok = [Windows.MessageBox]::Show("Switch your GoXLR to the profile '$name'?`n`nYour faders, routing and lights change to that profile right away.", 'NerdyTeK GoXLR', 'YesNo', 'Question')
    if ($ok -ne 'Yes') { return }
    if ($session -ne $script:SessionId -or -not (Can-SendLive)) { Say 'Connection changed. Choose the profile again.'; return }
    Send-Command @{ LoadProfile = @($name, $true) }
    Say "Requested profile $name. Check the active profile after Utility responds."
}
function Save-Profile {
    if (-not (Can-SendLive)) { Say 'Saving needs Live mode.'; return }
    $session = $script:SessionId; $profile = $script:S.profile; $micProfile = $script:S.mic_profile
    $ok = [Windows.MessageBox]::Show("Save every change into your profile '$($script:S.profile)' and mic profile '$($script:S.mic_profile)'?`n`nThis is GoXLR Utility's copy. Your original files in Documents\GoXLR and the backup on your Desktop are not touched.", 'NerdyTeK GoXLR', 'YesNo', 'Question')
    if ($ok -ne 'Yes') { return }
    if ($session -ne $script:SessionId -or -not (Can-SendLive) -or $profile -ne $script:S.profile -or $micProfile -ne $script:S.mic_profile) {
        Say 'Connection or profile changed. Check the active profiles and try again.'; return
    }
    Send-Command @{ SaveProfile = @() }
    Send-Command @{ SaveMicProfile = @() }
    Say 'Requested both saves. Check the profiles in GoXLR Utility.'
}

# --- Routing page --------------------------------------------------------------------------------------
$script:Cells = @{}
function Build-Routing {
    $h = $el.RoutingHost; $h.Children.Clear()
    Add $h (New-Header 'Routing' 'Who hears what. A lit square means that sound goes there. Hover any square to see what it does.') | Out-Null
    $card = New-Card 20
    $g = New-Object Windows.Controls.Grid
    $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = New-Object Windows.GridLength(130); $g.ColumnDefinitions.Add($cd)
    foreach ($o in $Outputs.Keys) { $cd = New-Object Windows.Controls.ColumnDefinition; $cd.Width = New-Object Windows.GridLength(1, 'Star'); $g.ColumnDefinitions.Add($cd) }
    for ($r = 0; $r -le $Inputs.Count; $r++) { $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = [Windows.GridLength]::Auto; $g.RowDefinitions.Add($rd) }
    $c = 1
    foreach ($o in $Outputs.Keys) {
        $t = New-Text $Outputs[$o] 13 'Dim' 'SemiBold'; $t.HorizontalAlignment = 'Center'; $t.Margin = Th 0 0 0 8; $t.ToolTip = "$($Outputs[$o]): $($OutputWhy[$o])."
        [Windows.Controls.Grid]::SetColumn($t, $c); $g.Children.Add($t) | Out-Null; $c++
    }
    $r = 1
    $script:Cells = @{}
    foreach ($in in $Inputs.Keys) {
        $t = New-Text $Inputs[$in] 14; $t.VerticalAlignment = 'Center'
        [Windows.Controls.Grid]::SetRow($t, $r); $g.Children.Add($t) | Out-Null
        $c = 1
        foreach ($o in $Outputs.Keys) {
            $tb = New-Object Windows.Controls.Primitives.ToggleButton
            $tb.Style = $Win.FindResource('Cell'); $tb.Tag = "$in|$o"
            $tb.Add_Click({ param($s, $e) Toggle-Route $s })
            [Windows.Controls.Grid]::SetRow($tb, $r); [Windows.Controls.Grid]::SetColumn($tb, $c); $g.Children.Add($tb) | Out-Null
            $script:Cells["$in|$o"] = $tb
            $c++
        }
        $r++
    }
    $card.Child = $g
    Add $h $card | Out-Null
    $note = New-Text 'Careful with Mic to Headphones: you will hear yourself. Mic to Voice Chat is how people in Discord hear you.' 12 'Dim'
    $note.Margin = Th 4 0 0 0
    Add $h $note | Out-Null
}
function Paint-Routing {
    foreach ($key in $script:Cells.Keys) {
        $in, $o = $key.Split('|'); $on = [bool]$script:S.router[$in][$o]
        $tb = $script:Cells[$key]; $tb.IsChecked = $on
        $tb.ToolTip = "$($Inputs[$in]) to $($Outputs[$o]): $(if ($on) { 'ON' } else { 'off' }). When on, $($OutputWhy[$o]). Click to turn it $(if ($on) { 'off' } else { 'on' })."
    }
}
function Toggle-Route($tb) {
    $in, $o = ([string]$tb.Tag).Split('|')
    $on = [bool]$tb.IsChecked
    $script:S.router[$in][$o] = $on
    Send-Command @{ SetRouter = @($in, $o, $on) }
    Paint-Routing
    Note-Preview "$($Inputs[$in]) to $($Outputs[$o]) turned $(if ($on) { 'on' } else { 'off' })"
}

# --- Mic page ------------------------------------------------------------------------------------------
function Build-Mic {
    $h = $el.MicHost; $h.Children.Clear()
    Add $h (New-Header 'Mic' 'Everything that shapes your voice. Hover any setting for what it does. Small steps are best: change one thing, then listen.') | Out-Null

    $wrap = New-Wrap
    $c = New-Card; $c.Width = 470; $c.Margin = Th 0 0 14 14
    $sp = New-Stack
    Add $sp (New-Title 'Microphone') | Out-Null
    $script:MicTypeText = New-Text '' 13 'Dim'; $script:MicTypeText.Margin = Th 0 0 0 8
    Add $sp $script:MicTypeText | Out-Null
    Add $sp (New-SliderRow 'mic.gain' 'Gain' 0 72 ' dB' 'How much your mic is boosted before anything else. Too high = background noise and distortion.') | Out-Null
    Add $sp (New-SliderRow 'mic.deess' 'De-esser' 0 100 '%' 'Softens sharp S sounds.') | Out-Null
    $c.Child = $sp; Add $wrap $c | Out-Null

    $c = New-Card; $c.Width = 470; $c.Margin = Th 0 0 14 14
    $sp = New-Stack
    Add $sp (New-Title 'Noise gate' 'Turns your mic down when you are not talking, so keyboard and room noise stay out.') | Out-Null
    Add $sp (New-EditSwitch 'mic.gate.on' 'Noise gate on' 'Turns the noise gate on or off.') | Out-Null
    Add $sp (New-SliderRow 'mic.gate.threshold' 'Opens at' -59 0 ' dB' 'How loud you have to be before the gate lets you through. Lower = opens more easily.') | Out-Null
    Add $sp (New-SliderRow 'mic.gate.atten' 'Turns noise down by' 0 100 '%' 'How much quieter the gaps between words get. 100% = silent.') | Out-Null
    $c.Child = $sp; Add $wrap $c | Out-Null

    $c = New-Card; $c.Width = 470; $c.Margin = Th 0 0 14 14
    $sp = New-Stack
    Add $sp (New-Title 'Compressor' 'Evens out your voice: loud bits get turned down so you stay at one steady level.') | Out-Null
    Add $sp (New-SliderRow 'mic.comp.threshold' 'Starts at' -40 0 ' dB' 'The level where it starts turning loud bits down. Lower = it works more often.') | Out-Null
    Add $sp (New-SliderRow 'mic.comp.makeup' 'Makeup gain' 0 24 ' dB' 'Turns everything back up after the compressor.') | Out-Null
    Add $sp (New-Choice 'mic.comp.ratio' 'How strongly' $RatioChoices 'Higher numbers squash loud bits harder.') | Out-Null
    $c.Child = $sp; Add $wrap $c | Out-Null
    Add $h $wrap | Out-Null

    $eq = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Equalizer' 'Boost (+) or cut (-) parts of your voice. The picture shows the overall shape.') | Out-Null
    $script:EqCurve = New-Object Windows.Controls.Primitives.UniformGrid; $script:EqCurve.Columns = $EqBands.Count; $script:EqCurve.Height = 110; $script:EqCurve.Margin = Th 0 0 0 12
    Add $sp $script:EqCurve | Out-Null
    foreach ($k in $EqBands.Keys) { Add $sp (New-SliderRow "mic.eq.$k" "$k  ($($EqWords[$k]))" -9 9 ' dB' "Boost or cut the $($EqWords[$k]) part of your voice." $true) | Out-Null }
    $eq.Child = $sp
    Add $h $eq | Out-Null

    $mc = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Mic check' 'Talk and watch the bar. Works in Live mode.') | Out-Null
    $track = New-Object Windows.Controls.Border; $track.Height = 14; $track.CornerRadius = New-Object Windows.CornerRadius 7
    Res $track $BG 'Line'
    $script:MicLevelBar = New-Object Windows.Controls.Border; $script:MicLevelBar.CornerRadius = New-Object Windows.CornerRadius 7; $script:MicLevelBar.HorizontalAlignment = 'Left'; $script:MicLevelBar.Width = 0
    Res $script:MicLevelBar $BG 'Accent'
    $track.Child = $script:MicLevelBar
    Add $sp $track | Out-Null
    $mc.Child = $sp
    Add $h $mc | Out-Null
}
function Paint-EqCurve {
    $script:EqCurve.Children.Clear()
    foreach ($k in $EqBands.Keys) {
        $v = [double]$script:S.mic.eq[$k]
        $col = New-Object Windows.Controls.Grid
        foreach ($rh in 1, 1) { $rd = New-Object Windows.Controls.RowDefinition; $rd.Height = New-Object Windows.GridLength(1, 'Star'); $col.RowDefinitions.Add($rd) }
        $mid = New-Object Windows.Controls.Border; $mid.Height = 1; $mid.VerticalAlignment = 'Bottom'; Res $mid $BG 'Line'
        [Windows.Controls.Grid]::SetRow($mid, 0); $col.Children.Add($mid) | Out-Null
        $bar = New-Object Windows.Controls.Border; $bar.Width = 18; $bar.CornerRadius = New-Object Windows.CornerRadius 4
        $bar.Height = [Math]::Min(52, [Math]::Max(3, [Math]::Abs($v) / 9.0 * 52))
        if ($v -ge 0) { $bar.VerticalAlignment = 'Bottom'; [Windows.Controls.Grid]::SetRow($bar, 0); Res $bar $BG 'Accent' }
        else { $bar.VerticalAlignment = 'Top'; [Windows.Controls.Grid]::SetRow($bar, 1); Res $bar $BG 'Gold' }
        $bar.ToolTip = "$k : $(if ($v -gt 0) { '+' })$v dB"
        $col.Children.Add($bar) | Out-Null
        $script:EqCurve.Children.Add($col) | Out-Null
    }
}
function Paint-Mic {
    $m = $script:S.mic
    $script:MicTypeText.Text = "$($m.type) mic  ·  mic profile: $($script:S.mic_profile)"
    Paint-EqCurve
}
function Poll-MicLevel {
    if (-not ($script:Connected -and $el.PgMic.Visibility -eq 'Visible')) { $script:MicLevelBar.Width = 0; return }
    $Net.wantMic = $true
}
function Show-MicLevel([double]$lv) {
    if ($lv -lt 0 -or -not $script:Connected) { $script:MicLevelBar.Width = 0; return }
    # (0.8.13) 0.0 and 1.0, not 0 and 1: with whole numbers PowerShell rounds, so the bar was only ever empty or full
    $script:MicLevelBar.Width = [Math]::Max(0.0, [Math]::Min(1.0, $lv)) * $script:MicLevelBar.Parent.ActualWidth
}

# --- Effects page --------------------------------------------------------------------------------------
function New-FxCard([string]$title, [string]$sub) { $c = New-Card; $c.Width = 470; $c.Margin = Th 0 0 14 14; $sp = New-Stack; Add $sp (New-Title $title $sub) | Out-Null; $c.Child = $sp; return @($c, $sp) }
function Build-Effects {
    $h = $el.EffectsHost; $h.Children.Clear()
    Add $h (New-Header 'Effects' 'Your voice effects. Pick a preset, then change how each effect sounds. Changes apply to the preset that is on.') | Out-Null
    $card = New-Card
    $sp = New-Stack
    Add $sp (New-EditSwitch 'fx.on' 'Effects on (the FX button)' 'Turns all voice effects on or off.') | Out-Null
    Add $sp (New-Text 'Presets' 13 'Dim') | Out-Null
    $script:PresetGrid = New-Object Windows.Controls.Primitives.UniformGrid; $script:PresetGrid.Columns = 3; $script:PresetGrid.Margin = Th 0 8 0 0
    $script:PresetBtns = @()
    for ($i = 1; $i -le 6; $i++) {
        $b = New-Btn "Preset $i"; $b.Tag = $i; $b.Margin = Th 0 0 8 8; $b.Padding = Th 12 14 12 14
        $b.Add_Click({ param($s, $e) $script:S.effects.active = [int]$s.Tag; Send-Command @{ SetActiveEffectPreset = "Preset$([int]$s.Tag)" }; Paint-Effects; Note-Preview "Preset $([int]$s.Tag) chosen" })
        Add $script:PresetGrid $b | Out-Null; $script:PresetBtns += $b
    }
    Add $sp $script:PresetGrid | Out-Null
    $card.Child = $sp
    Add $h $card | Out-Null

    $wrap = New-Wrap
    $c, $sp = New-FxCard 'Reverb' 'Makes you sound like you are in a room or a hall.'
    Add $sp (New-Choice 'fx.reverb.style' '' $ReverbStyles 'The kind of room.') | Out-Null
    Add $sp (New-SliderRow 'fx.reverb.amount' 'Amount' 0 100 '%' 'How much reverb.') | Out-Null
    Add $wrap $c | Out-Null
    $c, $sp = New-FxCard 'Echo' 'Repeats of your voice.'
    Add $sp (New-Choice 'fx.echo.style' '' $EchoStyles 'The rhythm of the repeats.') | Out-Null
    Add $sp (New-SliderRow 'fx.echo.amount' 'Amount' 0 100 '%' 'How loud the echo is.') | Out-Null
    Add $wrap $c | Out-Null
    $c, $sp = New-FxCard 'Pitch' 'Makes your voice higher or lower.'
    Add $sp (New-Choice 'fx.pitch.style' '' $PitchStyles 'Narrow = small steps, Wide = big steps.') | Out-Null
    Add $sp (New-SliderRow 'fx.pitch.amount' 'Amount' -24 24 '' 'Up for higher, down for lower. With hard tune on it moves in whole notes.' $true) | Out-Null
    Add $wrap $c | Out-Null
    $c, $sp = New-FxCard 'Gender' 'Makes your voice sound deeper or lighter.'
    Add $sp (New-Choice 'fx.gender.style' '' $GenderStyles 'How far the slider can go.') | Out-Null
    Add $sp (New-SliderRow 'fx.gender.amount' 'Amount' -12 12 '' 'Down = deeper, up = lighter.' $true) | Out-Null
    Add $wrap $c | Out-Null
    $c, $sp = New-FxCard 'Megaphone' ''
    Add $sp (New-EditSwitch 'fx.mega.on' 'Megaphone on' 'The megaphone button.') | Out-Null
    Add $sp (New-Choice 'fx.mega.style' '' $MegaStyles 'The kind of sound.') | Out-Null
    Add $sp (New-SliderRow 'fx.mega.amount' 'Amount' 0 100 '%' 'How strong it is.') | Out-Null
    Add $wrap $c | Out-Null
    $c, $sp = New-FxCard 'Robot' ''
    Add $sp (New-EditSwitch 'fx.robot.on' 'Robot on' 'The robot button.') | Out-Null
    Add $sp (New-Choice 'fx.robot.style' '' $RobotStyles 'The kind of robot.') | Out-Null
    Add $wrap $c | Out-Null
    $c, $sp = New-FxCard 'Hard tune' 'Snaps your voice to musical notes (auto-tune).'
    Add $sp (New-EditSwitch 'fx.tune.on' 'Hard tune on' 'The hard tune button.') | Out-Null
    Add $sp (New-Choice 'fx.tune.style' '' $TuneStyles 'How hard it snaps.') | Out-Null
    Add $sp (New-SliderRow 'fx.tune.amount' 'Amount' 0 100 '%' 'How strong it is.') | Out-Null
    Add $sp (New-Choice 'fx.tune.source' 'Follows the key of' $TuneSources 'Which sound it listens to for the musical key.') | Out-Null
    Add $wrap $c | Out-Null
    Add $h $wrap | Out-Null
}
function Paint-Effects {
    $fx = $script:S.effects
    for ($i = 1; $i -le 6; $i++) {
        $b = $script:PresetBtns[$i - 1]; $n = $fx.names[$i - 1]
        $b.Content = $(if ($n) { "$i  ·  $n" } else { "Preset $i" })
        $b.ToolTip = "Make preset $i the one your effects use."
        Mark $b ($i -eq $fx.active)
    }
}

# --- Lights page ---------------------------------------------------------------------------------------
function Build-Lights {
    $h = $el.LightsHost; $h.Children.Clear()
    Add $h (New-Header 'Lights' 'Every light on your GoXLR. Click a color to change it. Saved looks let you switch the whole lot in one click.') | Out-Null

    # quick looks
    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Quick looks' 'One click changes all the lights. Mute buttons always stay red when muted, so you can see it.') | Out-Null
    $w = New-Wrap
    $b = New-Btn 'Match this app' 'Lights in the colors of the look this app uses.'; $b.Margin = Th 0 0 8 8
    $b.Add_Click({ $t = Theme-Of; Apply-Look (One-Colour-Look $t.accent $t.gold) "the $($t.name) colors" })
    Add $w $b | Out-Null
    $b = New-Btn 'All one color...' 'Pick one color for every light.'; $b.Margin = Th 0 0 8 8
    $b.Add_Click({ param($s, $e) Show-OneColour $s })
    Add $w $b | Out-Null
    $b = New-Btn 'Rainbow' 'Turns on the rainbow animation.'; $b.Margin = Th 0 0 8 8
    $b.Add_Click({ Set-Edit 'light.anim.mode' 'RetroRainbow'; Note-Preview 'Rainbow on' })
    Add $w $b | Out-Null
    $b = New-Btn 'Undo lights' 'Puts the lights back to how they were before the last look.'; $b.Margin = Th 0 0 8 8
    $b.Add_Click({ if ($script:LightUndo) { $u = $script:LightUndo; $script:LightUndo = $null; Apply-Look $u 'how they were' $true } else { Say 'Nothing to undo yet.' } })
    Add $w $b | Out-Null
    Add $sp $w | Out-Null
    Add $sp (New-Text 'My saved looks' 13 'Dim') | Out-Null
    $r = New-Row @(-1, 0); $r.Margin = Th 0 6 0 8
    $script:LookName = New-Object Windows.Controls.TextBox; $script:LookName.Style = $Win.FindResource('Field'); $script:LookName.Text = 'My look'
    $save = New-Btn 'Save these lights' 'Saves every light color as a look you can switch back to.'; $save.Margin = Th 8 0 0 0
    $save.Add_Click({ Save-Look })
    Put $r $script:LookName 0; Put $r $save 1
    Add $sp $r | Out-Null
    $script:LookList = New-Wrap
    Add $sp $script:LookList | Out-Null
    $card.Child = $sp
    Add $h $card | Out-Null

    # how it looks
    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'How your faders look' 'A rough picture of the four fader lights.') | Out-Null
    $script:LightPreview = New-Object Windows.Controls.Primitives.UniformGrid; $script:LightPreview.Columns = 4; $script:LightPreview.Height = 150
    Add $sp $script:LightPreview | Out-Null
    $card.Child = $sp
    Add $h $card | Out-Null

    $wrap = New-Wrap
    $c, $sp = New-FxCard 'Main color and animation' 'The main color is used across the GoXLR.'
    Add $sp (New-ColourRow 'light.global' 'Main color' 'The GoXLR''s main color.') | Out-Null
    Add $sp (New-ColourRow 'light.simple.Accent' 'GoXLR logo' 'The light behind the GoXLR logo.') | Out-Null
    Add $sp (New-Choice 'light.anim.mode' 'Animation' $AnimModes 'Moving light effects. Needs recent GoXLR firmware.') | Out-Null
    Add $sp (New-SliderRow 'light.anim.mod1' 'Animation setting 1' 0 100 '' 'Changes the animation (speed or spread, depending on the animation).') | Out-Null
    Add $sp (New-SliderRow 'light.anim.mod2' 'Animation setting 2' 0 100 '' 'Changes the animation. Some animations do not use this one; then it does nothing.') | Out-Null
    Add $sp (New-Choice 'light.anim.dir' 'Waterfall' $AnimDirs 'Which way the colors flow down the faders.') | Out-Null
    Add $wrap $c | Out-Null
    foreach ($l in $Letters) {
        $c, $sp = New-FxCard "Fader $l" ''
        Add $sp (New-ColourRow "light.$l.top" 'Top color' "The color at the top of fader $l.") | Out-Null
        Add $sp (New-ColourRow "light.$l.bottom" 'Bottom color' "The color at the bottom of fader $l.") | Out-Null
        Add $sp (New-Choice "light.$l.style" 'Style' $FaderStyles 'Meter = the lights bounce with the sound.') | Out-Null
        Add $sp (New-ColourRow "light.simple.Scribble$([array]::IndexOf($Letters, $l) + 1)" 'Screen color' "The little screen above fader $l.") | Out-Null
        Add $wrap $c | Out-Null
    }
    foreach ($b in $LightButtons.Keys) {
        $c, $sp = New-FxCard $LightButtons[$b] ''
        Add $sp (New-ColourRow "light.btn.$b.on" 'When on / pressed' 'The color when the button is on.') | Out-Null
        Add $sp (New-ColourRow "light.btn.$b.off" 'When off' 'The color when the button is off (used by the off look below).') | Out-Null
        Add $sp (New-Choice "light.btn.$b.offstyle" 'When off, the button' $OffStyles 'What the button shows while it is off.') | Out-Null
        Add $wrap $c | Out-Null
    }
    Add $h $wrap | Out-Null
}
function Paint-LightPreview {
    if (-not $script:LightPreview) { return }
    $script:LightPreview.Children.Clear()
    foreach ($l in $Letters) {
        $lf = $script:S.lighting.faders[$l]
        $sp = New-Stack; $sp.HorizontalAlignment = 'Center'
        $bar = New-Object Windows.Controls.Border; $bar.Width = 26; $bar.Height = 110; $bar.CornerRadius = New-Object Windows.CornerRadius 6
        try {
            if ($lf.style -eq 'TwoColour') {
                $gb = New-Object Windows.Media.LinearGradientBrush; $gb.StartPoint = '0.5,0'; $gb.EndPoint = '0.5,1'
                foreach ($st in @(@($lf.top, 0), @($lf.top, 0.5), @($lf.bottom, 0.5), @($lf.bottom, 1))) { $gb.GradientStops.Add((New-Object Windows.Media.GradientStop ([Windows.Media.ColorConverter]::ConvertFromString($st[0])), $st[1])) }
            } else {
                $gb = New-Object Windows.Media.LinearGradientBrush ([Windows.Media.ColorConverter]::ConvertFromString($lf.top)), ([Windows.Media.ColorConverter]::ConvertFromString($lf.bottom)), 90
            }
            $bar.Background = $gb
        } catch { Res $bar $BG 'Accent' }
        $bar.BorderThickness = Th 1 1 1 1; Res $bar ([Windows.Controls.Border]::BorderBrushProperty) 'Line'
        $f = Fader-Of $script:S $l
        $lbl = New-Text "$l  ·  $(if ($f.text) { $f.text } else { $Channels[$f.channel] })" 12 'Dim'; $lbl.HorizontalAlignment = 'Center'; $lbl.Margin = Th 0 8 0 0
        Add $sp $bar | Out-Null; Add $sp $lbl | Out-Null
        Add $script:LightPreview $sp | Out-Null
    }
}
# a look = every light key and its color/value
function Light-Keys {
    $k = @('light.global', 'light.anim.mode')
    foreach ($l in $Letters) { $k += "light.$l.top", "light.$l.bottom", "light.$l.style" }
    foreach ($b in $LightButtons.Keys) { $k += "light.btn.$b.on", "light.btn.$b.off", "light.btn.$b.offstyle" }
    foreach ($t in $LightSimple.Keys) { $k += "light.simple.$t" }
    return $k
}
function Current-Look { $v = [ordered]@{}; foreach ($k in Light-Keys) { $v[$k] = [string](Get-Value $script:S $k) }; return $v }
function One-Colour-Look([string]$main, [string]$second) {
    $v = Current-Look
    $v['light.global'] = $main; $v['light.anim.mode'] = 'None'
    foreach ($l in $Letters) { $v["light.$l.top"] = $second; $v["light.$l.bottom"] = $main }
    foreach ($b in $LightButtons.Keys) { $v["light.btn.$b.on"] = $(if ($b -in 'FaderMute', 'Cough') { '#FF0000' } else { $second }); $v["light.btn.$b.off"] = $main; $v["light.btn.$b.offstyle"] = 'Colour2' }
    foreach ($t in $LightSimple.Keys) { $v["light.simple.$t"] = $main }
    return $v
}
$script:LightUndo = $null
function Apply-Look($look, [string]$what, [bool]$isUndo = $false) {
    if (-not $isUndo) { $script:LightUndo = Current-Look }
    $n = 0
    foreach ($k in Light-Keys) {
        $v = $look.$k
        if ($null -ne $v -and [string]$v -ne [string](Get-Value $script:S $k)) { Set-Edit $k ([string]$v) $true; $n++ }
    }
    Paint-Edits; Paint-Mixer; Paint-LightPreview
    Note-Preview "Lights set to $what ($n changes)"
}
function Show-OneColour($target) {
    $sp = New-Stack; $sp.Width = 300
    Add $sp (New-Text 'Pick one color for every light' 13 'Dim') | Out-Null
    $grid = New-Object Windows.Controls.Primitives.UniformGrid; $grid.Columns = 8; $grid.Margin = Th 0 8 0 0
    foreach ($c in $PickerColours) {
        $d = New-Object Windows.Controls.Button; $d.Style = $Win.FindResource('Dot'); $d.Background = Brush $c; $d.Tag = $c; $d.ToolTip = $c
        $d.Add_Click({ param($s, $e) Close-Pop; $c2 = [string]$s.Tag; Apply-Look (One-Colour-Look $c2 $c2) "all $c2" })
        Add $grid $d | Out-Null
    }
    Add $sp $grid | Out-Null
    Show-Pop $target $sp
}
function Save-Look {
    $name = $script:LookName.Text.Trim()
    if (-not $name) { Say 'Give your look a name first.'; return }
    if (-not $Cfg.Contains('looks')) { $Cfg['looks'] = @() }
    $Cfg.looks = @($Cfg.looks | Where-Object { $_ -and $_.name -ne $name }) + @([ordered]@{ name = $name; values = (Current-Look) })
    Save-Cfg; Paint-Looks
    Say "Saved the look '$name'."
}
function Paint-Looks {
    $script:LookList.Children.Clear()
    $looks = @(); if ($Cfg.Contains('looks')) { $looks = @($Cfg.looks | Where-Object { $_ }) }
    if ($looks.Count -eq 0) { Add $script:LookList (New-Text 'No saved looks yet.' 12 'Dim') | Out-Null; return }
    foreach ($lk in $looks) {
        $b = New-Btn ([string]$lk.name) "Switch the lights to '$($lk.name)'. Right-click to delete it."; $b.Tag = [string]$lk.name; $b.Margin = Th 0 0 8 8
        $b.Add_Click({ param($s, $e) $one = @($Cfg.looks | Where-Object { $_.name -eq [string]$s.Tag })[0]; if ($one) { Apply-Look $one.values "'$($one.name)'" } })
        $b.Add_MouseRightButtonUp({ param($s, $e)
            $n = [string]$s.Tag
            if ([Windows.MessageBox]::Show("Delete the look '$n'?", 'NerdyTeK GoXLR', 'YesNo', 'Question') -eq 'Yes') { $Cfg.looks = @($Cfg.looks | Where-Object { $_.name -ne $n }); Save-Cfg; Paint-Looks }
        })
        Add $script:LookList $b | Out-Null
    }
}

# --- Sampler page --------------------------------------------------------------------------------------
$script:ViewBank = ''
function Build-Sampler {
    $h = $el.SamplerHost; $h.Children.Clear()
    Add $h (New-Header 'Sampler' 'Your sample pads in each bank. Choose how each pad plays. In Live, Play and Stop work from here.') | Out-Null
    $row = New-Stack; $row.Orientation = 'Horizontal'; $row.Margin = Th 0 0 0 14
    $script:BankBtns = @{}
    foreach ($b in 'A', 'B', 'C') {
        $btn = New-Btn "Bank $b" "Show bank $b. In Live this also makes it the active bank on your GoXLR."; $btn.Tag = $b; $btn.Margin = Th 0 0 8 0; $btn.MinWidth = 90
        $btn.Add_Click({ param($s, $e) $script:ViewBank = [string]$s.Tag; Send-Command @{ SetActiveSamplerBank = [string]$s.Tag }; Paint-Sampler })
        Add $row $btn | Out-Null; $script:BankBtns[$b] = $btn
    }
    Add $h $row | Out-Null
    $script:PadGrid = New-Object Windows.Controls.Primitives.UniformGrid; $script:PadGrid.Columns = 2
    Add $h $script:PadGrid | Out-Null
}
function Paint-Sampler {
    $sm = $script:S.sampler
    if (-not $script:ViewBank) { $script:ViewBank = $sm.active }
    $bank = $script:ViewBank
    foreach ($b in 'A', 'B', 'C') {
        $btn = $script:BankBtns[$b]
        $btn.Content = $(if ($b -eq $sm.active) { "Bank $b  (active)" } else { "Bank $b" })
        Mark $btn ($b -eq $bank)
    }
    $script:PadGrid.Children.Clear()
    foreach ($p in $Pads.Keys) {
        $c = New-Card 16; $c.Margin = Th 0 0 14 14
        $sp = New-Stack
        $hr = New-Row @(-1, 0)
        $t = New-Text $Pads[$p] 15 'Text' 'SemiBold'; $t.VerticalAlignment = 'Center'
        $stop = New-Btn ([string][char]0xE71A) 'Stop this pad (Live only).'; $stop.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $stop.Padding = Th 10 6 10 6
        $stop.Tag = "$bank|$p"; $stop.Add_Click({ param($s, $e) $b2, $p2 = ([string]$s.Tag).Split('|'); Send-Command @{ StopSamplePlayback = @($b2, $p2) } })
        Put $hr $t 0; Put $hr $stop 1
        Add $sp $hr | Out-Null
        # how this pad plays
        $mw = New-Wrap; $mw.Margin = Th 0 8 0 4
        foreach ($m in $PadModes.Keys) {
            $mb = New-Btn $PadModes[$m] 'How this pad plays when you press it.'; $mb.Padding = Th 10 5 10 5; $mb.Margin = Th 0 0 6 6
            $mb.Tag = "$bank|$p|$m"
            $mb.Add_Click({ param($s, $e) $b2, $p2, $m2 = ([string]$s.Tag).Split('|'); $script:S.sampler.modes[$b2][$p2] = $m2
                Send-Command @{ SetSamplerFunction = @($b2, $p2, $m2) }; Paint-Sampler; Note-Preview "Pad set to $($PadModes[$m2])" })
            Mark $mb ($sm.modes[$bank][$p] -eq $m)
            Add $mw $mb | Out-Null
        }
        Add $sp $mw | Out-Null
        $names = @($sm.banks[$bank][$p])
        if ($names.Count -eq 0) { Add $sp (New-Text 'Empty pad' 13 'Dim') | Out-Null }
        $k = 0
        foreach ($n in $names) {
            $r = New-Row @(-1, 0); $r.Margin = Th 0 6 0 0
            $nt = New-Text ([IO.Path]::GetFileNameWithoutExtension($n)) 13 'Dim'; $nt.VerticalAlignment = 'Center'; $nt.ToolTip = $n
            $play = New-Btn ([string][char]0xE768) "Play $n on your GoXLR (Live only)"; $play.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $play.Padding = Th 10 6 10 6
            $play.Tag = "$bank|$p|$k"
            $play.Add_Click({ param($s, $e) $b2, $p2, $k2 = ([string]$s.Tag).Split('|'); Send-Command @{ PlaySampleByIndex = @($b2, $p2, [int]$k2) }; if (Is-Preview) { Say 'Playing samples needs Live mode.' } })
            Put $r $nt 0; Put $r $play 1
            Add $sp $r | Out-Null
            $k++
        }
        $c.Child = $sp
        Add $script:PadGrid $c | Out-Null
    }
}

# --- Scenes page ---------------------------------------------------------------------------------------
$script:Undo = $null
$script:Opening = $null
function Snapshot([string]$name) {
    $v = [ordered]@{}; foreach ($c in $Channels.Keys) { $v[$c] = [int]$script:S.volumes[$c] }
    $r = [ordered]@{}; foreach ($in in $Inputs.Keys) { $r[$in] = [ordered]@{}; foreach ($o in $Outputs.Keys) { $r[$in][$o] = [bool]$script:S.router[$in][$o] } }
    $m = [ordered]@{}; $states = [ordered]@{}
    foreach ($f in $script:S.faders) {
        $state = Get-MuteState $f
        $m[$f.letter] = ($state -in @('MutedToX','MutedToAll'))
        $states[$f.letter] = [ordered]@{ channel = $f.channel; state = $state; target = (Get-MuteTarget $f) }
    }
    return [ordered]@{ name = $name; volumes = $v; router = $r; mutes = $m; faderStates = $states; saved = (Get-Date).ToString('d MMM, h:mm tt') }
}
function Apply-Scene($sc, [string]$how = 'scene') {
    # Validate every fader before changing any volume or route. Old scenes have boolean mutes only.
    if ($script:HoldMute.Count) { Say 'Wait for the previous mute change before switching scenes.'; return }
    $desired = @{}
    foreach ($f in $script:S.faders) {
        $letter = $f.letter
        if ($sc.faderStates) {
            $entry = $sc.faderStates.$letter
            if (-not $entry -or $entry.channel -ne $f.channel -or
                $entry.state -notin @('Unmuted','MutedToX','MutedToAll') -or
                ($entry.state -eq 'MutedToX' -and ($entry.target -notin $MuteOrder -or $entry.target -ne (Get-MuteTarget $f)))) {
                Say "Scene skipped. Check fader $letter assignment and mute destination."
                return
            }
            $desired[$letter] = $entry.state
        } else {
            $v = $sc.mutes.$letter
            if ($null -eq $v) { continue }
            if (-not [bool]$v) { $desired[$letter] = 'Unmuted' }
            elseif ((Get-MuteState $f) -eq 'Unmuted') { $desired[$letter] = 'MutedToX' }
        }
    }
    if ($how -eq 'scene') { $script:Undo = Snapshot 'Before' }
    if ($how -eq 'undo') { $script:Undo = $null }
    $script:PendingVol = @{}
    $sent = 0
    foreach ($c in $Channels.Keys) {
        $v = $sc.volumes.$c
        if ($null -ne $v -and [int]$v -ne $script:S.volumes[$c]) { $script:S.volumes[$c] = [int]$v; Send-Command @{ SetVolume = @($c, [int]$v) }; $sent++ }
    }
    foreach ($in in $Inputs.Keys) { foreach ($o in $Outputs.Keys) {
        $v = $sc.router.$in.$o
        if ($null -ne $v -and [bool]$v -ne [bool]$script:S.router[$in][$o]) { $script:S.router[$in][$o] = [bool]$v; Send-Command @{ SetRouter = @($in, $o, [bool]$v) }; $sent++ }
    } }
    foreach ($f in $script:S.faders) {
        $state = $desired[$f.letter]
        if ($state -and $state -ne (Get-MuteState $f)) {
            Request-Mute $f $state
            $sent++
        }
    }
    Paint-All
    if (Is-Preview) { Say "Scene '$($sc.name)' in Preview. $sent changes on screen only." }
    else { Say "Scene '$($sc.name)' requested. $sent changes sent for confirmation." }
}
function Build-Scenes {
    $h = $el.ScenesHost; $h.Children.Clear()
    Add $h (New-Header 'Scenes' 'Save your whole mix (volumes, routing and mutes) and switch to it with one click. Great for Gaming, Streaming or Discord.') | Out-Null
    $card = New-Card
    $sp = New-Stack
    $row = New-Row @(-1, 0)
    $script:SceneName = New-Object Windows.Controls.TextBox; $script:SceneName.Style = $Win.FindResource('Field'); $script:SceneName.Text = 'Gaming'
    $script:SceneName.ToolTip = 'Name your scene, then press Save.'
    $save = New-Btn 'Save my current mix' 'Saves what you have now as a scene. A scene with the same name is replaced.'; $save.Margin = Th 10 0 0 0
    $save.Add_Click({ Save-Scene })
    Put $row $script:SceneName 0; Put $row $save 1
    Add $sp $row | Out-Null
    $w = New-Wrap; $w.Margin = Th 0 10 0 0
    $undo = New-Btn 'Undo last scene' 'Puts everything back to how it was before the last scene.'; $undo.Margin = Th 0 0 8 0
    $undo.Add_Click({ if ($script:Undo) { Apply-Scene $script:Undo 'undo' } else { Say 'Nothing to undo yet.' } })
    $back = New-Btn 'Back to how it was when I opened' 'Puts volumes, routing and mutes back to how they were when this app opened (or when Live connected).'
    $back.Add_Click({ if ($script:Opening) { Apply-Scene $script:Opening 'opening' } })
    Add $w $undo | Out-Null; Add $w $back | Out-Null
    Add $sp $w | Out-Null
    $card.Child = $sp
    Add $h $card | Out-Null
    $script:SceneList = New-Stack
    Add $h $script:SceneList | Out-Null

    # switch scenes by game
    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Switch scenes by game' 'When a program you list starts, its scene goes on. Off until you turn it on.') | Out-Null
    $script:AutoSwitch = New-Switch 'Switch scenes by game' 'Checks every few seconds which of your listed programs is running.'
    $script:AutoSwitch.IsChecked = [bool]$Cfg.autoScenes
    $script:AutoSwitch.Add_Click({ param($s, $e) $Cfg.autoScenes = [bool]$s.IsChecked; $script:LastRule = $null; Save-Cfg; Say $(if ($Cfg.autoScenes) { 'Switching scenes by game is on.' } else { 'Switching scenes by game is off.' }) })
    Add $sp $script:AutoSwitch | Out-Null
    $r = New-Row @(-1, 0, 0, 0); $r.Margin = Th 0 8 0 8
    $script:RuleExe = New-Object Windows.Controls.TextBox; $script:RuleExe.Style = $Win.FindResource('Field'); $script:RuleExe.Text = ''
    $script:RuleExe.ToolTip = 'The program name, like Wow or Discord (no .exe). Or press "Pick a running program".'
    $pick = New-Btn 'Pick a running program' 'Choose from the programs open right now.'; $pick.Margin = Th 8 0 0 0
    $pick.Add_Click({ param($s, $e) Show-ProgramPicker $s })
    $script:RuleSceneBtn = New-Btn 'Choose scene' 'Which scene goes on when this program starts.'; $script:RuleSceneBtn.Margin = Th 8 0 0 0; $script:RuleSceneBtn.Tag = ''
    $script:RuleSceneBtn.Add_Click({ param($s, $e) Show-ScenePicker $s 'rule' })
    $add = New-Btn 'Add' 'Add this program and scene to the list.'; $add.Margin = Th 8 0 0 0
    $add.Add_Click({ Add-Rule })
    Put $r $script:RuleExe 0; Put $r $pick 1; Put $r $script:RuleSceneBtn 2; Put $r $add 3
    Add $sp $r | Out-Null
    $script:RuleList = New-Stack
    Add $sp $script:RuleList | Out-Null
    $nr = New-Row @(-1, 0); $nr.Margin = Th 0 10 0 0
    $nt = New-Text 'When none of these programs is running:' 13 'Dim'; $nt.VerticalAlignment = 'Center'
    $script:NoGameBtn = New-Btn 'Leave it as it is' 'Which scene goes on when you close the last listed program.'
    $script:NoGameBtn.Add_Click({ param($s, $e) Show-ScenePicker $s 'nogame' })
    Put $nr $nt 0; Put $nr $script:NoGameBtn 1
    Add $sp $nr | Out-Null
    $card.Child = $sp
    Add $h $card | Out-Null
}
function Save-Scene {
    if ($script:HoldMute.Count) { Say 'Wait for Utility to confirm the mute change before saving.'; return }
    $name = $script:SceneName.Text.Trim()
    if (-not $name) { Say 'Give your scene a name first.'; return }
    $Cfg.scenes = @($Cfg.scenes | Where-Object { $_.name -ne $name }) + @(Snapshot $name)
    Save-Cfg; Paint-Scenes
    Say "Saved the scene '$name'."
}
function Find-Scene([string]$name) { return @($Cfg.scenes | Where-Object { $_.name -eq $name })[0] }
function Paint-Scenes {
    $l = $script:SceneList; $l.Children.Clear()
    if (@($Cfg.scenes).Count -eq 0) { Add $l (New-Text 'No scenes yet. Set your mix how you like it, name it above and press Save.' 13 'Dim') | Out-Null }
    $i = 1
    foreach ($sc in $Cfg.scenes) {
        $c = New-Card 14
        $r = New-Row @(-1, 0, 0)
        $sp = New-Stack
        $hk = $(if ($Cfg.hotkeys -and $i -le 9) { "   (Ctrl+Alt+$i)" } else { '' })
        Add $sp (New-Text ([string]$sc.name + $hk) 16 'Text' 'SemiBold') | Out-Null
        $sum = @(); foreach ($ch in 'Mic', 'Chat', 'Music', 'Game', 'System') { $v = $sc.volumes.$ch; if ($null -ne $v) { $sum += "$($Channels[$ch]) $(Pct ([int]$v))%" } }
        Add $sp (New-Text (($sum -join '   ') + "   ·   saved $($sc.saved)") 12 'Dim') | Out-Null
        $apply = New-Btn 'Apply' "Switch to the scene $($sc.name)."; $apply.Tag = [string]$sc.name; $apply.Margin = Th 10 0 0 0
        $apply.Add_Click({ param($s, $e) $one = Find-Scene ([string]$s.Tag); if ($one) { Apply-Scene $one } })
        $del = New-Btn 'Delete' "Delete the scene $($sc.name). Your GoXLR doesn't change."; $del.Tag = [string]$sc.name; $del.Margin = Th 8 0 0 0
        $del.Add_Click({ param($s, $e)
            $n = [string]$s.Tag
            if ([Windows.MessageBox]::Show("Delete the scene '$n'?", 'NerdyTeK GoXLR', 'YesNo', 'Question') -eq 'Yes') {
                $Cfg.scenes = @($Cfg.scenes | Where-Object { $_.name -ne $n }); Save-Cfg; Paint-Scenes; Say "Deleted the scene '$n'."
            } })
        Put $r $sp 0; Put $r $apply 1; Put $r $del 2
        $c.Child = $r
        Add $l $c | Out-Null
        $i++
    }
    # game rules
    $script:RuleList.Children.Clear()
    foreach ($ru in @($Cfg.gameRules)) {
        $r = New-Row @(-1, 0); $r.Margin = Th 0 3 0 3
        $t = New-Text "When $($ru.exe) is running  →  $($ru.scene)$(if (-not (Find-Scene ([string]$ru.scene))) { '  (that scene is gone)' })" 13; $t.VerticalAlignment = 'Center'
        $d = New-Btn 'Remove' 'Take this program off the list.'; $d.Tag = [string]$ru.exe
        $d.Add_Click({ param($s, $e) $Cfg.gameRules = @($Cfg.gameRules | Where-Object { $_.exe -ne [string]$s.Tag }); Save-Cfg; Paint-Scenes })
        Put $r $t 0; Put $r $d 1
        Add $script:RuleList $r | Out-Null
    }
    if (@($Cfg.gameRules).Count -eq 0) { Add $script:RuleList (New-Text 'No programs listed yet.' 12 'Dim') | Out-Null }
    $script:NoGameBtn.Content = $(if ($Cfg.noGameScene) { [string]$Cfg.noGameScene } else { 'Leave it as it is' })
    $script:RuleSceneBtn.Content = $(if ($script:RuleSceneBtn.Tag) { [string]$script:RuleSceneBtn.Tag } else { 'Choose scene' })
    if ($script:TrayScenes) { Fill-TrayScenes }
}
function Show-ScenePicker($target, [string]$for) {
    $sp = New-Stack; $sp.MinWidth = 220
    if ($for -eq 'nogame') {
        $b = New-Btn 'Leave it as it is'; $b.Margin = Th 0 2 0 2; $b.Tag = ''
        $b.Add_Click({ param($s, $e) Close-Pop; $Cfg.noGameScene = ''; Save-Cfg; Paint-Scenes })
        Add $sp $b | Out-Null
    }
    foreach ($sc in $Cfg.scenes) {
        $b = New-Btn ([string]$sc.name); $b.Margin = Th 0 2 0 2; $b.Tag = "$for|$($sc.name)"
        $b.Add_Click({ param($s, $e) Close-Pop; $f2, $n2 = ([string]$s.Tag).Split('|', 2)
            if ($f2 -eq 'nogame') { $Cfg.noGameScene = $n2; Save-Cfg } else { $script:RuleSceneBtn.Tag = $n2 }
            Paint-Scenes })
        Add $sp $b | Out-Null
    }
    if (@($Cfg.scenes).Count -eq 0) { Add $sp (New-Text 'Save a scene first.' 13 'Dim') | Out-Null }
    Show-Pop $target $sp
}
function Show-ProgramPicker($target) {
    $sp = New-Stack; $sp.MinWidth = 260
    $names = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowTitle } | Select-Object -ExpandProperty ProcessName -Unique | Sort-Object)
    $sv = New-Object Windows.Controls.ScrollViewer; $sv.MaxHeight = 360; $sv.VerticalScrollBarVisibility = 'Auto'
    $inner = New-Stack
    foreach ($n in $names) {
        $b = New-Btn $n; $b.Margin = Th 0 2 0 2; $b.Tag = $n
        $b.Add_Click({ param($s, $e) Close-Pop; $script:RuleExe.Text = [string]$s.Tag })
        Add $inner $b | Out-Null
    }
    $sv.Content = $inner
    Add $sp $sv | Out-Null
    Show-Pop $target $sp
}
function Add-Rule {
    $exe = ($script:RuleExe.Text.Trim() -replace '\.exe$', '')
    $sc = [string]$script:RuleSceneBtn.Tag
    if (-not $exe) { Say 'Type a program name or press "Pick a running program".'; return }
    if (-not $sc) { Say 'Choose which scene goes on for it.'; return }
    $Cfg.gameRules = @($Cfg.gameRules | Where-Object { $_.exe -ne $exe }) + @([ordered]@{ exe = $exe; scene = $sc })
    Save-Cfg; $script:RuleExe.Text = ''; $script:RuleSceneBtn.Tag = ''; Paint-Scenes
    Say "Added: when $exe starts, '$sc' goes on$(if (-not $Cfg.autoScenes) { ' (turn on Switch scenes by game for it to work)' })."
}
# every few seconds: which listed program is running? (newest rule order wins)
$script:LastRule = $null
function Check-Games {
    if (-not $Cfg.autoScenes -or $script:HoldMute.Count) { return }
    $hit = $null
    foreach ($ru in @($Cfg.gameRules)) { if (Get-Process -Name ([string]$ru.exe) -ErrorAction SilentlyContinue) { $hit = $ru; break } }
    $id = $(if ($hit) { [string]$hit.exe } else { '' })
    if ($id -eq $script:LastRule) { return }
    $was = $script:LastRule; $script:LastRule = $id
    if ($null -eq $was -and -not $hit) { return }
    if ($hit) { $sc = Find-Scene ([string]$hit.scene); if ($sc) { Log "game scene: $($hit.exe) -> $($hit.scene)"; Apply-Scene $sc } }
    elseif ($Cfg.noGameScene) { $sc = Find-Scene ([string]$Cfg.noGameScene); if ($sc) { Log "game scene: none -> $($Cfg.noGameScene)"; Apply-Scene $sc } }
}

# --- help and reports (0.8) ---------------------------------------------------------------------------------
function Shared-Look { $t = Theme-Of; return @{ bg = $t.bg; card = $t.card; text = $t.text; dim = $t.dim; accent = $t.accent } }
function Open-Report {
    if (-not $script:SharedOk) { Say 'The report helper file (NerdyTeK.Shared.ps1) is missing from this folder. The log is in %APPDATA%\NerdyTeK\goxlr.log.'; return }
    # GoXLR serial numbers never go in a report
    $hide = @($script:Serial)
    try { $hide += @(Select-String -Path $LogPath -Pattern 'connected to (\S+)' -AllMatches | ForEach-Object { $_.Matches } | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique) } catch { }
    $extra = @("Mode: $(if ($script:S.source -eq 'live') { 'Live' } else { 'Preview' })", "Look: $([string]$Cfg.theme)", "Windows page loaded: $($script:SoundOk)")
    try { $null = Show-NerdyReport -App 'NerdyTeK GoXLR' -Version $Version -LogPath $LogPath -CfgPath $CfgPath -Hide $hide -Extra $extra -Where $ReportWhere -Url $ReportUrl -Look (Shared-Look) }
    catch { Log "report window: $_"; Say 'The report window would not open (the reason is in the log).' }
}
$HelpItems = @(
    @{ head = 'The small bar' },
    @{ icon = 0xE700; name = 'Grip'; text = 'Drag here (or any empty spot) to move the bar. Double-click the bar to open the big window.' },
    @{ name = 'Fader tiles'; text = 'Your four faders: name, a bar in its GoXLR color, and its level. Scroll the mouse wheel on one to change it. Click it to mute or unmute.' },
    @{ icon = 0xE720; name = 'Mic'; text = 'Your mic. Plain = on. Red and crossed out = muted to everything. Amber with a ! = muted to only some outputs, for example stream only. Click to switch. Same as the cough button on the GoXLR.' },
    @{ icon = 0xE740; name = 'More'; text = 'Opens the big window with every setting.' },
    @{ icon = 0xE711; name = 'Close'; text = 'Hides the small bar while the big window is open. If the big window is closed, this closes the app. Your GoXLR keeps playing either way.' },
    @{ head = 'The big window' },
    @{ icon = 0xE767; name = 'Mixer'; text = 'The four faders, the cough button and every channel volume. The gear on a fader changes what it controls, what its mute does, and its name.' },
    @{ icon = 0xE71B; name = 'Routing'; text = 'Who hears what. A lit square means that sound goes there, for example Music to Stream.' },
    @{ icon = 0xE720; name = 'Mic'; text = 'Gain, noise gate, compressor, de-esser and the 10-band EQ. Change one thing, then listen.' },
    @{ icon = 0xE945; name = 'Effects'; text = 'The six effect presets and each effect: reverb, echo, pitch, gender, megaphone, robot, hard tune.' },
    @{ icon = 0xE706; name = 'Lights'; text = 'Every light on the GoXLR. Quick looks change them all at once; Undo puts them back.' },
    @{ icon = 0xE8D6; name = 'Sampler'; text = 'Your sample pads in banks A, B and C, and how each pad plays.' },
    @{ icon = 0xE8F1; name = 'Scenes'; text = 'Save your whole mix under a name and switch back to it with one click.' },
    @{ icon = 0xE7F5; name = 'Windows'; text = 'Every program''s own volume, which programs are playing and how loud, and your playback and recording devices.' },
    @{ icon = 0xE713; name = 'Settings'; text = 'Looks, colors that react, Live control, linking with NerdyTeK Music, and reporting a problem.' },
    @{ head = 'Words on screen' },
    @{ name = 'Live'; text = 'Green. This app is controlling your real GoXLR through GoXLR Utility.' },
    @{ name = 'Preview'; text = 'Orange. This app is only showing a copy of your saved profile. Nothing you do reaches the GoXLR.' },
    @{ name = 'Save to profile'; text = 'Changes work straight away but are only kept for next time when you press this.' },
    @{ name = 'beta'; text = 'This app is still being built. If something goes wrong, use Settings, Report a problem.' }
)
function Open-Help {
    if (-not $script:SharedOk) { Say 'The help file (NerdyTeK.Shared.ps1) is missing from this folder.'; return }
    try { $null = Show-NerdyHelp -App 'NerdyTeK GoXLR' -Items $HelpItems -Intro 'Hover anything in the app for a line about what it does. This is the whole map.' -Look (Shared-Look) }
    catch { Log "help window: $_"; Say 'The help window would not open (the reason is in the log).' }
}

# --- link with NerdyTeK Music (0.8): when both are running, the small bar sits right under the Music bar ----------
$MusicBarPath = Join-Path $DataDir 'music.bar.json'
$script:LinkAt = [DateTime]::MinValue; $script:LinkStamp = [DateTime]::MinValue; $script:LinkRect = $null
$script:LinkMoving = $false; $script:Linked = $false; $script:MusicAlive = $false; $script:MusicAliveAt = [DateTime]::MinValue
function Music-Alive {
    if (((Get-Date) - $script:MusicAliveAt).TotalSeconds -lt 2) { return $script:MusicAlive }
    $script:MusicAliveAt = Get-Date
    $m = $null; $ok = $false
    try { $ok = [Threading.Mutex]::TryOpenExisting('Local\NerdyTeKMusic', [ref]$m) } catch { $ok = $false }
    if ($m) { try { $m.Dispose() } catch { } }
    $script:MusicAlive = [bool]$ok
    return $script:MusicAlive
}
function Sync-Link {
    # while the Music bar is being dragged this runs on every beat of the fast link timer, so the bars move together;
    # the rest of the time it looks about eight times a second
    $hot = ((Get-Date) -lt $script:LinkHotUntil)
    if (-not $hot -and ((Get-Date) - $script:LinkAt).TotalMilliseconds -lt 120) { return }
    $script:LinkAt = Get-Date
    if (-not $hot) { Paint-LinkBtn }
    $was = $script:Linked; $script:Linked = $false
    if (-not $Cfg.link -or -not $script:Mini -or -not $script:Mini.IsVisible) { return }
    if (-not (Music-Alive) -or -not (Test-Path $MusicBarPath)) { return }
    $st = [IO.File]::GetLastWriteTimeUtc($MusicBarPath)
    if ($st -ne $script:LinkStamp) {
        $script:LinkHotUntil = (Get-Date).AddMilliseconds(900)         # it is moving: follow closely for a moment
        # (caught mid-write? then try again on the next beat instead of keeping the old place)
        try { $script:LinkRect = [IO.File]::ReadAllText($MusicBarPath) | ConvertFrom-Json; $script:LinkStamp = $st } catch { return }
    }
    $r = $script:LinkRect
    if (-not $r -or -not $r.visible -or [double]$r.w -lt 50) { return }
    $mw = $script:Mini.ActualWidth; $mh = $script:Mini.ActualHeight
    if ($mw -lt 10) { return }
    $x = [double]$r.x + ([double]$r.w - $mw) / 2; $y = [double]$r.y + [double]$r.h + 6
    $bottom = [Windows.SystemParameters]::VirtualScreenTop + [Windows.SystemParameters]::VirtualScreenHeight
    if ($y + $mh -gt $bottom) { $y = [double]$r.y - $mh - 6 }        # no room under it: sit on top of it
    # (0.8.1) never off the side of the screen (the Music bar in a corner is narrower than this bar)
    $left = [Windows.SystemParameters]::VirtualScreenLeft; $right = $left + [Windows.SystemParameters]::VirtualScreenWidth
    $x = [Math]::Max($left + 4, [Math]::Min($right - $mw - 4, $x))
    $script:Linked = $true
    if ([Math]::Abs($script:Mini.Left - $x) -gt 0.5 -or [Math]::Abs($script:Mini.Top - $y) -gt 0.5) {
        $far = ([Math]::Abs($script:Mini.Left - $x) + [Math]::Abs($script:Mini.Top - $y)) -gt 300
        $script:LinkMoving = $true
        try { $script:Mini.Left = $x; $script:Mini.Top = $y } finally { $script:LinkMoving = $false }
        # (0.8.6) a big jump (the Music bar went to another screen): make sure this bar is still on top there
        if ($far) { Keep-MiniOnTop $true; Log "small bar followed the Music bar to $([int]$x), $([int]$y)" }
    }
}
# (0.8.6) about once a second: if Windows has taken "always on
# top" away from the small bar, put it back. Nothing is activated, moved or resized.
$script:TopAt = [DateTime]::MinValue; $script:MiniHwnd = [IntPtr]::Zero
function Keep-MiniOnTop([bool]$force = $false) {
    if (-not $script:Mini -or -not $script:Mini.IsVisible) { return }
    if (-not $force -and ((Get-Date) - $script:TopAt).TotalMilliseconds -lt 1000) { return }
    $script:TopAt = Get-Date
    try {
        if ($script:MiniHwnd -eq [IntPtr]::Zero) { $script:MiniHwnd = (New-Object Windows.Interop.WindowInteropHelper $script:Mini).Handle }
        if ($script:MiniHwnd -eq [IntPtr]::Zero) { return }
        if ([NtGxWin]::KeepOnTop($script:MiniHwnd, $force)) { Log "small bar had lost 'always on top' at $([int]$script:Mini.Left), $([int]$script:Mini.Top): put back" }
    } catch { }
}

# --- Windows page (0.7) ----------------------------------------------------------------------------------
$script:WinApps = $null; $script:WinOut = $null; $script:WinIn = $null; $script:WinPainting = $false
function Build-Windows {
    $h = $el.WindowsHost; $h.Children.Clear()
    $top = New-Row @(-1, 0)
    Add $top (New-Header 'Windows sound' 'Every program''s volume and your devices, without opening Windows settings.') | Out-Null
    $rf = New-Btn 'Refresh' 'Read it again from Windows.'; $rf.VerticalAlignment = 'Center'; $rf.Add_Click({ Paint-Windows; Say 'Read again from Windows.' })
    Put $top $rf 1
    Add $h $top | Out-Null

    $card = New-Card; $sp = New-Stack
    Add $sp (New-Title 'Programs' 'Each program''s own volume, like the Windows volume mixer. The green bar is how loud it is right now.') | Out-Null
    $script:WinApps = New-Stack; Add $sp $script:WinApps | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card; $sp = New-Stack
    Add $sp (New-Title 'Playback' 'Where sound comes out, and how loud each one is right now. Just a list: it changes nothing.') | Out-Null
    $script:WinOut = New-Stack; Add $sp $script:WinOut | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card; $sp = New-Stack
    Add $sp (New-Title 'Recording' 'Where sound comes in. A level only shows while some program is listening to it. Just a list.') | Out-Null
    $script:WinIn = New-Stack; Add $sp $script:WinIn | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card; $sp = New-Stack
    Add $sp (New-Title 'Open in Windows' 'For the things this page does not change, such as which device is the default.') | Out-Null
    $w = New-Wrap
    foreach ($it in @(@('Sound settings', 'ms-settings:sound', ''), @('Volume mixer', 'ms-settings:apps-volume', ''), @('Classic sound panel', 'control.exe', 'mmsys.cpl'))) {
        $b = New-Btn $it[0] "Opens the Windows $($it[0].ToLower())."; $b.Margin = Th 0 0 8 8; $b.Tag = $it
        $b.Add_Click({ param($s, $e) try { if ($s.Tag[2]) { Start-Process $s.Tag[1] $s.Tag[2] } else { Start-Process $s.Tag[1] } } catch { Say "Windows would not open that: $($_.Exception.Message)" } })
        Add $w $b | Out-Null
    }
    Add $sp $w | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null
}
# "Music (3- TC-Helicon GoXLR)" -> "GoXLR Music"
function Short-Device([string]$n) {
    if ($n -match '^(.*?)\s*\(\d*-?\s*TC-Helicon GoXLR[^)]*\)\s*$') { return 'GoXLR ' + $Matches[1].Trim() }
    return ($n -replace '^\d+\s*-\s*', '')
}
function App-Name($a) {
    if ([string]$a.Exe -match '^(AMP|AppleMusic)') { return 'Apple Music' }
    if ([int]$a.Pid -eq 0) { return 'System sounds' }
    return [string]$a.Name
}
function Add-DeviceRows($host2, [int]$flow) {
    $host2.Children.Clear()
    $list = @([NtGxSound.Sound]::Devices($flow))
    if ($list.Count -eq 0) { Add $host2 (New-Text 'None found.' 13 'Dim') | Out-Null; return }
    foreach ($d in $list) {
        $row = New-Row @(-1, 0, 76, 50); $row.Margin = Th 0 3 0 3
        $n = New-Text (Short-Device ([string]$d.Name)) 13; $n.VerticalAlignment = 'Center'; $n.TextTrimming = 'CharacterEllipsis'; $n.TextWrapping = 'NoWrap'; $n.ToolTip = [string]$d.Name
        $tags = New-Object Windows.Controls.StackPanel; $tags.Orientation = 'Horizontal'; $tags.VerticalAlignment = 'Center'
        foreach ($tg in @($(if ($d.IsDefault) { 'Default' }), $(if ($d.IsComm) { 'Calls' })) | Where-Object { $_ }) {
            $pill = New-Object Windows.Controls.Border; $pill.CornerRadius = New-Object Windows.CornerRadius 9; $pill.Padding = Th 8 1 8 2; $pill.Margin = Th 6 0 0 0
            Res $pill $BG 'Accent'
            $pt = New-Text $tg 11 'Ink' 'SemiBold'; $pill.Child = $pt
            $pill.ToolTip = $(if ($tg -eq 'Default') { 'Windows plays sound here unless a program is told otherwise.' } else { 'Windows uses this one for calls.' })
            $null = $tags.Children.Add($pill)
        }
        $v = New-Text $(if ($d.Muted) { 'muted' } elseif ($d.Volume -ge 0) { "$($d.Volume)%" } else { '' }) 12 'Dim'; $v.HorizontalAlignment = 'Right'; $v.VerticalAlignment = 'Center'
        $mt = New-Meter 60; $mt.track.Margin = Th 12 0 0 0; $mt.track.ToolTip = 'How loud this device is right now.'
        $script:WinMeters["d|$([string]$d.Id)"] = $mt
        Put $row $n 0; Put $row $tags 1; Put $row $mt.track 2; Put $row $v 3
        Add $host2 $row | Out-Null
    }
}
# a thin level bar: @{ track; fill; max; now }
function New-Meter([double]$w) {
    $track = New-Object Windows.Controls.Border; $track.Width = $w; $track.Height = 4; $track.CornerRadius = New-Object Windows.CornerRadius 2
    $track.HorizontalAlignment = 'Left'; $track.VerticalAlignment = 'Center'; Res $track $BG 'Line'
    $fill = New-Object Windows.Controls.Border; $fill.Height = 4; $fill.CornerRadius = New-Object Windows.CornerRadius 2; $fill.HorizontalAlignment = 'Left'; $fill.Width = 0
    Res $fill $BG 'Good'
    $track.Child = $fill
    return @{ track = $track; fill = $fill; max = $w; now = 0.0 }
}
$script:WinMeters = @{}; $script:LevelSkip = 0
# about 6 times a second while you are looking at the Windows page: move the level bars. Read-only.
function Sync-Levels {
    if (-not $script:SoundOk -or $script:WinMeters.Count -eq 0) { return }
    if ($el.PgWindows.Visibility -ne 'Visible' -or -not $Win.IsVisible -or $Win.WindowState -eq 'Minimized') { return }
    $script:LevelSkip = ($script:LevelSkip + 1) % 2; if ($script:LevelSkip -ne 0) { return }
    $lv = [NtGxSound.Sound]::Levels()
    foreach ($k in @($script:WinMeters.Keys)) {
        $m = $script:WinMeters[$k]
        $p = 0.0; if ($lv.ContainsKey($k)) { $p = [double]$lv[$k] }
        $p = [Math]::Sqrt([Math]::Max(0.0, [Math]::Min(1.0, $p)))          # quiet sounds still show
        $m.now = [Math]::Max($p, $m.now * 0.72)                             # falls back smoothly
        $m.fill.Width = [Math]::Round($m.max * $m.now, 1)
    }
}
# what the Programs list would show, as one line of text: the page only rebuilds when this changes
function Windows-Sig {
    if (-not $script:SoundOk) { return '' }
    return (@([NtGxSound.Sound]::Apps() | ForEach-Object { "$($_.Pid)|$($_.DeviceId)|$($_.Volume)|$($_.Muted)|$($_.Playing)" }) -join ';')
}
$script:WinSig = ''; $script:WinAt = [DateTime]::MinValue
function Paint-Windows {
    if (-not $script:WinApps) { return }
    if (-not $script:SoundOk) {
        $script:WinApps.Children.Clear()
        Add $script:WinApps (New-Text 'This page could not load on this PC (the reason is in the log). The buttons at the bottom still open the Windows pages.' 13 'Dim') | Out-Null
        return
    }
    $script:WinPainting = $true
    try {
        $script:WinApps.Children.Clear(); $script:WinMeters = @{}
        $all = @([NtGxSound.Sound]::Apps())
        $script:WinSig = (@($all | ForEach-Object { "$($_.Pid)|$($_.DeviceId)|$($_.Volume)|$($_.Muted)|$($_.Playing)" }) -join ';')
        # idle system sounds and our own helper windows only add noise: they show when they are actually playing
        $apps = @($all | Where-Object { $_.Playing -or ([int]$_.Pid -ne 0 -and [string]$_.Exe -notmatch '^(powershell|pwsh)$') } | Sort-Object @{ Expression = { -not $_.Playing } }, @{ Expression = { App-Name $_ } })
        if ($apps.Count -eq 0) { Add $script:WinApps (New-Text 'No program has a volume in Windows right now.' 13 'Dim') | Out-Null }
        foreach ($a in $apps) {
            $nmText = App-Name $a
            $row = New-Row @(210, -1, 50, 0); $row.Margin = Th 0 3 0 3
            $nm = New-Stack; $nm.VerticalAlignment = 'Center'
            $n1 = New-Text $nmText 13 'Text' 'SemiBold'; $n1.TextTrimming = 'CharacterEllipsis'; $n1.TextWrapping = 'NoWrap'
            $n2 = New-Text ($(if ($a.Playing) { 'Playing on ' } else { 'On ' }) + (Short-Device ([string]$a.Device))) 11 $(if ($a.Playing) { 'Gold' } else { 'Dim' }); $n2.TextTrimming = 'CharacterEllipsis'; $n2.TextWrapping = 'NoWrap'
            Add $nm $n1 | Out-Null; Add $nm $n2 | Out-Null
            $mt = New-Meter 150; $mt.track.Margin = Th 0 4 0 0; $mt.track.ToolTip = "How loud $nmText is right now."
            Add $nm $mt.track | Out-Null; $script:WinMeters["a|$([int]$a.Pid)|$([string]$a.DeviceId)"] = $mt
            $pct = New-Text "$($a.Volume)%" 13 'Gold' 'SemiBold'; $pct.HorizontalAlignment = 'Right'; $pct.VerticalAlignment = 'Center'
            $sl = New-Object Windows.Controls.Slider; $sl.Style = $Win.FindResource('HSlider'); $sl.VerticalAlignment = 'Center'; $sl.Margin = Th 10 0 0 0
            $sl.Value = [double]$a.Volume
            $sl.Tag = @{ dev = [string]$a.DeviceId; pid = [int]$a.Pid; pct = $pct; name = $nmText }
            $sl.ToolTip = "$nmText`: its own volume in Windows. Drag or click (the mouse wheel scrolls the page here)."
            $sl.Add_ValueChanged({ param($s, $e)
                if ($script:WinPainting) { return }
                $t = $s.Tag; $v = [int][Math]::Round($s.Value)
                $done = [NtGxSound.Sound]::SetVolume($t.dev, $t.pid, $v)
                $t.pct.Text = "$v%"; $script:WinAt = (Get-Date).AddSeconds(2)
                if ($done -lt 1) { Say "Windows did not take that for $($t.name). Press Refresh." } else { Say "$($t.name): $v% in Windows." }
            })
            # a round speaker button, like the Music bar's: red and crossed out when that program is muted
            $mu = New-Btn ([string][char]$(if ($a.Muted) { 0xE74F } else { 0xE767 })) "Mute or unmute $nmText in Windows."
            $mu.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $mu.FontWeight = [Windows.FontWeights]::Normal
            $mu.Padding = Th 0 0 0 0; $mu.Width = 32; $mu.Height = 32; $mu.Margin = Th 10 0 0 0
            if ($a.Muted) { $mu.Background = Brush '#FF453A' }
            $mu.Tag = @{ dev = [string]$a.DeviceId; pid = [int]$a.Pid; muted = [bool]$a.Muted; name = $nmText }
            $mu.Add_Click({ param($s, $e)
                $t = $s.Tag; $want = -not $t.muted
                $done = [NtGxSound.Sound]::SetMute($t.dev, $t.pid, $want)
                if ($done -ge 1) { $t.muted = $want; $s.Content = [string][char]$(if ($want) { 0xE74F } else { 0xE767 }); if ($want) { $s.Background = Brush '#FF453A' } else { $s.ClearValue($CtlBG) }; Say "$($t.name) $(if ($want) { 'muted' } else { 'unmuted' }) in Windows." }
                else { Say "Windows did not take that for $($t.name). Press Refresh." }
                $script:WinAt = (Get-Date).AddSeconds(2)
            })
            Put $row $nm 0; Put $row $sl 1; Put $row $pct 2; Put $row $mu 3
            Add $script:WinApps $row | Out-Null
        }
        Add-DeviceRows $script:WinOut 0
        Add-DeviceRows $script:WinIn 1
        if ([NtGxSound.Sound]::Error) { Log "windows page: $([NtGxSound.Sound]::Error)" }
    } finally { $script:WinPainting = $false }
}
# while you are on the Windows page it keeps itself up to date (a new program appears by itself). It never
# rebuilds while a mouse button is down, so it cannot pull a slider out of your hand.
function Sync-Windows {
    if (-not $script:SoundOk -or $el.PgWindows.Visibility -ne 'Visible' -or -not $Win.IsVisible) { return }
    if ((Get-Date) -lt $script:WinAt) { return }
    $script:WinAt = (Get-Date).AddSeconds(2)
    if ([Windows.Input.Mouse]::LeftButton -eq 'Pressed') { return }
    if ((Windows-Sig) -ne $script:WinSig) { Paint-Windows }
}

# --- Settings page -------------------------------------------------------------------------------------
$script:LookBtns = @{}
function Paint-LookPicker {
    foreach ($k in @($script:LookBtns.Keys)) { $script:LookBtns[$k].Content = $(if ($k -eq [string]$Cfg.theme) { [string][char]0x2713 + ' ' + $Themes[$k].name } else { $Themes[$k].name }) }
}
function Build-Settings {
    $h = $el.SettingsHost; $h.Children.Clear()
    Add $h (New-Header 'Settings' 'Everything that does something by itself starts off.') | Out-Null

    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Help' 'This app is still being built (beta). If anything goes wrong, a report shows exactly what happened.') | Out-Null
    $w = New-Wrap
    $b = New-Btn 'How to use' 'What every button and icon does.'; $b.Margin = Th 0 0 8 0; $b.Add_Click({ Open-Help }); Add $w $b | Out-Null
    $b = New-Btn 'Report a problem' 'Builds one block of text with everything needed to fix a problem, for you to copy. Nothing is sent by itself.'; $b.Margin = Th 0 0 8 0; $b.Add_Click({ Open-Report }); Add $w $b | Out-Null
    $b = New-Btn 'Open the log' 'The plain-text diary this app keeps.'; $b.Add_Click({ try { if (Test-Path $LogPath) { Start-Process notepad.exe $LogPath } } catch { } }); Add $w $b | Out-Null
    Add $sp $w | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Look' 'The first one follows whatever NerdyTeK Music is set to. Then its eight looks, the loud ones, two that move, and the glass ones.') | Out-Null
    $tw = New-Wrap
    foreach ($k in $Themes.Keys) {
        $t = $Themes[$k]
        $b = New-Btn $t.name "Use the $($t.name) colors."; $b.Tag = $k; $b.Margin = Th 0 0 8 8; $b.MinWidth = 96
        $b.Background = Brush $t.card; $b.Foreground = Brush $t.accent
        $b.Add_Click({ param($s, $e) $Cfg.theme = [string]$s.Tag; $script:MusicLook = $null; Save-Cfg; Apply-Theme; Paint-All; Paint-LookPicker })
        Add $tw $b | Out-Null; $script:LookBtns[$k] = $b
    }
    Add $sp $tw | Out-Null
    Paint-LookPicker
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Colors that react' 'On screen only. Nothing here is sent to your GoXLR, and it never listens to your sound.') | Out-Null
    $x = New-Switch 'Turn the edge red for a full mic mute' 'Only when Utility reports a mute to all outputs.'; $x.IsChecked = [bool]$Cfg.reactMute
    $x.Add_Click({ param($s, $e) $Cfg.reactMute = [bool]$s.IsChecked; Save-Cfg; Paint-Edge })
    Add $sp $x | Out-Null
    $x = New-Switch 'Take the color of the fader I am moving' 'Move a fader and the window glides to that fader''s color for a moment, then back.'; $x.IsChecked = [bool]$Cfg.reactFader
    $x.Add_Click({ param($s, $e) $Cfg.reactFader = [bool]$s.IsChecked; Save-Cfg })
    Add $sp $x | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Live control') | Out-Null
    Add $sp (New-Text ("Off: Preview. This window shows a copy of your saved profile and can't change your sound at all.`n" +
        "On: this window controls your GoXLR through GoXLR Utility, the free open-source GoXLR app. It only works while GoXLR Utility is running (and the official GoXLR App is closed). Leave this off until we switch over together.") 13 'Dim') | Out-Null
    $script:LiveSwitch = New-Switch 'Control my GoXLR (Live)' 'Turns Live control on or off. Off is always safe.'
    $script:LiveSwitch.Margin = Th 0 12 0 6
    $script:LiveSwitch.Add_Click({ param($s, $e) Set-Live ([bool]$s.IsChecked) })
    Add $sp $script:LiveSwitch | Out-Null
    $script:LiveStatus = New-Text '' 12 'Gold'
    Add $sp $script:LiveStatus | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Handy extras') | Out-Null
    $x = New-Switch 'TeK icon by the clock' 'Right-click it for mic mute and your scenes.'; $x.IsChecked = [bool]$Cfg.tray
    $x.Add_Click({ param($s, $e) $Cfg.tray = [bool]$s.IsChecked; Save-Cfg; if ($script:Tray) { $script:Tray.Visible = $Cfg.tray } })
    Add $sp $x | Out-Null
    $x = New-Switch 'Closing the window keeps it by the clock' 'The X hides the window instead of closing it. Quit from the TeK icon.'; $x.IsChecked = [bool]$Cfg.closeToTray
    $x.Add_Click({ param($s, $e) $Cfg.closeToTray = [bool]$s.IsChecked; Save-Cfg })
    Add $sp $x | Out-Null
    $x = New-Switch 'Show "MIC MUTED" on top of everything when my mic is fully muted (Live)' 'A small red tag at the top of your screen when your mic is muted to everything. Clicks go straight through it.'; $x.IsChecked = [bool]$Cfg.overlay
    $x.Add_Click({ param($s, $e) $Cfg.overlay = [bool]$s.IsChecked; Save-Cfg; Paint-Overlay })
    Add $sp $x | Out-Null
    $x = New-Switch 'Hotkeys: Ctrl+Alt+1 to 9 for scenes, Ctrl+Alt+M to mute my mic' 'Work even while you are in a game. Off by default so they never clash with Discord, OBS or your games.'; $x.IsChecked = [bool]$Cfg.hotkeys
    $x.Add_Click({ param($s, $e) $Cfg.hotkeys = [bool]$s.IsChecked; Save-Cfg; Apply-Hotkeys; Paint-Scenes })
    Add $sp $x | Out-Null
    $script:HotkeyNote = New-Text '' 12 'Gold'
    Add $sp $script:HotkeyNote | Out-Null
    $x = New-Switch 'Start with Windows' 'Opens NerdyTeK GoXLR when you sign in to Windows.'; $x.IsChecked = [bool]$Cfg.startup
    $x.Add_Click({ param($s, $e) $Cfg.startup = [bool]$s.IsChecked; Save-Cfg; Set-Startup $Cfg.startup })
    Add $sp $x | Out-Null
    $x = New-Switch 'Link with NerdyTeK Music (the small bar sits right under the Music bar and moves with it)' 'Only does anything while NerdyTeK Music is running. Each app still works on its own.'; $x.IsChecked = [bool]$Cfg.link
    $script:LinkSwitch = $x
    $x.Add_Click({ param($s, $e) Set-Link ([bool]$s.IsChecked) })
    Add $sp $x | Out-Null
    $x = New-Switch 'Open small (the little panel first, the full window when I ask)' 'On: starting NerdyTeK GoXLR shows the small panel. Its arrow button opens this full window.'; $x.IsChecked = [bool]$Cfg.startSmall
    $x.Add_Click({ param($s, $e) $Cfg.startSmall = [bool]$s.IsChecked; Save-Cfg })
    Add $sp $x | Out-Null
    $x = New-Switch 'Fade the small panel when my mouse is not on it' 'Like the NerdyTeK Music bar: see-through until you point at it. If Music is installed it uses the same amount of fade.'; $x.IsChecked = [bool]$Cfg.miniFade
    $x.Add_Click({ param($s, $e) $Cfg.miniFade = [bool]$s.IsChecked; Save-Cfg; Fade-Mini })
    Add $sp $x | Out-Null
    $x = New-Switch 'Keep this window on top' 'Keeps NerdyTeK GoXLR above other windows.'; $x.IsChecked = [bool]$Cfg.onTop
    $x.Add_Click({ param($s, $e) $Cfg.onTop = [bool]$s.IsChecked; $Win.Topmost = $Cfg.onTop; Save-Cfg })
    Add $sp $x | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Your other audio apps' '') | Out-Null
    Add $sp (New-Text ("The only Windows sound setting this app can change is one program's volume or mute, on the Windows page, when you move that slider or press that button. It never changes default devices, never records, and uses nothing exclusive. Discord, OBS, games and music players keep using the same GoXLR devices (System, Game, Chat, Music, Sample, Chat Mic, Stream Mix).`n" +
        "Its hotkeys are off unless you turn them on, and it tells you if another app already uses one.") 13 'Dim') | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null

    $card = New-Card
    $sp = New-Stack
    Add $sp (New-Title 'Your files' 'Your original GoXLR files in Documents\GoXLR are never changed by this app. A backup of your profiles is on your Desktop.') | Out-Null
    $r = New-Wrap
    $b1 = New-Btn 'Open my backup' 'Opens the GoXLR Backup folder on your Desktop.'; $b1.Margin = Th 0 0 8 0
    $b1.Add_Click({
        $bk = Get-ChildItem -Path ([Environment]::GetFolderPath('Desktop')) -Directory -Filter 'GoXLR Backup*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
        if ($bk) { Start-Process explorer.exe $bk.FullName } else { Say 'No GoXLR Backup folder on your Desktop.' } })
    $b2 = New-Btn 'Open the log' 'Opens goxlr.log, handy if something looks wrong.'
    $b2.Add_Click({ if (Test-Path $LogPath) { Start-Process notepad.exe $LogPath } })
    Add $r $b1 | Out-Null; Add $r $b2 | Out-Null
    Add $sp $r | Out-Null
    $card.Child = $sp; Add $h $card | Out-Null
}
function Set-Live([bool]$on) {
    if ($on) {
        $ok = [Windows.MessageBox]::Show("Turn on Live control?`n`nThis window will then change your GoXLR for real, through GoXLR Utility. If GoXLR Utility isn't running, nothing happens.", 'NerdyTeK GoXLR', 'YesNo', 'Warning')
        if ($ok -ne 'Yes') { $script:LiveSwitch.IsChecked = $false; return }
    }
    $Cfg.live = $on; Save-Cfg
    $Net.live = $on
    if (-not $on) { Clear-Sends; Drop-Live; Say 'Live is off. Preview only: nothing here can change your sound.' }
    else { $script:NextTry = [DateTime]::MinValue; $script:LiveAsked = $true; Poll-Live; Say 'Live is on. Looking for GoXLR Utility...' }
    Paint-Header
}
# (0.8.9) when this window is brought forward by a second start, Live is read from goxlr.json again: the switch
# scripts write it there, and an open window must not keep showing (or later save back) the old setting.
# No question is asked here: the switch script already asked you.
function Reload-Live {
    try {
        if (-not (Test-Path $CfgPath)) { return }
        $j = Get-Content -Path $CfgPath -Raw | ConvertFrom-Json
        if ($null -eq $j -or $null -eq $j.PSObject.Properties['live']) { return }
        $on = [bool]$j.live
        if ($on -eq [bool]$Cfg.live) { return }
        Log "Live changed in goxlr.json while open: now $on"
        $Cfg.live = $on
        $Net.live = $on
        if (-not $on) { Clear-Sends; Drop-Live; Say 'Live is off. Preview only: nothing here can change your sound.' }
        else { $script:NextTry = [DateTime]::MinValue; $script:LiveAsked = $true; Poll-Live; Say 'Live is on. Looking for GoXLR Utility...' }
        Paint-Header
    } catch { Log "could not re-read Live: $_" }
}
function Set-Startup([bool]$on) {
    $lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'NerdyTeK GoXLR.lnk'
    try {
        if ($on) {
            $sh = New-Object -ComObject WScript.Shell
            $s = $sh.CreateShortcut($lnk)
            $s.TargetPath = Join-Path $Here 'Start NerdyTeK GoXLR.cmd'; $s.WorkingDirectory = $Here; $s.WindowStyle = 7
            if (Test-Path $IcoPath) { $s.IconLocation = $IcoPath }
            $s.Save()
            Say 'NerdyTeK GoXLR will open when you sign in to Windows.'
        } elseif (Test-Path $lnk) { Remove-Item $lnk; Say 'NerdyTeK GoXLR will no longer open with Windows.' }
    } catch { Log "startup: $_"; Say "Couldn't change Start with Windows: $($_.Exception.Message)" }
}

# --- hotkeys, the TeK icon by the clock, and the MIC MUTED tag -----------------------------------------
$script:Hot = $null
function Apply-Hotkeys {
    try {
        if (-not $script:Hot) {
            $script:Hot = New-Object NtGxHotkeys
            $script:Hot.OnPress = [Action[int]] { param($id)
                if ($id -eq 20) { Toggle-Cough; return }
                $sc = @($Cfg.scenes)[$id - 1]; if ($sc) { Apply-Scene $sc }
            }
        }
        $script:Hot.Clear()
        $script:HotkeyNote.Text = ''
        if (-not $Cfg.hotkeys) { return }
        $taken = @()
        for ($i = 1; $i -le 9; $i++) { if (-not $script:Hot.Add($i, 3, [uint32](0x30 + $i))) { $taken += "Ctrl+Alt+$i" } }
        if (-not $script:Hot.Add(20, 3, 0x4D)) { $taken += 'Ctrl+Alt+M' }
        if ($taken.Count) { $script:HotkeyNote.Text = "Another app already uses: $($taken -join ', '). Those keys stay with that app." ; Log "hotkeys taken: $($taken -join ', ')" }
    } catch { Log "hotkeys: $_" }
}

$script:Tray = $null
$script:TrayScenes = $null
$script:Quitting = $false
# (0.7.2) the big window comes back the size and place you left it
function Keep-WinPlace {
    try {
        if ($Win.WindowState -ne 'Normal' -or -not $Win.IsVisible) { return }
        $Cfg.winW = [int]$Win.Width; $Cfg.winH = [int]$Win.Height; $Cfg.winX = [int]$Win.Left; $Cfg.winY = [int]$Win.Top
    } catch { }
}
function Use-WinPlace {
    try {
        if ([int]$Cfg.winW -lt 600 -or [int]$Cfg.winH -lt 400) { return }
        $vx = [Windows.SystemParameters]::VirtualScreenLeft; $vy = [Windows.SystemParameters]::VirtualScreenTop
        $vw = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $Win.Width = [Math]::Min([int]$Cfg.winW, $vw); $Win.Height = [Math]::Min([int]$Cfg.winH, $vh)
        # only if it would still be on a screen
        if ([int]$Cfg.winX -ge $vx - 40 -and [int]$Cfg.winY -ge $vy - 10 -and [int]$Cfg.winX -lt $vx + $vw - 200 -and [int]$Cfg.winY -lt $vy + $vh - 120) {
            $Win.WindowStartupLocation = 'Manual'; $Win.Left = [int]$Cfg.winX; $Win.Top = [int]$Cfg.winY
        }
    } catch { Log "window place: $_" }
}
function Show-Main { $Win.Show(); if ($Win.WindowState -eq 'Minimized') { $Win.WindowState = 'Normal' }; $Win.Activate() | Out-Null }
function Quit-App { $script:Quitting = $true; try { $Win.Close() } catch { }; try { [Windows.Application]::Current.Shutdown() } catch { } }
function Fill-TrayScenes {
    $script:TrayScenes.DropDownItems.Clear()
    foreach ($sc in $Cfg.scenes) { $mi = New-Object System.Windows.Forms.ToolStripMenuItem ([string]$sc.name); $mi.Tag = [string]$sc.name; $mi.Add_Click({ param($s, $e) $one = Find-Scene ([string]$s.Tag); if ($one) { Apply-Scene $one } }); $null = $script:TrayScenes.DropDownItems.Add($mi) }
    if (@($Cfg.scenes).Count -eq 0) { $mi = New-Object System.Windows.Forms.ToolStripMenuItem 'No scenes yet'; $mi.Enabled = $false; $null = $script:TrayScenes.DropDownItems.Add($mi) }
}
function Make-Tray {
    try {
        $t = New-Object System.Windows.Forms.NotifyIcon
        $t.Icon = $(if (Test-Path $IcoPath) { New-Object System.Drawing.Icon $IcoPath } else { [System.Drawing.SystemIcons]::Application })
        $t.Text = 'NerdyTeK GoXLR'
        $m = New-Object System.Windows.Forms.ContextMenuStrip
        $null = $m.Items.Add('Open NerdyTeK GoXLR', $null, { Show-Main })
        $null = $m.Items.Add('Mute / unmute my mic', $null, { Toggle-Cough })
        $null = $m.Items.Add('Mini bar on / off', $null, { Toggle-Mini })
        $script:TrayScenes = New-Object System.Windows.Forms.ToolStripMenuItem 'Scenes'
        $null = $m.Items.Add($script:TrayScenes)
        $null = $m.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
        $null = $m.Items.Add('Close NerdyTeK GoXLR', $null, { Quit-App })
        $t.ContextMenuStrip = $m
        $t.Add_MouseClick({ param($s, $e) if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-Main } })
        $t.Visible = [bool]$Cfg.tray
        $script:Tray = $t
        Fill-TrayScenes
    } catch { Log "tray: $_" }
}

# --- the mini bar: four faders and your mic, on top of the game (0.4) -------------------------------------
# Like the NerdyTeK Music bar: it never takes the keyboard from the game. Scroll on a fader to change it,
# click its name to mute it, the mic button mutes your mic, the arrow opens the full window. In Preview it
# moves on screen only, the same as the full window.
$script:Mini = $null
$script:MiniUI = @()
function Mini-Wheel($sender, $e) {
    $i = [int]$sender.Tag; $f = $script:S.faders[$i]; $c = $f.channel
    # (0.8.5) 2% a notch, 5% when the wheel is spun fast; works in whole percents so it never lands on "76.4"
    $now = Get-Date
    $fast = (($now - $script:WheelAt).TotalMilliseconds -lt 70)
    $script:WheelAt = $now
    $pc = (Pct ([int]$script:S.volumes[$c])) + [Math]::Sign($e.Delta) * $(if ($fast) { 5 } else { 2 })
    $pc = [Math]::Max(0, [Math]::Min(100, $pc))
    $v = [int][Math]::Round($pc * 255 / 100.0)
    $e.Handled = $true
    if ($v -eq $script:S.volumes[$c]) { return }
    $script:S.volumes[$c] = $v
    $script:Hold[$c] = (Get-Date).AddMilliseconds(900)
    if (Can-SendLive) { $script:PendingVol[$c] = $v }
    Paint-Volumes
    if (Is-Preview) { Say "Preview: $($Channels[$c]) set to $(Pct $v)% on screen only. Your GoXLR isn't touched." }
}
$script:WheelAt = [DateTime]::MinValue
# (0.8.4) the color bar on a small-bar tile is a slider: press on it and drag (a click anywhere else on the tile still mutes)
function Mini-Slide($sender, $e) {
    $i = [int]$sender.Tag; $f = $script:S.faders[$i]; if (-not $f) { return }
    $c = $f.channel; $tr = $script:MiniUI[$i].track
    $w = [double]$tr.ActualWidth; if ($w -lt 10) { return }
    $x = $e.GetPosition($tr).X / $w
    $v = [int][Math]::Round(255 * [Math]::Max(0.0, [Math]::Min(1.0, $x)))
    if ($v -eq $script:S.volumes[$c]) { return }
    $script:S.volumes[$c] = $v
    $script:Hold[$c] = (Get-Date).AddMilliseconds(900)
    if (Can-SendLive) { $script:PendingVol[$c] = $v }
    Paint-Volumes
    if (Is-Preview) { Say "Preview: $($Channels[$c]) set to $(Pct $v)% on screen only. Your GoXLR isn't touched." }
}
# the link button on the small bar: only there while NerdyTeK Music is running
function Paint-LinkBtn {
    if (-not $script:MiniLink) { return }
    $want = $(if (Music-Alive) { 'Visible' } else { 'Collapsed' })
    if ([string]$script:MiniLink.Visibility -ne $want) { $script:MiniLink.Visibility = $want }
    $on = [bool]$Cfg.link
    $script:MiniLink.Opacity = $(if ($on) { 1.0 } else { 0.45 })
    $script:MiniLink.ToolTip = $(if ($on) { 'Linked: this bar sits under the NerdyTeK Music bar and moves with it. Click to unlink (or just drag this bar away).' } else { 'Not linked: this bar stays where you put it. Click to link it under the NerdyTeK Music bar again.' })
}
function Set-Link([bool]$on) {
    $Cfg.link = $on; Save-Cfg
    if (-not $on) { $script:Linked = $false; if ($script:Mini) { $Cfg.miniX = [int]$script:Mini.Left; $Cfg.miniY = [int]$script:Mini.Top; Save-Cfg } }
    if ($script:LinkSwitch) { try { $script:LinkSwitch.IsChecked = $on } catch { } }
    $script:LinkAt = [datetime]::MinValue
    Paint-LinkBtn
}
function Make-Mini {
    if ($script:Mini) { return }
    $o = New-Object Windows.Window
    $o.Title = 'NerdyTeK GoXLR mini'
    $o.WindowStyle = 'None'; $o.AllowsTransparency = $true; $o.Background = [Windows.Media.Brushes]::Transparent
    $o.Topmost = $true; $o.ShowInTaskbar = $false; $o.ShowActivated = $false
    $o.SizeToContent = 'WidthAndHeight'; $o.ResizeMode = 'NoResize'; $o.FontFamily = $Win.FontFamily
    $o.Resources = $Win.Resources          # the same look as the full window, and it follows look changes
    $card = New-Object Windows.Controls.Border; $card.CornerRadius = New-Object Windows.CornerRadius 18; $card.Padding = Th 12 8 10 8
    $card.BorderThickness = Th 1 1 1 1
    $row = New-Object Windows.Controls.StackPanel; $row.Orientation = 'Horizontal'
    $grip = New-Object Windows.Controls.TextBlock; $grip.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $grip.Text = [string][char]0xE700
    $grip.FontSize = 12; $grip.Margin = Th 0 0 8 0; $grip.VerticalAlignment = 'Center'; $grip.Cursor = [Windows.Input.Cursors]::SizeAll; $grip.ToolTip = 'Drag to move. (While it is linked with NerdyTeK Music, dragging it away unlinks it. The link button links it again.)'
    $null = $row.Children.Add($grip)
    $dot = New-Object Windows.Shapes.Ellipse; $dot.Width = 8; $dot.Height = 8; $dot.Margin = Th 0 0 10 0; $dot.VerticalAlignment = 'Center'
    $null = $row.Children.Add($dot)
    $script:MiniUI = @()
    for ($i = 0; $i -lt 4; $i++) {
        $tile = New-Object Windows.Controls.StackPanel; $tile.Width = 92
        $cell = New-Object Windows.Controls.Border; $cell.CornerRadius = New-Object Windows.CornerRadius 14; $cell.Padding = Th 10 7 10 7; $cell.Margin = Th 0 0 8 0
        $cell.Child = $tile
        $cell.Tag = $i; $cell.Cursor = [Windows.Input.Cursors]::Hand
        $name = New-Object Windows.Controls.TextBlock; $name.FontSize = 12; $name.FontWeight = [Windows.FontWeights]::SemiBold; $name.TextTrimming = 'CharacterEllipsis'
        $track = New-Object Windows.Controls.Border; $track.Height = 8; $track.CornerRadius = New-Object Windows.CornerRadius 4; $track.VerticalAlignment = 'Center'
        $fill = New-Object Windows.Controls.Border; $fill.Height = 8; $fill.CornerRadius = New-Object Windows.CornerRadius 4; $fill.HorizontalAlignment = 'Left'; $fill.Width = 0
        $track.Child = $fill
        # a taller see-through strip around the thin bar, so it is easy to grab
        $grab = New-Object Windows.Controls.Border; $grab.Background = [Windows.Media.Brushes]::Transparent; $grab.Height = 18; $grab.Margin = Th 0 1 0 0
        $grab.Child = $track; $grab.Tag = $i; $grab.Cursor = [Windows.Input.Cursors]::SizeWE
        $grab.ToolTip = 'Drag to set this fader. (Scrolling works too. A click on the name mutes it.)'
        $grab.Add_MouseLeftButtonDown({ param($s, $e) $null = $s.CaptureMouse(); Mini-Slide $s $e; $e.Handled = $true })
        $grab.Add_MouseMove({ param($s, $e) if ($s.IsMouseCaptured) { Mini-Slide $s $e } })
        $grab.Add_MouseLeftButtonUp({ param($s, $e) if ($s.IsMouseCaptured) { $s.ReleaseMouseCapture() }; $e.Handled = $true })
        $pct = New-Object Windows.Controls.TextBlock; $pct.FontSize = 11
        # (0.8.5) a small mute button on every tile, next to the percent
        $mb = New-Object Windows.Controls.Border; $mb.Width = 24; $mb.Height = 16; $mb.CornerRadius = New-Object Windows.CornerRadius 8; $mb.Tag = $i
        $mb.Cursor = [Windows.Input.Cursors]::Hand; $mb.VerticalAlignment = 'Center'
        $mi = New-Object Windows.Controls.TextBlock; $mi.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $mi.FontSize = 10
        $mi.HorizontalAlignment = 'Center'; $mi.VerticalAlignment = 'Center'; $mi.IsHitTestVisible = $false
        $mb.Child = $mi
        $mb.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
        $mb.Add_MouseLeftButtonUp({ param($s, $e) Toggle-FaderMute ([int]$s.Tag); $e.Handled = $true })
        $foot = New-Object Windows.Controls.DockPanel; $foot.LastChildFill = $true
        [Windows.Controls.DockPanel]::SetDock($mb, 'Right'); $null = $foot.Children.Add($mb); $null = $foot.Children.Add($pct)
        $pct.VerticalAlignment = 'Center'
        $null = $tile.Children.Add($name); $null = $tile.Children.Add($grab); $null = $tile.Children.Add($foot)
        $cell.ToolTip = 'Drag the color bar or scroll to change this fader. The small speaker button mutes it (so does a click on the name).'
        $cell.Add_MouseWheel({ param($s, $e) Mini-Wheel $s $e })
        $cell.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })    # a click on a fader mutes it; it does not drag the bar
        $cell.Add_MouseLeftButtonUp({ param($s, $e) Toggle-FaderMute ([int]$s.Tag); $e.Handled = $true })
        $null = $row.Children.Add($cell)
        $script:MiniUI += @{ name = $name; track = $track; fill = $fill; pct = $pct; tile = $tile; cell = $cell; mute = $mb; muteIcon = $mi }
    }
    $mic = New-Object Windows.Controls.Button; $mic.Style = $Win.Resources['Btn']; $mic.Padding = Th 0 0 0 0; $mic.Width = 34; $mic.Height = 34; $mic.Margin = Th 2 0 6 0; $mic.Focusable = $false
    $mic.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $mic.FontSize = 15; $mic.FontWeight = [Windows.FontWeights]::Normal
    $mic.Add_Click({ Toggle-Cough })
    $null = $row.Children.Add($mic)
    $lk = New-Object Windows.Controls.Button; $lk.Style = $Win.Resources['Btn']; $lk.Padding = Th 0 0 0 0; $lk.Width = 30; $lk.Height = 30; $lk.FontWeight = [Windows.FontWeights]::Normal; $lk.Margin = Th 0 0 6 0; $lk.Focusable = $false
    $lk.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $lk.Content = [string][char]0xE71B; $lk.Visibility = 'Collapsed'
    $lk.Add_Click({ Set-Link (-not [bool]$Cfg.link) })
    $null = $row.Children.Add($lk); $script:MiniLink = $lk
    $big = New-Object Windows.Controls.Button; $big.Style = $Win.Resources['Btn']; $big.Padding = Th 0 0 0 0; $big.Width = 30; $big.Height = 30; $big.FontWeight = [Windows.FontWeights]::Normal; $big.Margin = Th 0 0 4 0; $big.Focusable = $false
    $big.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $big.Content = [string][char]0xE740
    $big.ToolTip = 'More: open the full window with every setting'; $big.Add_Click({ Show-Main })
    $null = $row.Children.Add($big)
    $x = New-Object Windows.Controls.Button; $x.Style = $Win.Resources['Btn']; $x.Padding = Th 0 0 0 0; $x.Width = 30; $x.Height = 30; $x.FontWeight = [Windows.FontWeights]::Normal; $x.Focusable = $false
    $x.FontFamily = New-Object Windows.Media.FontFamily 'Segoe MDL2 Assets'; $x.Content = [string][char]0xE711
    $x.ToolTip = 'Close. If the full window is open this only hides the small panel; if not, it closes NerdyTeK GoXLR.'; $x.Add_Click({ if ($Win.IsVisible) { Hide-Mini } else { Quit-App } })
    $null = $row.Children.Add($x)
    $card.Child = $row; $o.Content = $card
    # drag it from anywhere that is not a button; it remembers where
    $card.Add_MouseLeftButtonDown({ param($s, $e)
        if ($e.ClickCount -ge 2) { Show-Main; $e.Handled = $true; return }       # double-click the bar: open the big window
        if ($e.OriginalSource -is [Windows.Controls.TextBlock] -or $e.OriginalSource -is [Windows.Controls.Border]) {
            if ($script:Linked) { Set-Link $false; Say 'Unlinked from NerdyTeK Music. The link button on the small bar links it again.' }
            try { $script:Mini.DragMove() } catch { }
        } })
    # (while it is linked under the Music bar its place is not yours, so it is not remembered)
    $o.Add_LocationChanged({ if ($script:Mini -and -not $script:LinkMoving -and -not $script:Linked) { $Cfg.miniX = [int]$script:Mini.Left; $Cfg.miniY = [int]$script:Mini.Top } })
    $o.Add_SourceInitialized({ param($s, $e) try { [NtGxWin]::NoActivate((New-Object Windows.Interop.WindowInteropHelper $s).Handle) } catch { } })
    $o.Add_ContentRendered({ param($s, $e)
        $wa = [Windows.SystemParameters]::WorkArea
        # a screen to the left of or above the main one has negative places, so only -1,-1 means "never placed"
        $vx = [Windows.SystemParameters]::VirtualScreenLeft; $vy = [Windows.SystemParameters]::VirtualScreenTop
        $vr = $vx + [Windows.SystemParameters]::VirtualScreenWidth; $vb = $vy + [Windows.SystemParameters]::VirtualScreenHeight
        $mx = [int]$Cfg.miniX; $my = [int]$Cfg.miniY
        if (-not ($mx -eq -1 -and $my -eq -1) -and $mx -ge $vx - 40 -and $mx -lt $vr - 60 -and $my -ge $vy - 10 -and $my -lt $vb - 30) { $s.Left = $mx; $s.Top = $my }
        else { $s.Left = $wa.Left + ($wa.Width - $s.ActualWidth) / 2; $s.Top = $wa.Bottom - $s.ActualHeight - 12 }
    })
    # like the NerdyTeK Music bar: see-through until the mouse is on it
    $o.Add_MouseEnter({ if ($script:Mini) { $script:Mini.Opacity = 1.0 } })
    $o.Add_MouseLeave({ Fade-Mini })
    $script:Mini = $o
    $script:MiniCard = $card; $script:MiniDot = $dot; $script:MiniMic = $mic; $script:MiniGrip = $grip
}
# How see-through the small bar is while the mouse is away. Uses the Music bar's own setting when Music is installed, so the two match.
function Mini-IdleOpacity {
    if (-not $Cfg.miniFade) { return 1.0 }
    $v = 0.6
    try {
        if (Test-Path $MusicCfgPath) {
            $m = Get-Content -Path $MusicCfgPath -Raw | ConvertFrom-Json
            if ($null -ne $m.idleOpacity) { $v = [double]$m.idleOpacity }
        }
    } catch { }
    if ($v -lt 0.3) { $v = 0.3 }; if ($v -gt 1.0) { $v = 1.0 }
    return $v
}
function Fade-Mini {
    if (-not $script:Mini) { return }
    try { $script:Mini.Opacity = $(if ($script:Mini.IsMouseOver) { 1.0 } else { Mini-IdleOpacity }) } catch { }
}
function Show-Mini {
    try { Make-Mini; $Cfg.mini = $true; Save-Cfg; Paint-Mini; $script:Mini.Show(); Fade-Mini } catch { Log "mini bar: $_" }
}
function Hide-Mini { $Cfg.mini = $false; Save-Cfg; if ($script:Mini) { $script:Mini.Hide() } }
function Toggle-Mini { if ($script:Mini -and $script:Mini.IsVisible) { Hide-Mini } else { Show-Mini } }
function Paint-Mini {
    if (-not $script:Mini -or $script:MiniUI.Count -lt 4) { return }
    $t = Theme-Of
    $script:MiniCard.Background = Brush ('#F0' + $t.bg.TrimStart('#'))
    $script:MiniCard.BorderBrush = Brush $(if ($t.glass) { Mix-Hex $t.card $t.text 0.16 } elseif ($Cfg.reactMute -and (Mic-Muted)) { '#FF453A' } else { $t.accent })
    $script:MiniGrip.Foreground = Brush $t.dim
    $script:MiniDot.Fill = Brush $(if ($script:S.source -eq 'live') { '#4CD07D' } else { '#FFB020' })
    $script:MiniDot.ToolTip = $(if ($script:S.source -eq 'live') { 'Live: controlling your GoXLR' } else { 'Preview: changes are on screen only' })
    for ($i = 0; $i -lt 4; $i++) {
        $f = $script:S.faders[$i]; $u = $script:MiniUI[$i]
        if (-not $f) { continue }
        $u.name.Text = $(if ($f.text) { $f.text } else { $Channels[$f.channel] })
        $u.name.Foreground = Brush $(if ($f.muted) { '#FF6961' } else { $t.text })
        $p = Pct $script:S.volumes[$f.channel]
        $u.pct.Text = "$p%"; $u.pct.Foreground = Brush $t.dim
        if ($u.mute) {
            $u.muteIcon.Text = [string][char]$(if ($f.muted) { 0xE74F } else { 0xE767 })
            $u.muteIcon.Foreground = Brush $(if ($f.muted) { '#FFFFFF' } else { $t.dim })
            $scope = Get-MuteScope $f
            $u.mute.Background = Brush $(if ($scope -eq 'All') { '#FF453A' } elseif ($scope -ne 'Off') { '#A35A00' } else { '#1E' + $t.text.TrimStart('#') })
            $u.mute.ToolTip = $(if ($scope -eq 'All') { 'Muted to every output.' } elseif ($scope -eq 'Off') { "Click to mute $($MuteWords[$f.mute_fn])." } elseif ($scope -in @('Pending','Unknown')) { 'Mute unconfirmed.' } else { "Muted to $($MuteWords[$scope])." })
        }
        $u.track.Background = Brush (Mix-Hex $t.card $t.text 0.16)
        $u.cell.Background = Brush ('#12' + $t.text.TrimStart('#'))
        try { $u.fill.Background = Brush $f.colour } catch { $u.fill.Background = Brush $t.accent }
        $u.fill.Width = 92 * $p / 100.0
        $u.fill.Opacity = $(if ($f.muted) { 0.35 } else { 1.0 })
    }
    $scope = Get-MicScope
    $script:MiniMic.Content = $(if (Mic-Muted) { [string][char]0xEC54 } elseif ($scope -eq 'Off') { [string][char]0xE720 } else { '!' })
    $script:MiniMic.ToolTip = "$(Mute-Text $scope). Click toggles only the cough button."
    if (Mic-Muted) { $script:MiniMic.Background = Brush '#FF453A' }
    elseif ($scope -ne 'Off') { $script:MiniMic.Background = Brush '#A35A00' }
    else { $script:MiniMic.ClearValue($CtlBG) }
}

$script:Overlay = $null
function Make-Overlay {
    try {
        $o = New-Object Windows.Window
        $o.WindowStyle = 'None'; $o.AllowsTransparency = $true; $o.Background = [Windows.Media.Brushes]::Transparent
        $o.Topmost = $true; $o.ShowInTaskbar = $false; $o.ShowActivated = $false; $o.IsHitTestVisible = $false
        $o.SizeToContent = 'WidthAndHeight'; $o.ResizeMode = 'NoResize'
        $b = New-Object Windows.Controls.Border; $b.CornerRadius = New-Object Windows.CornerRadius 16; $b.Padding = Th 16 6 16 6
        $b.Background = Brush '#E0D93636'
        $tx = New-Object Windows.Controls.TextBlock; $tx.Text = 'MIC MUTED'; $tx.FontSize = 15; $tx.FontWeight = [Windows.FontWeights]::Bold; $tx.Foreground = [Windows.Media.Brushes]::White; $tx.FontFamily = New-Object Windows.Media.FontFamily 'Segoe UI'
        $b.Child = $tx; $o.Content = $b
        $o.Add_SourceInitialized({ param($s, $e) try { [NtGxWin]::ClickThrough((New-Object Windows.Interop.WindowInteropHelper $s).Handle) } catch { } })
        $o.Add_ContentRendered({ param($s, $e) $wa = [Windows.SystemParameters]::WorkArea; $s.Left = $wa.Left + ($wa.Width - $s.ActualWidth) / 2; $s.Top = $wa.Top + 150 })
        $script:Overlay = $o
    } catch { Log "overlay: $_" }
}
function Paint-Overlay {
    if (-not $script:Overlay) { return }
    $want = ($Cfg.overlay -and $script:S.source -eq 'live' -and (Mic-Muted))
    if ($want -and -not $script:Overlay.IsVisible) { $script:Overlay.Show() }
    elseif (-not $want -and $script:Overlay.IsVisible) { $script:Overlay.Hide() }
}

# --- top bar and page switching ------------------------------------------------------------------------
function Paint-Header {
    if ($script:S.source -eq 'live') {
        $el.ModeText.Text = 'Live'; $el.ModePill.SetResourceReference($BG, 'Good')
        $el.ModeHint.Text = "Controlling your GoXLR $($script:S.device) through GoXLR Utility"
    } else {
        $el.ModeText.Text = 'Preview'; $el.ModePill.SetResourceReference($BG, 'Warn')
        $el.ModeHint.Text = $(if ($Cfg.live) { 'Live is on, waiting for GoXLR Utility. Showing your saved profile.' } else { "Your saved profile ($($script:S.when)). Nothing here changes your sound." })
    }
    if ($script:LiveSwitch) {
        $script:LiveSwitch.IsChecked = [bool]$Cfg.live
        $script:LiveStatus.Text = $(if (-not $Cfg.live) { 'Live is off.' } elseif ($script:Connected) { "Connected to your GoXLR ($($script:Serial))." } else { 'GoXLR Utility not found on this PC yet.' })
    }
}
# (0.5.4) the Mixer, the top bar and the shared settings are always kept up to date; the other pages are painted
# when you are on them, and again the moment you open them
function Paint-Page([string]$p) {
    switch ($p) { 'Routing' { Paint-Routing } 'Mic' { Paint-Mic } 'Effects' { Paint-Effects } 'Sampler' { Paint-Sampler } 'Lights' { Paint-LightPreview } }
}
function Paint-All {
    Paint-Header; Paint-Mixer; Paint-Edits; Paint-Overlay; Paint-Page ([string]$Cfg.page)
}
function Show-Page([string]$p) {
    foreach ($x in $Pages) { $el["Pg$x"].Visibility = $(if ($x -eq $p) { 'Visible' } else { 'Collapsed' }) }
    $Cfg.page = $p
    if ($script:S) { try { Paint-Page $p } catch { Log "paint $p`: $_" } }
    if ($p -eq 'Windows') { try { Paint-Windows } catch { Log "windows page: $_" } }
}
foreach ($p in $Pages) {
    $el["Nav$p"].Add_Checked({ param($s, $e) Show-Page ([string]$s.Content); Save-Cfg })
}
$el.MicQuick.Add_Click({ Toggle-Cough })
# (0.8.4) "Small" means: go small. Show the little panel and put this big window away.
# (It used to switch the little panel on and off, so with the panel already showing it just hid it.)
$el.MiniBtn.Add_Click({ Show-Mini; Keep-WinPlace; Save-Cfg; $Win.Hide() })
$el.HelpBtn.Add_Click({ Open-Help })
# scroll the mouse wheel over any slider to move it (in Live this moves the GoXLR's motor faders too),
# instead of scrolling the page
$Win.AddHandler([Windows.UIElement]::PreviewMouseWheelEvent, [Windows.Input.MouseWheelEventHandler]{ param($s, $e)
    $d = $e.OriginalSource
    while ($d -and -not ($d -is [Windows.Controls.Slider])) {
        try { $d = $(if ($d -is [Windows.Media.Visual]) { [Windows.Media.VisualTreeHelper]::GetParent($d) } else { [Windows.LogicalTreeHelper]::GetParent($d) }) } catch { $d = $null }
    }
    if (-not $d -or -not $d.IsEnabled) { return }
    # (0.7.1) on the Windows page the wheel scrolls the page: it never moves a program's volume by accident
    if ($d.Tag -is [hashtable] -and $d.Tag.ContainsKey('pid')) { return }
    $range = $d.Maximum - $d.Minimum
    $step = $(if ($range -gt 200) { 5 } elseif ($range -gt 50) { 2 } else { 1 })
    $d.Value = [Math]::Max($d.Minimum, [Math]::Min($d.Maximum, $d.Value + [Math]::Sign($e.Delta) * $step))
    $e.Handled = $true
})
$el.MinBtn.Add_Click({ $Win.WindowState = 'Minimized' })
$el.MaxBtn.Add_Click({ $Win.WindowState = $(if ($Win.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }) })
$el.CloseBtn.Add_Click({ $Win.Close() })
$Win.Add_StateChanged({
    $max = ($Win.WindowState -eq 'Maximized')
    $el.Root.Margin = $(if ($max) { Th 7 7 7 7 } else { Th 0 0 0 0 })
    $el.MaxBtn.Content = $(if ($max) { [string][char]0xE923 } else { [string][char]0xE922 })
})
$Win.Add_Closing({ param($s, $e)
    Keep-WinPlace; Save-Cfg
    if ($script:Quitting) { return }
    # (0.6) while the small panel is showing, the X only puts the full window away
    if ($script:Mini -and $script:Mini.IsVisible) { $e.Cancel = $true; $Win.Hide(); return }
    if ($Cfg.closeToTray -and $Cfg.tray) { $e.Cancel = $true; $Win.Hide(); Say 'Still running by the clock.' }
})

# (perf) the big window comes up above the small bars while you use it, so a bar can never sit over its X or
# its buttons. When you click away it goes back to how Settings has it (on top or not).
$Win.Add_Activated({ try { $Win.Topmost = $true } catch { } })
$Win.Add_Deactivated({ try { $Win.Topmost = [bool]$Cfg.onTop } catch { } })

# (perf) the app needs about 70-100 MB to run, but .NET keeps every bit of memory it has ever touched until it is
# asked to tidy up, so it used to sit at 280-400 MB. 20 s after it starts, and then every 2 minutes when it has
# grown past 150 MB again: tidy up and hand back what is not in use. Never while a mouse button is down.
$script:MemAt = (Get-Date).AddSeconds(20); $script:MemFirst = $true
function Free-Memory {
    if ((Get-Date) -lt $script:MemAt) { return }
    $script:MemAt = (Get-Date).AddMinutes(2)
    if ([Windows.Input.Mouse]::LeftButton -eq 'Pressed') { $script:MemAt = (Get-Date).AddSeconds(10); return }
    try {
        if (-not $script:MemFirst -and [Diagnostics.Process]::GetCurrentProcess().WorkingSet64 -lt 150MB) { return }
        $script:MemFirst = $false
        [Runtime.GCSettings]::LargeObjectHeapCompactionMode = 'CompactOnce'
        [GC]::Collect()
        [NtGxWin]::Trim()
    } catch { }
}

# --- timers --------------------------------------------------------------------------------------------
$script:FastUntil = [DateTime]::MinValue
$script:LastPoll = [DateTime]::MinValue
$script:LastGames = [DateTime]::MinValue
$Tick = New-Object Windows.Threading.DispatcherTimer
$Tick.Interval = [TimeSpan]::FromMilliseconds(80)
$Tick.Add_Tick({
    try {
        if ($CloseSignal.WaitOne(0)) { Log 'asked to close by the switch script'; Quit-App; return }
        if ($ShowSignal.WaitOne(0)) { Reload-Live; Show-Main }      # started a second time: come forward
        Read-Net
        try { Flow-Tick } catch { }
        try { Sync-Windows } catch { Log "windows sync: $_" }
        try { Sync-Levels } catch { }
        try { Sync-Link } catch { }
        try { Keep-MiniOnTop } catch { }
        Free-Memory
        if (((Get-Date) - $script:MusicAt).TotalSeconds -ge 3) { $script:MusicAt = Get-Date; try { Sync-MusicLook } catch { Log "music look: $_" } }
        # send slider moves at most every 80 ms
        if ($script:PendingVol.Count -gt 0) {
            $p = $script:PendingVol; $script:PendingVol = @{}
            foreach ($c in $p.Keys) { Send-Command @{ SetVolume = @($c, [int]$p[$c]) } }
            $script:LastVolSend = Get-Date
        }
        if ($script:PendingEdit.Count -gt 0) {
            $p = $script:PendingEdit; $script:PendingEdit = @{}
            foreach ($k in $p.Keys) { $cmd = Command-For $k $p[$k]; if ($cmd) { Send-Command $cmd } }
            if (Is-Preview) { Say 'Preview: changed on screen only. Your GoXLR isn''t touched.' }
        }
        $now = Get-Date
        # (0.7.2) ask the GoXLR about 7 times a second (it was once a second): a mute or fader you move on the
        # GoXLR itself shows here almost at once. Cheap now, because an unchanged answer costs the window nothing.
        $every = $(if ($now -lt $script:FastUntil) { 100 } else { 150 })
        if ($Cfg.live -and ($now - $script:LastPoll).TotalMilliseconds -ge $every) {
            $script:LastPoll = $now
            $hadSource = $script:S.source
            Poll-Live
            if ($hadSource -ne $script:S.source) { Paint-Header }
        }
        if ($script:Connected -and $el.PgMic.Visibility -eq 'Visible') { Poll-MicLevel }
        if ($Cfg.autoScenes -and ($now - $script:LastGames).TotalSeconds -ge 3) { $script:LastGames = $now; Check-Games }
    } catch { Log "tick: $_" }
})

# the fast link timer: only does real work while the Music bar is moving (Sync-Link returns at once otherwise)
$script:LinkHotUntil = [DateTime]::MinValue
$LinkTick = New-Object Windows.Threading.DispatcherTimer
$LinkTick.Interval = [TimeSpan]::FromMilliseconds(16)
$LinkTick.Add_Tick({ try { Sync-Link } catch { } })

# --- go ------------------------------------------------------------------------------------------------
try {
    Apply-Theme
    $script:S = Safe-Preview
    $script:Opening = Snapshot 'How it was when I opened'
    foreach ($b in 'Mixer', 'Routing', 'Mic', 'Effects', 'Lights', 'Sampler', 'Scenes', 'Windows', 'Settings') { Log "build $b"; & "Build-$b" }
    Log 'built'
    Make-Tray; Make-Overlay; Log 'tray + overlay'
    Paint-All; Log 'painted'; Paint-Scenes; Paint-Looks
    Apply-Hotkeys; Log 'hotkeys'
    $Win.Topmost = [bool]$Cfg.onTop
    $start = $(if ($Pages -contains [string]$Cfg.page) { [string]$Cfg.page } else { 'Mixer' })
    $el["Nav$start"].IsChecked = $true; Show-Page $start
    Say $(if ($script:S.problem) { "Preview: $($script:S.problem)" } elseif ($Cfg.live) { 'Live is on. Looking for GoXLR Utility...' } else { "Preview: showing your saved $($script:S.profile) profile. Sliders here only move on screen: nothing changes your GoXLR until you switch to Live in Settings." })
    Start-Net
    $Tick.Start(); $LinkTick.Start()
    $app = New-Object Windows.Application
    $app.ShutdownMode = 'OnExplicitShutdown'
    # a mistake in one button must never close the app: log it and carry on
    $app.Add_DispatcherUnhandledException({ param($s, $e) Log "error: $($e.Exception.Message)"; Say "Something went wrong there (it's in the log). Your GoXLR is fine."; $e.Handled = $true })
    $Win.Add_Closed({ $Tick.Stop(); $app.Shutdown() })
    Use-WinPlace
    # small first: the little panel opens, the full window is one click away (Settings can turn this off)
    if ($Cfg.startSmall -or $Cfg.mini) { Show-Mini }
    if (-not $Cfg.startSmall -or -not ($script:Mini -and $script:Mini.IsVisible)) { $Win.Show() }
    Log 'shown'
    $app.Run() | Out-Null
} catch {
    Log "crashed: $($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
    [Windows.MessageBox]::Show("NerdyTeK GoXLR hit a problem and closed:`n`n$($_.Exception.Message)`n`nYour GoXLR is not affected. The details are in $LogPath", 'NerdyTeK GoXLR') | Out-Null
} finally {
    try { $Tick.Stop(); $LinkTick.Stop() } catch { }
    $Net.stop = $true
    try { if ($script:Mini) { $script:Mini.Close() } } catch { }
    try { if ($script:Hot) { $script:Hot.Dispose() } } catch { }
    try { if ($script:Tray) { $script:Tray.Visible = $false; $script:Tray.Dispose() } } catch { }
    try { if ($script:Overlay) { $script:Overlay.Close() } } catch { }
    try { $Mutex.ReleaseMutex() } catch { }
    Log 'closed'
}
