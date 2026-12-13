using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;
using BoltType.Core;
using SherpaOnnx;

namespace BoltType;

/// <summary>
/// Speech recognition on this PC: NVIDIA Parakeet TDT v3 (int8) via sherpa-onnx, runs on the CPU, no internet after the
/// one-time download (~490 MB, SHA-256 pinned). Windows has no good built-in dictation API for apps, so this is the offline option.
/// </summary>
internal static class LocalRecognizer
{
    static readonly object Gate = new();
    static OfflineRecognizer? _rec;

    static string ModelsDir => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Brand.Name, "models");
    static string ModelDir => Path.Combine(ModelsDir, LocalModel.Folder);
    static string F(string name) => Path.Combine(ModelDir, name);

    public static bool IsInstalled => LocalModel.Files.All(f => File.Exists(F(f)));

    public static void Register() => Transcriber.LocalEngine = (wav, lang, ct) => Task.Run(() => Transcribe(wav), ct);

    public static async Task InstallAsync(IProgress<double> progress, CancellationToken ct)
    {
        Directory.CreateDirectory(ModelsDir);
        var archive = Path.Combine(ModelsDir, "download.tar.bz2");
        try
        {
            using (var http = new HttpClient(new SocketsHttpHandler { AllowAutoRedirect = true, MaxAutomaticRedirections = 5 }) { Timeout = Timeout.InfiniteTimeSpan })
            using (var resp = await http.GetAsync(LocalModel.Url, HttpCompletionOption.ResponseHeadersRead, ct))
            {
                resp.EnsureSuccessStatusCode();
                // Redirects may only stay on GitHub's own hosts.
                var host = resp.RequestMessage?.RequestUri?.Host ?? "";
                if (resp.RequestMessage?.RequestUri?.Scheme != "https" || !(host == "github.com" || host.EndsWith(".githubusercontent.com")))
                    throw new InvalidOperationException("Download von unerwarteter Adresse abgebrochen.");
                await using var src = await resp.Content.ReadAsStreamAsync(ct);
                await using var dst = File.Create(archive);
                using var sha = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                var buf = new byte[1 << 16];
                long total = 0;
                int n;
                while ((n = await src.ReadAsync(buf, ct)) > 0)
                {
                    await dst.WriteAsync(buf.AsMemory(0, n), ct);
                    sha.AppendData(buf, 0, n);
                    total += n;
                    if (total > LocalModel.Size + 1024) throw new InvalidOperationException("Download größer als erwartet – abgebrochen.");
                    progress.Report((double)total / LocalModel.Size);
                }
                if (Convert.ToHexString(sha.GetHashAndReset()).ToLowerInvariant() != LocalModel.Sha256)
                    throw new InvalidOperationException("Prüfsumme des Modells stimmt nicht – abgebrochen.");
            }
            // Windows' own tar (bsdtar) unpacks .tar.bz2 and refuses absolute paths and „..“.
            var tar = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "tar.exe");
            var psi = new ProcessStartInfo(tar) { UseShellExecute = false, CreateNoWindow = true };
            foreach (var a in new[] { "-xjf", archive, "-C", ModelsDir }) psi.ArgumentList.Add(a);
            using var p = Process.Start(psi) ?? throw new InvalidOperationException("Entpacken fehlgeschlagen.");
            await p.WaitForExitAsync(ct);
            if (p.ExitCode != 0 || !IsInstalled) throw new InvalidOperationException("Entpacken fehlgeschlagen.");
        }
        finally
        {
            try { File.Delete(archive); } catch (Exception) { }
        }
    }

    public static void Uninstall()
    {
        lock (Gate) { _rec?.Dispose(); _rec = null; }
        try { if (Directory.Exists(ModelDir)) Directory.Delete(ModelDir, recursive: true); } catch (Exception) { }
    }

    static OfflineRecognizer Recognizer()
    {
        if (_rec != null) return _rec;
        if (!IsInstalled) throw new TranscriptionException("Modell für die Erkennung auf dem Gerät fehlt (Einstellungen → Erkennung → Installieren).");
        var c = new OfflineRecognizerConfig();
        c.FeatConfig.SampleRate = Wav.SampleRate;
        c.FeatConfig.FeatureDim = 80;
        c.ModelConfig.Transducer.Encoder = F("encoder.int8.onnx");
        c.ModelConfig.Transducer.Decoder = F("decoder.int8.onnx");
        c.ModelConfig.Transducer.Joiner = F("joiner.int8.onnx");
        c.ModelConfig.Tokens = F("tokens.txt");
        c.ModelConfig.ModelType = "nemo_transducer";
        c.ModelConfig.NumThreads = Math.Clamp(Environment.ProcessorCount / 2, 1, 8);
        c.ModelConfig.Debug = 0;
        c.DecodingMethod = "greedy_search";
        _rec = new OfflineRecognizer(c);
        return _rec;
    }

    /// <summary>Loads the model ahead of time (first dictation is then fast).</summary>
    public static void Prewarm() => Task.Run(() => { try { lock (Gate) Recognizer(); } catch (Exception) { } });

    public static string Transcribe(byte[] wav)
    {
        var samples = AudioFile.ToFloat(wav.AsSpan(Math.Min(44, wav.Length)));
        lock (Gate)
        {
            var rec = Recognizer();
            using var s = rec.CreateStream();
            s.AcceptWaveform(Wav.SampleRate, samples);
            rec.Decode(s);
            return s.Result.Text.Trim();
        }
    }

    // ---------- device check ----------

    public sealed record Device(string Cpu, int Cores, int MemoryGb, int FreeDiskGb, string Os);

    public static Device Check()
    {
        string cpu = "";
        try { cpu = (Registry.GetValue(@"HKEY_LOCAL_MACHINE\HARDWARE\DESCRIPTION\System\CentralProcessor\0", "ProcessorNameString", "") as string ?? "").Trim(); } catch (Exception) { }
        var mem = (int)(GC.GetGCMemoryInfo().TotalAvailableMemoryBytes / 1_073_741_824);
        long free = 0;
        try { free = new DriveInfo(Path.GetPathRoot(ModelsDir) ?? "C:\\").AvailableFreeSpace; } catch (Exception) { }
        return new Device(cpu, Environment.ProcessorCount, mem, (int)(free / 1_000_000_000), Environment.OSVersion.VersionString);
    }

    /// <summary>Rough advice before downloading.</summary>
    public static string Advice(Device d) =>
        d.MemoryGb < 4 ? "Zu wenig Arbeitsspeicher (mind. 4 GB) – Cloud empfohlen."
        : d.FreeDiskGb < 2 ? "Zu wenig freier Speicher (mind. 2 GB)."
        : d.Cores >= 8 ? "Gut geeignet – Diktate meist in unter einer Sekunde."
        : d.Cores >= 4 ? "Geeignet – kurze Wartezeit nach dem Sprechen."
        : "Langsamer Rechner – eher Cloud verwenden.";

    /// <summary>Speaks a test sentence with the Windows voice, recognizes it locally and measures the time.</summary>
    public static Task<(double Seconds, double Audio, string Text)> BenchmarkAsync(string language) => Task.Run(() =>
    {
        var sentence = language == "en"
            ? "This is a short test of speech recognition on this computer. It should be fast and private."
            : "Das ist ein kurzer Test der Spracherkennung auf diesem Computer. Sie soll schnell und privat sein.";
        using var ms = new MemoryStream();
        using (var synth = new System.Speech.Synthesis.SpeechSynthesizer())
        {
            var culture = language == "en" ? "en" : "de";
            foreach (var v in synth.GetInstalledVoices())
                if (v.Enabled && v.VoiceInfo.Culture.TwoLetterISOLanguageName == culture) { synth.SelectVoice(v.VoiceInfo.Name); break; }
            synth.SetOutputToAudioStream(ms, new System.Speech.AudioFormat.SpeechAudioFormatInfo(Wav.SampleRate,
                System.Speech.AudioFormat.AudioBitsPerSample.Sixteen, System.Speech.AudioFormat.AudioChannel.Mono));
            synth.Speak(sentence);
        }
        var pcm = ms.ToArray();
        lock (Gate) Recognizer(); // loading is not part of the measurement
        var sw = Stopwatch.StartNew();
        var text = Transcribe(Wav.FromPcm16(pcm));
        return (sw.Elapsed.TotalSeconds, pcm.Length / 32000.0, text);
    });
}
