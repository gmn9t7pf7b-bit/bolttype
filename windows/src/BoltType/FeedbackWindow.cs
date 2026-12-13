using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using BoltType.Core;

namespace BoltType;

/// <summary>Kleines Feedback-Fenster (Fehler / Neue Funktion / Sicherheit), wie Feedback.swift auf dem Mac.</summary>
internal sealed class FeedbackWindow : Window
{
    string? _category;
    readonly TextBox _text = new() { AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, Height = 130, MaxLength = Feedback.MaxText, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(6) };
    readonly TextBox _mail = new() { Padding = new Thickness(6, 4, 6, 4) };
    readonly TextBlock _error = new() { Foreground = Brushes.Firebrick, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 0), Visibility = Visibility.Collapsed };
    readonly TextBlock _secHint = new() { Text = "Bitte keine API-Keys oder Passwörter mitschicken – nur beschreiben, was dir aufgefallen ist.", Foreground = Brushes.Firebrick, TextWrapping = TextWrapping.Wrap, FontSize = 12, Margin = new Thickness(0, 8, 0, 0), Visibility = Visibility.Collapsed };
    readonly Button _send = new() { Content = "Senden", IsDefault = false, Padding = new Thickness(18, 6, 18, 6), IsEnabled = false };
    readonly StackPanel _cats = new() { Orientation = Orientation.Horizontal };

    public FeedbackWindow()
    {
        Title = $"{Brand.Name} – Feedback";
        Width = 520; SizeToContent = SizeToContent.Height; ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        FontFamily = Theme.Ui; FontSize = 13.5;
        try { Icon = System.Windows.Media.Imaging.BitmapFrame.Create(new Uri("pack://application:,,,/BoltType.ico")); } catch (Exception) { }

        foreach (var (id, title, text) in Feedback.Categories)
        {
            var b = new Button
            {
                Tag = id, Width = 150, Margin = new Thickness(0, 0, 8, 0), Padding = new Thickness(10), HorizontalContentAlignment = HorizontalAlignment.Left,
                Background = Brushes.White, BorderBrush = new SolidColorBrush(Color.FromRgb(0xD5, 0xD8, 0xDD)),
                Content = new StackPanel
                {
                    Children =
                    {
                        new TextBlock { Text = title, FontWeight = FontWeights.SemiBold },
                        new TextBlock { Text = text, FontSize = 12, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap },
                    },
                },
            };
            AutomationProperties_SetName(b, title);
            b.Click += (_, _) => Select(id);
            _cats.Children.Add(b);
        }
        _text.TextChanged += (_, _) => Refresh();
        _send.Click += async (_, _) => await SendAsync();
        PreviewKeyDown += async (_, e) =>
        {
            if (e.Key == Key.Escape) Close();
            if (e.Key == Key.Enter && Keyboard.Modifiers.HasFlag(ModifierKeys.Control)) { e.Handled = true; await SendAsync(); }
        };

        var cancel = new Button { Content = "Abbrechen", Padding = new Thickness(14, 6, 14, 6), Margin = new Thickness(0, 0, 8, 0), IsCancel = true };
        cancel.Click += (_, _) => Close();
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 14, 0, 0), Children = { cancel, _send } };

        Content = new StackPanel
        {
            Margin = new Thickness(22),
            Children =
            {
                new TextBlock { Text = "Feedback senden", FontSize = 19, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 12) },
                Label("Worum geht es?"), _cats, _secHint,
                Label("Was möchtest du mitteilen?"), _text,
                Label("E-Mail für Rückfragen (freiwillig)"), _mail,
                new TextBlock
                {
                    Text = $"Mitgeschickt werden nur Kategorie, Text, deine E-Mail (falls angegeben), {Brand.Name}-Version {Brand.Version} und {Feedback.SystemVersion}. Keine Diktate, kein Verlauf.",
                    FontSize = 11.5, Foreground = Brushes.Gray, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 10, 0, 0),
                },
                _error, buttons,
            },
        };
    }

    static TextBlock Label(string t) => new() { Text = t, FontWeight = FontWeights.SemiBold, Foreground = Brushes.DimGray, FontSize = 12.5, Margin = new Thickness(0, 12, 0, 6) };
    static void AutomationProperties_SetName(DependencyObject d, string name) => System.Windows.Automation.AutomationProperties.SetName(d, name);

    void Select(string id)
    {
        _category = id;
        foreach (var b in _cats.Children.OfType<Button>())
        {
            var on = (string)b.Tag == id;
            b.BorderBrush = on ? Theme.Accent : new SolidColorBrush(Color.FromRgb(0xD5, 0xD8, 0xDD));
            b.BorderThickness = new Thickness(on ? 2 : 1);
            b.Background = on ? new SolidColorBrush(Color.FromArgb(0x1F, 0x3D, 0x8F, 0xFF)) : Brushes.White;
        }
        _secHint.Visibility = id == "sicherheit" ? Visibility.Visible : Visibility.Collapsed;
        Refresh();
    }

    void Refresh() => _send.IsEnabled = _category != null && _text.Text.Trim().Length >= 3 && (string)_send.Content == "Senden";

    async System.Threading.Tasks.Task SendAsync()
    {
        if (!_send.IsEnabled || _category == null) return;
        _send.IsEnabled = false; _send.Content = "Wird gesendet …"; _error.Visibility = Visibility.Collapsed;
        var err = await Feedback.SendAsync(_category, _text.Text, _mail.Text);
        _send.Content = "Senden";
        if (err != null)
        {
            _error.Text = err; _error.Visibility = Visibility.Visible; Refresh();
            return;
        }
        Content = new StackPanel
        {
            Margin = new Thickness(22, 34, 22, 28),
            Children =
            {
                new TextBlock { Text = "✓", FontSize = 34, Foreground = Theme.Success, HorizontalAlignment = HorizontalAlignment.Center },
                new TextBlock { Text = "Danke!", FontSize = 18, FontWeight = FontWeights.SemiBold, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 6, 0, 4) },
                new TextBlock { Text = "Dein Feedback ist angekommen.", Foreground = Brushes.Gray, HorizontalAlignment = HorizontalAlignment.Center },
                CloseButton(),
            },
        };
    }

    Button CloseButton()
    {
        var b = new Button { Content = "Schließen", Padding = new Thickness(18, 6, 18, 6), HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 16, 0, 0), IsDefault = true };
        b.Click += (_, _) => Close();
        return b;
    }
}
