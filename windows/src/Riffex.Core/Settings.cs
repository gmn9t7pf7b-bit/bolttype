using System.Text.Json;
using System.Text.Json.Serialization;

namespace Riffex.Core;

public enum OrbVisibility { Always, Active }

/// <summary>Toggle shortcut: Win32 modifier flags (MOD_ALT=1, MOD_CONTROL=2, MOD_SHIFT=4, MOD_WIN=8) + virtual key.</summary>
public sealed record HotkeySpec(uint Modifiers, uint VirtualKey, string Display)
{
    public static readonly HotkeySpec Default = new(0x0002 | 0x0001, 0x44, "Strg+Alt+D");
}

/// <summary>
/// Plain settings (no secrets – API keys live in the Windows Credential Manager).
/// Stored as JSON in %APPDATA%\Riffex\settings.json.
/// </summary>
public sealed class AppSettings
{
    public SttMode SttMode { get; set; } = SttMode.Live;
    public Provider Provider { get; set; } = Provider.ElevenLabs;
    public string Model { get; set; } = "scribe_v3_live";
    public bool PostEnabled { get; set; } = true;
    public Provider PostProvider { get; set; } = Provider.OpenAI;
    public string PostModel { get; set; } = "gpt-6-luna";
    public string PostPrompt { get; set; } = PostProcessor.DefaultPrompt;
    public string CustomBaseUrl { get; set; } = "";
    public string Language { get; set; } = "de";
    public string Vocabulary { get; set; } = "";
    /// <summary>Hold-to-talk key: "RightCtrl", "RightShift", "RightAlt", "None".</summary>
    public string HoldKey { get; set; } = "RightCtrl";
    public HotkeySpec? ToggleHotkey { get; set; } = HotkeySpec.Default;
    public double OrbSize { get; set; } = 40;
    public double IdleOpacity { get; set; } = 0.9;
    public OrbVisibility OrbVisibility { get; set; } = OrbVisibility.Always;
    public double? OrbX { get; set; }
    public double? OrbY { get; set; }
    public bool Sounds { get; set; } = true;
    public bool RestoreClipboard { get; set; } = true;
    public int McpPort { get; set; } = 51190;
    public bool SetupDone { get; set; }

    [JsonIgnore] public string BaseUrl => Provider.OpenAIBase(CustomBaseUrl);
    [JsonIgnore] public string[] SttModels => SttMode == SttMode.Live ? Provider.LiveModels() : Provider.BatchModels();
    /// <summary>Live only where the chosen provider can stream.</summary>
    [JsonIgnore] public bool UseLive => SttMode == SttMode.Live && Provider.SupportsLive();

    /// <summary>Keeps provider/model consistent after a change (same rules as the Mac app).</summary>
    public void Normalize()
    {
        if (SttMode == SttMode.Live && !Provider.SupportsLive()) Provider = Provider.ElevenLabs;
        var list = SttModels;
        if (list.Length > 0 && !list.Contains(Model)) Model = list[0];
        if (!PostProvider.SupportsText()) PostProvider = Provider.OpenAI;
        var text = PostProvider.TextModels();
        if (text is { Length: > 0 } && !text.Contains(PostModel)) PostModel = text[0];
        OrbSize = Math.Clamp(OrbSize, 26, 72);
        IdleOpacity = Math.Clamp(IdleOpacity, 0.2, 1);
        if (McpPort is < 1024 or > 65535) McpPort = 51190;
        if (Language.Length > 10) Language = "de";
    }

    static readonly JsonSerializerOptions Json = new()
    {
        WriteIndented = true,
        Converters = { new JsonStringEnumConverter() },
    };

    public static AppSettings Load(string path)
    {
        try
        {
            if (File.Exists(path))
            {
                var s = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(path), Json) ?? new AppSettings();
                s.Normalize();
                return s;
            }
        }
        catch (Exception) { /* kaputte Datei → Standardwerte */ }
        return new AppSettings();
    }

    public void Save(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var tmp = path + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(this, Json));
        File.Move(tmp, path, overwrite: true);
    }
}
