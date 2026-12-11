using System.Windows;
using System.Windows.Media;

namespace Riffex;

/// <summary>Design tokens of the Mac app: dark glass, one iridescent accent.</summary>
internal static class Theme
{
    public static readonly Color[] Glow =
    {
        Color.FromRgb(0x33, 0x9E, 0xFF), Color.FromRgb(0x8C, 0x66, 0xFF), Color.FromRgb(0xFF, 0x61, 0xB3),
        Color.FromRgb(0xFF, 0x9E, 0x4D), Color.FromRgb(0x33, 0x9E, 0xFF),
    };
    public static readonly SolidColorBrush Glass = Freeze(new SolidColorBrush(Color.FromArgb(0xFF, 0x0A, 0x0A, 0x0B)));
    public static readonly SolidColorBrush Card = Freeze(new SolidColorBrush(Color.FromArgb(0xFF, 0x0C, 0x0C, 0x0D)));
    public static readonly SolidColorBrush Hairline = Freeze(new SolidColorBrush(Color.FromArgb(0x29, 0xFF, 0xFF, 0xFF)));
    public static readonly SolidColorBrush White = Brushes.White;
    public static readonly SolidColorBrush White85 = Freeze(new SolidColorBrush(Color.FromArgb(0xD9, 0xFF, 0xFF, 0xFF)));
    public static readonly SolidColorBrush White60 = Freeze(new SolidColorBrush(Color.FromArgb(0x99, 0xFF, 0xFF, 0xFF)));
    public static readonly SolidColorBrush Success = Freeze(new SolidColorBrush(Color.FromRgb(0x38, 0xDB, 0x78)));
    public static readonly SolidColorBrush Warning = Freeze(new SolidColorBrush(Color.FromRgb(0xFF, 0xA8, 0x33)));
    public static readonly SolidColorBrush Accent = Freeze(new SolidColorBrush(Color.FromRgb(0x3D, 0x8F, 0xFF)));

    /// <summary>Fluent icons on Windows 11, MDL2 on Windows 10 – same code points.</summary>
    public static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    public static readonly FontFamily Ui = new("Segoe UI Variable Text, Segoe UI");

    public const string IconMic = "", IconCheck = "", IconPaste = "", IconWarning = "";

    public static LinearGradientBrush GlowBrush()
    {
        var stops = new GradientStopCollection();
        for (int i = 0; i < Glow.Length; i++) stops.Add(new GradientStop(Glow[i], i / (double)(Glow.Length - 1)));
        return new LinearGradientBrush(stops, new Point(0, 0), new Point(1, 1))
        {
            RelativeTransform = new RotateTransform(0, 0.5, 0.5),
        };
    }

    static T Freeze<T>(T f) where T : Freezable { f.Freeze(); return f; }
}
