using System;
using System.Diagnostics;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using BoltType.Core;

namespace BoltType;

/// <summary>Settings with a sidebar like the Mac app.</summary>
internal sealed class SettingsWindow : Window
{
    readonly AppSettings _s;
    readonly DictationController _c;
    readonly Action _changed;
    readonly Func<string> _mcpStatus;
    readonly Updater _updater;
    readonly Action _openMeetings;
    readonly ListBox _nav = new() { BorderThickness = new Thickness(0), Background = Brushes.Transparent, Width = 190, Padding = new Thickness(6) };
    readonly ContentControl _page = new();
    static readonly string[] Pages = { "Allgemein", "Erkennung", "Modi", "Wörterbuch", "Tastenkürzel", "Meetings", "KI-Assistenten", "Verlauf", "Info" };

    public SettingsWindow(AppSettings s, DictationController c, Action changed, Func<string> mcpStatus, Updater updater, Action openMeetings, string startPage = "Allgemein")
    {
        _s = s; _c = c; _changed = changed; _mcpStatus = mcpStatus; _updater = updater; _openMeetings = openMeetings;
        Title = $"{Brand.Name} – Einstellungen";
        Width = 820; Height = 620; MinWidth = 700; MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = Theme.Ui;
        FontSize = 13.5;
        try { Icon = System.Windows.Media.Imaging.BitmapFrame.Create(new Uri("pack://application:,,,/BoltType.ico")); } catch (Exception) { }

        foreach (var p in Pages) _nav.Items.Add(new ListBoxItem { Content = p, Padding = new Thickness(12, 8, 12, 8), FontSize = 14 });
        _nav.SelectionChanged += (_, _) => Show(Pages[Math.Max(0, _nav.SelectedIndex)]);
        var side = new Border { Background = new SolidColorBrush(Color.FromRgb(0xF3, 0xF3, 0xF5)), Child = _nav };
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.Children.Add(side);
        var scroll = new ScrollViewer { Content = _page, Padding = new Thickness(28, 20, 28, 20), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Grid.SetColumn(scroll, 1);
        grid.Children.Add(scroll);
        Content = grid;
        _nav.SelectedIndex = Math.Max(0, Array.IndexOf(Pages, startPage));
        _c.HistoryChanged += OnHistory;
        _updater.Changed += OnUpdater;
        Closed += (_, _) => { _c.HistoryChanged -= OnHistory; _updater.Changed -= OnUpdater; };
    }

    string Current => Pages[Math.Max(0, _nav.SelectedIndex)];
    void OnHistory() { if (Current == "Verlauf") Show("Verlauf"); }
    void OnUpdater() { if (Current == "Allgemein") Show("Allgemein"); }

    public void Navigate(string page) => _nav.SelectedIndex = Math.Max(0, Array.IndexOf(Pages, page));

    void Save() { _s.Normalize(); _changed(); }

    void Show(string page) => _page.Content = page switch
    {
        "Erkennung" => Recognition(),
        "Modi" => ModesPage(),
        "Wörterbuch" => Dictionary(),
        "Tastenkürzel" => Shortcuts(),
        "Meetings" => MeetingsPage(),
        "KI-Assistenten" => Assistants(),
        "Verlauf" => HistoryPage(),
        "Info" => Info(),
        _ => General(),
    };

    // ---------- building blocks ----------

    static TextBlock H1(string t) => new() { Text = t, FontSize = 22, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 14) };
    static TextBlock H2(string t) => new() { Text = t, FontSize = 14.5, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 18, 0, 6) };
    static TextBlock Note(string t) => new() { Text = t, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, FontSize = 12.5, Margin = new Thickness(0, 4, 0, 0) };

    static Grid Row(string label, UIElement control)
    {
        var g = new Grid { Margin = new Thickness(0, 5, 0, 5) };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(200) });
        g.ColumnDefinitions.Add(new ColumnDefinition());
        g.Children.Add(new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(control, 1);
        g.Children.Add(control);
        return g;
    }

    static StackPanel Page(params UIElement[] items)
    {
        var sp = new StackPanel { MaxWidth = 620, HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var i in items) sp.Children.Add(i);
        return sp;
    }

    CheckBox Check(string text, bool value, Action<bool> set)
    {
        var cb = new CheckBox { Content = text, IsChecked = value, Margin = new Thickness(0, 5, 0, 5) };
        cb.Click += (_, _) => { set(cb.IsChecked == true); Save(); };
        return cb;
    }

    ComboBox Choice<T>(T[] items, Func<T, string> title, T selected, Action<T> set)
    {
        var cb = new ComboBox { MinWidth = 260, HorizontalAlignment = HorizontalAlignment.Left };
        foreach (var i in items) cb.Items.Add(new ComboBoxItem { Content = title(i), Tag = i });
        cb.SelectedIndex = Math.Max(0, Array.IndexOf(items, selected));
        cb.SelectionChanged += (_, _) => { if (cb.SelectedItem is ComboBoxItem { Tag: T v }) { set(v); Save(); } };
        return cb;
    }

    ComboBox ModelBox(string[] suggestions, string value, Action<string> set)
    {
        var cb = new ComboBox { IsEditable = true, MinWidth = 260, HorizontalAlignment = HorizontalAlignment.Left, Text = value };
        foreach (var m in suggestions) cb.Items.Add(m);
        cb.Text = value;
        void Commit()
        {
            var t = cb.Text.Trim();
            if (t.Length > 0 && t != value && Transcriber.IsSafeModel(t)) { value = t; set(t); Save(); }
        }
        cb.LostKeyboardFocus += (_, _) => Commit();
        cb.SelectionChanged += (_, _) => { if (cb.SelectedItem is string m) { cb.Text = m; Commit(); } };
        return cb;
    }

    TextBox Text(string value, Action<string> set, bool multiline = false, double height = 0)
    {
        var tb = new TextBox
        {
            Text = value, Padding = new Thickness(6, 4, 6, 4), AcceptsReturn = multiline, TextWrapping = multiline ? TextWrapping.Wrap : TextWrapping.NoWrap,
            VerticalScrollBarVisibility = multiline ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled,
        };
        if (height > 0) tb.Height = height;
        tb.LostKeyboardFocus += (_, _) => { if (tb.Text != value) { value = tb.Text; set(tb.Text); Save(); } };
        return tb;
    }

    Slider SliderBox(double min, double max, double value, Action<double> set)
    {
        var sl = new Slider { Minimum = min, Maximum = max, Value = value, Width = 260, HorizontalAlignment = HorizontalAlignment.Left };
        sl.ValueChanged += (_, e) => { set(e.NewValue); Save(); };
        return sl;
    }

    /// <summary>API key per provider – Credential Manager only. Paste works (Strg+V, Rechtsklick, Knopf).</summary>
    StackPanel KeySection(Provider p)
    {
        var box = new PasswordBox { Width = 300, Padding = new Thickness(6, 4, 6, 4) };
        var status = new TextBlock { Margin = new Thickness(0, 6, 0, 0) };
        var stored = new TextBlock { Foreground = Brushes.Gray, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0) };
        var test = new Button { Content = "Testen", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 0, 8, 0) };
        var remove = new Button { Content = "Entfernen", Padding = new Thickness(12, 4, 12, 4) };
        void RefreshStored()
        {
            var k = SecretStore.Get(p.KeyAccount());
            stored.Text = string.IsNullOrEmpty(k) ? "Noch kein Key hinterlegt" : $"Gespeichert: …{k[^Math.Min(4, k.Length)..]}";
            test.Visibility = remove.Visibility = string.IsNullOrEmpty(k) ? Visibility.Collapsed : Visibility.Visible;
        }
        var paste = new Button { Content = "Einfügen", Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(8, 0, 0, 0), ToolTip = "Aus der Zwischenablage einfügen" };
        paste.Click += (_, _) => { try { box.Password = Clipboard.GetText().Trim(); } catch (Exception) { } };
        var save = new Button { Content = "Speichern", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(8, 0, 0, 0) };
        save.Click += (_, _) =>
        {
            var k = box.Password.Trim();
            if (k.Length == 0) return;
            status.Text = SecretStore.Set(p.KeyAccount(), k) ? "✓ In der Windows-Anmeldeinformationsverwaltung gespeichert" : "✗ Speichern fehlgeschlagen";
            box.Clear();
            RefreshStored();
            _changed();
        };
        box.KeyDown += (_, e) => { if (e.Key == Key.Enter) save.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent)); };
        test.Click += async (_, _) =>
        {
            test.IsEnabled = false;
            status.Text = "Prüfe …";
            status.Text = await Transcriber.TestKeyAsync(p, p.OpenAIBase(_s.CustomBaseUrl), SecretStore.Get(p.KeyAccount()) ?? "");
            test.IsEnabled = true;
        };
        remove.Click += (_, _) => { SecretStore.Set(p.KeyAccount(), null); status.Text = "Key entfernt"; RefreshStored(); _changed(); };
        RefreshStored();

        var input = new StackPanel { Orientation = Orientation.Horizontal };
        input.Children.Add(box); input.Children.Add(paste); input.Children.Add(save);
        var stateRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
        stateRow.Children.Add(stored); stateRow.Children.Add(test); stateRow.Children.Add(remove);
        return Page(H2($"API-Key ({p.Title()})"), input, stateRow, status,
            Note($"Woher: {p.KeyHint()}. Der Key liegt nur in der Windows-Anmeldeinformationsverwaltung und geht nur an {p.Title()}."));
    }

    /// <summary>Records a shortcut (Strg/Alt/Win + key, or F-key alone).</summary>
    StackPanel HotkeyRecorder(HotkeySpec? current, Action<HotkeySpec?> set)
    {
        var record = new Button { Content = current?.Display ?? "Aus", MinWidth = 160, Padding = new Thickness(12, 4, 12, 4), HorizontalAlignment = HorizontalAlignment.Left };
        var off = new Button { Content = "Aus", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(8, 0, 0, 0) };
        var recording = false;
        record.Click += (_, _) => { recording = true; record.Content = "Tasten drücken …"; record.Focus(); };
        record.PreviewKeyDown += (_, e) =>
        {
            if (!recording) return;
            e.Handled = true;
            var key = e.Key == Key.System ? e.SystemKey : e.Key;
            if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
            if (key == Key.Escape) { recording = false; record.Content = current?.Display ?? "Aus"; return; }
            uint mods = 0; var name = "";
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) { mods |= 2; name += "Strg+"; }
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Alt)) { mods |= 1; name += "Alt+"; }
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) { mods |= 4; name += "Umschalt+"; }
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Windows)) { mods |= 8; name += "Win+"; }
            if (mods == 0 && key is not (>= Key.F1 and <= Key.F24)) { record.Content = "Bitte mit Strg/Alt/Win kombinieren"; return; }
            var vk = (uint)KeyInterop.VirtualKeyFromKey(key);
            current = new HotkeySpec(mods, vk, name + new KeyConverter().ConvertToString(key));
            recording = false;
            record.Content = current.Display;
            set(current);
            Save();
        };
        off.Click += (_, _) => { current = null; record.Content = "Aus"; set(null); Save(); };
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        row.Children.Add(record); row.Children.Add(off);
        return row;
    }

    static Button Btn(string text) => new() { Content = text, Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 0, 8, 0), HorizontalAlignment = HorizontalAlignment.Left };

    // ---------- pages ----------

    UIElement General()
    {
        var mcp = new TextBlock { Text = _mcpStatus() };
        var upd = new StackPanel { Orientation = Orientation.Horizontal };
        upd.Children.Add(new TextBlock { Text = _updater.Message, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 12, 0), Foreground = Brushes.Gray });
        if (_updater.State == Updater.Kind.Available)
        {
            var install = Btn("Jetzt installieren");
            install.Click += async (_, _) => await _updater.Install();
            upd.Children.Add(install);
        }
        else if (_updater.State is not (Updater.Kind.Checking or Updater.Kind.Downloading or Updater.Kind.Installing))
        {
            var check = Btn("Jetzt suchen");
            check.Click += async (_, _) => await _updater.Check(manual: true);
            upd.Children.Add(check);
        }
        return Page(H1("Allgemein"),
            Row("Beim Anmelden starten", Check("", Autostart.IsEnabled, on => Autostart.Set(on))),
            Row("Töne", Check("", _s.Sounds, v => _s.Sounds = v)),
            Row("Zwischenablage", Check("Nach dem Einfügen wiederherstellen", _s.RestoreClipboard, v => _s.RestoreClipboard = v)),
            Row("Ton beim Sprechen", Check("Musik und Videos stummschalten, während du sprichst", _s.MuteWhileRecording, v => _s.MuteWhileRecording = v)),
            Row("Sprache", Choice(new[] { "de", "en", "" }, l => l switch { "de" => "Deutsch", "en" => "Englisch", _ => "Automatisch" }, _s.Language, v => _s.Language = v)),
            H2("Kugel"),
            Row("Größe", SliderBox(26, 72, _s.OrbSize, v => _s.OrbSize = v)),
            Row("Deckkraft in Ruhe", SliderBox(0.2, 1, _s.IdleOpacity, v => _s.IdleOpacity = v)),
            Row("Anzeigen", Choice(new[] { OrbVisibility.Always, OrbVisibility.Active }, v => v == OrbVisibility.Always ? "Immer sichtbar" : "Nur beim Diktieren", _s.OrbVisibility, v => _s.OrbVisibility = v)),
            Note("Die Kugel mit der Maus verschieben. Mausrad darüber ändert die Größe, Rechtsklick öffnet das Menü."),
            H2("Updates"),
            Row("Automatisch suchen", Check("", _s.CheckUpdates, v => _s.CheckUpdates = v)),
            Row($"Version {Brand.Version}", upd),
            Note("Updates kommen direkt aus den Veröffentlichungen des Projekts und werden vor der Installation geprüft (SHA-256)."),
            H2("Status"),
            Row("MCP-Server", mcp),
            Note("Mikrofon: Windows-Einstellungen → Datenschutz und Sicherheit → Mikrofon → „Desktop-Apps den Zugriff erlauben“."));
    }

    UIElement Recognition()
    {
        var p = Page(H1("Erkennung"));
        p.Children.Add(Row("Anbieter", Choice(ProviderInfo.All, x => x.Title(), _s.Provider, v => { _s.Provider = v; _s.Normalize(); Save(); Show("Erkennung"); })));
        if (_s.Provider == Provider.Local)
        {
            p.Children.Add(LocalSection());
            return p;
        }
        // One list: live models first, then models that work after speaking – the model decides how it runs.
        var live = _s.Provider.LiveModels();
        var models = live.Concat(_s.Provider.BatchModels()).ToArray();
        p.Children.Add(Row("Modell", ModelBox(models, _s.Model, v => { _s.Model = v; Show("Erkennung"); })));
        p.Children.Add(Row("Art", new TextBlock { Text = _s.UseLive ? "Live – Text sofort da" : "Nach dem Sprechen", Foreground = Brushes.Gray }));
        if (_s.Provider == Provider.Custom)
            p.Children.Add(Row("Endpunkt (https)", Text(_s.CustomBaseUrl, v => _s.CustomBaseUrl = v.Trim())));
        p.Children.Add(Note(_s.UseLive
            ? "Live: Der Ton wird schon beim Sprechen übertragen, der Text ist direkt nach dem Loslassen da. Klappt Live nicht, wird die Aufnahme automatisch als Datei geschickt."
            : "Die Aufnahme wird nach dem Sprechen hochgeladen. Eigene Modellnamen lassen sich direkt ins Feld tippen."));
        p.Children.Add(KeySection(_s.Provider));
        return p;
    }

    /// <summary>On-device recognition: device check, one-time download (~490 MB), speed test.</summary>
    StackPanel LocalSection()
    {
        var d = LocalRecognizer.Check();
        var p = Page(H2("Erkennung auf dem Gerät"),
            Row("Modell", new TextBlock { Text = "NVIDIA Parakeet TDT v3 (25 Sprachen, auch Deutsch)" }),
            Row("Dieser PC", new TextBlock { Text = $"{(d.Cpu.Length > 0 ? d.Cpu : "Prozessor")} · {d.Cores} Kerne", TextWrapping = TextWrapping.Wrap }),
            Row("Ausstattung", new TextBlock { Text = $"{d.MemoryGb} GB Arbeitsspeicher · {d.FreeDiskGb} GB frei" }),
            Row("Einschätzung", new TextBlock { Text = LocalRecognizer.Advice(d), TextWrapping = TextWrapping.Wrap }));
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 0) };
        var bar = new ProgressBar { Maximum = 1, Height = 6, Width = 300, HorizontalAlignment = HorizontalAlignment.Left, Visibility = Visibility.Collapsed, Margin = new Thickness(0, 8, 0, 0) };
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 8, 0, 0) };
        if (!LocalRecognizer.IsInstalled)
        {
            var install = Btn("Installieren (≈ 490 MB)");
            install.Click += async (_, _) =>
            {
                install.IsEnabled = false;
                bar.Visibility = Visibility.Visible;
                status.Text = "Lädt …";
                try
                {
                    await LocalRecognizer.InstallAsync(new Progress<double>(v => bar.Value = v), default);
                    LocalRecognizer.Prewarm();
                    Show("Erkennung");
                }
                catch (Exception e) { status.Text = "✗ " + (e is InvalidOperationException ? e.Message : "Download fehlgeschlagen."); install.IsEnabled = true; }
            };
            buttons.Children.Add(install);
        }
        else
        {
            var test = Btn("Geschwindigkeit testen");
            test.Click += async (_, _) =>
            {
                test.IsEnabled = false;
                status.Text = "Misst …";
                try
                {
                    var r = await LocalRecognizer.BenchmarkAsync(_s.Language);
                    var factor = r.Seconds > 0 ? r.Audio / r.Seconds : 0;
                    var verdict = factor >= 4 ? "flüssig nutzbar" : factor >= 1.5 ? "nutzbar, mit kurzer Wartezeit" : "eher langsam – Cloud empfohlen";
                    status.Text = $"{r.Audio:0} s Sprache in {r.Seconds:0.0} s erkannt ({factor:0}× Echtzeit) – {verdict}.\nErkannt: „{r.Text}“";
                }
                catch (Exception e) { status.Text = "✗ " + e.Message; }
                test.IsEnabled = true;
            };
            var remove = Btn("Modell entfernen");
            remove.Click += (_, _) => { LocalRecognizer.Uninstall(); Show("Erkennung"); };
            buttons.Children.Add(test); buttons.Children.Add(remove);
            status.Text = "✓ Installiert – Diktate bleiben auf diesem PC.";
        }
        p.Children.Add(buttons); p.Children.Add(bar); p.Children.Add(status);
        p.Children.Add(Note("Ton und Text verlassen den PC nicht – keine Kosten, kein Konto. Der Download kommt von GitHub (sherpa-onnx) und wird per Prüfsumme kontrolliert. " +
                            "Modi mit Textmodell nutzen weiter den Anbieter unter „Modi“; für ganz offline den Modus „Wortgenau“ wählen."));
        return p;
    }

    UIElement ModesPage()
    {
        var p = Page(H1("Modi"),
            Note("Ein Modus bestimmt, was mit deinem Diktat passiert. Halte-Taste und Haupt-Kürzel nutzen den Standard-Modus; jeder Modus kann ein eigenes Kürzel bekommen. " +
                 "Tipp: Halte-Taste gedrückt halten und das Kürzel eines Modus drücken – dann läuft diese Aufnahme in dem Modus weiter."));
        foreach (var m in _s.Modes.ToList())
        {
            var mode = m;
            var head = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 14, 0, 4) };
            var sym = new ComboBox { Width = 56, Margin = new Thickness(0, 0, 8, 0) };
            foreach (var x in DictationMode.Symbols) sym.Items.Add(x);
            sym.SelectedItem = mode.Symbol;
            sym.SelectionChanged += (_, _) => { if (sym.SelectedItem is string x) { mode.Symbol = x; Save(); } };
            var name = new TextBox { Text = mode.Name, Width = 220, Padding = new Thickness(6, 3, 6, 3) };
            name.LostKeyboardFocus += (_, _) => { if (name.Text.Trim() is { Length: > 0 } n && n != mode.Name) { mode.Name = n; Save(); } };
            head.Children.Add(sym); head.Children.Add(name);
            var isDefault = _s.DefaultModeId == mode.Id;
            var def = new RadioButton { Content = "Standard", IsChecked = isDefault, GroupName = "defaultMode", Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            def.Checked += (_, _) => { _s.DefaultModeId = mode.Id; Save(); };
            head.Children.Add(def);
            p.Children.Add(head);
            p.Children.Add(Row("Eigenes Kürzel", HotkeyRecorder(mode.Hotkey, v => mode.Hotkey = v)));
            p.Children.Add(Text(mode.Prompt, v => mode.Prompt = v, multiline: true, height: 110));
            p.Children.Add(Note(mode.UsesModel ? "Anweisung an das Textmodell." : "Leer = wortgenau: kein Textmodell, nur Wörterbuch-Regeln (am schnellsten, auch offline)."));
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 0) };
            var builtin = DictationMode.Defaults().FirstOrDefault(d => d.Id == mode.Id);
            if (builtin != null)
            {
                var reset = Btn("Standardtext");
                reset.Click += (_, _) => { mode.Prompt = builtin.Prompt; Save(); Show("Modi"); };
                actions.Children.Add(reset);
            }
            if (_s.Modes.Count > 1)
            {
                var del = Btn("Löschen");
                del.Click += (_, _) =>
                {
                    if (MessageBox.Show(this, $"Modus „{mode.Name}“ löschen?", Brand.Name, MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
                    _s.Modes.Remove(mode); Save(); Show("Modi");
                };
                actions.Children.Add(del);
            }
            p.Children.Add(actions);
        }
        var add = Btn("＋ Neuer Modus");
        add.Margin = new Thickness(0, 18, 0, 0);
        add.Click += (_, _) => { _s.Modes.Add(new DictationMode { Prompt = PostProcessor.DefaultPrompt }); Save(); Show("Modi"); };
        p.Children.Add(add);

        p.Children.Add(H2("Textmodell"));
        var textProviders = ProviderInfo.All.Where(x => x.SupportsText()).ToArray();
        p.Children.Add(Row("Anbieter", Choice(textProviders, x => x.Title(), _s.PostProvider, v => { _s.PostProvider = v; _s.Normalize(); Save(); Show("Modi"); })));
        p.Children.Add(Row("Modell", ModelBox(_s.PostProvider.TextModels() ?? Array.Empty<string>(), _s.PostModel, v => _s.PostModel = v)));
        if (_s.PostProvider != _s.Provider) p.Children.Add(KeySection(_s.PostProvider));
        else p.Children.Add(Note($"Nutzt denselben {_s.PostProvider.Title()}-Key wie die Erkennung."));
        p.Children.Add(Note("Schlägt das Textmodell fehl, wird der unbearbeitete Text eingefügt."));
        return p;
    }

    UIElement Dictionary()
    {
        var p = Page(H1("Wörterbuch"), H2("Eigene Wörter"));
        p.Children.Add(Text(_s.Vocabulary, v => _s.Vocabulary = v, multiline: true, height: 70));
        p.Children.Add(Note("Namen und Fachbegriffe, durch Komma getrennt – helfen Erkennung und Textmodell."));
        p.Children.Add(H2("Ersetzungen"));
        p.Children.Add(Note("Gesprochen → geschrieben, z. B. „n acht n“ → „n8n“. Ganze Wörter, Groß-/Kleinschreibung egal."));
        foreach (var r in _s.Replacements.ToList())
        {
            var rep = r;
            var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 0) };
            var from = new TextBox { Text = rep.From, Width = 200, Padding = new Thickness(6, 3, 6, 3) };
            from.LostKeyboardFocus += (_, _) => { rep.From = from.Text; Save(); };
            var to = new TextBox { Text = rep.To, Width = 200, Padding = new Thickness(6, 3, 6, 3), Margin = new Thickness(8, 0, 8, 0) };
            to.LostKeyboardFocus += (_, _) => { rep.To = to.Text; Save(); };
            var del = new Button { Content = "✕", Padding = new Thickness(8, 2, 8, 2), ToolTip = "Entfernen" };
            del.Click += (_, _) => { _s.Replacements.Remove(rep); Save(); Show("Wörterbuch"); };
            row.Children.Add(from); row.Children.Add(new TextBlock { Text = "→", VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 0, 0) });
            row.Children.Add(to); row.Children.Add(del);
            p.Children.Add(row);
        }
        var add = Btn("＋ Ersetzung");
        add.Margin = new Thickness(0, 8, 0, 0);
        add.Click += (_, _) => { _s.Replacements.Add(new Replacement()); Save(); Show("Wörterbuch"); };
        p.Children.Add(add);
        p.Children.Add(H2("Schreibweise"));
        p.Children.Add(Row("Uhrzeiten", Check("Als Ziffern („sechzehn Uhr dreißig“ → „16:30 Uhr“)", _s.TimesAsDigits, v => _s.TimesAsDigits = v)));
        p.Children.Add(Row("Rechtschreibung", Choice(new[] { Spelling.Standard, Spelling.Swiss }, x => x == Spelling.Swiss ? "Schweiz (ss statt ß)" : "Deutschland / Österreich (ß)", _s.Spelling, v => _s.Spelling = v)));
        return p;
    }

    UIElement Shortcuts() => Page(H1("Tastenkürzel"),
        Row("Halten zum Sprechen", Choice(new[] { "RightCtrl", "RightShift", "RightAlt", "None" },
            k => k switch { "RightCtrl" => "Rechte Strg-Taste", "RightShift" => "Rechte Umschalttaste", "RightAlt" => "Rechte Alt-Taste (AltGr)", _ => "Aus" },
            _s.HoldKey, v => _s.HoldKey = v)),
        Note("Taste gedrückt halten → sprechen → loslassen fügt ein. Kurzes Antippen oder Kürzel wie Strg+C lösen nichts aus. AltGr wird auf deutschen Tastaturen für @ und € gebraucht."),
        Row("Starten/Stoppen", HotkeyRecorder(_s.ToggleHotkey, v => _s.ToggleHotkey = v)),
        Note("Einmal drücken = Start, nochmal = Stopp. Während so einer Aufnahme fügt auch Enter ein und gibt Enter an das Programm weiter. Esc bricht ab. Eigene Kürzel pro Modus unter „Modi“."));

    UIElement MeetingsPage()
    {
        var open = Btn("Meetings öffnen");
        open.Click += (_, _) => _openMeetings();
        var file = Btn("Audiodatei in Text umwandeln …");
        file.Click += (_, _) => { if (PickAudio() is { } f) _c.TranscribeFile(f); };
        var para = Btn("… mit Absätzen");
        para.Click += (_, _) => { if (PickAudio() is { } f) _c.TranscribeFile(f, paragraphs: true); };
        var files = new StackPanel { Orientation = Orientation.Horizontal };
        files.Children.Add(file); files.Children.Add(para);
        return Page(H1("Meetings"), open,
            Row("Zusammenfassung", Check("Mit Entscheidungen und To-dos", _s.MeetingSummary, v => _s.MeetingSummary = v)),
            Note("Im Raum (Mikrofon) oder online (Mikrofon + Ton vom PC). Transkript nach Personen (mit ElevenLabs), Namen änderbar, Zusammenfassung, Live-Notizen (Beta), " +
                 "Export als Markdown oder Untertitel. Meetings liegen verschlüsselt auf dem PC und folgen der Aufbewahrungsdauer des Verlaufs."),
            H2("Audiodateien"), files,
            Note("Sprachmemos, Sprachnachrichten, Aufnahmen (mp3, m4a, wav, wma, aac …). Der Text landet in der Zwischenablage und im Verlauf. Als Meeting auswerten: im Meeting-Fenster."));
    }

    string? PickAudio()
    {
        var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Audio|*.mp3;*.m4a;*.wav;*.wma;*.aac;*.ogg;*.opus;*.flac;*.mp4|Alle Dateien|*.*" };
        return dlg.ShowDialog(this) == true ? dlg.FileName : null;
    }

    UIElement Assistants()
    {
        var exe = System.IO.Path.Combine(AppContext.BaseDirectory, "bolttype-mcp.exe");
        var p = Page(H1("KI-Assistenten"),
            Row("MCP-Server", new TextBlock { Text = _mcpStatus() }),
            Row("Werkzeug", new TextBlock { Text = "ask_user_dictation" }),
            Note("KI-Assistenten stellen dir Fragen, du antwortest per Sprache. Die Karte erscheint neben der Kugel – sprechen, Enter drücken (oder Esc zum Überspringen)."),
            Row("Fragen vorlesen", Check("Neue Fragen automatisch vorlesen (Windows-Stimme)", _s.SpeakQuestions, v => _s.SpeakQuestions = v)));
        var test = Btn("Testfrage stellen");
        test.Margin = new Thickness(0, 6, 0, 0);
        test.Click += async (_, _) => await _c.Ask(new[] { $"Testfrage: Wie klingt {Brand.Name} für dich?" }, null);
        p.Children.Add(test);
        foreach (var (id, title) in Core.Assistants.All)
        {
            var cmd = Core.Assistants.Snippet(id, exe);
            p.Children.Add(H2(id is "opencode" or "json" ? $"{title} (Konfiguration)" : $"{title} (einmalig im Terminal)"));
            var box = new TextBox { Text = cmd, IsReadOnly = true, FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 12, TextWrapping = TextWrapping.Wrap, Padding = new Thickness(6) };
            var copy = Btn("Kopieren");
            copy.Margin = new Thickness(0, 6, 0, 0);
            copy.Click += (_, _) => { TextInserter.SetClipboard(cmd, false); copy.Content = "Kopiert ✓"; };
            p.Children.Add(box); p.Children.Add(copy);
        }
        p.Children.Add(Note("OpenCode: in opencode.json einfügen. Andere Programme: den JSON-Eintrag in deren MCP-Konfiguration übernehmen."));
        return p;
    }

    System.Media.SoundPlayer? _player;

    UIElement HistoryPage()
    {
        var p = Page(H1("Verlauf"),
            Row("Aufbewahren", Choice(Enum.GetValues<HistoryRetention>(), r => r.Title(), _s.Retention, v => { _s.Retention = v; _c.PurgeHistory(); })),
            Row("Aufnahmen", Check("Aufnahmen behalten (zum Anhören und Neuversuch)", _s.KeepAudio, v => _s.KeepAudio = v)),
            Note("Verschlüsselt auf diesem PC (nur dein Windows-Konto kann es lesen). Fehlgeschlagene Aufnahmen bleiben drin und werden im Hintergrund erneut versucht."));
        if (_c.History.Count == 0) p.Children.Add(Note("Noch keine Einträge."));
        foreach (var item in _c.History.Take(200))
        {
            var it = item;
            var row = new Grid { Margin = new Thickness(0, 6, 0, 6) };
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var failed = it.Status == HistoryStatus.Failed;
            var text = new TextBox
            {
                Text = failed ? "⚠ " + (it.Error ?? "Fehlgeschlagen") : it.Text, IsReadOnly = true, BorderThickness = new Thickness(0), TextWrapping = TextWrapping.Wrap,
                Background = Brushes.Transparent, Foreground = failed ? Brushes.DarkOrange : Brushes.Black,
            };
            var meta = $"{it.Date:g}" + (_s.Mode(it.ModeId) is { } m ? $" · {m.Name}" : "") + (it.Source == HistorySource.Question ? " · Antwort" : it.Source == HistorySource.File ? " · Datei" : "");
            row.Children.Add(new StackPanel { Children = { text, Note(meta) } });
            var buttons = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Top };
            if (it.HasAudio)
            {
                var play = new Button { Content = "▶", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0), ToolTip = "Anhören" };
                play.Click += (_, _) =>
                {
                    _player?.Stop();
                    if (_c.HistoryAudio(it.Id) is { } wav) { _player = new System.Media.SoundPlayer(new System.IO.MemoryStream(wav)); _player.Play(); }
                };
                buttons.Children.Add(play);
            }
            if (failed && it.HasAudio)
            {
                var retry = new Button { Content = "Erneut versuchen", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0) };
                retry.Click += async (_, _) => { retry.IsEnabled = false; await _c.Retry(it.Id); };
                buttons.Children.Add(retry);
            }
            if (!failed)
            {
                var copy = new Button { Content = "Kopieren", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0) };
                copy.Click += (_, _) => TextInserter.SetClipboard(it.Text, false);
                buttons.Children.Add(copy);
                if (it.Raw != null)
                {
                    var raw = new Button { Content = "Roh", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0), ToolTip = "Unbearbeiteten Text kopieren" };
                    raw.Click += (_, _) => TextInserter.SetClipboard(it.Raw, false);
                    buttons.Children.Add(raw);
                }
            }
            var del = new Button { Content = "✕", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0), ToolTip = "Löschen" };
            del.Click += (_, _) => _c.DeleteHistory(it.Id);
            buttons.Children.Add(del);
            Grid.SetColumn(buttons, 1);
            row.Children.Add(buttons);
            p.Children.Add(row);
        }
        if (_c.History.Count > 0)
        {
            var clear = Btn("Verlauf leeren");
            clear.Margin = new Thickness(0, 12, 0, 0);
            clear.Click += (_, _) =>
            {
                if (MessageBox.Show(this, "Den ganzen Verlauf mit allen Aufnahmen endgültig löschen?", Brand.Name, MessageBoxButton.YesNo) == MessageBoxResult.Yes) _c.ClearHistory();
            };
            p.Children.Add(clear);
        }
        return p;
    }

    UIElement Info() => Page(H1(Brand.Name),
        Note($"Version {Brand.Version}"),
        Note("Diktieren mit kleiner Kugel. Deine Stimme geht nur an den Anbieter, den du auswählst, mit deinem eigenen API-Key – oder bleibt mit der Erkennung auf dem Gerät ganz auf dem PC. " +
             "Keine Telemetrie. Verlauf und Meetings liegen verschlüsselt auf dem PC, nur so lange wie eingestellt."),
        Note($"Einstellungen: {Paths.SettingsFile}"),
        Note("Lizenz: kostenlos nutzbar, Veränderungen nur mit ausdrücklicher schriftlicher Erlaubnis (siehe LICENSE.txt)."));
}
