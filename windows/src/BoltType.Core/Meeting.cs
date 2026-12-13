using System.Globalization;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace BoltType.Core;

public sealed class MeetingSegment
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public int Speaker { get; set; }
    public double? Start { get; set; }
    public double? End { get; set; }
    public string Text { get; set; } = "";
}

public enum MeetingKind { Room, Online, File }

public sealed class Meeting
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Title { get; set; } = "Meeting";
    public DateTime Date { get; set; } = DateTime.Now;
    public double Duration { get; set; }
    public MeetingKind Kind { get; set; }
    public List<string> Speakers { get; set; } = new();
    public List<MeetingSegment> Segments { get; set; } = new();
    public string? Summary { get; set; }
    public string? LiveNotes { get; set; }
    public HistoryStatus Status { get; set; } = HistoryStatus.Done;
    public string? Error { get; set; }
    public bool HasAudio { get; set; }

    public string SpeakerName(int i) => i >= 0 && i < Speakers.Count ? Speakers[i] : $"Person {i + 1}";

    public string Markdown()
    {
        var de = CultureInfo.GetCultureInfo("de-DE");
        var sb = new StringBuilder($"# {Title}\n\n{Date.ToString("d. MMMM yyyy, HH:mm", de)} · {Math.Round(Duration / 60)} Min.\n\n");
        if (!string.IsNullOrWhiteSpace(Summary)) sb.Append(Summary).Append("\n\n");
        sb.Append("## Transkript\n\n");
        foreach (var s in Segments) sb.Append($"**{SpeakerName(s.Speaker)}:** {s.Text}\n\n");
        return sb.ToString();
    }

    public string Srt()
    {
        static string Ts(double t)
        {
            var ms = (long)Math.Round(t * 1000);
            return $"{ms / 3_600_000:00}:{ms / 60_000 % 60:00}:{ms / 1000 % 60:00},{ms % 1000:000}";
        }
        var sb = new StringBuilder();
        var n = 0;
        foreach (var s in Segments)
        {
            if (s.Start is not double a) continue;
            sb.Append($"{++n}\n{Ts(a)} --> {Ts(s.End ?? a + 3)}\n{SpeakerName(s.Speaker)}: {s.Text}\n\n");
        }
        return sb.ToString();
    }

    /// <summary>Names for the speakers found: online, index 0 is the own microphone („Ich“).</summary>
    public void NameSpeakers()
    {
        var count = Segments.Count == 0 ? 0 : Segments.Max(s => s.Speaker) + 1;
        for (var i = Speakers.Count; i < count; i++)
            Speakers.Add(Kind == MeetingKind.Online ? (i == 0 ? "Ich" : $"Person {i}") : $"Person {i + 1}");
    }
}

/// <summary>Meetings are stored encrypted like the history and follow the same retention.</summary>
public sealed class MeetingStore
{
    readonly Vault _vault;
    static readonly JsonSerializerOptions Json = new() { Converters = { new JsonStringEnumConverter() } };
    public List<Meeting> Items { get; } = new();

    public MeetingStore(Vault vault)
    {
        _vault = vault;
        foreach (var n in _vault.Names("meeting"))
        {
            try { if (_vault.Read(n) is { } d && JsonSerializer.Deserialize<Meeting>(d, Json) is { } m) Items.Add(m); }
            catch (JsonException) { }
        }
        Items.Sort((a, b) => b.Date.CompareTo(a.Date));
    }

    public void Save(Meeting m)
    {
        _vault.Write(JsonSerializer.SerializeToUtf8Bytes(m, Json), m.Id + ".meeting");
        var i = Items.FindIndex(x => x.Id == m.Id);
        if (i >= 0) Items[i] = m; else Items.Insert(0, m);
    }

    public void SaveAudio(Guid id, byte[]? mic, byte[]? system)
    {
        if (mic != null) _vault.Write(mic, id + ".mic");
        if (system != null) _vault.Write(system, id + ".sys");
    }

    public (byte[]? Mic, byte[]? System) Audio(Guid id) => (_vault.Read(id + ".mic"), _vault.Read(id + ".sys"));

    public void DropAudio(Guid id) { _vault.Remove(id + ".mic"); _vault.Remove(id + ".sys"); }

    public void Delete(Guid id)
    {
        _vault.Remove(id + ".meeting");
        DropAudio(id);
        Items.RemoveAll(x => x.Id == id);
    }

    public void Purge(TimeSpan? olderThan, DateTime? now = null)
    {
        if (olderThan is not TimeSpan span) return;
        var limit = (now ?? DateTime.Now) - span;
        foreach (var m in Items.Where(m => m.Date < limit).ToList()) Delete(m.Id);
    }
}

public sealed record Word(string Text, double Start, double End, string? Speaker);

public static class MeetingTranscriber
{
    /// <summary>ElevenLabs Scribe with speaker separation and word times. Long recordings are one upload.</summary>
    public static async Task<List<Word>> DiarizedAsync(byte[] wav, TranscriptionConfig c, bool speakers, CancellationToken ct = default)
    {
        if (string.IsNullOrEmpty(c.ApiKey)) throw TranscriptionException.NoKey();
        var model = c.Provider.BatchModels().Contains(c.Model) ? c.Model : c.Provider.FallbackBatchModel();
        using var form = new MultipartFormDataContent("bolttype-" + Guid.NewGuid().ToString("N"));
        form.Add(new StringContent(model), "model_id");
        if (c.Language.Length > 0) form.Add(new StringContent(c.Language), "language_code");
        form.Add(new StringContent("false"), "tag_audio_events");
        form.Add(new StringContent(speakers ? "true" : "false"), "diarize");
        form.Add(new StringContent("word"), "timestamps_granularity");
        var f = new ByteArrayContent(wav);
        f.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
        form.Add(f, "file", "meeting.wav");
        using var req = new HttpRequestMessage(HttpMethod.Post, "https://api.elevenlabs.io/v1/speech-to-text") { Content = form };
        req.Headers.Add("xi-api-key", c.ApiKey);
        var json = await Transcriber.SendAsync(req, TimeSpan.FromMinutes(30), ct);
        return ParseWords(json);
    }

    internal static List<Word> ParseWords(JsonNode? json)
    {
        var list = new List<Word>();
        if (json?["words"] is not JsonArray words) return list;
        foreach (var w in words)
        {
            if (w is not JsonObject o) continue;
            var type = o["type"]?.GetValue<string>() ?? "word";
            if (type != "word" || o["text"]?.GetValue<string>() is not string t) continue;
            list.Add(new Word(t, Num(o["start"]), Num(o["end"]), o["speaker_id"]?.GetValue<string>()));
        }
        return list;
    }

    static double Num(JsonNode? n) { try { return n?.GetValue<double>() ?? 0; } catch (Exception) { return 0; } }

    /// <summary>Groups words into speaker turns (new segment on speaker change or a pause > 2.5 s).</summary>
    public static List<MeetingSegment> Segments(IEnumerable<Word> words, Func<string?, int> speakerIndex)
    {
        var outList = new List<MeetingSegment>();
        foreach (var w in words)
        {
            var sp = speakerIndex(w.Speaker);
            var last = outList.LastOrDefault();
            if (last != null && last.Speaker == sp && w.Start - (last.End ?? w.Start) < 2.5)
            {
                last.Text += " " + w.Text;
                last.End = w.End;
            }
            else outList.Add(new MeetingSegment { Speaker = sp, Start = w.Start, End = w.End, Text = w.Text });
        }
        foreach (var s in outList) s.Text = Regex.Replace(s.Text, " ([.,!?;:])", "$1");
        return outList;
    }

    static HashSet<string> WordSet(string t) =>
        Regex.Split(t.ToLowerInvariant(), "[^\\p{L}\\p{N}]+").Where(x => x.Length > 0).ToHashSet();

    /// <summary>The microphone also hears the loudspeakers: an own segment that repeats what others said at the same time is an echo.</summary>
    public static bool IsEcho(MeetingSegment s, IEnumerable<MeetingSegment> others)
    {
        var mine = WordSet(s.Text);
        if (mine.Count == 0 || s.Start is not double a || s.End is not double b) return false;
        foreach (var o in others)
        {
            if (o.Start is not double oa || o.End is not double ob || oa >= b + 1.5 || ob <= a - 1.5) continue;
            var theirs = WordSet(o.Text);
            if ((double)mine.Count(theirs.Contains) / mine.Count >= 0.6) return true;
        }
        return false;
    }

    /// <summary>Online: microphone = „Ich“ (0), system audio told apart by voice (1…). Room: all from the microphone.</summary>
    public static List<MeetingSegment> Merge(MeetingKind kind, List<Word> micWords, List<Word> systemWords)
    {
        var ids = new Dictionary<string, int>();
        if (kind == MeetingKind.Online)
        {
            var others = Segments(systemWords, sp =>
            {
                var k = sp ?? "?";
                if (!ids.TryGetValue(k, out var i)) ids[k] = i = ids.Count + 1;
                return i;
            });
            var mine = Segments(micWords, _ => 0).Where(s => !IsEcho(s, others));
            return mine.Concat(others).OrderBy(s => s.Start ?? 0).ToList();
        }
        return Segments(micWords, sp =>
        {
            var k = sp ?? "?";
            if (!ids.TryGetValue(k, out var i)) ids[k] = i = ids.Count;
            return i;
        });
    }

    /// <summary>Providers without one big upload: 10-minute pieces, one after another.</summary>
    public static async Task<string> LongAsync(byte[] pcm, TranscriptionConfig c, CancellationToken ct = default)
    {
        const int chunk = Wav.SampleRate * 2 * 600;
        var parts = new List<string>();
        for (var off = 0; off < pcm.Length; off += chunk)
        {
            var len = Math.Min(chunk, pcm.Length - off);
            if (len < Wav.SampleRate) break; // < 0.5 s
            var t = await Transcriber.TranscribeAsync(Wav.FromPcm16(pcm.AsSpan(off, len)), c, ct);
            if (t.Length > 0) parts.Add(t);
        }
        return string.Join(" ", parts);
    }
}
