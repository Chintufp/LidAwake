// LidAwake, exe edition: a tray toggle that keeps Windows fully running, even with the lid closed.
// It behaves like the script edition (LidAwake.ps1) and shares its saved settings. See README.md.
//
// While ON:
//   1. It holds a "system required" wake lock (SetThreadExecutionState), so the idle sleep timer never
//      fires. Windows drops the wake lock by itself if this process ends.
//   2. It sets "When I close the lid" to "Do nothing" (battery and plugged in) for the current power plan.
// The original lid setting is saved under HKCU\Software\LidAwake before it is changed. It is put back when
// LidAwake is switched OFF, or at the next start if LidAwake was killed or the PC restarted while ON.
// Idle cost: no polling. It only wakes up for clicks, power events and an optional end timer.
//
// Command line (talks to the running copy, or starts one):
//   LidAwake.exe on [minutes] | off | toggle | exit
//
// Built by build.ps1 with the C# compiler that ships with Windows, so this file sticks to C# 5.

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("LidAwake")]
[assembly: AssemblyDescription("Keeps Windows running, even with the lid closed")]
[assembly: AssemblyProduct("LidAwake")]
[assembly: AssemblyVersion("1.1.0.0")]
[assembly: AssemblyFileVersion("1.1.0.0")]

namespace LidAwake
{
    static class Program
    {
        public const string Version = "1.1.0";
        public const string HomePage = "https://github.com/Chintufp/LidAwake";
        public const string HostTitle = "LidAwake.Host";
        public const int CmdOn = 1, CmdOff = 2, CmdToggle = 3, CmdExit = 4;

        [STAThread]
        static int Main(string[] args)
        {
            string verb = args.Length > 0 ? args[0].TrimStart('-', '/').ToLowerInvariant() : "";
            if (verb == "export-icon" && args.Length > 1) { IconArt.ExportIco(args[1]); return 0; }
            if (verb == "preview" && args.Length > 1) { IconArt.ExportPreview(args[1]); return 0; }

            int cmd = 0, minutes = 0;
            if (verb == "on") { cmd = CmdOn; if (args.Length > 1) int.TryParse(args[1], out minutes); }
            else if (verb == "off") cmd = CmdOff;
            else if (verb == "toggle") cmd = CmdToggle;
            else if (verb == "exit" || verb == "quit") cmd = CmdExit;

            bool firstInstance;
            using (var mutex = new Mutex(true, @"Local\LidAwake.SingleInstance", out firstInstance))
            {
                if (!firstInstance)
                {
                    IntPtr h = Native.FindWindow(null, HostTitle);
                    if (h != IntPtr.Zero && cmd != 0)
                        Native.PostMessage(h, Native.WM_LIDAWAKE_CMD, (IntPtr)cmd, (IntPtr)minutes);
                    return 0;
                }
                if (cmd == CmdOff || cmd == CmdExit)
                {
                    // Not running: just make sure the power settings are back to normal.
                    try { PowerOverrides.RestoreAll(); } catch (Exception ex) { Log("Restore: " + ex.Message); return 1; }
                    return 0;
                }

                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
                Application.ThreadException += delegate(object s, ThreadExceptionEventArgs e) { Log("Unhandled: " + e.Exception); };
                AppDomain.CurrentDomain.UnhandledException += delegate(object s, UnhandledExceptionEventArgs e)
                {
                    Log("Crash: " + e.ExceptionObject);
                    try { Native.SetThreadExecutionState(Native.ES_CONTINUOUS); PowerOverrides.RestoreAll(); } catch { }
                };

                bool startOn = cmd == CmdOn || cmd == CmdToggle;
                var app = new TrayApp(startOn);
                if (startOn) app.TurnOn(minutes);
                Application.Run(app);
                GC.KeepAlive(mutex);
            }
            return 0;
        }

        public static void Log(string message)
        {
            try
            {
                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LidAwake");
                Directory.CreateDirectory(dir);
                File.AppendAllText(Path.Combine(dir, "LidAwake.log"), DateTime.Now.ToString("s") + "  " + message + Environment.NewLine);
            }
            catch { }
        }
    }

    class TrayApp : ApplicationContext
    {
        const int BatteryThreshold = 10;
        static readonly string Dash = " " + (char)0x2014 + " ";   // em dash, kept out of the source as ASCII

        readonly NotifyIcon tray;
        readonly HostWindow host;
        readonly System.Windows.Forms.Timer endTimer = new System.Windows.Forms.Timer();
        ContextMenu menu;
        MenuItem miStatus, miToggle, miFor, miScreen, miBattery, miStartup;
        Icon iconOn, iconOff;

        bool active;
        DateTime until = DateTime.MinValue;   // MinValue = no end time
        bool keepScreen, batteryGuard;
        int batteryPct = -1;
        bool onBattery;

        public TrayApp(bool startingOn)
        {
            keepScreen = Settings.GetBool("KeepScreenOn", false);
            batteryGuard = Settings.GetBool("BatteryGuard", true);

            // If the last run (of either edition) ended while ON, put the settings back now.
            // Starting ON takes them over as they are instead, so there's no moment where the lid would sleep.
            if (!startingOn)
            {
                try { PowerOverrides.RestoreAll(); } catch (Exception ex) { Program.Log("Repair: " + ex.Message); }
            }

            Theme.ApplyMenuTheme();
            BuildMenu();
            tray = new NotifyIcon();
            tray.ContextMenu = menu;
            tray.MouseClick += delegate(object s, MouseEventArgs e) { if (e.Button == MouseButtons.Left) Toggle(); };
            RefreshIcons();
            tray.Visible = true;

            endTimer.Tick += OnEndTimer;
            host = new HostWindow(this);

            if (Startup.IsEnabled()) Startup.Set(true);   // keep the path current if the exe moved

            if (!Settings.GetBool("FirstRunDone", false))
            {
                Settings.SetBool("FirstRunDone", true);
                Startup.Set(true);
                Notify("LidAwake is in your tray",
                    "Click the cup to keep your PC fully running, even with the lid closed. Right-click for more.");
                // Windows 11 hides new tray icons; show this one in the taskbar once.
                RunLater(3000, delegate { if (!TrayPromoter.Promote()) RunLater(10000, delegate { TrayPromoter.Promote(); }); });
            }
        }

        void BuildMenu()
        {
            miStatus = new MenuItem("Off");
            miStatus.Enabled = false;
            miToggle = new MenuItem("Turn on", delegate { Toggle(); });
            miToggle.DefaultItem = true;

            miFor = new MenuItem("Turn on for");
            int[] mins = { 30, 60, 120, 240, 480 };
            string[] labels = { "30 minutes", "1 hour", "2 hours", "4 hours", "8 hours" };
            for (int i = 0; i < mins.Length; i++)
            {
                int m = mins[i];
                miFor.MenuItems.Add(new MenuItem(labels[i], delegate { TurnOn(m); }));
            }

            miScreen = new MenuItem("Keep screen on too", delegate
            {
                keepScreen = !keepScreen;
                Settings.SetBool("KeepScreenOn", keepScreen);
                ApplyWakeLock();
                UpdateUi();
            });
            miBattery = new MenuItem("Turn off below " + BatteryThreshold + "% battery", delegate
            {
                batteryGuard = !batteryGuard;
                Settings.SetBool("BatteryGuard", batteryGuard);
                UpdateUi();
                CheckBattery();
            });
            miStartup = new MenuItem("Start with Windows", delegate { Startup.Set(!Startup.IsEnabled()); UpdateUi(); });
            var miAbout = new MenuItem("About LidAwake " + Program.Version, delegate
            {
                try { Process.Start(Program.HomePage); } catch (Exception ex) { Program.Log("About: " + ex.Message); }
            });
            var miExit = new MenuItem("Exit", delegate { ExitApp(); });

            menu = new ContextMenu(new MenuItem[] {
                miStatus, new MenuItem("-"),
                miToggle, miFor, new MenuItem("-"),
                miScreen, miBattery, miStartup, new MenuItem("-"),
                miAbout, miExit });
            menu.Popup += delegate { UpdateUi(); };
        }

        // ---- on / off ----

        void Toggle()
        {
            if (active) TurnOff(null); else TurnOn(0);
        }

        public void TurnOn(int minutes)
        {
            string problem = null;
            try
            {
                PowerOverrides.Enable(PowerOverrides.Lid, 0);
                PowerOverrides.ApplyPlan();
            }
            catch (Exception ex) { problem = ex.Message; Program.Log("Turn on: " + problem); }

            active = true;
            ApplyWakeLock();
            if (minutes > 0) { until = DateTime.Now.AddMinutes(minutes); ScheduleEnd(); }
            else { until = DateTime.MinValue; endTimer.Stop(); }
            UpdateUi();

            if (problem != null)
                Notify("Couldn't change the lid setting",
                    "Your PC will stay awake, but closing the lid may still put it to sleep. (" + problem + ")");
            CheckBattery();
        }

        public void TurnOff(string reason)
        {
            active = false;
            until = DateTime.MinValue;
            endTimer.Stop();
            ApplyWakeLock();

            string problem = null;
            try { PowerOverrides.RestoreAll(); }
            catch (Exception ex) { problem = ex.Message; Program.Log("Turn off: " + problem); }
            UpdateUi();

            if (problem != null)
                Notify("Couldn't put a power setting back", problem + " Check Control Panel > Power Options.");
            else if (reason != null)
                Notify("LidAwake turned off", reason);
        }

        void ApplyWakeLock()
        {
            uint flags = Native.ES_CONTINUOUS;
            if (active)
            {
                flags |= Native.ES_SYSTEM_REQUIRED;
                if (keepScreen) flags |= Native.ES_DISPLAY_REQUIRED;
            }
            Native.SetThreadExecutionState(flags);
        }

        void ScheduleEnd()
        {
            double ms = (until - DateTime.Now).TotalMilliseconds;
            endTimer.Stop();
            if (ms <= 0) { TurnOff("Time's up. Your PC can sleep normally again."); return; }
            endTimer.Interval = (int)Math.Min(ms + 250, int.MaxValue);
            endTimer.Start();
        }

        void OnEndTimer(object sender, EventArgs e)
        {
            endTimer.Stop();
            if (!active || until == DateTime.MinValue) return;
            if (DateTime.Now >= until) TurnOff("Time's up. Your PC can sleep normally again.");
            else ScheduleEnd();
        }

        // ---- events from the hidden window ----

        public void HandleCommand(int cmd, int minutes)
        {
            switch (cmd)
            {
                case Program.CmdOn: TurnOn(minutes); break;
                case Program.CmdOff: if (active) TurnOff(null); break;
                case Program.CmdToggle: Toggle(); break;
                case Program.CmdExit: ExitApp(); break;
            }
        }

        public void OnPowerSetting(Guid setting, int value)
        {
            if (setting == PowerGuids.BatteryPercent) batteryPct = value;
            else if (setting == PowerGuids.PowerSource) onBattery = value != 0;
            CheckBattery();
        }

        void CheckBattery()
        {
            if (active && batteryGuard && onBattery && batteryPct >= 0 && batteryPct <= BatteryThreshold)
                TurnOff("Battery is at " + batteryPct + "%, so your PC can sleep again. " +
                        "Plug in, or untick \"Turn off below " + BatteryThreshold + "% battery\".");
        }

        public void OnSessionEnding()
        {
            // Shutting down or signing out: leave the power settings as they were before.
            active = false;
            ApplyWakeLock();
            try { PowerOverrides.RestoreAll(); } catch (Exception ex) { Program.Log("Session end: " + ex.Message); }
        }

        public void OnThemeChanged()
        {
            Theme.ApplyMenuTheme();
            RefreshIcons();
        }

        // ---- UI ----

        void RefreshIcons()
        {
            int size = SystemInformation.SmallIconSize.Width;
            bool light = Theme.TaskbarIsLight();
            Icon oldOn = iconOn, oldOff = iconOff;
            iconOn = IconArt.MakeIcon(true, light, size);
            iconOff = IconArt.MakeIcon(false, light, size);
            UpdateUi();
            if (oldOn != null) oldOn.Dispose();
            if (oldOff != null) oldOff.Dispose();
        }

        void UpdateUi()
        {
            string status;
            if (!active)
                status = PowerOverrides.LidIgnoredByWindows()
                    ? "Off" + Dash + "Windows is set to ignore the lid"
                    : "Off" + Dash + "closing the lid sleeps";
            else if (until == DateTime.MinValue) status = "On" + Dash + "stays awake with the lid closed";
            else status = "On until " + until.ToString("t") + Dash + "lid can be closed";

            miStatus.Text = status;
            miToggle.Text = active ? "Turn off" : "Turn on";
            miScreen.Checked = keepScreen;
            miBattery.Checked = batteryGuard;
            miStartup.Checked = Startup.IsEnabled();

            tray.Icon = active ? iconOn : iconOff;
            string tip = "LidAwake: " + status;
            tray.Text = tip.Length > 63 ? tip.Substring(0, 63) : tip;
        }

        void Notify(string title, string text)
        {
            tray.ShowBalloonTip(5000, title, text, ToolTipIcon.None);
        }

        static void RunLater(int ms, EventHandler action)
        {
            var t = new System.Windows.Forms.Timer();
            t.Interval = ms;
            t.Tick += delegate(object s, EventArgs e) { t.Stop(); t.Dispose(); action(s, e); };
            t.Start();
        }

        void ExitApp()
        {
            if (active) TurnOff(null);
            else { try { PowerOverrides.RestoreAll(); } catch (Exception ex) { Program.Log("Exit: " + ex.Message); } }
            tray.Visible = false;
            tray.Dispose();
            host.Dispose();
            ExitThread();
        }
    }

    // Hidden top-level window: receives power notifications, shutdown, theme changes and commands
    // from a second "LidAwake.exe on/off" process. Everything is event driven.
    class HostWindow : NativeWindow, IDisposable
    {
        const int WM_POWERBROADCAST = 0x218, PBT_POWERSETTINGCHANGE = 0x8013;
        const int WM_QUERYENDSESSION = 0x11, WM_ENDSESSION = 0x16, WM_SETTINGCHANGE = 0x1A;

        readonly TrayApp app;
        readonly List<IntPtr> registrations = new List<IntPtr>();

        public HostWindow(TrayApp app)
        {
            this.app = app;
            var cp = new CreateParams();
            cp.Caption = Program.HostTitle;
            cp.ExStyle = 0x80;   // WS_EX_TOOLWINDOW, never shown
            CreateHandle(cp);
            Register(PowerGuids.PowerSource);
            Register(PowerGuids.BatteryPercent);
        }

        void Register(Guid setting)
        {
            IntPtr h = Native.RegisterPowerSettingNotification(Handle, ref setting, 0);
            if (h != IntPtr.Zero) registrations.Add(h);
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_LIDAWAKE_CMD)
            {
                app.HandleCommand(m.WParam.ToInt32(), m.LParam.ToInt32());
                m.Result = (IntPtr)1;
                return;
            }
            switch (m.Msg)
            {
                case WM_POWERBROADCAST:
                    if (m.WParam.ToInt32() == PBT_POWERSETTINGCHANGE && m.LParam != IntPtr.Zero)
                    {
                        // POWERBROADCAST_SETTING { GUID PowerSetting; DWORD DataLength; BYTE Data[]; }
                        Guid g = (Guid)Marshal.PtrToStructure(m.LParam, typeof(Guid));
                        int value = Marshal.ReadInt32(m.LParam, 20);
                        app.OnPowerSetting(g, value);
                    }
                    m.Result = (IntPtr)1;
                    return;
                case WM_QUERYENDSESSION:
                    m.Result = (IntPtr)1;
                    return;
                case WM_ENDSESSION:
                    if (m.WParam != IntPtr.Zero) app.OnSessionEnding();
                    m.Result = IntPtr.Zero;
                    return;
                case WM_SETTINGCHANGE:
                    if (m.LParam != IntPtr.Zero && Marshal.PtrToStringUni(m.LParam) == "ImmersiveColorSet")
                        app.OnThemeChanged();
                    break;
            }
            base.WndProc(ref m);
        }

        public void Dispose()
        {
            foreach (IntPtr h in registrations) Native.UnregisterPowerSettingNotification(h);
            registrations.Clear();
            DestroyHandle();
        }
    }

    class PowerSetting
    {
        public readonly string Name;
        public readonly Guid Subgroup, Setting;
        public readonly uint Fallback;

        public PowerSetting(string name, string subgroup, string setting, uint fallback)
        {
            Name = name;
            Subgroup = new Guid(subgroup);
            Setting = new Guid(setting);
            Fallback = fallback;
        }
    }

    // Power-plan changes, saved and restored with the same registry layout as LidAwake.ps1:
    // HKCU\Software\LidAwake  Engaged_<Name>, Scheme_<Name>, AC_<Name>, DC_<Name>
    static class PowerOverrides
    {
        public static readonly PowerSetting Lid = new PowerSetting("Lid", "4f971e89-eebd-4455-a8de-9e59040e7347", "5ca83367-6e45-459f-a27b-476b1d01c936", 1);
        public static readonly PowerSetting Sleep = new PowerSetting("Sleep", "238c9fa8-0aad-41ed-83f4-97be242c8f20", "29f6c1db-86da-48c5-9fdb-f2b67b1f44da", 1800);
        public static readonly PowerSetting Hibernate = new PowerSetting("Hibernate", "238c9fa8-0aad-41ed-83f4-97be242c8f20", "9d7815a6-7ee4-497e-8888-515a05f02364", 0);
        public static readonly PowerSetting Screen = new PowerSetting("Screen", "7516b95f-f776-4464-8c53-06167f40cc99", "3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e", 600);
        static readonly PowerSetting[] All = { Lid, Sleep, Hibernate, Screen };

        const uint DoNothing = 0, SleepAction = 1;

        static void Check(uint result)
        {
            if (result != 0) throw new Win32Exception((int)result);
        }

        static Guid ActiveScheme()
        {
            IntPtr p;
            Check(Native.PowerGetActiveScheme(IntPtr.Zero, out p));
            try { return (Guid)Marshal.PtrToStructure(p, typeof(Guid)); }
            finally { Native.LocalFree(p); }
        }

        static bool TryRead(Guid scheme, PowerSetting s, out uint ac, out uint dc)
        {
            Guid sub = s.Subgroup, id = s.Setting;
            dc = 0;
            return Native.PowerReadACValueIndex(IntPtr.Zero, ref scheme, ref sub, ref id, out ac) == 0
                && Native.PowerReadDCValueIndex(IntPtr.Zero, ref scheme, ref sub, ref id, out dc) == 0;
        }

        static void Write(Guid scheme, PowerSetting s, uint ac, uint dc)
        {
            Guid sub = s.Subgroup, id = s.Setting;
            Check(Native.PowerWriteACValueIndex(IntPtr.Zero, ref scheme, ref sub, ref id, ac));
            Check(Native.PowerWriteDCValueIndex(IntPtr.Zero, ref scheme, ref sub, ref id, dc));
        }

        // Re-applies the active plan so changes take effect immediately.
        public static void ApplyPlan()
        {
            Guid active = ActiveScheme();
            Check(Native.PowerSetActiveScheme(IntPtr.Zero, ref active));
        }

        static bool IsEngaged(PowerSetting s)
        {
            return Settings.GetInt("Engaged_" + s.Name, 0) == 1;
        }

        public static void Enable(PowerSetting s, uint value)
        {
            Guid scheme = ActiveScheme();
            if (IsEngaged(s) && !string.Equals(Settings.GetString("Scheme_" + s.Name, ""), scheme.ToString(), StringComparison.OrdinalIgnoreCase))
                Disable(s);   // the power plan was switched while ON; fix the old one first

            if (!IsEngaged(s))
            {
                uint ac, dc;
                if (!TryRead(scheme, s, out ac, out dc)) { Program.Log("Skipped " + s.Name + " (not available on this PC)"); return; }
                Settings.SetString("Scheme_" + s.Name, scheme.ToString());
                Settings.SetString("AC_" + s.Name, ac.ToString());
                Settings.SetString("DC_" + s.Name, dc.ToString());
                Settings.SetInt("Engaged_" + s.Name, 1);   // saved before anything is changed
            }
            Write(scheme, s, value, value);
        }

        // Returns true if it changed something.
        public static bool Disable(PowerSetting s)
        {
            if (!IsEngaged(s)) return false;
            Guid scheme;
            try { scheme = new Guid(Settings.GetString("Scheme_" + s.Name, "")); }
            catch (FormatException) { scheme = ActiveScheme(); }

            uint ac = Settings.GetUInt("AC_" + s.Name, s.Fallback);
            uint dc = Settings.GetUInt("DC_" + s.Name, s.Fallback);
            if (s == Lid)
            {
                // OFF means closing the lid sleeps, even if it had been left on "Do nothing" by hand.
                if (ac == DoNothing) ac = SleepAction;
                if (dc == DoNothing) dc = SleepAction;
            }
            Write(scheme, s, ac, dc);
            Settings.SetInt("Engaged_" + s.Name, 0);
            return true;
        }

        public static void RestoreAll()
        {
            bool changed = false;
            var errors = new List<string>();
            foreach (PowerSetting s in All)
            {
                try { if (Disable(s)) changed = true; }
                catch (Exception ex) { errors.Add(s.Name + ": " + ex.Message); }
            }
            if (changed) ApplyPlan();
            if (errors.Count > 0) throw new InvalidOperationException(string.Join(" ", errors.ToArray()));
        }

        // True when Windows itself ignores the lid (e.g. changed by hand), on battery and plugged in.
        public static bool LidIgnoredByWindows()
        {
            try
            {
                uint ac, dc;
                return TryRead(ActiveScheme(), Lid, out ac, out dc) && ac == DoNothing && dc == DoNothing;
            }
            catch (Exception) { return false; }
        }
    }

    static class PowerGuids
    {
        public static readonly Guid PowerSource = new Guid("5d3e9a59-e9d5-4b00-a6bd-ff34ff516548");     // 0 = AC, 1 = battery
        public static readonly Guid BatteryPercent = new Guid("a7ad8041-b45a-4cae-87a3-eecbb468a9e1");
    }

    static class Settings
    {
        const string KeyPath = @"Software\LidAwake";

        static object Get(string name)
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(KeyPath))
                return k == null ? null : k.GetValue(name);
        }

        public static int GetInt(string name, int fallback)
        {
            object v = Get(name);
            return v is int ? (int)v : fallback;
        }

        public static uint GetUInt(string name, uint fallback)
        {
            object v = Get(name);
            if (v is int) return unchecked((uint)(int)v);
            uint parsed;
            if (v is string && uint.TryParse((string)v, out parsed)) return parsed;
            return fallback;
        }

        public static string GetString(string name, string fallback)
        {
            string v = Get(name) as string;
            return v ?? fallback;
        }

        public static void SetInt(string name, int value)
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(KeyPath))
                k.SetValue(name, value, RegistryValueKind.DWord);
        }

        public static void SetString(string name, string value)
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(KeyPath))
                k.SetValue(name, value, RegistryValueKind.String);
        }

        public static bool GetBool(string name, bool fallback) { return GetInt(name, fallback ? 1 : 0) != 0; }
        public static void SetBool(string name, bool value) { SetInt(name, value ? 1 : 0); }
    }

    static class Startup
    {
        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        const string Name = "LidAwake";

        public static bool IsEnabled()
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RunKey))
                return k != null && k.GetValue(Name) != null;
        }

        public static void Set(bool enabled)
        {
            using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RunKey))
            {
                if (enabled) k.SetValue(Name, "\"" + Application.ExecutablePath + "\"");
                else k.DeleteValue(Name, false);
            }
        }
    }

    static class TrayPromoter
    {
        // Windows 11 keeps per-icon "show in taskbar" flags under HKCU\Control Panel\NotifyIconSettings.
        public static bool Promote()
        {
            try
            {
                using (RegistryKey root = Registry.CurrentUser.OpenSubKey(@"Control Panel\NotifyIconSettings"))
                {
                    if (root == null) return false;
                    foreach (string name in root.GetSubKeyNames())
                    {
                        using (RegistryKey k = root.OpenSubKey(name, true))
                        {
                            string path = k == null ? null : k.GetValue("ExecutablePath") as string;
                            if (path != null && path.EndsWith(@"\LidAwake.exe", StringComparison.OrdinalIgnoreCase))
                            {
                                k.SetValue("IsPromoted", 1, RegistryValueKind.DWord);
                                return true;
                            }
                        }
                    }
                }
            }
            catch (Exception ex) { Program.Log("Tray: " + ex.Message); }
            return false;
        }
    }

    static class Theme
    {
        [DllImport("uxtheme.dll", EntryPoint = "#135")] static extern int SetPreferredAppMode(int mode);
        [DllImport("uxtheme.dll", EntryPoint = "#136")] static extern void FlushMenuThemes();

        public static bool TaskbarIsLight()
        {
            using (RegistryKey k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
            {
                object v = k == null ? null : k.GetValue("SystemUsesLightTheme");
                return v is int && (int)v != 0;
            }
        }

        // Dark tray menu when the taskbar is dark (Windows 10 1903+ / 11).
        public static void ApplyMenuTheme()
        {
            if (Environment.OSVersion.Version.Build < 18362) return;
            try
            {
                SetPreferredAppMode(TaskbarIsLight() ? 0 : 2);   // 0 = default, 2 = force dark
                FlushMenuThemes();
            }
            catch (Exception) { }
        }
    }

    // Same drawing as New-CupBitmap in LidAwake.ps1.
    static class IconArt
    {
        static readonly Color Accent = Color.FromArgb(255, 0xD9, 0x77, 0x57);

        // ON: a steaming coffee cup in Claude orange. OFF: an empty cup outline in the taskbar's text colour.
        // Drawn on a 16x16 grid and scaled to the size asked for.
        public static Bitmap Draw(bool on, bool lightTaskbar, int size)
        {
            var bmp = new Bitmap(size, size, PixelFormat.Format32bppArgb);
            using (Graphics g = Graphics.FromImage(bmp))
            {
                g.Clear(Color.Transparent);
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                float s = size / 16f;
                g.ScaleTransform(s, s);
                Color c = on ? Accent : (lightTaskbar ? Color.FromArgb(255, 0x1C, 0x1C, 0x1C) : Color.White);
                DrawCup(g, on, c);
            }
            return bmp;
        }

        static void DrawCup(Graphics g, bool on, Color c)
        {
            using (var body = new GraphicsPath())
            using (var handle = new Pen(c, 1.4f))
            {
                body.AddLine(1.6f, 6.4f, 11.0f, 6.4f);
                body.AddLine(11.0f, 6.4f, 11.0f, 11.5f);
                body.AddArc(6.0f, 9.0f, 5.0f, 5.0f, 0f, 90f);
                body.AddLine(8.5f, 14.0f, 4.1f, 14.0f);
                body.AddArc(1.6f, 9.0f, 5.0f, 5.0f, 90f, 90f);
                body.CloseFigure();

                handle.StartCap = LineCap.Round;
                handle.EndCap = LineCap.Round;
                g.DrawArc(handle, 9.2f, 7.6f, 5.2f, 4.6f, -90f, 180f);

                if (on)
                {
                    using (var fill = new SolidBrush(c)) g.FillPath(fill, body);
                    using (var steam = new Pen(c, 1.1f))
                    {
                        steam.StartCap = LineCap.Round;
                        steam.EndCap = LineCap.Round;
                        g.DrawBezier(steam, 4.6f, 4.8f, 3.6f, 3.6f, 5.6f, 2.6f, 4.6f, 1.0f);
                        g.DrawBezier(steam, 7.9f, 4.8f, 6.9f, 3.6f, 8.9f, 2.6f, 7.9f, 1.0f);
                    }
                }
                else
                {
                    using (var outline = new Pen(c, 1.3f))
                    {
                        outline.LineJoin = LineJoin.Round;
                        g.DrawPath(outline, body);
                    }
                }
            }
        }

        public static Icon MakeIcon(bool on, bool lightTaskbar, int size)
        {
            using (Bitmap b = Draw(on, lightTaskbar, size))
            using (var ms = new MemoryStream(BuildIco(new Bitmap[] { b })))
                return new Icon(ms, size, size);
        }

        public static void ExportIco(string path)
        {
            int[] sizes = { 16, 20, 24, 32, 40, 48, 64, 256 };
            var bitmaps = new Bitmap[sizes.Length];
            for (int i = 0; i < sizes.Length; i++) bitmaps[i] = Draw(true, false, sizes[i]);
            File.WriteAllBytes(path, BuildIco(bitmaps));
            foreach (Bitmap b in bitmaps) b.Dispose();
        }

        // Upscaled sheet of every state, for checking the art by eye.
        public static void ExportPreview(string path)
        {
            int[] sizes = { 16, 20, 24, 32 };
            const int zoom = 6, pad = 12;
            int cell = 32 * zoom + pad;
            using (var sheet = new Bitmap(cell * sizes.Length * 2 + pad, cell * 2 + pad, PixelFormat.Format32bppArgb))
            using (Graphics g = Graphics.FromImage(sheet))
            {
                g.InterpolationMode = InterpolationMode.NearestNeighbor;
                g.PixelOffsetMode = PixelOffsetMode.Half;
                for (int row = 0; row < 2; row++)
                {
                    bool light = row == 1;
                    using (var bg = new SolidBrush(light ? Color.FromArgb(243, 243, 243) : Color.FromArgb(32, 32, 32)))
                        g.FillRectangle(bg, 0, row * cell, sheet.Width, cell + pad);
                    int col = 0;
                    foreach (bool on in new bool[] { false, true })
                        foreach (int size in sizes)
                        {
                            using (Bitmap b = Draw(on, light, size))
                                g.DrawImage(b, pad + col * cell, pad + row * cell, size * zoom, size * zoom);
                            col++;
                        }
                }
                sheet.Save(path, ImageFormat.Png);
            }
        }

        // .ico with 32-bit DIB entries (PNG for 256px), alpha preserved.
        static byte[] BuildIco(Bitmap[] images)
        {
            var data = new List<byte[]>();
            foreach (Bitmap b in images) data.Add(b.Width >= 256 ? Png(b) : Dib(b));
            using (var ms = new MemoryStream())
            using (var w = new BinaryWriter(ms))
            {
                w.Write((short)0); w.Write((short)1); w.Write((short)images.Length);
                int offset = 6 + 16 * images.Length;
                for (int i = 0; i < images.Length; i++)
                {
                    int sz = images[i].Width;
                    w.Write((byte)(sz >= 256 ? 0 : sz));
                    w.Write((byte)(sz >= 256 ? 0 : sz));
                    w.Write((byte)0); w.Write((byte)0);
                    w.Write((short)1); w.Write((short)32);
                    w.Write(data[i].Length);
                    w.Write(offset);
                    offset += data[i].Length;
                }
                foreach (byte[] d in data) w.Write(d);
                w.Flush();
                return ms.ToArray();
            }
        }

        static byte[] Png(Bitmap b)
        {
            using (var ms = new MemoryStream()) { b.Save(ms, ImageFormat.Png); return ms.ToArray(); }
        }

        static byte[] Dib(Bitmap b)
        {
            int w = b.Width, h = b.Height;
            int maskStride = ((w + 31) / 32) * 4;
            using (var ms = new MemoryStream())
            using (var bw = new BinaryWriter(ms))
            {
                bw.Write(40); bw.Write(w); bw.Write(h * 2);
                bw.Write((short)1); bw.Write((short)32);
                bw.Write(0); bw.Write(w * h * 4 + maskStride * h);
                bw.Write(0); bw.Write(0); bw.Write(0); bw.Write(0);
                BitmapData bits = b.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
                try
                {
                    var row = new byte[w * 4];
                    for (int y = h - 1; y >= 0; y--)   // DIBs are stored bottom-up
                    {
                        Marshal.Copy(bits.Scan0 + y * bits.Stride, row, 0, row.Length);
                        bw.Write(row);
                    }
                }
                finally { b.UnlockBits(bits); }
                bw.Write(new byte[maskStride * h]);
                bw.Flush();
                return ms.ToArray();
            }
        }
    }

    static class Native
    {
        public const uint ES_CONTINUOUS = 0x80000000, ES_SYSTEM_REQUIRED = 0x1, ES_DISPLAY_REQUIRED = 0x2;
        public static readonly int WM_LIDAWAKE_CMD = RegisterWindowMessage("LidAwake.Command.v1");

        [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);
        [DllImport("kernel32.dll")] public static extern IntPtr LocalFree(IntPtr mem);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int RegisterWindowMessage(string name);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
        [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam);
        [DllImport("user32.dll")] public static extern IntPtr RegisterPowerSettingNotification(IntPtr recipient, ref Guid setting, int flags);
        [DllImport("user32.dll")] public static extern bool UnregisterPowerSettingNotification(IntPtr handle);

        [DllImport("powrprof.dll")] public static extern uint PowerGetActiveScheme(IntPtr root, out IntPtr scheme);
        [DllImport("powrprof.dll")] public static extern uint PowerSetActiveScheme(IntPtr root, ref Guid scheme);
        [DllImport("powrprof.dll")] public static extern uint PowerReadACValueIndex(IntPtr root, ref Guid scheme, ref Guid subgroup, ref Guid setting, out uint value);
        [DllImport("powrprof.dll")] public static extern uint PowerReadDCValueIndex(IntPtr root, ref Guid scheme, ref Guid subgroup, ref Guid setting, out uint value);
        [DllImport("powrprof.dll")] public static extern uint PowerWriteACValueIndex(IntPtr root, ref Guid scheme, ref Guid subgroup, ref Guid setting, uint value);
        [DllImport("powrprof.dll")] public static extern uint PowerWriteDCValueIndex(IntPtr root, ref Guid scheme, ref Guid subgroup, ref Guid setting, uint value);
    }
}
