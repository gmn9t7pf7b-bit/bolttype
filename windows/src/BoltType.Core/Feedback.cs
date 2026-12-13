using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace BoltType.Core;

/// <summary>Feedback an den Entwickler: Fehler / Neue Funktion / Sicherheit (wie Feedback.swift auf dem Mac).
/// Geht per HTTPS an feedback.jojuworld.com. Mitgeschickt werden nur Kategorie, Text, freiwillige E-Mail,
/// App-Version und Windows-Version – keine Diktate, kein Verlauf, keine Keys.</summary>
public static class Feedback
{
    public static readonly Uri Endpoint = new("https://feedback.jojuworld.com/api/feedback");
    public const int MaxText = 4000;

    public static readonly (string Id, string Title, string Text)[] Categories =
    {
        ("fehler", "Fehler", "Etwas funktioniert nicht."),
        ("wunsch", "Neue Funktion", "Etwas fehlt dir."),
        ("sicherheit", "Sicherheit", "Eine Lücke oder ein Risiko."),
    };

    static readonly Regex Email = new(@"^[^\s@<>()"",;:\\]{1,64}@[A-Za-z0-9.-]{1,190}\.[A-Za-z]{2,24}$", RegexOptions.CultureInvariant);

    public static string SystemVersion => $"Windows {Environment.OSVersion.Version.Major}.{Environment.OSVersion.Version.Minor}.{Environment.OSVersion.Version.Build}";

    /// <summary>Prüft die Eingaben. Liefert eine Fehlermeldung oder null.</summary>
    public static string? Validate(string? category, string? text, string? contact)
    {
        if (category is null || !Categories.Any(c => c.Id == category)) return "Bitte eine Kategorie wählen.";
        if ((text ?? "").Trim().Length < 3) return "Bitte ein paar Worte schreiben.";
        var mail = (contact ?? "").Trim();
        if (mail.Length > 0 && !Email.IsMatch(mail)) return "Die E-Mail-Adresse sieht nicht gültig aus.";
        return null;
    }

    internal static string BuildJson(string category, string text, string? contact)
    {
        var o = new JsonObject
        {
            ["app"] = "bolttype",
            ["kategorie"] = category,
            ["text"] = Truncate(text.Trim(), MaxText),
            ["version"] = Brand.Version,
            ["system"] = SystemVersion,
        };
        var mail = (contact ?? "").Trim();
        if (mail.Length > 0) o["kontakt"] = mail;
        return o.ToJsonString();
    }

    static string Truncate(string s, int max) => s.Length <= max ? s : s[..max];

    /// <summary>Schickt das Feedback. Liefert null bei Erfolg, sonst eine verständliche Fehlermeldung.</summary>
    public static async Task<string?> SendAsync(string category, string text, string? contact, HttpClient? client = null, CancellationToken ct = default)
    {
        var invalid = Validate(category, text, contact);
        if (invalid != null) return invalid;
        using var req = new HttpRequestMessage(HttpMethod.Post, Endpoint)
        {
            Content = new StringContent(BuildJson(category, text, contact), Encoding.UTF8, "application/json"),
        };
        try
        {
            using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            cts.CancelAfter(TimeSpan.FromSeconds(15));
            using var res = await (client ?? Transcriber.Http).SendAsync(req, cts.Token).ConfigureAwait(false);
            if (res.IsSuccessStatusCode) return null;
            var body = await res.Content.ReadAsStringAsync(cts.Token).ConfigureAwait(false);
            try
            {
                var msg = JsonNode.Parse(body)?["error"]?.GetValue<string>();
                if (!string.IsNullOrWhiteSpace(msg)) return Truncate(msg, 200);
            }
            catch (JsonException) { }
            return $"Senden hat nicht geklappt (Fehler {(int)res.StatusCode}).";
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException or OperationCanceledException)
        {
            return "Keine Verbindung zum Feedback-Dienst. Bitte später noch einmal versuchen.";
        }
    }
}
