using System.Net.WebSockets;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Channels;

namespace BoltType.Core;

public sealed record LiveConfig(Provider Provider, string Model, string Language, string Vocabulary, string ApiKey);

/// <summary>
/// Streams 16 kHz mono PCM over a WebSocket while the user is still talking
/// (ElevenLabs Scribe Live, OpenAI Realtime transcription, Gemini Live transcription) – port of the Mac LiveTranscriber.
/// Audio that arrives before the server is ready is buffered, so recording starts instantly.
/// All state is guarded by <see cref="_gate"/>; audio arrives from the recorder thread.
/// </summary>
public sealed class LiveTranscriber : IDisposable
{
    /// <summary>Partial text (committed + current hypothesis). Called on a thread-pool thread.</summary>
    public event Action<string>? Partial;

    readonly LiveConfig _cfg;
    readonly object _gate = new();
    readonly ClientWebSocket _ws = new();
    readonly CancellationTokenSource _cts = new();
    readonly Channel<string> _out = Channel.CreateUnbounded<string>(new UnboundedChannelOptions { SingleReader = true });

    const int ChunkBytes = 3200;                      // 100 ms
    const int MaxPendingBytes = 16000 * 2 * 120;      // 2 minutes while connecting
    const int MaxMessageBytes = 4 * 1024 * 1024;

    bool _ready, _closed, _finishing, _finishSent;
    readonly List<byte[]> _pending = new();
    int _pendingBytes;
    readonly MemoryStream _acc = new();
    readonly List<string> _segments = new();
    string _partial = "";
    string? _failure;
    TaskCompletionSource<string>? _done;
    Timer? _idle, _hardCap;

    public LiveTranscriber(LiveConfig cfg) { _cfg = cfg; }

    public void Start()
    {
        if (string.IsNullOrEmpty(_cfg.ApiKey)) throw TranscriptionException.NoKey();
        if (!Transcriber.IsSafeModel(_cfg.Model) || _cfg.Model.Contains('/')) throw TranscriptionException.BadModel();
        var uri = BuildUri() ?? throw TranscriptionException.BadUrl();
        switch (_cfg.Provider)
        {
            case Provider.ElevenLabs: _ws.Options.SetRequestHeader("xi-api-key", _cfg.ApiKey); break;
            case Provider.OpenAI: _ws.Options.SetRequestHeader("Authorization", "Bearer " + _cfg.ApiKey); break;
        }
        _ws.Options.KeepAliveInterval = TimeSpan.FromSeconds(15);
        foreach (var m in OpeningMessages()) _out.Writer.TryWrite(m);
        _ = RunAsync(uri);
    }

    async Task RunAsync(Uri uri)
    {
        try
        {
            using (var connect = CancellationTokenSource.CreateLinkedTokenSource(_cts.Token))
            {
                connect.CancelAfter(TimeSpan.FromSeconds(30));
                await _ws.ConnectAsync(uri, connect.Token);
            }
            _ = SendLoopAsync();
            await ReceiveLoopAsync();
        }
        catch (Exception e) when (e is WebSocketException or OperationCanceledException or InvalidOperationException)
        {
            Fail(Describe(e));
        }
    }

    // ---------- public API ----------

    /// <summary>Called from the audio thread with PCM16 bytes.</summary>
    public void Send(ReadOnlySpan<byte> pcm)
    {
        lock (_gate)
        {
            if (_closed || _finishing) return;
            _acc.Write(pcm);
            while (_acc.Length >= ChunkBytes)
            {
                var all = _acc.ToArray();
                Enqueue(all[..ChunkBytes]);
                _acc.SetLength(0);
                _acc.Write(all, ChunkBytes, all.Length - ChunkBytes);
            }
        }
    }

    public Task<string> FinishAsync()
    {
        lock (_gate)
        {
            if (_closed && _done == null)
            {
                var text = BestText();
                return text.Length > 0 ? Task.FromResult(text)
                    : Task.FromException<string>(new TranscriptionException(_failure ?? "Live-Verbindung getrennt."));
            }
            if (_done != null) return _done.Task;
            _done = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
            _finishing = true;
            if (_acc.Length > 0) { Enqueue(_acc.ToArray()); _acc.SetLength(0); }
            if (_ready) SendFinish();
            _hardCap = new Timer(_ => Resolve(), null, TimeSpan.FromSeconds(15), Timeout.InfiniteTimeSpan); // never hang the UI
            return _done.Task;
        }
    }

    public void Cancel()
    {
        TaskCompletionSource<string>? done;
        lock (_gate)
        {
            _closed = true;
            _pending.Clear();
            _acc.SetLength(0);
            done = _done; _done = null;
        }
        _cts.Cancel();
        _out.Writer.TryComplete();
        done?.TrySetCanceled();
    }

    public void Dispose()
    {
        Cancel();
        _idle?.Dispose(); _hardCap?.Dispose();
        _ws.Dispose();
        _cts.Dispose();
    }

    // ---------- sending ----------

    void Enqueue(byte[] chunk)
    {
        if (_ready) _out.Writer.TryWrite(AudioMessage(chunk));
        else if (_pendingBytes < MaxPendingBytes) { _pending.Add(chunk); _pendingBytes += chunk.Length; }
    }

    void BecameReady()
    {
        if (_ready) return;
        _ready = true;
        foreach (var c in _pending) _out.Writer.TryWrite(AudioMessage(c));
        _pending.Clear();
        _pendingBytes = 0;
        if (_finishing) SendFinish();
    }

    void SendFinish()
    {
        if (_finishSent) return;
        _finishSent = true;
        foreach (var m in FinishMessages()) _out.Writer.TryWrite(m);
        ArmIdle();
    }

    async Task SendLoopAsync()
    {
        try
        {
            await foreach (var msg in _out.Reader.ReadAllAsync(_cts.Token))
            {
                await _ws.SendAsync(Encoding.UTF8.GetBytes(msg), WebSocketMessageType.Text, true, _cts.Token);
            }
        }
        catch (Exception e) when (e is WebSocketException or OperationCanceledException or InvalidOperationException or ObjectDisposedException)
        {
            if (!_cts.IsCancellationRequested) Fail(Describe(e));
        }
    }

    // ---------- receiving ----------

    async Task ReceiveLoopAsync()
    {
        var buf = new byte[64 * 1024];
        var msg = new MemoryStream();
        while (_ws.State == WebSocketState.Open && !_cts.IsCancellationRequested)
        {
            var r = await _ws.ReceiveAsync(buf, _cts.Token);
            if (r.MessageType == WebSocketMessageType.Close) { Fail("Live-Verbindung vom Anbieter beendet."); return; }
            msg.Write(buf, 0, r.Count);
            if (msg.Length > MaxMessageBytes) { Fail("Live-Antwort zu groß."); return; }
            if (!r.EndOfMessage) continue;
            JsonNode? json = null;
            try { json = JsonNode.Parse(msg.ToArray()); } catch (System.Text.Json.JsonException) { }
            msg.SetLength(0);
            if (json is JsonObject o) lock (_gate) Handle(o);
        }
    }

    internal void Handle(JsonObject j)
    {
        switch (_cfg.Provider)
        {
            case Provider.ElevenLabs: HandleElevenLabs(j); break;
            case Provider.OpenAI: HandleOpenAI(j); break;
            case Provider.Gemini: HandleGemini(j); break;
        }
        if (_finishSent) ArmIdle();
    }

    static string? Str(JsonNode? n) => n is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    void HandleElevenLabs(JsonObject j)
    {
        var type = Str(j["message_type"]) ?? "";
        switch (type)
        {
            case "session_started": BecameReady(); break;
            case "partial_transcript": _partial = Str(j["text"]) ?? ""; Publish(); break;
            case "committed_transcript":
            case "committed_transcript_with_timestamps":
                AddSegment(Str(j["text"]) ?? ""); _partial = ""; Publish();
                if (_finishSent) ResolveLocked();
                break;
            default:
                var err = Str(j["error"]);
                if (err != null)
                {
                    // Too little speech at the end is not a real error – keep what we have.
                    if (_finishSent && type is "insufficient_audio_activity" or "commit_throttled") { ResolveLocked(); return; }
                    FailLocked("ElevenLabs: " + Transcriber.SafeMessage(err));
                }
                break;
        }
    }

    void HandleOpenAI(JsonObject j)
    {
        var type = Str(j["type"]) ?? "";
        switch (type)
        {
            case "session.updated": BecameReady(); break;
            case "conversation.item.input_audio_transcription.delta": _partial += Str(j["delta"]) ?? ""; Publish(); break;
            case "conversation.item.input_audio_transcription.completed":
                AddSegment(Str(j["transcript"]) ?? ""); _partial = ""; Publish();
                if (_finishSent) ResolveLocked();
                break;
            case "conversation.item.input_audio_transcription.failed":
            case "error":
                var msg = Str(j["error"]?["message"]) ?? "Fehler";
                if (_finishSent && msg.Contains("buffer", StringComparison.OrdinalIgnoreCase)) { ResolveLocked(); return; }
                FailLocked("OpenAI: " + Transcriber.SafeMessage(msg));
                break;
        }
    }

    void HandleGemini(JsonObject j)
    {
        if (j["setupComplete"] != null) { BecameReady(); return; }
        if (j["serverContent"] is JsonObject sc)
        {
            var interim = Str(sc["interimInputTranscription"]?["text"]);
            if (interim != null) { _partial = interim; Publish(); }
            if (sc["inputTranscription"] is JsonObject fin) { AddSegment(Str(fin["text"]) ?? ""); _partial = ""; Publish(); }
            if (sc["turnComplete"] is JsonValue tc && tc.TryGetValue<bool>(out var b) && b && _finishSent) ResolveLocked();
        }
        if (j["error"] is JsonObject err) FailLocked("Gemini: " + Transcriber.SafeMessage(Str(err["message"]) ?? "Fehler"));
    }

    void AddSegment(string s) { var t = s.Trim(); if (t.Length > 0) _segments.Add(t); }

    internal string BestText()
    {
        var parts = new List<string>(_segments);
        var p = _partial.Trim();
        if (p.Length > 0) parts.Add(p);
        return string.Join(" ", parts);
    }

    void Publish()
    {
        var text = BestText();
        var h = Partial;
        if (h != null) ThreadPool.QueueUserWorkItem(_ => h(text));
    }

    // ---------- end ----------

    /// <summary>After the finish request, resolve once the server has been quiet for a moment.</summary>
    void ArmIdle()
    {
        _idle?.Dispose();
        _idle = new Timer(_ => Resolve(), null, TimeSpan.FromSeconds(3), Timeout.InfiniteTimeSpan);
    }

    void Resolve() { lock (_gate) ResolveLocked(); }

    void ResolveLocked()
    {
        _idle?.Dispose();
        var done = _done;
        if (done == null) return;
        _done = null;
        _closed = true;
        var text = BestText();
        _cts.Cancel();
        _out.Writer.TryComplete();
        if (text.Length == 0 && _failure != null) done.TrySetException(new TranscriptionException(_failure));
        else done.TrySetResult(text);
    }

    void Fail(string message) { lock (_gate) FailLocked(message); }

    void FailLocked(string message)
    {
        if (_closed) return;
        _failure ??= message;
        if (_done != null) { ResolveLocked(); return; }
        // Recording still running: stop streaming, FinishAsync() falls back to the file upload.
        _closed = true;
        _pending.Clear();
        _cts.Cancel();
        _out.Writer.TryComplete();
    }

    /// <summary>Deliberately generic: exception texts could otherwise carry the request URL (Gemini key!).</summary>
    static string Describe(Exception e)
    {
        if (e.Message.Contains("401") || e.Message.Contains("403"))
            return "Live-Verbindung abgelehnt – API-Key prüfen.";
        if (e.Message.Contains("429")) return "Live-Verbindung: zu viele Anfragen (HTTP 429).";
        return "Live-Verbindung getrennt.";
    }

    // ---------- provider dialects ----------

    internal Uri? BuildUri()
    {
        static string Q(string s) => Uri.EscapeDataString(s);
        switch (_cfg.Provider)
        {
            case Provider.ElevenLabs:
                var q = $"model_id={Q(_cfg.Model)}&audio_format=pcm_16000&commit_strategy=manual";
                if (_cfg.Language.Length > 0) q += "&language_code=" + Q(_cfg.Language);
                return new Uri("wss://api.elevenlabs.io/v1/speech-to-text/realtime?" + q);
            case Provider.OpenAI:
                return new Uri("wss://api.openai.com/v1/realtime?intent=transcription");
            case Provider.Gemini:
                // The Live API documents the key as query parameter; this URI is never logged or shown.
                return new Uri("wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=" + Q(_cfg.ApiKey));
            default:
                return null;
        }
    }

    IEnumerable<string> VocabularyList =>
        _cfg.Vocabulary.Split(new[] { ',', ';', '\n' }, StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Take(100).Select(v => Transcriber.Truncate(v, 50));

    internal IEnumerable<string> OpeningMessages()
    {
        switch (_cfg.Provider)
        {
            case Provider.OpenAI:
                var t = new JsonObject { ["model"] = _cfg.Model };
                if (_cfg.Language.Length > 0)
                {
                    if (_cfg.Model == "gpt-live-transcribe") t["languages"] = new JsonArray(_cfg.Language);
                    else t["language"] = _cfg.Language;
                }
                if (_cfg.Vocabulary.Length > 0) t["prompt"] = "Fachbegriffe und Namen: " + Transcriber.Truncate(_cfg.Vocabulary, 800);
                yield return new JsonObject
                {
                    ["type"] = "session.update",
                    ["session"] = new JsonObject
                    {
                        ["type"] = "transcription",
                        ["audio"] = new JsonObject
                        {
                            ["input"] = new JsonObject
                            {
                                ["format"] = new JsonObject { ["type"] = "audio/pcm", ["rate"] = 16000 },
                                ["transcription"] = t,
                                ["turn_detection"] = null,
                            },
                        },
                    },
                }.ToJsonString();
                break;
            case Provider.Gemini:
                var g = new JsonObject();
                var code = Bcp47(_cfg.Language);
                if (code != null) g["languageCodes"] = new JsonArray(code);
                var vocab = VocabularyList.ToArray();
                if (vocab.Length > 0) g["customVocabulary"] = new JsonArray(vocab.Select(v => (JsonNode)v).ToArray());
                yield return new JsonObject
                {
                    ["setup"] = new JsonObject
                    {
                        ["model"] = "models/" + _cfg.Model,
                        ["generationConfig"] = new JsonObject { ["responseModalities"] = new JsonArray("TEXT") },
                        ["inputAudioTranscription"] = g,
                    },
                }.ToJsonString();
                break;
        }
    }

    internal string AudioMessage(byte[] chunk)
    {
        var b64 = Convert.ToBase64String(chunk);
        return _cfg.Provider switch
        {
            Provider.ElevenLabs => new JsonObject { ["message_type"] = "input_audio_chunk", ["audio_base_64"] = b64, ["commit"] = false, ["sample_rate"] = 16000 }.ToJsonString(),
            Provider.OpenAI => new JsonObject { ["type"] = "input_audio_buffer.append", ["audio"] = b64 }.ToJsonString(),
            _ => new JsonObject { ["realtimeInput"] = new JsonObject { ["audio"] = new JsonObject { ["mimeType"] = "audio/pcm;rate=16000", ["data"] = b64 } } }.ToJsonString(),
        };
    }

    internal IEnumerable<string> FinishMessages() => _cfg.Provider switch
    {
        Provider.ElevenLabs => new[] { new JsonObject { ["message_type"] = "input_audio_chunk", ["audio_base_64"] = "", ["commit"] = true, ["sample_rate"] = 16000 }.ToJsonString() },
        Provider.OpenAI => new[] { new JsonObject { ["type"] = "input_audio_buffer.commit" }.ToJsonString() },
        _ => new[] { new JsonObject { ["realtimeInput"] = new JsonObject { ["audioStreamEnd"] = true } }.ToJsonString() },
    };

    internal static string? Bcp47(string lang) => lang switch
    {
        "" => null,
        "de" => "de-DE",
        "en" => "en-US",
        _ => lang,
    };
}
