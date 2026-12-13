using System;
using System.IO;
using System.Media;

namespace BoltType;

/// <summary>
/// Soft start/stop chimes generated in memory (no sound files to ship): two bell notes, rising E5→B5 on start,
/// falling B5→E5 on stop, with a gentle attack, slight beating and a short room echo.
/// Same synthesis as the Mac app (Sources/Murmel/Chimes.swift).
/// </summary>
internal static class Sounds
{
    const int SampleRate = 44100;
    const double E5 = 659.25, B5 = 987.77;

    static readonly byte[] StartWav = Render(new[] { (E5, 0.0, 0.8), (B5, 0.075, 1.0) });
    static readonly byte[] StopWav = Render(new[] { (B5, 0.0, 0.8), (E5, 0.075, 0.85) });

    public static void Start() => Play(StartWav);
    public static void Stop() => Play(StopWav);

    static void Play(byte[] wav)
    {
        try { new SoundPlayer(new MemoryStream(wav)).Play(); } catch (Exception) { }
    }

    static byte[] Render((double f, double t0, double amp)[] notes, double length = 0.75, double volume = 0.22)
    {
        int n = (int)(SampleRate * length);
        var buf = new double[n];
        var partials = new (double ratio, double gain, double tau)[] { (1.0, 1.0, 0.22), (1.0035, 0.35, 0.22), (2.0, 0.22, 0.09), (3.0, 0.06, 0.04) };
        foreach (var (f, t0, amp) in notes)
        {
            for (int i = (int)(t0 * SampleRate); i < n; i++)
            {
                double t = (double)i / SampleRate - t0;
                double attack = 0.5 - 0.5 * Math.Cos(Math.PI * Math.Min(1, t / 0.006));
                double v = 0;
                foreach (var p in partials) v += p.gain * Math.Sin(2 * Math.PI * f * p.ratio * t) * Math.Exp(-t / p.tau);
                buf[i] += amp * attack * v;
            }
        }
        var rev = (double[])buf.Clone();
        foreach (var (d, g) in new[] { (0.023, 0.22), (0.037, 0.17), (0.053, 0.13), (0.079, 0.09) })
        {
            int k = (int)(d * SampleRate);
            for (int i = k; i < n; i++) rev[i] += g * rev[i - k] * 0.6 + g * buf[i - k];
        }
        double peak = 1e-9;
        foreach (var x in rev) peak = Math.Max(peak, Math.Abs(x));

        const int fadeLen = 2000;
        var pcm = new byte[n * 2];
        for (int i = 0; i < n; i++)
        {
            double fade = i < n - fadeLen ? 1.0 : (double)(n - i) / fadeLen;
            short s = (short)(Math.Clamp(rev[i] / peak * volume * fade, -1, 1) * short.MaxValue);
            pcm[2 * i] = (byte)s; pcm[2 * i + 1] = (byte)(s >> 8);
        }
        using var ms = new MemoryStream();
        using var w = new BinaryWriter(ms);
        w.Write("RIFF"u8); w.Write(36 + pcm.Length); w.Write("WAVE"u8);
        w.Write("fmt "u8); w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(SampleRate); w.Write(SampleRate * 2); w.Write((short)2); w.Write((short)16);
        w.Write("data"u8); w.Write(pcm.Length); w.Write(pcm);
        w.Flush();
        return ms.ToArray();
    }
}
