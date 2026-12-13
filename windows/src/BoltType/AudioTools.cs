using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;
using BoltType.Core;

namespace BoltType;

/// <summary>Mutes the speakers while you dictate (music, videos) and restores the previous state afterwards.</summary>
internal sealed class OutputMuter
{
    bool? _was;

    public void Mute()
    {
        try
        {
            using var en = new MMDeviceEnumerator();
            using var dev = en.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
            if (_was == null) _was = dev.AudioEndpointVolume.Mute;
            dev.AudioEndpointVolume.Mute = true;
        }
        catch (Exception) { _was = null; }
    }

    public void Restore()
    {
        if (_was is not bool was) return;
        _was = null;
        try
        {
            using var en = new MMDeviceEnumerator();
            using var dev = en.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
            dev.AudioEndpointVolume.Mute = was;
        }
        catch (Exception) { }
    }
}

internal static class AudioFile
{
    /// <summary>Any audio file Windows can play (mp3, m4a, wav, wma, aac …) → 16 kHz mono PCM16, max. 4 hours.</summary>
    public static Task<byte[]> Pcm16kAsync(string path) => Task.Run(() =>
    {
        using var reader = new MediaFoundationReader(path);
        if (reader.TotalTime > TimeSpan.FromHours(4)) throw new InvalidOperationException("Datei länger als 4 Stunden.");
        ISampleProvider sp = reader.ToSampleProvider();
        if (sp.WaveFormat.Channels == 2) sp = new StereoToMonoSampleProvider(sp) { LeftVolume = 0.5f, RightVolume = 0.5f };
        else if (sp.WaveFormat.Channels > 2) sp = new MonoMix(sp);
        if (sp.WaveFormat.SampleRate != Wav.SampleRate) sp = new WdlResamplingSampleProvider(sp, Wav.SampleRate);
        return ToPcm16(sp);
    });

    public static byte[] ToPcm16(ISampleProvider sp)
    {
        using var ms = new MemoryStream();
        var buf = new float[Wav.SampleRate];
        int n;
        while ((n = sp.Read(buf, 0, buf.Length)) > 0)
        {
            for (var i = 0; i < n; i++)
            {
                var v = (short)Math.Clamp(buf[i] * 32767f, short.MinValue, short.MaxValue);
                ms.WriteByte((byte)v); ms.WriteByte((byte)(v >> 8));
            }
        }
        return ms.ToArray();
    }

    public static float[] ToFloat(ReadOnlySpan<byte> pcm16)
    {
        var f = new float[pcm16.Length / 2];
        for (var i = 0; i < f.Length; i++) f[i] = (short)(pcm16[2 * i] | (pcm16[2 * i + 1] << 8)) / 32768f;
        return f;
    }
}

/// <summary>Records what Windows plays (Teams, Zoom, Meet …) via WASAPI loopback as 16 kHz mono PCM16. No permission prompt needed.</summary>
internal sealed class SystemAudioRecorder : IDisposable
{
    WasapiLoopbackCapture? _cap;
    readonly object _lock = new();
    readonly MemoryStream _pcm = new();
    BufferedWaveProvider? _buffer;
    ISampleProvider? _chain;
    const long MaxBytes = 16000L * 2 * 3600 * 4;
    public event Action<float>? Level;

    public void Start()
    {
        var cap = new WasapiLoopbackCapture();
        _buffer = new BufferedWaveProvider(cap.WaveFormat) { DiscardOnBufferOverflow = true, BufferDuration = TimeSpan.FromSeconds(5), ReadFully = false };
        ISampleProvider sp = _buffer.ToSampleProvider();
        if (sp.WaveFormat.Channels == 2) sp = new StereoToMonoSampleProvider(sp) { LeftVolume = 0.5f, RightVolume = 0.5f };
        else if (sp.WaveFormat.Channels > 2) sp = new MonoMix(sp);
        if (sp.WaveFormat.SampleRate != Wav.SampleRate) sp = new WdlResamplingSampleProvider(sp, Wav.SampleRate);
        _chain = sp;
        cap.DataAvailable += (_, e) =>
        {
            _buffer.AddSamples(e.Buffer, 0, e.BytesRecorded);
            var pcm = AudioFile.ToPcm16(new Drain(_chain));
            if (pcm.Length == 0) return;
            lock (_lock) { if (_pcm.Length < MaxBytes) _pcm.Write(pcm); }
            Level?.Invoke(Wav.Level(pcm));
        };
        cap.StartRecording();
        _cap = cap;
    }

    public byte[] Snapshot(int offset)
    {
        lock (_lock)
        {
            var all = _pcm.GetBuffer();
            var len = (int)_pcm.Length;
            return offset < len ? all.AsSpan(offset, len - offset).ToArray() : Array.Empty<byte>();
        }
    }

    public byte[] Stop()
    {
        try { _cap?.StopRecording(); } catch (Exception) { }
        _cap?.Dispose();
        _cap = null;
        lock (_lock) return _pcm.ToArray();
    }

    public void Dispose() { try { _cap?.Dispose(); } catch (Exception) { } }

    /// <summary>Reads only what is buffered right now (the loopback stream is pushed, not pulled).</summary>
    sealed class Drain(ISampleProvider src) : ISampleProvider
    {
        public WaveFormat WaveFormat => src.WaveFormat;
        public int Read(float[] buffer, int offset, int count) => src.Read(buffer, offset, count);
    }

}

/// <summary>Downmix for more than two channels.</summary>
internal sealed class MonoMix(ISampleProvider src) : ISampleProvider
{
    readonly int _ch = src.WaveFormat.Channels;
    float[] _tmp = Array.Empty<float>();
    public WaveFormat WaveFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(src.WaveFormat.SampleRate, 1);
    public int Read(float[] buffer, int offset, int count)
    {
        if (_tmp.Length < count * _ch) _tmp = new float[count * _ch];
        var n = src.Read(_tmp, 0, count * _ch) / _ch;
        for (var i = 0; i < n; i++)
        {
            float s = 0;
            for (var c = 0; c < _ch; c++) s += _tmp[i * _ch + c];
            buffer[offset + i] = s / _ch;
        }
        return n;
    }
}

/// <summary>Reads questions aloud with the Windows voice (offline).</summary>
internal sealed class Speaker : IDisposable
{
    System.Speech.Synthesis.SpeechSynthesizer? _synth;

    public void Speak(string text, string language)
    {
        Stop();
        try
        {
            var s = new System.Speech.Synthesis.SpeechSynthesizer();
            s.SetOutputToDefaultAudioDevice();
            var culture = language == "en" ? "en" : "de";
            foreach (var v in s.GetInstalledVoices())
                if (v.Enabled && v.VoiceInfo.Culture.TwoLetterISOLanguageName == culture) { s.SelectVoice(v.VoiceInfo.Name); break; }
            s.SpeakAsync(text);
            _synth = s;
        }
        catch (Exception) { }
    }

    public void Stop()
    {
        try { _synth?.SpeakAsyncCancelAll(); _synth?.Dispose(); } catch (Exception) { }
        _synth = null;
    }

    public void Dispose() => Stop();
}
