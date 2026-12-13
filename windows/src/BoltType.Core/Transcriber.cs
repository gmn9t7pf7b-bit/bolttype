using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace BoltType.Core;

public sealed record TranscriptionConfig(Provider Provider, string BaseUrl, string Model, string Language, string Prompt, string ApiKey);

public sealed class TranscriptionException(string message) : Exception(message)
{
    public int? Status { get; init; }
    public static TranscriptionException NoKey() => new("Kein API-Key hinterlegt (Einstellungen → Erkennung).");
    public static TranscriptionException BadUrl() => new("Endpunkt ungültig – nur https erlaubt.");
    public static TranscriptionException BadModel() => new("Modellname ungültig.");
    public static TranscriptionException BadResponse() => new("Unerwartete Antwort der API.");
    public static TranscriptionException Http(int code, string msg) => new($"API-Fehler {code}: {msg}") { Status = code };
}

public static class Transcriber
{
    /// <summary>One shared client, no proxy credentials, no cookies.</summary>
    internal static readonly HttpClient Http = new(new SocketsHttpHandler
    {
        UseCookies = false,
        AllowAutoRedirect = false, // never forward an API key to a redirect target
        PooledConnectionLifetime = TimeSpan.FromMinutes(5),
    })
    { Timeout = Timeout.InfiniteTimeSpan };

    /// <summary>https only; plain http only for localhost (eigener lokaler Endpunkt).</summary>
    public static Uri? ValidatedUrl(string baseUrl, string path)
    {
        var b = (baseUrl ?? "").Trim().TrimEnd('/');
        if (!Uri.TryCreate(b + path, UriKind.Absolute, out var url)) return null;
        if (!string.IsNullOrEmpty(url.UserInfo)) return null;
        if (url.Scheme == Uri.UriSchemeHttps) return url;
        if (url.Scheme == Uri.UriSchemeHttp && (url.Host == "127.0.0.1" || url.Host == "localhost")) return url;
        return null;
    }

    /// <summary>Model names end up in URL paths/query strings – allow only plain identifiers.</summary>
    public static bool IsSafeModel(string m) =>
        !string.IsNullOrEmpty(m) && m.Length <= 100 && !m.Contains("..") &&
        m.All(c => c < 128 && (char.IsLetterOrDigit(c) || "-_.:/".Contains(c)));

    /// <summary>On-device engine (set by the Windows app; takes WAV + language).</summary>
    public static Func<byte[], string, CancellationToken, Task<string>>? LocalEngine { get; set; }

    public static async Task<string> TranscribeAsync(byte[] wav, TranscriptionConfig c, CancellationToken ct = default)
    {
        if (c.Provider == Provider.Local)
            return LocalEngine is { } local ? Clean(await local(wav, c.Language, ct)) : throw new TranscriptionException("Erkennung auf dem Gerät ist nicht installiert (Einstellungen → Erkennung).");
        if (string.IsNullOrEmpty(c.ApiKey)) throw TranscriptionException.NoKey();
        if (!IsSafeModel(c.Model)) throw TranscriptionException.BadModel();
        return c.Provider switch
        {
            Provider.ElevenLabs => await ElevenLabs(wav, c, ct),
            Provider.Gemini => await Gemini(wav, c, ct),
            _ => await OpenAICompatible(wav, c, ct),
        };
    }

    static async Task<string> OpenAICompatible(byte[] wav, TranscriptionConfig c, CancellationToken ct)
    {
        var url = ValidatedUrl(c.BaseUrl, "/audio/transcriptions") ?? throw TranscriptionException.BadUrl();
        using var form = new MultipartFormDataContent("bolttype-" + Guid.NewGuid().ToString("N"));
        form.Add(new StringContent(c.Model), "model");
        if (c.Language.Length > 0) form.Add(new StringContent(c.Language), "language");
        if (c.Prompt.Length > 0) form.Add(new StringContent(Truncate(c.Prompt, 800)), "prompt");
        form.Add(new StringContent("json"), "response_format");
        form.Add(WavContent(wav), "file", "audio.wav");
        using var req = new HttpRequestMessage(HttpMethod.Post, url) { Content = form };
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", c.ApiKey);
        var json = await SendAsync(req, TimeSpan.FromSeconds(120), ct);
        return Clean(json?["text"]?.GetValue<string>() ?? throw TranscriptionException.BadResponse());
    }

    static async Task<string> ElevenLabs(byte[] wav, TranscriptionConfig c, CancellationToken ct)
    {
        using var form = new MultipartFormDataContent("bolttype-" + Guid.NewGuid().ToString("N"));
        form.Add(new StringContent(c.Model), "model_id");
        if (c.Language.Length > 0) form.Add(new StringContent(c.Language), "language_code");
        form.Add(new StringContent("false"), "tag_audio_events");
        form.Add(WavContent(wav), "file", "audio.wav");
        using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.elevenlabs.io/v1/speech-to-text") { Content = form };
        req.Headers.Add("xi-api-key", c.ApiKey);
        var json = await SendAsync(req, TimeSpan.FromSeconds(120), ct);
        return Clean(json?["text"]?.GetValue<string>() ?? throw TranscriptionException.BadResponse());
    }

    static async Task<string> Gemini(byte[] wav, TranscriptionConfig c, CancellationToken ct)
    {
        if (c.Model.Contains('/') || c.Model.Contains(':')) throw TranscriptionException.BadModel();
        var instruction = "Schreibe die Sprachaufnahme wörtlich ab. Gib nur den gesprochenen Text zurück, ohne Kommentar, ohne Anführungszeichen. Ist nichts Verständliches gesprochen, gib nichts zurück.";
        if (c.Language.Length > 0) instruction += $" Sprache: {c.Language}.";
        if (c.Prompt.Length > 0) instruction += " Mögliche Fachbegriffe/Namen: " + Truncate(c.Prompt, 800);
        var body = new JsonObject
        {
            ["contents"] = new JsonArray(new JsonObject
            {
                ["role"] = "user",
                ["parts"] = new JsonArray(
                    new JsonObject { ["text"] = instruction },
                    new JsonObject { ["inline_data"] = new JsonObject { ["mime_type"] = "audio/wav", ["data"] = Convert.ToBase64String(wav) } }),
            }),
            ["generationConfig"] = new JsonObject { ["temperature"] = 0 },
        };
        using var req = new HttpRequestMessage(HttpMethod.Post, $"https://generativelanguage.googleapis.com/v1beta/models/{c.Model}:generateContent")
        {
            Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json"),
        };
        req.Headers.Add("x-goog-api-key", c.ApiKey);
        var json = await SendAsync(req, TimeSpan.FromSeconds(120), ct);
        var parts = json?["candidates"]?[0]?["content"]?["parts"]?.AsArray() ?? throw TranscriptionException.BadResponse();
        return Clean(string.Concat(parts.Select(p => p?["text"]?.GetValue<string>() ?? "")));
    }

    static ByteArrayContent WavContent(byte[] wav)
    {
        var f = new ByteArrayContent(wav);
        f.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
        return f;
    }

    internal static async Task<JsonNode?> SendAsync(HttpRequestMessage req, TimeSpan timeout, CancellationToken ct)
    {
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(timeout);
        HttpResponseMessage resp;
        try
        {
            resp = await Http.SendAsync(req, cts.Token);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new TranscriptionException("Zeitüberschreitung bei der API.");
        }
        catch (HttpRequestException)
        {
            // Deliberately generic: exception texts can carry the request URL.
            throw new TranscriptionException("Keine Verbindung zur API.");
        }
        using (resp)
        {
            var text = await resp.Content.ReadAsStringAsync(cts.Token);
            JsonNode? json = null;
            try { json = JsonNode.Parse(text); } catch (JsonException) { }
            var code = (int)resp.StatusCode;
            if (code is < 200 or >= 300) throw TranscriptionException.Http(code, ErrorMessage(json, resp.StatusCode));
            return json;
        }
    }

    /// <summary>Pulls a readable message out of the various provider error shapes (never echoes request data).</summary>
    public static string ErrorMessage(JsonNode? json, HttpStatusCode code)
    {
        string? msg = null;
        try
        {
            var err = json?["error"];
            if (err is JsonObject eo) msg = eo["message"]?.GetValue<string>();
            else if (err is JsonValue ev && ev.TryGetValue<string>(out var es)) msg = es;
            var detail = json?["detail"];
            if (msg == null && detail is JsonObject d) msg = d["message"]?.GetValue<string>();
            if (msg == null && detail is JsonValue dv && dv.TryGetValue<string>(out var ds)) msg = ds;
            if (msg == null && detail is JsonArray da) msg = da.FirstOrDefault()?["msg"]?.GetValue<string>();
        }
        catch (InvalidOperationException) { }
        return SafeMessage(msg ?? code.ToString());
    }

    /// <summary>Some providers echo the submitted key in auth errors – never show that on screen.</summary>
    public static string SafeMessage(string raw)
    {
        var l = raw.ToLowerInvariant();
        if (l.Contains("api key") || l.Contains("api_key") || l.Contains("apikey") || l.Contains("token") || l.Contains("key="))
            return "API-Key ungültig oder ohne Berechtigung";
        return Truncate(raw, 160);
    }

    /// <summary>Quick key check without spending money: lists models.</summary>
    public static async Task<string> TestKeyAsync(Provider p, string baseUrl, string apiKey)
    {
        HttpRequestMessage req;
        switch (p)
        {
            case Provider.ElevenLabs:
                req = new HttpRequestMessage(HttpMethod.Get, "https://api.elevenlabs.io/v1/models");
                req.Headers.Add("xi-api-key", apiKey);
                break;
            case Provider.Gemini:
                req = new HttpRequestMessage(HttpMethod.Get, "https://generativelanguage.googleapis.com/v1beta/models");
                req.Headers.Add("x-goog-api-key", apiKey);
                break;
            default:
                var url = ValidatedUrl(baseUrl, "/models");
                if (url == null) return TranscriptionException.BadUrl().Message;
                req = new HttpRequestMessage(HttpMethod.Get, url);
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);
                break;
        }
        using (req)
        {
            try
            {
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
                using var resp = await Http.SendAsync(req, cts.Token);
                return resp.IsSuccessStatusCode ? "✓ Key funktioniert" : $"✗ Abgelehnt (HTTP {(int)resp.StatusCode})";
            }
            catch (Exception)
            {
                return "✗ Keine Verbindung";
            }
        }
    }

    /// <summary>Whisper-style models sometimes invent TV credits on near-silent audio.</summary>
    static readonly string[] Hallucinations =
    {
        "untertitel im auftrag des zdf", "untertitel der amara.org-community", "untertitelung des zdf",
        "vielen dank fürs zuschauen", "vielen dank für's zuschauen", "copyright wdr", "thanks for watching",
        "thank you for watching", "bis zum nächsten mal",
    };

    public static string Clean(string raw)
    {
        var text = (raw ?? "").Trim();
        var lower = text.ToLowerInvariant().Trim(' ', '.', ',', '!', '?', '"', '„', '“');
        if (text.Length < 90 && Hallucinations.Any(lower.Contains)) return "";
        return text;
    }

    internal static string Truncate(string s, int max) => s.Length <= max ? s : s[..max];
}
