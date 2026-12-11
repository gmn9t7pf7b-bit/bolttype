using System;
using System.IO;
using NAudio.Wave;
using Riffex.Core;

namespace Riffex;

/// <summary>Records the default microphone as 16 kHz mono PCM16 (Windows resamples) and reports a 0…1 level.</summary>
internal sealed class AudioRecorder
{
    public sealed record Result(byte[] Wav, double Seconds, float Peak);

    public event Action<float>? Level;
    /// <summary>PCM16 chunks for live streaming (recorder thread).</summary>
    public Action<byte[]>? Chunk;

    WaveInEvent? _wave;
    readonly object _lock = new();
    MemoryStream _pcm = new();
    float _peak;
    const int MaxBytes = 16000 * 2 * 60 * 12; // 12 minutes, below the 25 MB API limit

    public bool IsRunning => _wave != null;

    public void Start()
    {
        Cancel();
        if (WaveInEvent.DeviceCount == 0) throw new InvalidOperationException("Kein Mikrofon gefunden.");
        var w = new WaveInEvent { WaveFormat = new WaveFormat(Wav.SampleRate, 16, 1), BufferMilliseconds = 50, NumberOfBuffers = 4 };
        lock (_lock) { _pcm = new MemoryStream(); _peak = 0; }
        w.DataAvailable += OnData;
        try
        {
            w.StartRecording();
        }
        catch (Exception)
        {
            w.Dispose();
            throw new InvalidOperationException("Mikrofon nicht verfügbar – Windows-Einstellungen → Datenschutz → Mikrofon → „Desktop-Apps Zugriff erlauben“.");
        }
        _wave = w;
    }

    void OnData(object? sender, WaveInEventArgs e)
    {
        var data = e.Buffer.AsSpan(0, e.BytesRecorded);
        var level = Core.Wav.Level(data);
        byte[]? chunk = null;
        lock (_lock)
        {
            if (level > _peak) _peak = level;
            if (_pcm.Length < MaxBytes)
            {
                _pcm.Write(data);
                chunk = data.ToArray();
            }
        }
        if (chunk != null) Chunk?.Invoke(chunk);
        Level?.Invoke(level);
    }

    public Result? Stop()
    {
        var w = _wave;
        if (w == null) return null;
        _wave = null;
        w.DataAvailable -= OnData;
        try { w.StopRecording(); } catch (Exception) { }
        w.Dispose();
        byte[] data; float peak;
        lock (_lock) { data = _pcm.ToArray(); peak = _peak; _pcm = new MemoryStream(); }
        return new Result(Core.Wav.FromPcm16(data), data.Length / 32000.0, peak);
    }

    public void Cancel()
    {
        var w = _wave;
        if (w == null) return;
        _wave = null;
        w.DataAvailable -= OnData;
        try { w.StopRecording(); } catch (Exception) { }
        w.Dispose();
        lock (_lock) _pcm = new MemoryStream();
    }
}
