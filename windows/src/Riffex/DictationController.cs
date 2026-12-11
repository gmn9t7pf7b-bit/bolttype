using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Threading;
using Riffex.Core;

namespace Riffex;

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

internal sealed record HistoryItem(string Text, DateTime Date);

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
    public ObservableCollection<HistoryItem> History { get; } = new();
    /// <summary>True while a toggle dictation records – Return then finishes and inserts.</summary>
    public bool ReturnFinishes => _mode == Mode.Toggle;

    readonly AppSettings _s;
    readonly Dispatcher _ui;
    readonly AudioRecorder _recorder = new();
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
    }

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

    public void Toggle()
    {
        if (Session != null) { SubmitQuestion(); return; }
        if (_mode == Mode.Toggle || (_mode == Mode.Hold && _holdVisible)) { FinishDictation(); return; }
        if (_mode != null || Phase.Kind == PhaseKind.Transcribing) return;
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
        if (!SecretStore.Has(_s.Provider))
        {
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
            var result = await Recognize(r, l);
            await Deliver(result, pressReturn);
        }
        catch (Exception e)
        {
            Flash(Phase.Error(e is TranscriptionException ? e.Message : "Erkennung fehlgeschlagen."), 5);
        }
    }

    sealed record Recognized(string Text, string? PostError);

    /// <summary>Live result (or file upload as fallback), then optional clean-up by a text model.</summary>
    async Task<Recognized> Recognize(AudioRecorder.Result r, LiveTranscriber? l)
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
        raw = Transcriber.Clean(raw);
        if (!_s.PostEnabled || raw.Length < 3 || PostProcessor.CanSkip(raw)) return new Recognized(raw, null);
        try { return new Recognized(await PostProcessor.ProcessAsync(raw, PostConfig()), null); }
        catch (Exception e) { return new Recognized(raw, e is TranscriptionException ? e.Message : "Fehler"); }
    }

    async Task Deliver(Recognized result, bool pressReturn = false)
    {
        if (result.Text.Length == 0) { Flash(Phase.Error("Nichts erkannt"), 1.5); return; }
        Remember(result.Text);
        var how = await TextInserter.InsertAsync(result.Text, _s.RestoreClipboard, pressReturn);
        if (result.PostError != null) { Flash(Phase.Error("Unbearbeitet eingefügt – Nachbearbeitung: " + result.PostError), 4); return; }
        Flash(how == InsertResult.Pasted ? new Phase(PhaseKind.Inserted) : new Phase(PhaseKind.Clipboard), how == InsertResult.Pasted ? 0.9 : 2.4);
    }

    PostConfig PostConfig()
    {
        var p = _s.PostProvider;
        return new PostConfig(p, p.OpenAIBase(_s.CustomBaseUrl), _s.PostModel, _s.PostPrompt, _s.Vocabulary, SecretStore.Get(p.KeyAccount()) ?? "");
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

    void Remember(string text)
    {
        History.Insert(0, new HistoryItem(text, DateTime.Now));
        while (History.Count > 30) History.RemoveAt(History.Count - 1);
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
            var text = (await Recognize(r, l)).Text;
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
        StopLive();
        _recorder.Cancel();
        SetMode(null);
        Session.Answers.Add(null);
        Advance();
    }

    void Answer(string text)
    {
        Remember(text);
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
