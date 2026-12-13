namespace BoltType.Core;

public enum Provider { ElevenLabs, OpenAI, Gemini, Groq, Custom, Local }

public static class ProviderInfo
{
    public static readonly Provider[] All = Enum.GetValues<Provider>();

    public static string Title(this Provider p) => p switch
    {
        Provider.ElevenLabs => "ElevenLabs",
        Provider.OpenAI => "OpenAI",
        Provider.Gemini => "Google Gemini",
        Provider.Groq => "Groq",
        Provider.Local => "Auf dem Gerät (offline, kostenlos)",
        _ => "Eigener Endpunkt (OpenAI-kompatibel)",
    };

    /// <summary>Models for live (streaming) recognition – empty = no live support.</summary>
    public static string[] LiveModels(this Provider p) => p switch
    {
        Provider.ElevenLabs => new[] { "scribe_v3_live", "scribe_v2_realtime" },
        Provider.OpenAI => new[] { "gpt-live-transcribe", "gpt-transcribe", "gpt-realtime-whisper" },
        Provider.Gemini => new[] { "gemini-transcribe-live-1", "gemini-3.5-transcribe-live" },
        _ => Array.Empty<string>(),
    };

    /// <summary>Models for normal recognition (upload after speaking).</summary>
    public static string[] BatchModels(this Provider p) => p switch
    {
        Provider.ElevenLabs => new[] { "scribe_v3", "scribe_v2" },
        Provider.OpenAI => new[] { "gpt-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1" },
        Provider.Gemini => new[] { "gemini-3.5-flash-lite", "gemini-4-hydrogen" },
        Provider.Groq => new[] { "whisper-large-v3-turbo", "whisper-large-v3" },
        Provider.Local => new[] { LocalModel.Id },
        _ => Array.Empty<string>(),
    };

    /// <summary>Text models for post-processing – null = provider has no text models.</summary>
    public static string[]? TextModels(this Provider p) => p switch
    {
        Provider.ElevenLabs or Provider.Local => null,
        Provider.OpenAI => new[] { "gpt-5.4-nano", "gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol" },
        Provider.Gemini => new[] { "gemini-3.5-flash-lite", "gemini-4-hydrogen", "gemini-3.6-flash" },
        Provider.Groq => new[] { "llama-3.3-70b-versatile" },
        _ => Array.Empty<string>(),
    };

    /// <summary>On-device recognition needs no key.</summary>
    public static bool NeedsKey(this Provider p) => p != Provider.Local;

    public static bool SupportsLive(this Provider p) => p.LiveModels().Length > 0;
    public static bool SupportsText(this Provider p) => p.TextModels() != null;

    /// <summary>OpenAI-compatible base URL (transcription for OpenAI/Groq/custom, chat for all text providers).</summary>
    public static string OpenAIBase(this Provider p, string custom) => p switch
    {
        Provider.OpenAI => "https://api.openai.com/v1",
        Provider.Groq => "https://api.groq.com/openai/v1",
        Provider.Gemini => "https://generativelanguage.googleapis.com/v1beta/openai",
        Provider.Custom => custom,
        _ => "",
    };

    /// <summary>Model used when live recognition fails and the recording is sent as a file instead.</summary>
    public static string FallbackBatchModel(this Provider p) => p.BatchModels().FirstOrDefault() ?? "";

    public static string KeyHint(this Provider p) => p switch
    {
        Provider.ElevenLabs => "elevenlabs.io → Developers → API Keys (Recht „Speech to Text“)",
        Provider.OpenAI => "platform.openai.com → API keys",
        Provider.Gemini => "aistudio.google.com → Get API key",
        Provider.Groq => "console.groq.com → API Keys",
        Provider.Local => "Kein Key nötig",
        _ => "Key deines Endpunkts",
    };

    /// <summary>Same account names as the Mac keychain (apikey.&lt;anbieter&gt;).</summary>
    public static string KeyAccount(this Provider p) => "apikey." + p.ToString().ToLowerInvariant();
}

/// <summary>The downloadable on-device model (NVIDIA Parakeet TDT 0.6B v3, int8, via sherpa-onnx – 25 European languages incl. German).</summary>
public static class LocalModel
{
    public const string Id = "parakeet-tdt-0.6b-v3";
    public const string Folder = "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8";
    public const string Url = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2";
    /// <summary>Pinned: the download is only unpacked if it matches exactly.</summary>
    public const string Sha256 = "1495e91b59d7fc53ddca91f3431758ec99f8fa253fdb0e1e851be0f72b14b0f9";
    public const long Size = 487_211_443;
    public static readonly string[] Files = { "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt" };
}
