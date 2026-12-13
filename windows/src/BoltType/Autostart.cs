using System;
using Microsoft.Win32;
using BoltType.Core;

namespace BoltType;

/// <summary>Per-user autostart (HKCU\…\Run) – no admin rights, removed by the uninstaller.</summary>
internal static class Autostart
{
    const string Key = @"Software\Microsoft\Windows\CurrentVersion\Run";

    static string Command => $"\"{Environment.ProcessPath}\" --background";

    public static bool IsEnabled
    {
        get
        {
            using var k = Registry.CurrentUser.OpenSubKey(Key);
            return k?.GetValue(Brand.Name) is string v && v == Command;
        }
    }

    public static void Set(bool on)
    {
        using var k = Registry.CurrentUser.CreateSubKey(Key);
        if (on) k.SetValue(Brand.Name, Command);
        else k.DeleteValue(Brand.Name, false);
    }
}
