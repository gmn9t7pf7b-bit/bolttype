using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Effects;
using BoltType.Core;

namespace BoltType;

/// <summary>
/// Card next to the orb that shows Claude's question. Takes focus so Enter/Esc/typing work,
/// and hands focus back to the previous window (e.g. the terminal) when done.
/// </summary>
internal sealed class QuestionWindow : Window
{
    readonly DictationController _c;
    readonly OrbWindow _orb;
    readonly TextBlock _counter = new() { Foreground = Theme.White60, FontSize = 12, FontFamily = Theme.Ui, HorizontalAlignment = HorizontalAlignment.Right };
    readonly TextBox _question = new()
    {
        IsReadOnly = true, TextWrapping = TextWrapping.Wrap, Background = Brushes.Transparent, BorderThickness = new Thickness(0),
        Foreground = Brushes.White, FontSize = 17, FontWeight = FontWeights.SemiBold, FontFamily = Theme.Ui, MaxHeight = 320,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0),
    };
    readonly TextBlock _status = new() { Foreground = Theme.White85, FontSize = 13, FontFamily = Theme.Ui, VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock _live = new() { Foreground = Theme.White85, FontSize = 13.5, FontFamily = Theme.Ui, TextWrapping = TextWrapping.Wrap, MaxHeight = 140 };
    readonly TextBlock _hint = new() { Foreground = Theme.Warning, FontSize = 12, FontFamily = Theme.Ui, TextWrapping = TextWrapping.Wrap };
    readonly TextBox _typed = new()
    {
        FontSize = 13.5, FontFamily = Theme.Ui, Foreground = Brushes.White, CaretBrush = Brushes.White,
        Background = new SolidColorBrush(Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF)), BorderBrush = Theme.Hairline,
        Padding = new Thickness(8, 6, 8, 6), TextWrapping = TextWrapping.Wrap, AcceptsReturn = false, MaxHeight = 120,
    };
    IntPtr _previous;
    Guid? _sessionId;

    public QuestionWindow(DictationController c, OrbWindow orb)
    {
        _c = c; _orb = orb;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        Width = 460;
        SizeToContent = SizeToContent.Height;
        Title = $"{Brand.Name} – Frage";

        var header = new Grid();
        header.Children.Add(new TextBlock
        {
            Text = "✦  Claude fragt", Foreground = Theme.White85, FontSize = 12.5, FontWeight = FontWeights.SemiBold, FontFamily = Theme.Ui,
        });
        header.Children.Add(_counter);

        _typed.TextChanged += (_, _) => _c.SetTyped(_typed.Text);
        var placeholder = new TextBlock { Text = "Oder hier tippen …", Foreground = Theme.White60, FontSize = 13.5, Margin = new Thickness(10, 6, 0, 0), IsHitTestVisible = false, FontFamily = Theme.Ui };
        _typed.TextChanged += (_, _) => placeholder.Visibility = _typed.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var typedBox = new Grid();
        typedBox.Children.Add(_typed);
        typedBox.Children.Add(placeholder);

        var skip = Button("Überspringen  Esc", false);
        skip.Click += (_, _) => _c.SkipQuestion();
        var done = Button("Fertig  ↵", true);
        done.Click += (_, _) => _c.SubmitQuestion();
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(skip);
        buttons.Children.Add(done);

        var stack = new StackPanel();
        foreach (var (el, gap) in new (UIElement, double)[] { (header, 0), (_question, 10), (_status, 12), (_live, 6), (_hint, 6), (typedBox, 12), (buttons, 12) })
        {
            if (el is FrameworkElement fe) fe.Margin = new Thickness(0, gap, 0, 0);
            stack.Children.Add(el);
        }
        Content = new Border
        {
            Background = Theme.Card, BorderBrush = Theme.Hairline, BorderThickness = new Thickness(0.8),
            CornerRadius = new CornerRadius(22), Padding = new Thickness(20, 16, 20, 16), Margin = new Thickness(14),
            Effect = new DropShadowEffect { BlurRadius = 24, ShadowDepth = 6, Direction = 270, Opacity = 0.4 },
            Child = stack,
        };

        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Shift) == 0) { _c.SubmitQuestion(); e.Handled = true; }
            else if (e.Key == Key.Escape) { _c.SkipQuestion(); e.Handled = true; }
        };
        MouseLeftButtonDown += (_, e) => { if (e.OriginalSource is Border) try { DragMove(); } catch (InvalidOperationException) { } };
        SizeChanged += (_, _) => KeepOnScreen();
        _c.SessionChanged += Update;
        _c.Changed += UpdateLive;
    }

    static Button Button(string text, bool primary) => new()
    {
        Content = text, Margin = new Thickness(8, 0, 0, 0), Padding = new Thickness(14, 6, 14, 6), FontFamily = Theme.Ui,
        Foreground = Brushes.White, BorderThickness = new Thickness(0), Cursor = Cursors.Hand,
        Background = primary ? Theme.Accent : new SolidColorBrush(Color.FromArgb(0x24, 0xFF, 0xFF, 0xFF)),
    };

    void Update()
    {
        var s = _c.Session;
        if (s == null)
        {
            if (IsVisible)
            {
                Hide();
                if (_previous != IntPtr.Zero && Native.IsWindow(_previous)) Native.SetForegroundWindow(_previous);
            }
            _sessionId = null;
            return;
        }
        _counter.Text = s.Questions.Length > 1 ? $"{s.Index + 1} / {s.Questions.Length}" : "";
        if (_question.Text != s.Current) { _question.Text = s.Current; _typed.Text = s.Typed; }
        _status.Text = s.Status switch
        {
            QStatus.Listening => "● Ich höre zu – Enter, wenn du fertig bist",
            QStatus.Transcribing => "… Erkenne",
            _ => "Pausiert – Enter für neuen Versuch",
        };
        _hint.Text = s.Hint ?? "";
        _hint.Visibility = s.Hint == null ? Visibility.Collapsed : Visibility.Visible;
        UpdateLive();
        if (!IsVisible || _sessionId != s.Id)
        {
            _sessionId = s.Id;
            _previous = Native.GetForegroundWindow();
            Position();
            Show();
            Activate();
            _typed.Focus();
        }
    }

    void UpdateLive()
    {
        var text = _c.Session != null && (_c.Session.Typed.Length == 0) ? _c.LiveText : "";
        _live.Text = text;
        _live.Visibility = text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    void Position()
    {
        var c = _orb.Center;
        var a = _orb.WorkArea(c);
        UpdateLayout();
        var h = ActualHeight > 0 ? ActualHeight : 240;
        var x = c.X > (a.Left + a.Right) / 2 ? c.X - 40 - Width : c.X + 40;
        Left = x; Top = c.Y - h / 2;
        KeepOnScreen();
    }

    /// <summary>The card grows with live text – never let it slide off the screen.</summary>
    void KeepOnScreen()
    {
        var a = _orb.WorkArea(new Point(Left + Width / 2, Top + 20));
        var h = ActualHeight > 0 ? ActualHeight : 240;
        Left = Math.Min(Math.Max(Left, a.Left + 8), a.Right - Width - 8);
        Top = Math.Min(Math.Max(Top, a.Top + 8), a.Bottom - h - 8);
    }
}
