using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using BoltType.Core;

namespace BoltType;

internal enum PhaseKind { Idle, Recording, Transcribing, Inserted, Clipboard, Error }

internal sealed record Phase(PhaseKind Kind, string Message = "")
{
    public static readonly Phase Idle = new(PhaseKind.Idle);
    public static Phase Error(string m) => new(PhaseKind.Error, m);
}

internal enum QStatus { Listening, Transcribing, Paused }

internal sealed class QuestionSession
{
    public required Guid Id { get; init; }
    public required string[] Questions { get; init; }
    public int Index { get; set; }
    public List<string?> Answers { get; } = new();
    public QStatus Status { get; set; } = QStatus.Listening;
    public string Typed { get; set; } = "";
    public string? Hint { get; set; }
    public string Current => Questions[Index];
}

/// <summary>
/// The state machine behind the orb: hold-to-talk, toggle, and questions from Claude (MCP).
/// Lives on the UI thread (port of the Mac DictationController).
/// </summary>
internal sealed class DictationController
{
    enum Mode { Hold, Toggle, Question }

    public event Action? Changed;          // phase / level / live text / session
    public event Action? SessionChanged;

    public Phase Phase { get; private set; } = Phase.Idle;
    public float Level { get; private set; }
    public string LiveText { get; private set; } = "";
    public QuestionSession? Session { get; private set; }
    public IReadOnlyList<HistoryItem> History => _store.Items;
    public event Action? HistoryChanged;
    /// <summary>True while a toggle dictation records – Return then finishes and inserts.</summary>
    public bool ReturnFinishes => _mode == Mode.Toggle;

    readonly AppSettings _s;
    readonly Dispatcher _ui;
    readonly AudioRecorder _recorder = new();
    readonly HistoryStore _store = new(DpapiProtector.Vault("History"));
    readonly Dictionary<Guid, CancellationTokenSource> _retries = new();
    readonly OutputMuter _muter = new();
    readonly Speaker _speaker = new();
    readonly DispatcherTimer _purgeTimer;
    string? _activeModeId;
    int _spokenIndex = -1;
    LiveTranscriber? _live;
    Mode? _mode;
    bool _holdVisible;
    CancellationTokenSource? _holdCts, _resetCts;
    DateTime _lastSubmit = DateTime.MinValue;

    sealed record PendingAsk(Guid Id, string? Key, string[] Questions, TaskCompletionSource<string?[]> Tcs);
    readonly List<PendingAsk> _queue = new();
    PendingAsk? _current;

    /// <summary>Minimum loudness (≈ −46 dB) before audio is sent to the API – saves money on empty recordings.</summary>
    const float SilenceThreshold = 0.2f;

    public Action<bool>? ReturnCaptureChanged;

    public DictationController(AppSettings settings, Dispatcher ui)
    {
        _s = settings;
        _ui = ui;
        _recorder.Level += l => _ui.BeginInvoke(() => Ingest(l));
        PurgeHistory();
        _purgeTimer = new DispatcherTimer(TimeSpan.FromMinutes(10), DispatcherPriority.Background, (_, _) => PurgeHistory(), ui);
        _purgeTimer.Start();
        foreach (var f in _store.Items.Where(i => i.Status == HistoryStatus.Failed && i.HasAudio)) ScheduleRetry(f);
    }

    DictationMode ActiveMode => _s.Mode(_activeModeId) ?? _s.DefaultMode;

    public bool IsBusy => _mode != null || Phase.Kind == PhaseKind.Transcribing;

    void SetMode(Mode? m)
    {
        var before = ReturnFinishes;
        _mode = m;
        if (before != ReturnFinishes) ReturnCaptureChanged?.Invoke(ReturnFinishes);
    }

    // ---------------- hotkey entry points ----------------

    public void HoldDown()
    {
        if (_mode != null || Phase.Kind == PhaseKind.Transcribing || Session != null) return;
        _activeModeId = null;
        if (!BeginRecording(Mode.Hold)) return;
        _holdVisible = false;
        _holdCts?.Cancel();
        var cts = _holdCts = new CancellationTokenSource();
        _ = Task.Delay(200, cts.Token).ContinueWith(t =>
        {
            if (t.IsCanceled || _mode != Mode.Hold) return;
            _holdVisible = true;
            SetPhase(new Phase(PhaseKind.Recording));
            PlayStart();
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    public void HoldUp()
    {
        if (_mode != Mode.Hold) return;
        _holdCts?.Cancel();
        if (_holdVisible) FinishDictation(); else CancelRecording();
    }

    public void HoldInterrupted()
    {
        // Another key while holding = keyboard shortcut, not dictation.
        if (_mode != Mode.Hold || _holdVisible) return;
        _holdCts?.Cancel();
        CancelRecording();
    }

    /// <summary>Main shortcut (default mode) or a mode's own shortcut. Pressed while the hold key is down,
    /// the hold recording becomes a toggle recording in that mode (e.g. hold key + mode shortcut).</summary>
    public void Toggle() => Toggle(null);

    public void Toggle(string? modeId)
    {
        if (Session != null) { SubmitQuestion(); return; }
        if (_mode == Mode.Hold && modeId != null)
        {
            _holdCts?.Cancel();
            _activeModeId = modeId;
            SetMode(Mode.Toggle);
            if (!_holdVisible) { _holdVisible = true; SetPhase(new Phase(PhaseKind.Recording)); PlayStart(); }
            return;
        }
        if (_mode == Mode.Toggle || (_mode == Mode.Hold && _holdVisible)) { FinishDictation(); return; }
        if (_mode != null || Phase.Kind == PhaseKind.Transcribing) return;
        _activeModeId = modeId;
        if (BeginRecording(Mode.Toggle)) { SetPhase(new Phase(PhaseKind.Recording)); PlayStart(); }
    }

    /// <summary>Enter during a shortcut dictation: finish, insert – and pass the Enter on to the app (e.g. send).</summary>
    public void ReturnPressed()
    {
        if (_mode == Mode.Toggle) FinishDictation(pressReturn: true);
    }

    public void Escape()
    {
        if (Session != null) { SkipQuestion(); return; }
        if (_mode is Mode.Toggle or Mode.Hold) { _holdCts?.Cancel(); CancelRecording(); }
    }

    // ---------------- recording ----------------

    bool BeginRecording(Mode m)
    {
        if (!SecretStore.Has(_s.Provider) || (_s.Provider == Provider.Local && !LocalRecognizer.IsInstalled))
        {
            if (_s.Provider == Provider.Local) { Flash(Phase.Error("Modell für die Erkennung auf dem Gerät fehlt (Einstellungen → Erkennung)"), 4); return false; }
            Flash(Phase.Error($"API-Key für {_s.Provider.Title()} fehlt (Einstellungen → Erkennung)"), 4);
            return false;
        }
        StartLive();
        try
        {
            _recorder.Start();
        }
        catch (Exception e)
        {
            StopLive();
            Flash(Phase.Error(e.Message), 5);
            return false;
        }
        _resetCts?.Cancel();
        SetMode(m);
        Level = 0;
        if (_s.MuteWhileRecording && m != Mode.Question) _muter.Mute();
        return true;
    }

    void StartLive()
    {
        StopLive();
        if (!_s.UseLive) return;
        var l = new LiveTranscriber(new LiveConfig(_s.Provider, _s.Model, _s.Language, _s.Vocabulary, SecretStore.Get(_s.Provider.KeyAccount()) ?? ""));
        l.Partial += text => _ui.BeginInvoke(() =>
        {
            if (!ReferenceEquals(_live, l)) return;
            LiveText = text;
            Changed?.Invoke();
        });
        try { l.Start(); }
        catch (Exception) { l.Dispose(); return; } // falls back to the file upload after speaking
        _live = l;
        _recorder.Chunk = pcm => l.Send(pcm);
    }

    LiveTranscriber? DetachLive()
    {
        _recorder.Chunk = null;
        var l = _live;
        _live = null;
        LiveText = "";
        return l;
    }

    void StopLive() => DetachLive()?.Dispose();

    void CancelRecording()
    {
        StopLive();
        _recorder.Cancel();
        _muter.Restore();
        SetMode(null);
        Level = 0;
        if (Phase.Kind == PhaseKind.Recording) SetPhase(Phase.Idle);
        Changed?.Invoke();
    }

    async void FinishDictation(bool pressReturn = false)
    {
        if (_mode is null or Mode.Question) return;
        SetMode(null);
        Level = 0;
        var l = DetachLive();
        var r = _recorder.Stop();
        _muter.Restore();
        var mode = ActiveMode;
        if (r == null) { l?.Dispose(); SetPhase(Phase.Idle); return; }
        PlayStop();
        if (r.Seconds < 0.35 || r.Peak < SilenceThreshold)
        {
            l?.Dispose();
            Flash(Phase.Error("Nichts gehört"), 1.5);
            return;
        }
        SetPhase(new Phase(PhaseKind.Transcribing));
        try
        {
            var result = await Recognize(r, l, mode);
            await Deliver(result, mode, r.Wav, pressReturn);
        }
        catch (Exception e)
        {
            var msg = e is TranscriptionException ? e.Message : "Erkennung fehlgeschlagen.";
            SaveFailed(r.Wav, mode, msg);
            Flash(Phase.Error(msg + " – im Verlauf gespeichert, neuer Versuch folgt."), 5);
        }
    }

    sealed record Recognized(string Text, string Raw, string? PostError);

    /// <summary>Live result (or file upload as fallback), then optional clean-up by a text model.</summary>
    async Task<Recognized> Recognize(AudioRecorder.Result r, LiveTranscriber? l, DictationMode mode)
    {
        string raw;
        if (l != null)
        {
            try { raw = await l.FinishAsync(); }
            catch (Exception) { raw = await Transcriber.TranscribeAsync(r.Wav, TranscriptionConfig(fallback: true)); }
            finally { l.Dispose(); }
        }
        else
        {
            raw = await Transcriber.TranscribeAsync(r.Wav, TranscriptionConfig(fallback: _s.UseLive));
        }
        return await Polish(Transcriber.Clean(raw), mode);
    }

    /// <summary>Mode (text model) + dictionary rules.</summary>
    async Task<Recognized> Polish(string raw, DictationMode mode)
    {
        var rules = _s.TextRules;
        var skip = !mode.UsesModel || raw.Length < 3 || (mode.Id == "clean" && PostProcessor.CanSkip(raw));
        if (skip) return new Recognized(TextRules.Apply(raw, rules), raw, null);
        try { return new Recognized(TextRules.Apply(await PostProcessor.ProcessAsync(raw, PostConfig(mode.Prompt)), rules), raw, null); }
        catch (Exception e) { return new Recognized(TextRules.Apply(raw, rules), raw, e is TranscriptionException ? e.Message : "Fehler"); }
    }

    async Task Deliver(Recognized result, DictationMode mode, byte[]? wav, bool pressReturn = false)
    {
        if (result.Text.Length == 0) { Flash(Phase.Error("Nichts erkannt"), 1.5); return; }
        Remember(new HistoryItem { Text = result.Text, Raw = result.Raw != result.Text ? result.Raw : null, ModeId = mode.Id },
                 _s.KeepAudio ? wav : null);
        var how = await TextInserter.InsertAsync(result.Text, _s.RestoreClipboard, pressReturn);
        if (result.PostError != null) { Flash(Phase.Error("Unbearbeitet eingefügt – Nachbearbeitung: " + result.PostError), 4); return; }
        Flash(how == InsertResult.Pasted ? new Phase(PhaseKind.Inserted) : new Phase(PhaseKind.Clipboard), how == InsertResult.Pasted ? 0.9 : 2.4);
    }

    PostConfig PostConfig(string prompt)
    {
        var p = _s.PostProvider;
        return new PostConfig(p, p.OpenAIBase(_s.CustomBaseUrl), _s.PostModel, prompt, _s.Vocabulary, SecretStore.Get(p.KeyAccount()) ?? "");
    }

    /// <summary><paramref name="fallback"/>: live streaming failed, send the recording with the provider's file model.</summary>
    TranscriptionConfig TranscriptionConfig(bool fallback) => new(
        _s.Provider, _s.BaseUrl, fallback ? _s.Provider.FallbackBatchModel() : _s.Model,
        _s.Language, _s.Vocabulary, SecretStore.Get(_s.Provider.KeyAccount()) ?? "");

    void Ingest(float l)
    {
        if (_mode == null) return;
        Level = l > Level ? Level * 0.35f + l * 0.65f : Level * 0.82f + l * 0.18f;
        Changed?.Invoke();
    }

    void SetPhase(Phase p)
    {
        _resetCts?.Cancel();
        if (Phase != p) { Phase = p; Changed?.Invoke(); }
    }

    void Flash(Phase p, double seconds)
    {
        SetPhase(p);
        var cts = _resetCts = new CancellationTokenSource();
        _ = Task.Delay(TimeSpan.FromSeconds(seconds), cts.Token).ContinueWith(t =>
        {
            if (t.IsCanceled || _mode != null || Phase != p) return;
            Phase = Phase.Idle;
            Changed?.Invoke();
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    void Remember(HistoryItem item, byte[]? audio = null)
    {
        _store.Save(item, audio);
        HistoryChanged?.Invoke();
    }

    // ---------------- history: failures, retries ----------------

    void SaveFailed(byte[] wav, DictationMode mode, string error)
    {
        var item = new HistoryItem { Status = HistoryStatus.Failed, Error = error, ModeId = mode.Id, Attempts = 1 };
        Remember(item, wav);
        ScheduleRetry(item);
    }

    void ScheduleRetry(HistoryItem item)
    {
        if (HistoryStore.RetryDelay(item.Attempts) is not TimeSpan delay) return;
        if (_retries.Remove(item.Id, out var old)) old.Cancel();
        var cts = _retries[item.Id] = new CancellationTokenSource();
        _ = Task.Delay(delay, cts.Token).ContinueWith(async t =>
        {
            if (t.IsCanceled) return;
            _retries.Remove(item.Id);
            await Retry(item.Id, automatic: true);
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    /// <summary>Recognizes a failed recording again. By hand: the text goes to the clipboard.</summary>
    public async Task<bool> Retry(Guid id, bool automatic = false)
    {
        var item = _store.Items.FirstOrDefault(i => i.Id == id);
        var wav = _store.Audio(id);
        if (item == null || wav == null || item.Status != HistoryStatus.Failed) return false;
        if (_retries.Remove(id, out var pending)) pending.Cancel();
        var mode = _s.Mode(item.ModeId) ?? _s.DefaultMode;
        try
        {
            var raw = Transcriber.Clean(await Transcriber.TranscribeAsync(wav, TranscriptionConfig(fallback: _s.UseLive)));
            var result = await Polish(raw, mode);
            item.Status = HistoryStatus.Done;
            item.Error = null;
            item.Text = result.Text;
            item.Raw = result.Raw != result.Text ? result.Raw : null;
            _store.Save(item);
            if (!_s.KeepAudio) _store.DropAudio(id);
            HistoryChanged?.Invoke();
            if (!automatic && result.Text.Length > 0)
            {
                TextInserter.SetClipboard(result.Text, false);
                Flash(new Phase(PhaseKind.Clipboard), 2.4);
            }
            return true;
        }
        catch (Exception e)
        {
            item.Attempts++;
            item.Error = e is TranscriptionException ? e.Message : "Erkennung fehlgeschlagen.";
            _store.Save(item);
            HistoryChanged?.Invoke();
            if (automatic) ScheduleRetry(item);
            return false;
        }
    }

    public byte[]? HistoryAudio(Guid id) => _store.Audio(id);
    public void DeleteHistory(Guid id) { if (_retries.Remove(id, out var c)) c.Cancel(); _store.Delete(id); HistoryChanged?.Invoke(); }
    public void ClearHistory() { foreach (var c in _retries.Values) c.Cancel(); _retries.Clear(); _store.Clear(); HistoryChanged?.Invoke(); }
    public void PurgeHistory() { _store.Purge(_s.Retention.Span()); HistoryChanged?.Invoke(); MeetingController.Shared?.Purge(); }

    // ---------------- audio files ----------------

    /// <summary>Voice memos, voice messages, recordings → text in the clipboard and the history.</summary>
    public async void TranscribeFile(string path, bool paragraphs = false)
    {
        if (_mode != null || Phase.Kind == PhaseKind.Transcribing) return;
        if (!SecretStore.Has(_s.Provider)) { Flash(Phase.Error($"API-Key für {_s.Provider.Title()} fehlt"), 4); return; }
        SetPhase(new Phase(PhaseKind.Transcribing));
        try
        {
            var pcm = await AudioFile.Pcm16kAsync(path);
            var cfg = TranscriptionConfig(fallback: true);
            var raw = _s.Provider == Provider.ElevenLabs
                ? await Transcriber.TranscribeAsync(Wav.FromPcm16(pcm), cfg)
                : await MeetingTranscriber.LongAsync(pcm, cfg);
            var mode = _s.DefaultMode;
            if (paragraphs) mode = new DictationMode { Id = mode.Id, Prompt = (mode.UsesModel ? mode.Prompt : PostProcessor.DefaultPrompt) + "\nGliedere den Text in sinnvolle Absätze." };
            var result = await Polish(Transcriber.Clean(raw), mode);
            if (result.Text.Length == 0) { Flash(Phase.Error("Nichts erkannt"), 2); return; }
            Remember(new HistoryItem { Text = result.Text, Raw = result.Raw != result.Text ? result.Raw : null, ModeId = mode.Id, Source = HistorySource.File });
            TextInserter.SetClipboard(result.Text, false);
            Flash(new Phase(PhaseKind.Clipboard), 2.4);
        }
        catch (Exception e)
        {
            Flash(Phase.Error(e is TranscriptionException or InvalidOperationException ? e.Message : "Datei konnte nicht gelesen werden."), 5);
        }
    }

    void PlayStart() { if (_s.Sounds) Sounds.Start(); }
    void PlayStop() { if (_s.Sounds) Sounds.Stop(); }

    // ---------------- questions from Claude (MCP) ----------------

    public Task<string?[]> Ask(string[] questions, string? key)
    {
        var tcs = new TaskCompletionSource<string?[]>(TaskCreationOptions.RunContinuationsAsynchronously);
        _ui.BeginInvoke(() =>
        {
            _queue.Add(new PendingAsk(Guid.NewGuid(), key, questions, tcs));
            StartNextAsk();
        });
        return tcs.Task;
    }

    public void CancelAsk(string key) => _ui.BeginInvoke(() =>
    {
        if (_current != null && _current.Key == key) { FinishAsk(); return; }
        var i = _queue.FindIndex(a => a.Key == key);
        if (i >= 0)
        {
            var a = _queue[i];
            _queue.RemoveAt(i);
            a.Tcs.TrySetResult(new string?[a.Questions.Length]);
        }
    });

    void StartNextAsk()
    {
        if (_current != null || _queue.Count == 0) return;
        if (_mode is Mode.Hold or Mode.Toggle) { _holdCts?.Cancel(); CancelRecording(); }
        var a = _queue[0];
        _queue.RemoveAt(0);
        _current = a;
        Session = new QuestionSession { Id = a.Id, Questions = a.Questions };
        SessionChanged?.Invoke();
        Listen();
        var id = a.Id;
        _ = Task.Delay(TimeSpan.FromMinutes(20)).ContinueWith(_ =>
        {
            if (_current?.Id == id) FinishAsk();
        }, TaskScheduler.FromCurrentSynchronizationContext());
    }

    void Listen()
    {
        if (Session == null) return;
        if (_s.SpeakQuestions && _spokenIndex != Session.Index)
        {
            _spokenIndex = Session.Index;
            _speaker.Speak(Session.Current, _s.Language);
        }
        Session.Status = QStatus.Listening;
        if (BeginRecording(Mode.Question)) { SetPhase(new Phase(PhaseKind.Recording)); PlayStart(); }
        else
        {
            Session.Status = QStatus.Paused;
            Session.Hint = "Mikrofon oder API-Key nicht verfügbar – du kannst die Antwort tippen.";
        }
        SessionChanged?.Invoke();
    }

    public void SetTyped(string text) { if (Session != null) Session.Typed = text; }

    public async void SubmitQuestion()
    {
        var s = Session;
        if (s == null || s.Status == QStatus.Transcribing) return;
        if ((DateTime.Now - _lastSubmit).TotalSeconds < 0.35) return;
        _lastSubmit = DateTime.Now;
        var typed = s.Typed.Trim();
        if (typed.Length > 0)
        {
            StopLive();
            _recorder.Cancel();
            SetMode(null);
            Answer(typed);
            return;
        }
        var l = DetachLive();
        var r = _mode == Mode.Question ? _recorder.Stop() : null;
        if (r == null)
        {
            l?.Dispose();
            s.Hint = null;
            Listen();
            return;
        }
        SetMode(null);
        Level = 0;
        PlayStop();
        if (r.Seconds < 0.35 || r.Peak < SilenceThreshold)
        {
            l?.Dispose();
            s.Hint = "Nichts gehört – sprich nochmal oder tippe.";
            Listen();
            return;
        }
        s.Status = QStatus.Transcribing;
        s.Hint = null;
        SetPhase(new Phase(PhaseKind.Transcribing));
        SessionChanged?.Invoke();
        var id = s.Id; var index = s.Index;
        try
        {
            var text = (await Recognize(r, l, _s.DefaultMode)).Text;
            if (Session?.Id != id || Session.Index != index) return;
            if (text.Length == 0) { Session.Hint = "Nichts erkannt – sprich nochmal oder tippe."; Listen(); }
            else Answer(text);
        }
        catch (Exception e)
        {
            if (Session?.Id != id) return;
            Session.Status = QStatus.Paused;
            Session.Hint = (e is TranscriptionException ? e.Message : "Erkennung fehlgeschlagen.") + " – Enter für neuen Versuch.";
            SetPhase(Phase.Idle);
            SessionChanged?.Invoke();
        }
    }

    public void SkipQuestion()
    {
        if (Session == null) return;
        _speaker.Stop();
        StopLive();
        _recorder.Cancel();
        SetMode(null);
        Session.Answers.Add(null);
        Advance();
    }

    void Answer(string text)
    {
        _speaker.Stop();
        Remember(new HistoryItem { Text = text, Source = HistorySource.Question });
        Session?.Answers.Add(text);
        Advance();
    }

    void Advance()
    {
        var s = Session;
        if (s == null) return;
        if (s.Index + 1 < s.Questions.Length)
        {
            s.Index++;
            s.Typed = "";
            s.Hint = null;
            SessionChanged?.Invoke();
            Listen();
        }
        else FinishAsk();
    }

    void FinishAsk()
    {
        _speaker.Stop();
        _spokenIndex = -1;
        StopLive();
        _recorder.Cancel();
        SetMode(null);
        Level = 0;
        var answers = Session?.Answers.ToList() ?? new List<string?>();
        var count = _current?.Questions.Length ?? answers.Count;
        while (answers.Count < count) answers.Add(null);
        Session = null;
        SetPhase(Phase.Idle);
        SessionChanged?.Invoke();
        _current?.Tcs.TrySetResult(answers.Take(count).ToArray());
        _current = null;
        StartNextAsk();
    }
}
