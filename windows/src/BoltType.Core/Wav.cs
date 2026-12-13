namespace BoltType.Core;

public static class Wav
{
    public const int SampleRate = 16000;

    /// <summary>16 kHz mono PCM16 → WAV.</summary>
    public static byte[] FromPcm16(ReadOnlySpan<byte> pcm)
    {
        var d = new byte[44 + pcm.Length];
        using var w = new BinaryWriter(new MemoryStream(d));
        w.Write("RIFF"u8); w.Write(36 + pcm.Length);
        w.Write("WAVE"u8);
        w.Write("fmt "u8); w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(SampleRate); w.Write(SampleRate * 2); w.Write((short)2); w.Write((short)16);
        w.Write("data"u8); w.Write(pcm.Length);
        w.Write(pcm);
        return d;
    }

    /// <summary>0…1 loudness of PCM16 samples (−55 dB … −10 dB), same curve as the Mac app.</summary>
    public static float Level(ReadOnlySpan<byte> pcm16)
    {
        int n = pcm16.Length / 2;
        if (n == 0) return 0;
        double sum = 0;
        for (int i = 0; i < n; i++)
        {
            double s = (short)(pcm16[2 * i] | (pcm16[2 * i + 1] << 8)) / 32768.0;
            sum += s * s;
        }
        var rms = Math.Sqrt(sum / n);
        var db = 20 * Math.Log10(Math.Max(rms, 1e-7));
        return (float)Math.Clamp((db + 55) / 45, 0, 1);
    }
}
