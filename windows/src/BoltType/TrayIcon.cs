using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using BoltType.Core;
using Forms = System.Windows.Forms;

namespace BoltType;

/// <summary>Notification-area icon: own mark (ring + three bars, like the Mac menu bar icon), adapts to light/dark taskbar.</summary>
internal sealed class TrayIcon : IDisposable
{
    readonly Forms.NotifyIcon _icon = new();
    readonly Func<Forms.ContextMenuStrip> _menu;
    Icon? _current;

    public TrayIcon(Func<Forms.ContextMenuStrip> menu, Action onClick)
    {
        _menu = menu;
        _icon.Text = Brand.Name;
        UpdateImage();
        _icon.MouseUp += (_, e) =>
        {
            if (e.Button == Forms.MouseButtons.Left) onClick();
            else if (e.Button == Forms.MouseButtons.Right)
            {
                _icon.ContextMenuStrip = _menu();
                // NotifyIcon shows ContextMenuStrip itself on right click.
            }
        };
        _icon.ContextMenuStrip = _menu();
        _icon.Visible = true;
        SystemEvents.UserPreferenceChanged += OnPrefs;
    }

    void OnPrefs(object? s, UserPreferenceChangedEventArgs e) => UpdateImage();

    static bool TaskbarIsLight()
    {
        using var k = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        return k?.GetValue("SystemUsesLightTheme") is int v && v == 1;
    }

    void UpdateImage()
    {
        var size = Forms.SystemInformation.SmallIconSize.Width;
        var old = _current;
        _current = Draw(Math.Max(16, size), TaskbarIsLight() ? Color.FromArgb(30, 30, 30) : Color.White);
        _icon.Icon = _current;
        old?.Dispose();
    }

    /// <summary>Ring with three voice bars, drawn on an 18-unit grid like the Mac template icon.</summary>
    public static Icon Draw(int px, Color color)
    {
        using var bmp = new Bitmap(px, px);
        using (var g = Graphics.FromImage(bmp))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float k = px / 18f;
            using var pen = new Pen(color, 1.7f * k);
            g.DrawEllipse(pen, 1.5f * k, 1.5f * k, 15 * k, 15 * k);
            using var brush = new SolidBrush(color);
            foreach (var (x, h) in new[] { (5.5f, 4.2f), (8.15f, 8.2f), (10.8f, 5.6f) })
            {
                using var path = RoundRect(x * k, (9 - h / 2) * k, 1.7f * k, h * k, 0.85f * k);
                g.FillPath(brush, path);
            }
        }
        var h1 = bmp.GetHicon();
        var icon = (Icon)Icon.FromHandle(h1).Clone();
        DestroyIcon(h1);
        return icon;
    }

    static GraphicsPath RoundRect(float x, float y, float w, float h, float r)
    {
        var p = new GraphicsPath();
        p.AddArc(x, y, 2 * r, 2 * r, 180, 180);
        p.AddArc(x, y + h - 2 * r, 2 * r, 2 * r, 0, 180);
        p.CloseFigure();
        return p;
    }

    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr h);

    public void Balloon(string text)
    {
        _icon.BalloonTipTitle = Brand.Name;
        _icon.BalloonTipText = text;
        _icon.ShowBalloonTip(4000);
    }

    public void Dispose()
    {
        SystemEvents.UserPreferenceChanged -= OnPrefs;
        _icon.Visible = false;
        _icon.Dispose();
        _current?.Dispose();
    }
}
