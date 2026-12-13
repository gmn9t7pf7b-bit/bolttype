using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using BoltType.Core;

namespace BoltType;

/// <summary>Meetings: in the room (microphone) or online (microphone + what Windows plays), transcript by person,
/// summary with decisions and to-dos, live notes (beta). Stored encrypted, same retention as the history.</summary>
internal sealed class MeetingController
{
    public static MeetingController? Shared { get; private set; }

    public enum State { Idle, Recording, Processing, Failed }

    public State Phase { get; private set; } = State.Idle;
    public string Status { get; private set; } = "";
    public MeetingKind Kind { get; private set; }
    public DateTime? Started { get; private set; }
    public float MicLevel { get; private set; }
    public float SystemLevel { get; private set; }
    public string LiveNotes { get; private set; } = "";
    public bool LiveNotesEnabled { get; set; }
    public List<Meeting> Meetings => _store.Items;
    public event Action? Changed;

    readonly AppSettings _s;
    readonly Dispatcher _ui;
    readonly MeetingStore _store = new(DpapiProtector.Vault("Meetings"));
    readonly AudioRecorder _mic = new() { MaxBytes = 16000L * 2 * 3600 * 4 };
    SystemAudioRecorder? _system;
    CancellationTokenSource? _live;

    public MeetingController(AppSettings s, Dispatcher ui)
    {
        _s = s; _ui = ui;
        _mic.Level += l => _ui.BeginInvoke(() => { MicLevel = l; Changed?.Invoke(); });
        Shared = this;
        Purge();
    }

    public void Purge()
    {
        if (Phase is State.Recording or State.Processing) return;
        _store.Purge(_s.Retention.Span());
        Changed?.Invoke();
    }

    void Set(State p, string status = "") { Phase = p; Status = status; Changed?.Invoke(); }

    public void Start(MeetingKind kind)
    {
        if (Phase is State.Recording or State.Processing) return;
        if (!SecretStore.Has(_s.Provider)) { Set(State.Failed, $"API-Key für {_s.Provider.Title()} fehlt (Einstellungen → Erkennung)."); return; }
        Kind = kind;
        LiveNotes = "";
        try
        {
            _mic.Start();
            if (kind == MeetingKind.Online)
            {
                var sys = new SystemAudioRecorder();
                sys.Level += l => _ui.BeginInvoke(() => { SystemLevel = l; Changed?.Invoke(); });
                sys.Start();
                _system = sys;
            }
        }
        catch (Exception e)
        {
            _mic.Cancel();
            _system?.Dispose(); _system = null;
            Set(State.Failed, e is InvalidOperationException ? e.Message : "Aufnahme konnte nicht starten.");
            return;
        }
        Started = DateTime.Now;
        Set(State.Recording);
        if (LiveNotesEnabled) StartLiveNotes();
    }

    public void Cancel()
    {
        _live?.Cancel();
        _mic.Cancel();
        _system?.Stop(); _system = null;
        Started = null;
        Set(State.Idle);
    }

    public async Task Stop()
    {
        if (Phase != State.Recording) return;
        _live?.Cancel();
        var mic = _mic.Stop();
        var sys = _system?.Stop();
        _system = null;
        var start = Started ?? DateTime.Now;
        Started = null;
        var m = new Meeting
        {
            Title = "Meeting " + start.ToString("d. MMMM, HH:mm", CultureInfo.GetCultureInfo("de-DE")),
            Date = start, Duration = (DateTime.Now - start).TotalSeconds, Kind = Kind,
            LiveNotes = LiveNotes.Length > 0 ? LiveNotes : null, HasAudio = true,
        };
        // The recording stays (encrypted) until the transcript is done – a failure can be retried.
        _store.SaveAudio(m.Id, mic?.Wav, sys is { Length: > 0 } ? Wav.FromPcm16(sys) : null);
        _store.Save(m);
        Changed?.Invoke();
        await Process(m.Id);
    }

    public async Task Process(Guid id)
    {
        var m = _store.Items.FirstOrDefault(x => x.Id == id);
        if (m == null) return;
        var (mic, sys) = _store.Audio(id);
        Set(State.Processing, "Transkript wird erstellt …");
        try
        {
            m.Segments = await Transcribe(mic, sys, m.Kind);
            m.NameSpeakers();
            m.Status = HistoryStatus.Done;
            m.Error = null;
            if (_s.MeetingSummary && m.Segments.Count > 0)
            {
                Set(State.Processing, "Zusammenfassung wird geschrieben …");
                try { m.Summary = await MeetingAI.SummarizeAsync(m, PostConfig()); } catch (Exception) { }
            }
            _store.DropAudio(id);
            m.HasAudio = false;
            _store.Save(m);
            Set(State.Idle);
        }
        catch (Exception e)
        {
            m.Status = HistoryStatus.Failed;
            m.Error = e is TranscriptionException ? e.Message : "Transkript fehlgeschlagen.";
            _store.Save(m);
            Set(State.Failed, m.Error + " Die Aufnahme bleibt verschlüsselt gespeichert – „Erneut versuchen“.");
        }
    }

    TranscriptionConfig Config() => new(_s.Provider, _s.BaseUrl,
        _s.Provider.BatchModels().Contains(_s.Model) ? _s.Model : _s.Provider.FallbackBatchModel(),
        _s.Language, _s.Vocabulary, SecretStore.Get(_s.Provider.KeyAccount()) ?? "");

    PostConfig PostConfig()
    {
        var p = _s.PostProvider;
        return new PostConfig(p, p.OpenAIBase(_s.CustomBaseUrl), _s.PostModel, "", _s.Vocabulary, SecretStore.Get(p.KeyAccount()) ?? "");
    }

    async Task<List<MeetingSegment>> Transcribe(byte[]? mic, byte[]? sys, MeetingKind kind)
    {
        var cfg = Config();
        var rules = _s.TextRules;
        List<MeetingSegment> Fix(IEnumerable<MeetingSegment> segs) =>
            segs.Select(x => { x.Text = TextRules.Apply(x.Text, rules); return x; }).Where(x => x.Text.Length > 0).ToList();
        static byte[] Pcm(byte[] wav) => wav.AsSpan(44).ToArray();
        if (cfg.Provider != Provider.ElevenLabs)
        {
            // Without ElevenLabs: no speaker separation, one block per track.
            var list = new List<MeetingSegment>();
            if (mic is { Length: > 44 }) list.Add(new MeetingSegment { Speaker = 0, Text = await MeetingTranscriber.LongAsync(Pcm(mic), cfg) });
            if (sys is { Length: > 44 }) list.Add(new MeetingSegment { Speaker = 1, Text = await MeetingTranscriber.LongAsync(Pcm(sys), cfg) });
            return Fix(list);
        }
        static Task<List<Word>> Words(byte[]? wav, TranscriptionConfig c, bool speakers) =>
            wav is { Length: > 44 + 32000 } ? MeetingTranscriber.DiarizedAsync(wav, c, speakers) : Task.FromResult(new List<Word>());
        if (kind == MeetingKind.Online)
        {
            var mw = Words(mic, cfg, false);
            var sw = Words(sys, cfg, true);
            await Task.WhenAll(mw, sw);
            return Fix(MeetingTranscriber.Merge(kind, mw.Result, sw.Result));
        }
        return Fix(MeetingTranscriber.Merge(kind, await Words(mic, cfg, true), new List<Word>()));
    }

    public async Task Resummarize(Guid id)
    {
        var m = _store.Items.FirstOrDefault(x => x.Id == id);
        if (m == null) return;
        Set(State.Processing, "Zusammenfassung wird geschrieben …");
        try { m.Summary = await MeetingAI.SummarizeAsync(m, PostConfig()); _store.Save(m); Set(State.Idle); }
        catch (Exception e) { Set(State.Failed, e is TranscriptionException ? e.Message : "Zusammenfassung fehlgeschlagen."); }
    }

    /// <summary>Live notes (beta): every 3 minutes the new audio is transcribed and the notes are updated.</summary>
    void StartLiveNotes()
    {
        _live?.Cancel();
        var cts = _live = new CancellationTokenSource();
        _ = Task.Run(async () =>
        {
            int micOff = 0, sysOff = 0;
            while (!cts.IsCancellationRequested)
            {
                try { await Task.Delay(TimeSpan.FromMinutes(3), cts.Token); } catch (OperationCanceledException) { return; }
                var micPcm = _mic.Snapshot(micOff); micOff += micPcm.Length;
                var sysPcm = _system?.Snapshot(sysOff) ?? Array.Empty<byte>(); sysOff += sysPcm.Length;
                var cfg = Config();
                var part = "";
                try
                {
                    if (micPcm.Length > 96000) part += (Kind == MeetingKind.Online ? "Ich: " : "") + await MeetingTranscriber.LongAsync(micPcm, cfg, cts.Token) + "\n";
                    if (sysPcm.Length > 96000) part += "Andere: " + await MeetingTranscriber.LongAsync(sysPcm, cfg, cts.Token) + "\n";
                    if (part.Length == 0) continue;
                    var notes = await MeetingAI.ChatAsync(MeetingAI.LiveNotesPrompt, $"Bisherige Notizen:\n{LiveNotes}\n\nNeues Transkript:\n{part}", PostConfig(), TimeSpan.FromSeconds(60), cts.Token);
                    await _ui.InvokeAsync(() => { LiveNotes = notes; Changed?.Invoke(); });
                }
                catch (Exception) { }
            }
        });
    }

    public void Update(Meeting m) { _store.Save(m); Changed?.Invoke(); }
    public void Delete(Guid id) { _store.Delete(id); Changed?.Invoke(); }

    /// <summary>An audio file as meeting: transcript by person + summary.</summary>
    public async Task ImportFile(string path)
    {
        if (Phase is State.Recording or State.Processing) return;
        Set(State.Processing, "Datei wird gelesen …");
        try
        {
            var pcm = await AudioFile.Pcm16kAsync(path);
            var m = new Meeting { Title = System.IO.Path.GetFileNameWithoutExtension(path), Duration = pcm.Length / 32000.0, Kind = MeetingKind.File, HasAudio = true };
            _store.SaveAudio(m.Id, Wav.FromPcm16(pcm), null);
            _store.Save(m);
            await Process(m.Id);
        }
        catch (Exception e) { Set(State.Failed, e is InvalidOperationException ? e.Message : "Datei konnte nicht gelesen werden."); }
    }

    public void DismissError() { if (Phase == State.Failed) Set(State.Idle); }
}

/// <summary>The meeting window: list on the left, start page or meeting on the right.</summary>
internal sealed class MeetingWindow : Window
{
    readonly MeetingController _m;
    readonly AppSettings _s;
    readonly Action _save;
    readonly ListBox _list = new() { Width = 230, BorderThickness = new Thickness(0), Background = new SolidColorBrush(Color.FromRgb(0xF3, 0xF3, 0xF5)) };
    readonly ContentControl _page = new();
    readonly TextBlock _status = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(12, 8, 12, 8) };
    readonly DispatcherTimer _tick;
    Guid? _selected;
    TextBlock? _clock;
    ProgressBar? _micBar, _sysBar;

    public MeetingWindow(MeetingController m, AppSettings s, Action save)
    {
        _m = m; _s = s; _save = save;
        Title = $"{Brand.Name} – Meetings";
        Width = 960; Height = 660; MinWidth = 760; MinHeight = 500;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = Theme.Ui; FontSize = 13.5;
        AllowDrop = true;
        Drop += async (_, e) =>
        {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] { Length: > 0 } files) await _m.ImportFile(files[0]);
        };
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.RowDefinitions.Add(new RowDefinition());
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.Children.Add(_list);
        Grid.SetRowSpan(_list, 2);
        var scroll = new ScrollViewer { Content = _page, Padding = new Thickness(26, 20, 26, 20), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        Grid.SetColumn(scroll, 1);
        grid.Children.Add(scroll);
        Grid.SetColumn(_status, 1); Grid.SetRow(_status, 1);
        grid.Children.Add(_status);
        Content = grid;
        _list.SelectionChanged += (_, _) =>
        {
            if (_refreshing) return;
            _selected = (_list.SelectedItem as ListBoxItem)?.Tag as Guid?;
            ShowPage();
        };
        _m.Changed += OnChanged;
        Closed += (_, _) => { _m.Changed -= OnChanged; _tick?.Stop(); };
        _tick = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Normal, (_, _) => UpdateLive(), Dispatcher);
        _tick.Start();
        RefreshList();
        ShowPage();
    }

    MeetingController.State _lastPhase;
    bool _refreshing;
    int _lastCount = -1;

    void OnChanged()
    {
        if (_m.Phase != _lastPhase || _m.Meetings.Count != _lastCount)
        {
            if (_m.Phase == MeetingController.State.Idle && _lastPhase == MeetingController.State.Processing) _selected = _m.Meetings.FirstOrDefault()?.Id;
            _lastPhase = _m.Phase;
            RefreshList();
            ShowPage();
        }
        _status.Text = _m.Phase is MeetingController.State.Processing or MeetingController.State.Failed ? _m.Status : "";
        _status.Foreground = _m.Phase == MeetingController.State.Failed ? Brushes.DarkOrange : Brushes.Gray;
        UpdateLive();
    }

    void RefreshList()
    {
        _lastCount = _m.Meetings.Count;
        _refreshing = true;
        _list.Items.Clear();
        _list.Items.Add(new ListBoxItem { Content = "＋  Neues Meeting", Padding = new Thickness(12, 10, 12, 10), FontWeight = FontWeights.SemiBold, Tag = null });
        foreach (var m in _m.Meetings)
        {
            var item = new ListBoxItem
            {
                Padding = new Thickness(12, 6, 12, 6), Tag = m.Id,
                Content = new StackPanel { Children = { new TextBlock { Text = m.Title, TextTrimming = TextTrimming.CharacterEllipsis }, new TextBlock { Text = m.Date.ToString("g"), Foreground = Brushes.Gray, FontSize = 11.5 } } },
            };
            var menu = new ContextMenu();
            var del = new MenuItem { Header = "Löschen" };
            var id = m.Id;
            del.Click += (_, _) => { if (MessageBox.Show(this, "Meeting endgültig löschen?", Brand.Name, MessageBoxButton.YesNo) == MessageBoxResult.Yes) { _m.Delete(id); _selected = null; } };
            menu.Items.Add(del);
            item.ContextMenu = menu;
            _list.Items.Add(item);
            if (m.Id == _selected) item.IsSelected = true;
        }
        if (_selected == null) ((ListBoxItem)_list.Items[0]).IsSelected = true;
        _refreshing = false;
    }

    void ShowPage()
    {
        var meeting = _selected is Guid g ? _m.Meetings.FirstOrDefault(x => x.Id == g) : null;
        _page.Content = _m.Phase == MeetingController.State.Recording ? Recording() : meeting != null ? Detail(meeting) : StartPage();
    }

    static TextBlock H1(string t) => new() { Text = t, FontSize = 24, FontWeight = FontWeights.Bold, Margin = new Thickness(0, 0, 0, 16) };
    static TextBlock Note(string t) => new() { Text = t, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, FontSize = 12.5, Margin = new Thickness(0, 6, 0, 0) };
    static Button Btn(string t, bool primary = false) => new()
    {
        Content = t, Padding = new Thickness(14, 6, 14, 6), Margin = new Thickness(0, 0, 8, 0),
        Background = primary ? new SolidColorBrush(Color.FromRgb(0x25, 0x63, 0xEB)) : null, Foreground = primary ? Brushes.White : null,
    };

    UIElement StartPage()
    {
        var p = new StackPanel { MaxWidth = 640, HorizontalAlignment = HorizontalAlignment.Left };
        p.Children.Add(H1("Neues Meeting"));
        var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 14) };
        Button Big(string title, string sub, MeetingKind kind)
        {
            var b = new Button { Width = 230, Height = 110, Margin = new Thickness(0, 0, 14, 0), Padding = new Thickness(12) };
            b.Content = new StackPanel { Children = { new TextBlock { Text = title, FontSize = 17, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center }, new TextBlock { Text = sub, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, Margin = new Thickness(0, 6, 0, 0) } } };
            b.Click += (_, _) => _m.Start(kind);
            b.IsEnabled = _m.Phase != MeetingController.State.Processing;
            return b;
        }
        row.Children.Add(Big("Im Raum", "Mikrofon nimmt alle im Raum auf", MeetingKind.Room));
        row.Children.Add(Big("Online", "Mikrofon + Ton vom PC (Teams, Zoom, Meet)", MeetingKind.Online));
        p.Children.Add(row);
        var sum = new CheckBox { Content = "Zusammenfassung mit Entscheidungen und To-dos", IsChecked = _s.MeetingSummary, Margin = new Thickness(0, 4, 0, 4) };
        sum.Click += (_, _) => { _s.MeetingSummary = sum.IsChecked == true; _save(); };
        var live = new CheckBox { Content = "Live-Notizen während des Meetings (Beta)", IsChecked = _m.LiveNotesEnabled, Margin = new Thickness(0, 4, 0, 4) };
        live.Click += (_, _) => _m.LiveNotesEnabled = live.IsChecked == true;
        p.Children.Add(sum); p.Children.Add(live);
        var file = Btn("Audiodatei als Meeting auswerten …");
        file.HorizontalAlignment = HorizontalAlignment.Left;
        file.Margin = new Thickness(0, 12, 0, 0);
        file.Click += async (_, _) =>
        {
            var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Audio|*.mp3;*.m4a;*.wav;*.wma;*.aac;*.ogg;*.opus;*.flac;*.mp4|Alle Dateien|*.*" };
            if (dlg.ShowDialog(this) == true) await _m.ImportFile(dlg.FileName);
        };
        p.Children.Add(file);
        p.Children.Add(Note("✋ Bitte frag alle Beteiligten, bevor du aufnimmst."));
        p.Children.Add(Note(_s.Provider == Provider.ElevenLabs
            ? "Personen werden per ElevenLabs an der Stimme unterschieden. Die Aufnahme bleibt bis zum fertigen Transkript verschlüsselt auf dem PC und wird dann gelöscht. Dateien lassen sich auch ins Fenster ziehen."
            : $"Personen-Trennung gibt es mit ElevenLabs als Anbieter (Einstellungen → Erkennung). Mit {_s.Provider.Title()} entsteht ein Transkript ohne Personen."));
        return p;
    }

    UIElement Recording()
    {
        var p = new StackPanel { MaxWidth = 600, HorizontalAlignment = HorizontalAlignment.Left };
        p.Children.Add(H1(_m.Kind == MeetingKind.Online ? "Online-Meeting läuft" : "Meeting im Raum läuft"));
        _clock = new TextBlock { FontSize = 44, FontWeight = FontWeights.Light, Margin = new Thickness(0, 0, 0, 14) };
        p.Children.Add(_clock);
        _micBar = new ProgressBar { Maximum = 1, Height = 8, Width = 300, HorizontalAlignment = HorizontalAlignment.Left };
        p.Children.Add(new TextBlock { Text = "Mikrofon", Foreground = Brushes.Gray });
        p.Children.Add(_micBar);
        _sysBar = null;
        if (_m.Kind == MeetingKind.Online)
        {
            _sysBar = new ProgressBar { Maximum = 1, Height = 8, Width = 300, HorizontalAlignment = HorizontalAlignment.Left };
            p.Children.Add(new TextBlock { Text = "Ton vom PC", Foreground = Brushes.Gray, Margin = new Thickness(0, 8, 0, 0) });
            p.Children.Add(_sysBar);
        }
        if (_m.LiveNotesEnabled)
            p.Children.Add(new TextBox { Text = _m.LiveNotes.Length > 0 ? _m.LiveNotes : "Live-Notizen erscheinen alle paar Minuten …", IsReadOnly = true, TextWrapping = TextWrapping.Wrap, Height = 200, Margin = new Thickness(0, 16, 0, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Tag = "live" });
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 18, 0, 0) };
        var cancel = Btn("Abbrechen");
        cancel.Click += (_, _) => { if (MessageBox.Show(this, "Aufnahme verwerfen?", Brand.Name, MessageBoxButton.YesNo) == MessageBoxResult.Yes) _m.Cancel(); };
        var stop = Btn("Beenden und auswerten", primary: true);
        stop.Click += async (_, _) => await _m.Stop();
        buttons.Children.Add(cancel); buttons.Children.Add(stop);
        p.Children.Add(buttons);
        UpdateLive();
        return p;
    }

    void UpdateLive()
    {
        if (_m.Phase != MeetingController.State.Recording || _clock == null) return;
        var t = DateTime.Now - (_m.Started ?? DateTime.Now);
        _clock.Text = $"{(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}";
        if (_micBar != null) _micBar.Value = _m.MicLevel;
        if (_sysBar != null) _sysBar.Value = _m.SystemLevel;
        if (_page.Content is StackPanel sp && sp.Children.OfType<TextBox>().FirstOrDefault(x => (string?)x.Tag == "live") is { } box && _m.LiveNotes.Length > 0)
            box.Text = _m.LiveNotes;
    }

    static readonly Color[] Palette = { Color.FromRgb(0x25, 0x63, 0xEB), Color.FromRgb(0xEA, 0x58, 0x0C), Color.FromRgb(0x16, 0xA3, 0x4A), Color.FromRgb(0xDB, 0x27, 0x77), Color.FromRgb(0x93, 0x33, 0xEA), Color.FromRgb(0x0D, 0x94, 0x88) };

    UIElement Detail(Meeting m)
    {
        var p = new StackPanel { MaxWidth = 720, HorizontalAlignment = HorizontalAlignment.Left };
        var title = new TextBox { Text = m.Title, FontSize = 22, FontWeight = FontWeights.Bold, BorderThickness = new Thickness(0), Background = Brushes.Transparent };
        title.LostKeyboardFocus += (_, _) => { if (title.Text.Trim() is { Length: > 0 } t && t != m.Title) { m.Title = t; _m.Update(m); } };
        p.Children.Add(title);
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 6, 0, 12) };
        bar.Children.Add(new TextBlock { Text = $"{m.Date:g} · {Math.Round(m.Duration / 60)} Min.", Foreground = Brushes.Gray, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 16, 0) });
        var copy = Btn("Als Text kopieren");
        copy.Click += (_, _) => { TextInserter.SetClipboard(m.Markdown(), false); copy.Content = "Kopiert ✓"; };
        var md = Btn("Markdown speichern …");
        md.Click += (_, _) => Export(m, m.Markdown(), "md", "Markdown|*.md");
        var srt = Btn("Untertitel (.srt) …");
        srt.IsEnabled = m.Segments.Any(x => x.Start != null);
        srt.Click += (_, _) => Export(m, m.Srt(), "srt", "Untertitel|*.srt");
        bar.Children.Add(copy); bar.Children.Add(md); bar.Children.Add(srt);
        p.Children.Add(bar);

        if (m.Status == HistoryStatus.Failed)
        {
            var again = Btn("Erneut versuchen");
            again.IsEnabled = m.HasAudio;
            again.Click += async (_, _) => await _m.Process(m.Id);
            p.Children.Add(new Border
            {
                Background = new SolidColorBrush(Color.FromRgb(0xFF, 0xF4, 0xE5)), CornerRadius = new CornerRadius(8), Padding = new Thickness(12), Margin = new Thickness(0, 0, 0, 12),
                Child = new StackPanel { Children = { new TextBlock { Text = "⚠ " + (m.Error ?? "Fehlgeschlagen"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8) }, again } },
            });
        }

        if (m.Speakers.Count > 0)
        {
            p.Children.Add(new TextBlock { Text = "Personen", FontSize = 15, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 6) });
            for (var i = 0; i < m.Speakers.Count; i++)
            {
                var idx = i;
                var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 2, 0, 2) };
                row.Children.Add(new System.Windows.Shapes.Ellipse { Width = 10, Height = 10, Fill = new SolidColorBrush(Palette[i % Palette.Length]), Margin = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center });
                var name = new TextBox { Text = m.Speakers[i], Width = 220 };
                name.LostKeyboardFocus += (_, _) => { if (name.Text.Trim() is { Length: > 0 } n && n != m.Speakers[idx]) { m.Speakers[idx] = n; _m.Update(m); ShowPage(); } };
                row.Children.Add(name);
                p.Children.Add(row);
            }
        }

        if (!string.IsNullOrWhiteSpace(m.Summary))
        {
            var head = new DockPanel { Margin = new Thickness(0, 14, 0, 6) };
            var re = Btn("Neu schreiben");
            re.Click += async (_, _) => await _m.Resummarize(m.Id);
            DockPanel.SetDock(re, Dock.Right);
            head.Children.Add(re);
            head.Children.Add(new TextBlock { Text = "Zusammenfassung", FontSize = 15, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
            p.Children.Add(head);
            p.Children.Add(new Border
            {
                Background = new SolidColorBrush(Color.FromRgb(0xF5, 0xF5, 0xF7)), CornerRadius = new CornerRadius(10), Padding = new Thickness(14),
                Child = new TextBox { Text = m.Summary, IsReadOnly = true, BorderThickness = new Thickness(0), Background = Brushes.Transparent, TextWrapping = TextWrapping.Wrap },
            });
        }
        else if (m.Status == HistoryStatus.Done && m.Segments.Count > 0)
        {
            var write = Btn("Zusammenfassung schreiben");
            write.HorizontalAlignment = HorizontalAlignment.Left;
            write.Margin = new Thickness(0, 12, 0, 0);
            write.Click += async (_, _) => await _m.Resummarize(m.Id);
            p.Children.Add(write);
        }

        if (m.Segments.Count > 0)
        {
            p.Children.Add(new TextBlock { Text = "Transkript", FontSize = 15, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 18, 0, 6) });
            foreach (var seg in m.Segments)
            {
                var g = new Grid { Margin = new Thickness(0, 4, 0, 4) };
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(130) });
                g.ColumnDefinitions.Add(new ColumnDefinition());
                var who = new Button
                {
                    Content = m.SpeakerName(seg.Speaker), Foreground = new SolidColorBrush(Palette[Math.Max(0, seg.Speaker) % Palette.Length]),
                    FontWeight = FontWeights.SemiBold, Background = Brushes.Transparent, BorderThickness = new Thickness(0), HorizontalAlignment = HorizontalAlignment.Left,
                    VerticalAlignment = VerticalAlignment.Top, ToolTip = "Diesen Teil einer anderen Person zuordnen", Cursor = System.Windows.Input.Cursors.Hand,
                };
                var menu = new ContextMenu();
                for (var i = 0; i < m.Speakers.Count; i++)
                {
                    var idx = i; var segment = seg;
                    var mi = new MenuItem { Header = m.Speakers[i] };
                    mi.Click += (_, _) => { segment.Speaker = idx; _m.Update(m); ShowPage(); };
                    menu.Items.Add(mi);
                }
                who.ContextMenu = menu;
                who.Click += (_, _) => { menu.PlacementTarget = who; menu.IsOpen = true; };
                g.Children.Add(who);
                var text = new TextBox { Text = seg.Text, IsReadOnly = true, BorderThickness = new Thickness(0), Background = Brushes.Transparent, TextWrapping = TextWrapping.Wrap };
                Grid.SetColumn(text, 1);
                g.Children.Add(text);
                p.Children.Add(g);
            }
        }
        return p;
    }

    void Export(Meeting m, string text, string ext, string filter)
    {
        var name = string.Concat(m.Title.Split(System.IO.Path.GetInvalidFileNameChars()));
        var dlg = new Microsoft.Win32.SaveFileDialog { FileName = name + "." + ext, Filter = filter };
        if (dlg.ShowDialog(this) == true) System.IO.File.WriteAllText(dlg.FileName, text);
    }
}
