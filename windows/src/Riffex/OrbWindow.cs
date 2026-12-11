using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using Riffex.Core;
using Forms = System.Windows.Forms;

namespace Riffex;

/// <summary>Which way the message pill grows – near a screen edge it grows towards the middle (never off-screen).</summary>
internal enum PillAnchor { Center, GrowLeft, GrowRight }

/// <summary>
/// The small dark-glass orb. Transparent, topmost, never takes focus (WS_EX_NOACTIVATE), so dictation
/// goes to the app you're typing in. Fully transparent pixels let clicks through.
/// </summary>
internal sealed class OrbWindow : Window
{
    const double W = 700; // wide enough for a 330 px pill on one side of the orb

    readonly DictationController _c;
    readonly AppSettings _s;
    readonly Action _save;
    readonly Grid _root = new();
    readonly Ellipse _halo = new();
    readonly Border _pill = new();
    readonly Border _ring = new();
    readonly ContentControl _content = new();
    readonly Rectangle[] _bars = new Rectangle[5];
    readonly Ellipse[] _dots = new Ellipse[3];
    readonly LinearGradientBrush _ringBrush = Theme.GlowBrush();
    readonly RadialGradientBrush _haloBrush = new();
    PillAnchor _anchor = PillAnchor.Center;
    PhaseKind _shown = (PhaseKind)(-1);
    string _shownMsg = "";

    public Func<Forms.ContextMenuStrip>? MenuProvider;

    public OrbWindow(DictationController c, AppSettings s, Action save)
    {
        _c = c; _s = s; _save = save;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        ShowActivated = false;
        Topmost = true;
        Title = Brand.Name;
        Width = W;

        var stops = new GradientStopCollection();
        for (int i = 0; i < 4; i++) stops.Add(new GradientStop(Theme.Glow[i], i / 3.0));
        _haloBrush.GradientStops = new GradientStopCollection
        {
            new(Color.FromArgb(0xCC, 0x5A, 0x8C, 0xFF), 0), new(Color.FromArgb(0x88, 0xB0, 0x66, 0xFF), 0.55), new(Color.FromArgb(0, 0xFF, 0x61, 0xB3), 1),
        };
        _halo.Fill = _haloBrush;
        _halo.HorizontalAlignment = HorizontalAlignment.Center;
        _halo.VerticalAlignment = VerticalAlignment.Center;
        _halo.IsHitTestVisible = false;

        _pill.Background = Theme.Glass;
        _pill.BorderBrush = Theme.Hairline;
        _pill.BorderThickness = new Thickness(0.8);
        _pill.VerticalAlignment = VerticalAlignment.Center;
        _pill.Effect = new DropShadowEffect { BlurRadius = 14, ShadowDepth = 3, Direction = 270, Opacity = 0.35 };
        _pill.Cursor = Cursors.Hand;
        _ring.BorderBrush = _ringBrush;
        _ring.BorderThickness = new Thickness(1.6);
        _ring.IsHitTestVisible = false;
        var inner = new Grid();
        _content.HorizontalAlignment = HorizontalAlignment.Center;
        _content.VerticalAlignment = VerticalAlignment.Center;
        inner.Children.Add(_content);
        inner.Children.Add(_ring);
        _pill.Child = inner;

        for (int i = 0; i < 5; i++) _bars[i] = new Rectangle { Fill = Brushes.White, VerticalAlignment = VerticalAlignment.Center };
        for (int i = 0; i < 3; i++) _dots[i] = new Ellipse { Fill = Brushes.White };

        _root.Children.Add(_halo);
        _root.Children.Add(_pill);
        Content = _root;

        _pill.MouseLeftButtonDown += OnMouseDown;
        _pill.MouseRightButtonUp += (_, e) => { MenuProvider?.Invoke().Show(Forms.Cursor.Position); e.Handled = true; };
        _pill.MouseWheel += (_, e) =>
        {
            _s.OrbSize = Math.Clamp(_s.OrbSize + e.Delta / 60.0, 26, 72);
            _save();
            Relayout(keepCenter: true);
        };

        SourceInitialized += (_, _) =>
        {
            var h = new WindowInteropHelper(this).Handle;
            var ex = Native.GetWindowLongPtr(h, Native.GWL_EXSTYLE).ToInt64();
            Native.SetWindowLongPtr(h, Native.GWL_EXSTYLE, new IntPtr(ex | Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW | Native.WS_EX_TOPMOST));
        };
        _c.Changed += Refresh;
        _c.SessionChanged += Refresh;
        CompositionTarget.Rendering += Animate;
        Relayout(keepCenter: false);
        Refresh();
    }

    double D => _s.OrbSize;

    public Point Center => new(Left + Width / 2, Top + Height / 2);

    public void Relayout(bool keepCenter)
    {
        var c = keepCenter ? Center : (_s.OrbX is double x && _s.OrbY is double y ? new Point(x, y) : DefaultCenter());
        if (!OnSomeScreen(c)) c = DefaultCenter();
        Height = D * 2.4;
        Left = c.X - W / 2;
        Top = c.Y - Height / 2;
        _pill.Height = D;
        _pill.MinWidth = D;
        _pill.CornerRadius = new CornerRadius(D / 2);
        _ring.CornerRadius = new CornerRadius(D / 2);
        UpdateAnchor();
        _shown = (PhaseKind)(-1);
        Refresh();
    }

    public void ResetPosition()
    {
        _s.OrbX = null; _s.OrbY = null; _save();
        Relayout(keepCenter: false);
    }

    // ---- screens (WPF units = DIPs; Forms.Screen = pixels) ----

    double Scale => PresentationSource.FromVisual(this)?.CompositionTarget?.TransformToDevice.M11 ?? VisualTreeHelper.GetDpi(this).DpiScaleX;

    public Rect WorkArea(Point dip)
    {
        var k = Scale;
        var scr = Forms.Screen.FromPoint(new System.Drawing.Point((int)(dip.X * k), (int)(dip.Y * k)));
        var a = scr.WorkingArea;
        return new Rect(a.X / k, a.Y / k, a.Width / k, a.Height / k);
    }

    bool OnSomeScreen(Point dip)
    {
        var k = Scale;
        var p = new System.Drawing.Point((int)(dip.X * k), (int)(dip.Y * k));
        foreach (var s in Forms.Screen.AllScreens)
        {
            var b = s.Bounds; b.Inflate(-10, -10);
            if (b.Contains(p)) return true;
        }
        return false;
    }

    Point DefaultCenter()
    {
        var a = SystemParameters.WorkArea;
        return new Point(a.Right - 80, a.Bottom - 90);
    }

    void UpdateAnchor()
    {
        var c = Center;
        var a = WorkArea(c);
        const double half = 175;
        _anchor = a.Right - c.X < half ? PillAnchor.GrowLeft : c.X - a.Left < half ? PillAnchor.GrowRight : PillAnchor.Center;
        switch (_anchor)
        {
            case PillAnchor.Center:
                _pill.HorizontalAlignment = HorizontalAlignment.Center; _pill.Margin = new Thickness(0); break;
            case PillAnchor.GrowLeft: // right edge of the pill = right edge of the orb
                _pill.HorizontalAlignment = HorizontalAlignment.Right; _pill.Margin = new Thickness(0, 0, W / 2 - D / 2, 0); break;
            case PillAnchor.GrowRight:
                _pill.HorizontalAlignment = HorizontalAlignment.Left; _pill.Margin = new Thickness(W / 2 - D / 2, 0, 0, 0); break;
        }
    }

    // ---- mouse ----

    void OnMouseDown(object sender, MouseButtonEventArgs e)
    {
        var before = new Point(Left, Top);
        try { DragMove(); } catch (InvalidOperationException) { }
        if (Math.Abs(Left - before.X) < 3 && Math.Abs(Top - before.Y) < 3)
        {
            Left = before.X; Top = before.Y;
            _c.Toggle();
        }
        else
        {
            var c = Center;
            _s.OrbX = c.X; _s.OrbY = c.Y;
            _save();
            UpdateAnchor();
        }
    }

    // ---- state ----

    public void Refresh()
    {
        var p = _c.Phase;
        var visible = _s.OrbVisibility == OrbVisibility.Always || p.Kind != PhaseKind.Idle || _c.Session != null;
        if (visible && !IsVisible) Show();
        else if (!visible && IsVisible) Hide();

        Opacity = p.Kind == PhaseKind.Idle ? _s.IdleOpacity : 1;
        var recording = p.Kind == PhaseKind.Recording;
        _ring.Visibility = recording ? Visibility.Visible : Visibility.Collapsed;
        _halo.Visibility = recording ? Visibility.Visible : Visibility.Collapsed;
        if (_shown == p.Kind && _shownMsg == p.Message) return;
        _shown = p.Kind; _shownMsg = p.Message;

        bool pill = p.Kind is PhaseKind.Clipboard or PhaseKind.Error;
        _pill.Padding = new Thickness(pill ? D * 0.34 : 0, 0, pill ? D * 0.34 : 0, 0);
        _content.Content = p.Kind switch
        {
            PhaseKind.Idle => Glyph(Theme.IconMic, D * 0.38, Theme.White85),
            PhaseKind.Recording => Bars(),
            PhaseKind.Transcribing => Dots(),
            PhaseKind.Inserted => Glyph(Theme.IconCheck, D * 0.38, Theme.Success),
            PhaseKind.Clipboard => Row(Glyph(Theme.IconPaste, 14, Theme.White85), Label("Kopiert"), KeyCap("Strg+V")),
            _ => Row(Glyph(Theme.IconWarning, 14, Theme.Warning), ErrorLabel(p.Message)),
        };
    }

    static TextBlock Glyph(string g, double size, Brush b) =>
        new() { Text = g, FontFamily = Theme.Icons, FontSize = size, Foreground = b, VerticalAlignment = VerticalAlignment.Center };

    static TextBlock Label(string t) =>
        new() { Text = t, FontFamily = Theme.Ui, FontSize = 12.5, FontWeight = FontWeights.SemiBold, Foreground = Brushes.White, Margin = new Thickness(7, 0, 7, 0), VerticalAlignment = VerticalAlignment.Center };

    static TextBlock ErrorLabel(string t) => new()
    {
        Text = t, FontFamily = Theme.Ui, FontSize = 12.5, FontWeight = FontWeights.Medium, Foreground = Brushes.White,
        Margin = new Thickness(7, 0, 0, 0), MaxWidth = 300, TextTrimming = TextTrimming.CharacterEllipsis,
        VerticalAlignment = VerticalAlignment.Center, ToolTip = t,
    };

    static Border KeyCap(string t) => new()
    {
        Child = new TextBlock { Text = t, FontSize = 11, Foreground = Theme.White85, FontFamily = Theme.Ui },
        Background = new SolidColorBrush(Color.FromArgb(0x1A, 0xFF, 0xFF, 0xFF)),
        BorderBrush = new SolidColorBrush(Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF)),
        BorderThickness = new Thickness(0.5), CornerRadius = new CornerRadius(5), Padding = new Thickness(6, 1, 6, 1),
        VerticalAlignment = VerticalAlignment.Center,
    };

    static StackPanel Row(params UIElement[] items)
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        foreach (var i in items) sp.Children.Add(i);
        return sp;
    }

    StackPanel Bars()
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal, Height = D * 0.46 };
        var w = Math.Max(2, D * 0.07);
        foreach (var b in _bars)
        {
            (b.Parent as Panel)?.Children.Remove(b);
            b.Width = w; b.RadiusX = b.RadiusY = w / 2; b.Margin = new Thickness(Math.Max(0.75, D * 0.025), 0, Math.Max(0.75, D * 0.025), 0);
            sp.Children.Add(b);
        }
        return sp;
    }

    StackPanel Dots()
    {
        var sp = new StackPanel { Orientation = Orientation.Horizontal };
        var size = Math.Max(3.5, D * 0.11);
        foreach (var d in _dots)
        {
            (d.Parent as Panel)?.Children.Remove(d);
            d.Width = d.Height = size; d.Margin = new Thickness(size * 0.4, 0, size * 0.4, 0);
            sp.Children.Add(d);
        }
        return sp;
    }

    void Animate(object? sender, EventArgs e)
    {
        if (!IsVisible) return;
        var t = Environment.TickCount64 / 1000.0;
        var level = Math.Max(_c.Level, 0.04f);
        switch (_c.Phase.Kind)
        {
            case PhaseKind.Recording:
                double h = D * 0.46, center = 2;
                for (int i = 0; i < 5; i++)
                {
                    double weight = 1 - Math.Abs(i - center) / (center + 1) * 0.6;
                    double wobble = 0.55 + 0.45 * (Math.Sin(t * (7 + i * 1.7) + i * 1.3) + 1) / 2;
                    _bars[i].Height = Math.Max(_bars[i].Width, h * weight * (0.18 + 0.82 * level * wobble));
                }
                ((RotateTransform)_ringBrush.RelativeTransform).Angle = t * 120 % 360;
                _ring.Opacity = 0.55 + _c.Level * 0.45;
                var hs = D * (1.15 + _c.Level * 0.45) * 1.25;
                _halo.Width = _halo.Height = hs;
                _halo.Opacity = 0.35 + _c.Level * 0.55;
                if (_anchor != PillAnchor.Center) _halo.Margin = new Thickness(0); // orb itself never moves
                break;
            case PhaseKind.Transcribing:
                for (int i = 0; i < 3; i++)
                {
                    var p = (Math.Sin(t * 5 - i * 0.9) + 1) / 2;
                    _dots[i].Opacity = 0.35 + 0.65 * p;
                    _dots[i].RenderTransform = new TranslateTransform(0, -p * _dots[i].Width * 0.5);
                }
                break;
        }
    }
}
