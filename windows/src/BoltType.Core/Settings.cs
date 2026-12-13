using System.Text.Json;
using System.Text.Json.Serialization;

namespace BoltType.Core;

public enum OrbVisibility { Always, Active }

/// <summary>Toggle shortcut: Win32 modifier flags (MOD_ALT=1, MOD_CONTROL=2, MOD_SHIFT=4, MOD_WIN=8) + virtual key.</summary>
public sealed record HotkeySpec(uint Modifiers, uint VirtualKey, string Display)
{
    public static readonly HotkeySpec Default = new(0x0002 | 0x0001, 0x44, "Strg+Alt+D");
}

/// <summary>
/// Plain settings (no secrets – API keys live in the Windows Credential Manager).
/// Stored as JSON in %APPDATA%\BoltType\settings.json.
/// </summary>
public sealed class AppSettings
{
    public Provider Provider { get; set; } = Provider.ElevenLabs;
    public string Model { get; set; } = "scribe_v3_live";
    /// <summary>Writing modes (each with its own prompt and optional shortcut); the default one is used by hold key + main shortcut.</summary>
    public List<DictationMode> Modes { get; set; } = DictationMode.Defaults();
    public string DefaultModeId { get; set; } = "clean";
    public Provider PostProvider { get; set; } = Provider.OpenAI;
    public string PostModel { get; set; } = "gpt-5.4-nano";
    /// <summary>Old settings (before modes) – read once, migrated, never written again.</summary>
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public bool? PostEnabled { get; set; }
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] public string? PostPrompt { get; set; }
    public List<Replacement> Replacements { get; set; } = new();
    public bool TimesAsDigits { get; set; } = true;
    public Spelling Spelling { get; set; } =
        System.Globalization.RegionInfo.CurrentRegion.TwoLetterISORegionName is "CH" or "LI" ? Spelling.Swiss : Spelling.Standard;
    public HistoryRetention Retention { get; set; } = HistoryRetention.Day1;
    public bool KeepAudio { get; set; } = true;
    public bool SpeakQuestions { get; set; }
    public bool MuteWhileRecording { get; set; }
    public bool CheckUpdates { get; set; } = true;
    public bool MeetingSummary { get; set; } = true;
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
    /// <summary>Live = the chosen model is a streaming model (the model decides, no separate switch).</summary>
    [JsonIgnore] public bool UseLive => Provider.LiveModels().Contains(Model);
    [JsonIgnore] public DictationMode DefaultMode => Mode(DefaultModeId) ?? Modes.FirstOrDefault() ?? DictationMode.Defaults()[1];
    public DictationMode? Mode(string? id) => id == null ? null : Modes.FirstOrDefault(m => m.Id == id);
    [JsonIgnore] public TextRules.Config TextRules => new(Replacements, TimesAsDigits, Spelling);

    /// <summary>Keeps provider/model consistent after a change (same rules as the Mac app).</summary>
    public void Normalize()
    {
        // Migration from the single post-processing switch to modes.
        if (PostEnabled is bool enabled)
        {
            var clean = Mode("clean");
            if (clean != null && PostPrompt is { Length: > 0 } pp && pp != PostProcessor.DefaultPrompt) clean.Prompt = pp;
            DefaultModeId = enabled ? "clean" : "exact";
            PostEnabled = null;
            PostPrompt = null;
        }
        if (Modes.Count == 0) Modes = DictationMode.Defaults();
        if (Mode(DefaultModeId) == null) DefaultModeId = Modes[0].Id;
        var list = Provider.LiveModels().Concat(Provider.BatchModels()).ToArray();
        if (Provider != Provider.Custom && list.Length > 0 && !list.Contains(Model)) Model = list[0];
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
