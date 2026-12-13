using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using BoltType.Core;
using Forms = System.Windows.Forms;

namespace BoltType;

internal static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        if (args.Contains("--remove-user-data")) return RemoveUserData();
        // One instance per user session.
        using var mutex = new Mutex(true, @"Local\BoltType.SingleInstance", out var first);
        if (!first)
        {
            if (!args.Contains("--background")) SignalOpenSettings();
            return 0;
        }
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        var host = new AppHost(app, background: args.Contains("--background"));
        app.Startup += (_, _) => host.Start();
        app.Exit += (_, _) => host.Dispose();
        app.DispatcherUnhandledException += (_, e) =>
        {
            // Keep running; never show stack traces (they could contain paths) – just a short notice.
            e.Handled = true;
            host.Notify("Unerwarteter Fehler – " + e.Exception.GetType().Name);
        };
        return app.Run();
    }

    /// <summary>Called by the uninstaller (if the user agrees): API keys, settings, MCP token, autostart.</summary>
    static int RemoveUserData()
    {
        foreach (var p in ProviderInfo.All) SecretStore.Set(p.KeyAccount(), null);
        try { Autostart.Set(false); } catch (Exception) { }
        // Only our own files – never a recursive delete (the data dir can be redirected via BOLTTYPE_DATA_DIR).
        foreach (var f in new[] { Paths.SettingsFile, Paths.McpConfigFile })
            try { System.IO.File.Delete(f); } catch (Exception) { }
        // Encrypted history + meetings (only our own files) and the on-device model.
        foreach (var folder in new[] { "History", "Meetings" })
        {
            var v = DpapiProtector.Vault(folder);
            v.RemoveAll();
            try { System.IO.Directory.Delete(v.Dir, recursive: false); } catch (Exception) { }
        }
        LocalRecognizer.Uninstall();
        try { System.IO.Directory.Delete(Paths.DataDir, recursive: false); } catch (Exception) { }
        return 0;
    }

    /// <summary>Second start (e.g. from the Start menu) → ask the running instance to open its settings.</summary>
    static void SignalOpenSettings()
    {
        try { using var ev = EventWaitHandle.OpenExisting(@"Local\BoltType.OpenSettings"); ev.Set(); } catch (Exception) { }
    }
}

/// <summary>Wires everything together (the Windows counterpart of the Mac AppDelegate).</summary>
internal sealed class AppHost : IDisposable
{
    readonly Application _app;
    readonly bool _background;
    readonly AppSettings _s = AppSettings.Load(Paths.SettingsFile);
    DictationController _c = null!;
    HotkeyManager _hotkeys = null!;
    OrbWindow _orb = null!;
    QuestionWindow _questions = null!;
    TrayIcon? _tray;
    McpServer? _mcp;
    string _mcpStatus = "startet …";
    SettingsWindow? _settings;
    MeetingController _meetings = null!;
    MeetingWindow? _meetingWindow;
    Updater _updater = null!;
    readonly EventWaitHandle _openSignal = new(false, EventResetMode.AutoReset, @"Local\BoltType.OpenSettings");
    readonly CancellationTokenSource _cts = new();

    public AppHost(Application app, bool background) { _app = app; _background = background; }

    public void Start()
    {
        var ui = _app.Dispatcher;
        LocalRecognizer.Register();
        if (_s.Provider == Provider.Local && LocalRecognizer.IsInstalled) LocalRecognizer.Prewarm();
        _c = new DictationController(_s, ui);
        _meetings = new MeetingController(_s, ui);
        _updater = new Updater(_s, SaveSettings);
        _orb = new OrbWindow(_c, _s, SaveSettings) { MenuProvider = BuildMenu };
        _questions = new QuestionWindow(_c, _orb);
        _tray = new TrayIcon(BuildMenu, () => _c.Toggle());

        _hotkeys = new HotkeyManager(ui);
        _hotkeys.HoldDown += _c.HoldDown;
        _hotkeys.HoldUp += _c.HoldUp;
        _hotkeys.HoldInterrupted += _c.HoldInterrupted;
        _hotkeys.Toggle += _c.Toggle;
        _hotkeys.ModeToggle += id => _c.Toggle(id);
        _hotkeys.Escape += _c.Escape;
        _hotkeys.Return += _c.ReturnPressed;
        _c.ReturnCaptureChanged = on => _hotkeys.CaptureReturn = on;
        _hotkeys.Install();
        ApplyHotkeys();
        StartMcp();
        _updater.Start();

        // Second launch → open settings.
        Task.Run(() =>
        {
            while (!_cts.IsCancellationRequested)
            {
                if (_openSignal.WaitOne(1000)) ui.BeginInvoke(() => OpenSettings("Allgemein"));
            }
        });

        if (!_s.SetupDone || !SecretStore.Has(_s.Provider))
        {
            _s.SetupDone = true;
            SaveSettings();
            OpenSettings("Erkennung");
        }
        else if (!_background)
        {
            Notify($"{Brand.Name} läuft – {HoldHint()}");
        }
    }

    string HoldHint() => _s.HoldKey switch
    {
        "RightCtrl" => "rechte Strg-Taste halten und sprechen",
        "RightShift" => "rechte Umschalttaste halten und sprechen",
        "RightAlt" => "rechte Alt-Taste halten und sprechen",
        _ => _s.ToggleHotkey != null ? $"{_s.ToggleHotkey.Display} zum Diktieren" : "auf die Kugel klicken",
    };

    void ApplyHotkeys()
    {
        _hotkeys.HoldVk = HotkeyManager.VkFor(_s.HoldKey);
        if (!_hotkeys.RegisterToggle(_s.ToggleHotkey) && _s.ToggleHotkey != null)
            Notify($"Kürzel {_s.ToggleHotkey.Display} ist schon von einem anderen Programm belegt – bitte in den Einstellungen ändern.");
        var failed = _hotkeys.RegisterModes(_s.Modes);
        if (failed.Count > 0) Notify("Schon belegt: " + string.Join(", ", failed) + " – bitte unter „Modi“ ändern.");
    }

    void StartMcp()
    {
        try
        {
            var cfg = McpConfig.LoadOrCreate(Paths.McpConfigFile, _s.McpPort);
            _mcp = new McpServer(cfg.Port, cfg.Token,
                (qs, key, ct) => _c.Ask(qs, key),
                key => { _c.CancelAsk(key); return Task.CompletedTask; });
            _mcp.State += s => _mcpStatus = s;
            _mcp.Start();
        }
        catch (Exception)
        {
            _mcpStatus = $"Fehler: Port {_s.McpPort} belegt?";
        }
    }

    void SaveSettings()
    {
        try { _s.Save(Paths.SettingsFile); } catch (Exception) { }
    }

    void OnSettingsChanged()
    {
        SaveSettings();
        ApplyHotkeys();
        _orb.Relayout(keepCenter: true);
    }

    public void OpenSettings(string page)
    {
        if (_settings == null)
        {
            _settings = new SettingsWindow(_s, _c, OnSettingsChanged, () => _mcpStatus, _updater, OpenMeetings, page);
            _settings.Closed += (_, _) => _settings = null;
            _settings.Show();
        }
        else _settings.Navigate(page);
        // Tray apps may not steal focus – briefly topmost so the window never opens behind the active app.
        if (_settings.WindowState == WindowState.Minimized) _settings.WindowState = WindowState.Normal;
        _settings.Topmost = true;
        _settings.Activate();
        _settings.Topmost = false;
    }

    public void OpenMeetings()
    {
        if (_meetingWindow == null)
        {
            _meetingWindow = new MeetingWindow(_meetings, _s, SaveSettings);
            _meetingWindow.Closed += (_, _) => _meetingWindow = null;
            _meetingWindow.Show();
        }
        if (_meetingWindow.WindowState == WindowState.Minimized) _meetingWindow.WindowState = WindowState.Normal;
        _meetingWindow.Topmost = true;
        _meetingWindow.Activate();
        _meetingWindow.Topmost = false;
    }

    FeedbackWindow? _feedback;

    /// <summary>Feedback-Fenster (Fehler / Neue Funktion / Sicherheit) – wie die Einstellungen kurz nach vorn holen.</summary>
    public void OpenFeedback()
    {
        if (_feedback == null)
        {
            _feedback = new FeedbackWindow();
            _feedback.Closed += (_, _) => _feedback = null;
            _feedback.Show();
        }
        if (_feedback.WindowState == WindowState.Minimized) _feedback.WindowState = WindowState.Normal;
        _feedback.Topmost = true;
        _feedback.Activate();
        _feedback.Topmost = false;
    }

    Forms.ContextMenuStrip BuildMenu()
    {
        var m = new Forms.ContextMenuStrip();
        m.Items.Add(_c.IsBusy ? "Diktat beenden" : "Diktat starten", null, (_, _) => _c.Toggle());
        m.Items.Add(new Forms.ToolStripSeparator());
        foreach (var (name, v) in new[] { ("Klein", 30.0), ("Mittel", 40.0), ("Groß", 56.0) })
        {
            var it = new Forms.ToolStripMenuItem("Größe: " + name) { Checked = Math.Abs(_s.OrbSize - v) < 1 };
            it.Click += (_, _) => { _s.OrbSize = v; OnSettingsChanged(); };
            m.Items.Add(it);
        }
        var vis = new Forms.ToolStripMenuItem("Nur beim Diktieren zeigen") { Checked = _s.OrbVisibility == OrbVisibility.Active };
        vis.Click += (_, _) => { _s.OrbVisibility = _s.OrbVisibility == OrbVisibility.Always ? OrbVisibility.Active : OrbVisibility.Always; OnSettingsChanged(); _orb.Refresh(); };
        m.Items.Add(vis);
        m.Items.Add("Position zurücksetzen", null, (_, _) => _orb.ResetPosition());
        m.Items.Add(new Forms.ToolStripSeparator());
        m.Items.Add("Meetings …", null, (_, _) => OpenMeetings());
        m.Items.Add("Audiodatei in Text umwandeln …", null, (_, _) =>
        {
            var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Audio|*.mp3;*.m4a;*.wav;*.wma;*.aac;*.ogg;*.opus;*.flac;*.mp4|Alle Dateien|*.*" };
            if (dlg.ShowDialog() == true) _c.TranscribeFile(dlg.FileName);
        });
        m.Items.Add(new Forms.ToolStripSeparator());
        m.Items.Add("Einstellungen …", null, (_, _) => OpenSettings("Allgemein"));
        m.Items.Add("Feedback senden …", null, (_, _) => OpenFeedback());
        m.Items.Add($"{Brand.Name} beenden", null, (_, _) => _app.Shutdown());
        return m;
    }

    public void Notify(string text)
    {
        try { _tray?.Balloon(text); } catch (Exception) { }
    }

    public void Dispose()
    {
        _cts.Cancel();
        _mcp?.Dispose();
        _hotkeys?.Dispose();
        _tray?.Dispose();
        SaveSettings();
    }
}
