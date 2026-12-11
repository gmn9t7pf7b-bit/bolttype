using System;
using System.Diagnostics;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Riffex.Core;

namespace Riffex;

/// <summary>Settings with a sidebar like the Mac app (Allgemein, Erkennung, Nachbearbeitung, Tastenkürzel, Claude, Verlauf, Info).</summary>
internal sealed class SettingsWindow : Window
{
    readonly AppSettings _s;
    readonly DictationController _c;
    readonly Action _changed;
    readonly Func<string> _mcpStatus;
    readonly ListBox _nav = new() { BorderThickness = new Thickness(0), Background = Brushes.Transparent, Width = 190, Padding = new Thickness(6) };
    readonly ContentControl _page = new();
    static readonly string[] Pages = { "Allgemein", "Erkennung", "Nachbearbeitung", "Tastenkürzel", "Claude", "Verlauf", "Info" };

    public SettingsWindow(AppSettings s, DictationController c, Action changed, Func<string> mcpStatus, string startPage = "Allgemein")
    {
        _s = s; _c = c; _changed = changed; _mcpStatus = mcpStatus;
        Title = $"{Brand.Name} – Einstellungen";
        Width = 820; Height = 620; MinWidth = 700; MinHeight = 480;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = Theme.Ui;
        FontSize = 13.5;
        try { Icon = System.Windows.Media.Imaging.BitmapFrame.Create(new Uri("pack://application:,,,/Riffex.ico")); } catch (Exception) { }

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
    }

    public void Navigate(string page) => _nav.SelectedIndex = Math.Max(0, Array.IndexOf(Pages, page));

    void Save() { _s.Normalize(); _changed(); }

    void Show(string page) => _page.Content = page switch
    {
        "Erkennung" => Recognition(),
        "Nachbearbeitung" => Post(),
        "Tastenkürzel" => Shortcuts(),
        "Claude" => Claude(),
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

    // ---------- pages ----------

    UIElement General()
    {
        var mcp = new TextBlock { Text = _mcpStatus() };
        return Page(H1("Allgemein"),
            Row("Beim Anmelden starten", Check("", Autostart.IsEnabled, on => Autostart.Set(on))),
            Row("Töne", Check("", _s.Sounds, v => _s.Sounds = v)),
            Row("Zwischenablage", Check("Nach dem Einfügen wiederherstellen", _s.RestoreClipboard, v => _s.RestoreClipboard = v)),
            Row("Sprache", Choice(new[] { "de", "en", "" }, l => l switch { "de" => "Deutsch", "en" => "Englisch", _ => "Automatisch" }, _s.Language, v => _s.Language = v)),
            H2("Kugel"),
            Row("Größe", SliderBox(26, 72, _s.OrbSize, v => _s.OrbSize = v)),
            Row("Deckkraft in Ruhe", SliderBox(0.2, 1, _s.IdleOpacity, v => _s.IdleOpacity = v)),
            Row("Anzeigen", Choice(new[] { OrbVisibility.Always, OrbVisibility.Active }, v => v == OrbVisibility.Always ? "Immer sichtbar" : "Nur beim Diktieren", _s.OrbVisibility, v => _s.OrbVisibility = v)),
            Note("Die Kugel mit der Maus verschieben. Mausrad darüber ändert die Größe, Rechtsklick öffnet das Menü."),
            H2("Status"),
            Row("MCP-Server", mcp),
            Note("Mikrofon: Windows-Einstellungen → Datenschutz und Sicherheit → Mikrofon → „Desktop-Apps den Zugriff erlauben“."));
    }

    UIElement Recognition()
    {
        var p = Page(H1("Erkennung"));
        p.Children.Add(Row("Art", Choice(new[] { SttMode.Live, SttMode.Batch }, m => m == SttMode.Live ? "Live (Echtzeit)" : "Normal (nach dem Sprechen)", _s.SttMode,
            v => { _s.SttMode = v; _s.Normalize(); Show("Erkennung"); })));
        var providers = _s.SttMode == SttMode.Live ? ProviderInfo.All.Where(x => x.SupportsLive()).ToArray() : ProviderInfo.All;
        p.Children.Add(Row("Anbieter", Choice(providers, x => x.Title(), _s.Provider, v => { _s.Provider = v; _s.Normalize(); Save(); Show("Erkennung"); })));
        p.Children.Add(Row("Modell", ModelBox(_s.SttModels, _s.Model, v => _s.Model = v)));
        if (_s.Provider == Provider.Custom)
            p.Children.Add(Row("Endpunkt (https)", Text(_s.CustomBaseUrl, v => _s.CustomBaseUrl = v.Trim())));
        p.Children.Add(Note(_s.SttMode == SttMode.Live
            ? "Live: Der Ton wird schon beim Sprechen übertragen, der Text ist direkt nach dem Loslassen da. Klappt Live nicht, wird die Aufnahme automatisch als Datei geschickt."
            : "Normal: Die Aufnahme wird nach dem Sprechen hochgeladen."));
        p.Children.Add(KeySection(_s.Provider));
        p.Children.Add(H2("Eigene Wörter"));
        p.Children.Add(Text(_s.Vocabulary, v => _s.Vocabulary = v, multiline: true, height: 70));
        p.Children.Add(Note("Namen und Fachbegriffe, durch Komma getrennt – helfen Erkennung und Nachbearbeitung."));
        return p;
    }

    UIElement Post()
    {
        var p = Page(H1("Nachbearbeitung"),
            Check("Diktat mit einem Textmodell bereinigen (Satzzeichen, Füllwörter, Selbstkorrekturen)", _s.PostEnabled, v => _s.PostEnabled = v));
        var textProviders = ProviderInfo.All.Where(x => x.SupportsText()).ToArray();
        p.Children.Add(Row("Anbieter", Choice(textProviders, x => x.Title(), _s.PostProvider, v => { _s.PostProvider = v; _s.Normalize(); Save(); Show("Nachbearbeitung"); })));
        p.Children.Add(Row("Modell", ModelBox(_s.PostProvider.TextModels() ?? Array.Empty<string>(), _s.PostModel, v => _s.PostModel = v)));
        if (_s.PostProvider != _s.Provider) p.Children.Add(KeySection(_s.PostProvider));
        else p.Children.Add(Note($"Nutzt denselben {_s.PostProvider.Title()}-Key wie die Erkennung."));
        p.Children.Add(H2("Anweisung"));
        var prompt = Text(_s.PostPrompt, v => _s.PostPrompt = v, multiline: true, height: 220);
        p.Children.Add(prompt);
        var reset = new Button { Content = "Standard wiederherstellen", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 8, 0, 0), HorizontalAlignment = HorizontalAlignment.Left };
        reset.Click += (_, _) => { _s.PostPrompt = PostProcessor.DefaultPrompt; prompt.Text = _s.PostPrompt; Save(); };
        p.Children.Add(reset);
        p.Children.Add(Note("Schlägt die Nachbearbeitung fehl, wird der unbearbeitete Text eingefügt."));
        return p;
    }

    UIElement Shortcuts()
    {
        var record = new Button { Content = _s.ToggleHotkey?.Display ?? "Aus", MinWidth = 160, Padding = new Thickness(12, 4, 12, 4), HorizontalAlignment = HorizontalAlignment.Left };
        var off = new Button { Content = "Aus", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(8, 0, 0, 0) };
        var recording = false;
        record.Click += (_, _) => { recording = true; record.Content = "Tasten drücken …"; record.Focus(); };
        record.PreviewKeyDown += (_, e) =>
        {
            if (!recording) return;
            e.Handled = true;
            var key = e.Key == Key.System ? e.SystemKey : e.Key;
            if (key is Key.LeftCtrl or Key.RightCtrl or Key.LeftAlt or Key.RightAlt or Key.LeftShift or Key.RightShift or Key.LWin or Key.RWin) return;
            if (key == Key.Escape) { recording = false; record.Content = _s.ToggleHotkey?.Display ?? "Aus"; return; }
            uint mods = 0; var name = "";
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) { mods |= 2; name += "Strg+"; }
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Alt)) { mods |= 1; name += "Alt+"; }
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Shift)) { mods |= 4; name += "Umschalt+"; }
            if (Keyboard.Modifiers.HasFlag(ModifierKeys.Windows)) { mods |= 8; name += "Win+"; }
            if (mods == 0 && key is not (>= Key.F1 and <= Key.F24)) { record.Content = "Bitte mit Strg/Alt/Win kombinieren"; return; }
            var vk = (uint)KeyInterop.VirtualKeyFromKey(key);
            _s.ToggleHotkey = new HotkeySpec(mods, vk, name + new KeyConverter().ConvertToString(key));
            recording = false;
            record.Content = _s.ToggleHotkey.Display;
            Save();
        };
        off.Click += (_, _) => { _s.ToggleHotkey = null; record.Content = "Aus"; Save(); };
        var toggleRow = new StackPanel { Orientation = Orientation.Horizontal };
        toggleRow.Children.Add(record); toggleRow.Children.Add(off);

        return Page(H1("Tastenkürzel"),
            Row("Halten zum Sprechen", Choice(new[] { "RightCtrl", "RightShift", "RightAlt", "None" },
                k => k switch { "RightCtrl" => "Rechte Strg-Taste", "RightShift" => "Rechte Umschalttaste", "RightAlt" => "Rechte Alt-Taste (AltGr)", _ => "Aus" },
                _s.HoldKey, v => _s.HoldKey = v)),
            Note("Taste gedrückt halten → sprechen → loslassen fügt ein. Kurzes Antippen oder Kürzel wie Strg+C lösen nichts aus. AltGr wird auf deutschen Tastaturen für @ und € gebraucht."),
            Row("Starten/Stoppen", toggleRow),
            Note("Einmal drücken = Start, nochmal = Stopp. Während so einer Aufnahme fügt auch Enter ein (Enter geht dann nicht an das Programm darunter). Esc bricht ab."));
    }

    UIElement Claude()
    {
        var exe = System.IO.Path.Combine(AppContext.BaseDirectory, "riffex-mcp.exe");
        var cmd = $"claude mcp add --scope user {Brand.Id} -- \"{exe}\"";
        var box = new TextBox { Text = cmd, IsReadOnly = true, FontFamily = new FontFamily("Cascadia Mono, Consolas"), FontSize = 12, TextWrapping = TextWrapping.Wrap, Padding = new Thickness(6) };
        var copy = new Button { Content = "Befehl kopieren", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 8, 8, 0) };
        copy.Click += (_, _) => { TextInserter.SetClipboard(cmd, false); copy.Content = "Kopiert ✓"; };
        var test = new Button { Content = "Testfrage stellen", Padding = new Thickness(12, 4, 12, 4), Margin = new Thickness(0, 8, 0, 0) };
        test.Click += async (_, _) => await _c.Ask(new[] { $"Testfrage: Wie klingt {Brand.Name} für dich?" }, null);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal };
        buttons.Children.Add(copy); buttons.Children.Add(test);
        return Page(H1("Claude"),
            Row("MCP-Server", new TextBlock { Text = _mcpStatus() }),
            Row("Werkzeug", new TextBlock { Text = "ask_user_dictation" }),
            Note("Claude Code stellt dir Fragen, du antwortest per Sprache. Die Karte erscheint neben der Kugel – sprechen, Enter drücken (oder Esc zum Überspringen)."),
            H2("In Claude Code eintragen (einmalig, im Terminal)"), box, buttons);
    }

    UIElement HistoryPage()
    {
        var p = Page(H1("Verlauf"));
        if (_c.History.Count == 0) p.Children.Add(Note("Noch keine Diktate. Der Verlauf bleibt nur im Arbeitsspeicher und verschwindet beim Beenden."));
        foreach (var item in _c.History)
        {
            var row = new Grid { Margin = new Thickness(0, 4, 0, 4) };
            row.ColumnDefinitions.Add(new ColumnDefinition());
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var text = new TextBox { Text = item.Text, IsReadOnly = true, BorderThickness = new Thickness(0), TextWrapping = TextWrapping.Wrap, Background = Brushes.Transparent };
            row.Children.Add(new StackPanel { Children = { text, Note(item.Date.ToString("HH:mm")) } });
            var copy = new Button { Content = "Kopieren", Padding = new Thickness(10, 2, 10, 2), VerticalAlignment = VerticalAlignment.Top };
            copy.Click += (_, _) => TextInserter.SetClipboard(item.Text, false);
            Grid.SetColumn(copy, 1);
            row.Children.Add(copy);
            p.Children.Add(row);
        }
        if (_c.History.Count > 0)
        {
            var clear = new Button { Content = "Verlauf leeren", Padding = new Thickness(12, 4, 12, 4), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 12, 0, 0) };
            clear.Click += (_, _) => { _c.History.Clear(); Show("Verlauf"); };
            p.Children.Add(clear);
        }
        return p;
    }

    UIElement Info() => Page(H1(Brand.Name),
        Note($"Version {Brand.Version}"),
        Note("Diktieren mit kleiner Kugel. Deine Stimme geht nur an den Anbieter, den du auswählst, mit deinem eigenen API-Key. " +
             "Keine Telemetrie, keine Audiodateien auf der Festplatte, der Verlauf bleibt nur im Arbeitsspeicher."),
        Note($"Einstellungen: {Paths.SettingsFile}"),
        Note("Lizenz: MIT"));
}
