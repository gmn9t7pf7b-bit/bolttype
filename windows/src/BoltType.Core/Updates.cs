using System.Text.Json.Nodes;

namespace BoltType.Core;

/// <summary>Release check against the project's GitHub releases (the app downloads and verifies the installer).</summary>
public static class Updates
{
    public const string Repo = "gmn9t7pf7b-bit/bolttype";

    public sealed record Release(string Version, Uri Url, string? Sha256);

    /// <summary>Compares dotted versions numerically („1.10.0“ > „1.9.2“).</summary>
    public static bool IsNewer(string a, string b)
    {
        static int[] P(string v) => v.TrimStart('v').Split('.').Select(x => int.TryParse(new string(x.Where(char.IsDigit).ToArray()), out var n) ? n : 0).ToArray();
        var pa = P(a); var pb = P(b);
        for (var i = 0; i < Math.Max(pa.Length, pb.Length); i++)
        {
            var x = i < pa.Length ? pa[i] : 0; var y = i < pb.Length ? pb[i] : 0;
            if (x != y) return x > y;
        }
        return false;
    }

    /// <summary>Picks the Windows installer from a „latest release“ answer; only GitHub hosts, only https.</summary>
    public static Release? Parse(JsonNode? json, string assetSuffix = "-Windows-Setup.exe")
    {
        if (json?["tag_name"]?.GetValue<string>() is not string tag || json["assets"] is not JsonArray assets) return null;
        foreach (var a in assets)
        {
            if (a?["name"]?.GetValue<string>() is not string name || !name.EndsWith(assetSuffix, StringComparison.OrdinalIgnoreCase)) continue;
            if (a["browser_download_url"]?.GetValue<string>() is not string s || !Uri.TryCreate(s, UriKind.Absolute, out var u)) return null;
            if (u.Scheme != Uri.UriSchemeHttps || !(u.Host == "github.com" || u.Host.EndsWith(".githubusercontent.com"))) return null;
            var digest = a["digest"]?.GetValue<string>();
            if (digest != null && digest.StartsWith("sha256:")) digest = digest[7..];
            return new Release(tag.TrimStart('v'), u, digest?.ToLowerInvariant());
        }
        return null;
    }

    public static async Task<Release?> LatestAsync(CancellationToken ct = default)
    {
        using var req = new HttpRequestMessage(HttpMethod.Get, $"https://api.github.com/repos/{Repo}/releases/latest");
        req.Headers.Add("Accept", "application/vnd.github+json");
        req.Headers.UserAgent.ParseAdd(Brand.Id + "/" + Brand.Version);
        var json = await Transcriber.SendAsync(req, TimeSpan.FromSeconds(15), ct);
        return Parse(json);
    }
}

/// <summary>Setup snippets for MCP-capable AI assistants (Claude Code, Codex, Gemini CLI, OpenCode, generic JSON).</summary>
public static class Assistants
{
    public static readonly (string Id, string Title)[] All =
    {
        ("claude", "Claude Code"), ("codex", "Codex"), ("gemini", "Gemini CLI"), ("opencode", "OpenCode"), ("json", "Andere (JSON)"),
    };

    static string Q(string path) => "\"" + path + "\"";
    static string J(string path) => System.Text.Json.JsonSerializer.Serialize(path);

    public static string Snippet(string id, string mcpPath) => id switch
    {
        "claude" => $"claude mcp add --scope user {Brand.Id} -- {Q(mcpPath)}",
        "codex" => $"codex mcp add {Brand.Id} -- {Q(mcpPath)}",
        "gemini" => $"gemini mcp add --scope user {Brand.Id} {Q(mcpPath)}",
        "opencode" => $"{{\"mcp\":{{\"{Brand.Id}\":{{\"type\":\"local\",\"command\":[{J(mcpPath)}],\"enabled\":true}}}}}}",
        _ => $"{{\"mcpServers\":{{\"{Brand.Id}\":{{\"command\":{J(mcpPath)}}}}}}}",
    };
}
