using System;
using System.IO;
using System.Media;
using Riffex.Core;

namespace Riffex;

/// <summary>Two soft blips generated in memory (no sound files to ship).</summary>
internal static class Sounds
{
    static readonly byte[] StartWav = Tone(1320, 0.06, 0.12);
    static readonly byte[] StopWav = Tone(660, 0.07, 0.12);

    public static void Start() => Play(StartWav);
    public static void Stop() => Play(StopWav);

    static void Play(byte[] wav)
    {
        try { new SoundPlayer(new MemoryStream(wav)).Play(); } catch (Exception) { }
    }

    static byte[] Tone(double hz, double seconds, double volume)
    {
        int n = (int)(Wav.SampleRate * seconds);
        var pcm = new byte[n * 2];
        for (int i = 0; i < n; i++)
        {
            double env = Math.Min(1, i / 80.0) * Math.Exp(-5.0 * i / n);
            short v = (short)(Math.Sin(2 * Math.PI * hz * i / Wav.SampleRate) * env * volume * short.MaxValue);
            pcm[2 * i] = (byte)v; pcm[2 * i + 1] = (byte)(v >> 8);
        }
        return Wav.FromPcm16(pcm);
    }
}
