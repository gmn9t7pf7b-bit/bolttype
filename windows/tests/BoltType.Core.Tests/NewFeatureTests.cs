using System.Text.Json.Nodes;
using BoltType.Core;
using Xunit;

namespace BoltType.Core.Tests;

public class TextRulesTests
{
    static readonly TextRules.Config C = new(
        new[] { new Replacement { From = "n acht n", To = "n8n" }, new Replacement { From = "jojo world", To = "jojuworld" }, new Replacement { From = "preis", To = "$5" } },
        true, Spelling.Swiss);

    [Theory]
    [InlineData("Treffen um sechzehn Uhr fünfundvierzig bis siebzehn Uhr fünf", "Treffen um 16:45 Uhr bis 17:05 Uhr")]
    [InlineData("Ich kaufe eine Uhr und komme um 9 Uhr 30", "Ich kaufe eine Uhr und komme um 9:30 Uhr")]
    [InlineData("Wir nutzen N-acht-N und jojo world, das ist groß", "Wir nutzen n8n und jojuworld, das ist gross")]
    [InlineData("um drei Uhr nachmittags", "um 3 Uhr nachmittags")]
    [InlineData("Der Preis und die Preisliste", "Der $5 und die Preisliste")]
    public void Applies_rules(string input, string expected) => Assert.Equal(expected, TextRules.Apply(input, C));

    [Fact]
    public void Numbers() 
    {
        Assert.Equal(45, TextRules.Number("fünfundvierzig"));
        Assert.Equal(12, TextRules.Number("zwölf"));
        Assert.Null(TextRules.Number("hallo"));
    }
}

sealed class XorProtector : IProtector
{
    public byte[] Protect(byte[] p) => p.Select(b => (byte)(b ^ 0x5A)).ToArray();
    public byte[]? Unprotect(byte[] c) => Protect(c);
}

public class HistoryTests
{
    [Fact]
    public void Stores_encrypted_purges_and_reloads()
    {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var store = new HistoryStore(new Vault(dir, new XorProtector()));
        var old = new HistoryItem { Text = "alt geheim", Date = DateTime.Now.AddDays(-3) };
        var fresh = new HistoryItem { Text = "neu geheim", Status = HistoryStatus.Failed };
        store.Save(old);
        store.Save(fresh, audio: new byte[] { 1, 2, 3 });
        foreach (var f in Directory.GetFiles(dir)) Assert.DoesNotContain("geheim", File.ReadAllText(f));
        Assert.True(store.Items.First(i => i.Id == fresh.Id).HasAudio);
        store.Purge(HistoryRetention.Day1.Span());
        var again = new HistoryStore(new Vault(dir, new XorProtector()));
        Assert.Single(again.Items);
        Assert.Equal(new byte[] { 1, 2, 3 }, again.Audio(fresh.Id));
        again.DropAudio(fresh.Id);
        Assert.Null(again.Audio(fresh.Id));
        Assert.Null(HistoryRetention.Forever.Span());
        Assert.Equal(TimeSpan.FromSeconds(15), HistoryStore.RetryDelay(1));
        Assert.Null(HistoryStore.RetryDelay(6));
    }
}

public class MeetingTests
{
    static Word W(string t, double s, string? sp = null) => new(t, s, s + 0.4, sp);

    [Fact]
    public void Online_merge_names_and_drops_echo()
    {
        var sys = new List<Word> { W("Hallo", 0, "a"), W("zusammen", 0.5, "a"), W("Wie", 3.5, "b"), W("geht's?", 4, "b") };
        var mic = new List<Word> { W("hallo", 0.2), W("zusammen", 0.7), W("Gut", 6), W("danke", 6.4), W(".", 6.8) };
        var segs = MeetingTranscriber.Merge(MeetingKind.Online, mic, sys);
        Assert.Equal(3, segs.Count);
        Assert.Equal(1, segs[0].Speaker);
        Assert.Equal(2, segs[1].Speaker);
        Assert.Equal(0, segs[2].Speaker);
        Assert.Equal("Gut danke.", segs[2].Text);
        var m = new Meeting { Kind = MeetingKind.Online, Segments = segs, Title = "Test" };
        m.NameSpeakers();
        Assert.Equal(new[] { "Ich", "Person 1", "Person 2" }, m.Speakers);
        Assert.Contains("**Ich:** Gut danke.", m.Markdown());
        Assert.Contains("00:00:06,000 --> ", m.Srt());
    }

    [Fact]
    public void Parses_elevenlabs_words()
    {
        var json = JsonNode.Parse("{\"words\":[{\"text\":\"Hi\",\"start\":0.1,\"end\":0.3,\"type\":\"word\",\"speaker_id\":\"speaker_0\"},{\"text\":\" \",\"type\":\"spacing\"}]}");
        var w = MeetingTranscriber.ParseWords(json);
        Assert.Single(w);
        Assert.Equal("speaker_0", w[0].Speaker);
    }

    [Fact]
    public void Store_roundtrip_and_purge()
    {
        var dir = Directory.CreateTempSubdirectory().FullName;
        var s = new MeetingStore(new Vault(dir, new XorProtector()));
        var m = new Meeting { Title = "Planung", Date = DateTime.Now.AddDays(-2) };
        s.Save(m);
        s.SaveAudio(m.Id, new byte[] { 9 }, null);
        Assert.Equal(new byte[] { 9 }, new MeetingStore(new Vault(dir, new XorProtector())).Audio(m.Id).Mic);
        s.Purge(TimeSpan.FromDays(1));
        Assert.Empty(new MeetingStore(new Vault(dir, new XorProtector())).Items);
        Assert.Empty(Directory.GetFiles(dir));
    }
}

public class UpdateTests
{
    [Theory]
    [InlineData("1.10.0", "1.9.2", true)]
    [InlineData("v1.2", "1.2.0", false)]
    [InlineData("1.2.1", "1.2", true)]
    public void Versions(string a, string b, bool newer) => Assert.Equal(newer, Updates.IsNewer(a, b));

    [Fact]
    public void Picks_windows_asset_from_github_only()
    {
        var ok = JsonNode.Parse("{\"tag_name\":\"v1.3.0\",\"assets\":[{\"name\":\"BoltType-1.3.0-macOS.dmg\",\"browser_download_url\":\"https://github.com/x/y/a.dmg\"},{\"name\":\"BoltType-1.3.0-Windows-Setup.exe\",\"browser_download_url\":\"https://github.com/x/y/s.exe\",\"digest\":\"sha256:ABC\"}]}");
        var r = Updates.Parse(ok)!;
        Assert.Equal("1.3.0", r.Version);
        Assert.Equal("abc", r.Sha256);
        var evil = JsonNode.Parse("{\"tag_name\":\"v9\",\"assets\":[{\"name\":\"R-Windows-Setup.exe\",\"browser_download_url\":\"https://evil.example/s.exe\"}]}");
        Assert.Null(Updates.Parse(evil));
    }

    [Fact]
    public void Assistant_snippets_quote_paths()
    {
        var p = @"C:\Users\A B\AppData\Local\Programs\BoltType\bolttype-mcp.exe";
        Assert.Equal($"codex mcp add bolttype -- \"{p}\"", Assistants.Snippet("codex", p));
        Assert.NotNull(JsonNode.Parse(Assistants.Snippet("opencode", p)));
        Assert.Equal(p, JsonNode.Parse(Assistants.Snippet("json", p))!["mcpServers"]!["bolttype"]!["command"]!.GetValue<string>());
    }
}
