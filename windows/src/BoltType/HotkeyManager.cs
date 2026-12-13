using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Interop;
using System.Windows.Threading;
using BoltType.Core;

namespace BoltType;

/// <summary>
/// Hold-to-talk key + Esc/Return via a low-level keyboard hook (only these keys are evaluated, nothing is logged),
/// toggle shortcut via RegisterHotKey.
/// </summary>
internal sealed class HotkeyManager : IDisposable
{
    public event Action? HoldDown, HoldUp, HoldInterrupted, Toggle, Escape, Return;
    /// <summary>A mode's own shortcut (mode id).</summary>
    public event Action<string>? ModeToggle;
    readonly Dictionary<int, string> _modeIds = new();

    /// <summary>Virtual key of the hold key; 0 = off.</summary>
    public int HoldVk { get => _holdVk; set { _holdVk = value; _holdIsDown = false; } }
    /// <summary>While true, Return/Enter is swallowed and raises <see cref="Return"/> (toggle dictation running).</summary>
    public volatile bool CaptureReturn;

    int _holdVk;
    bool _holdIsDown;
    IntPtr _hook;
    readonly Native.LowLevelKeyboardProc _proc; // keep the delegate alive
    readonly Dispatcher _ui;
    HwndSource? _msgWindow;
    bool _toggleRegistered;
    const int ToggleId = 0x5246;
    const int VK_ESCAPE = 0x1B, VK_RETURN = 0x0D;

    public HotkeyManager(Dispatcher ui)
    {
        _ui = ui;
        _proc = HookProc;
    }

    public static int VkFor(string holdKey) => holdKey switch
    {
        "RightCtrl" => 0xA3,
        "RightShift" => 0xA1,
        "RightAlt" => 0xA5,
        _ => 0,
    };

    public void Install()
    {
        if (_hook != IntPtr.Zero) return;
        _hook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, _proc, Native.GetModuleHandle(null), 0);
        var p = new HwndSourceParameters("BoltTypeHotkeys") { Width = 0, Height = 0, ParentWindow = new IntPtr(-3) }; // HWND_MESSAGE
        _msgWindow = new HwndSource(p);
        _msgWindow.AddHook(WndProc);
    }

    IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode >= 0)
        {
            var k = Marshal.PtrToStructure<Native.KBDLLHOOKSTRUCT>(lParam);
            if ((k.flags & Native.LLKHF_INJECTED) == 0)
            {
                int msg = wParam.ToInt32();
                bool down = msg is Native.WM_KEYDOWN or Native.WM_SYSKEYDOWN;
                bool up = msg is Native.WM_KEYUP or Native.WM_SYSKEYUP;
                int vk = (int)k.vkCode;
                if (down)
                {
                    if (_holdVk != 0 && vk == _holdVk)
                    {
                        if (!_holdIsDown) { _holdIsDown = true; Post(HoldDown); } // auto-repeat ignored
                    }
                    else
                    {
                        if (vk == VK_ESCAPE) Post(Escape);
                        if (vk == VK_RETURN && CaptureReturn && !_holdIsDown)
                        {
                            Post(Return);
                            return (IntPtr)1; // swallow: no stray line break / sent message in the app below
                        }
                        if (_holdIsDown) Post(HoldInterrupted); // Strg+C etc. = shortcut, not dictation
                    }
                }
                else if (up && vk == _holdVk && _holdIsDown)
                {
                    _holdIsDown = false;
                    Post(HoldUp);
                }
                else if (up && vk == VK_RETURN && CaptureReturn)
                {
                    return (IntPtr)1;
                }
            }
        }
        return Native.CallNextHookEx(_hook, nCode, wParam, lParam);
    }

    void Post(Action? a) { if (a != null) _ui.BeginInvoke(a); }

    /// <summary>Returns false if another program already owns the combination.</summary>
    public bool RegisterToggle(HotkeySpec? hk)
    {
        if (_msgWindow == null) return false;
        if (_toggleRegistered) { Native.UnregisterHotKey(_msgWindow.Handle, ToggleId); _toggleRegistered = false; }
        if (hk == null) return true;
        _toggleRegistered = Native.RegisterHotKey(_msgWindow.Handle, ToggleId, hk.Modifiers | Native.MOD_NOREPEAT, hk.VirtualKey);
        return _toggleRegistered;
    }

    /// <summary>Registers the shortcuts of the modes; returns the names of those another program already owns.</summary>
    public List<string> RegisterModes(IEnumerable<DictationMode> modes)
    {
        var failed = new List<string>();
        if (_msgWindow == null) return failed;
        foreach (var id in _modeIds.Keys) Native.UnregisterHotKey(_msgWindow.Handle, id);
        _modeIds.Clear();
        var next = ToggleId + 1;
        foreach (var m in modes)
        {
            if (m.Hotkey is not { } hk) continue;
            var id = next++;
            if (Native.RegisterHotKey(_msgWindow.Handle, id, hk.Modifiers | Native.MOD_NOREPEAT, hk.VirtualKey)) _modeIds[id] = m.Id;
            else failed.Add($"{m.Name} ({hk.Display})");
        }
        return failed;
    }

    IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (msg == Native.WM_HOTKEY && wParam.ToInt32() == ToggleId) { handled = true; Toggle?.Invoke(); }
        else if (msg == Native.WM_HOTKEY && _modeIds.TryGetValue(wParam.ToInt32(), out var mode)) { handled = true; ModeToggle?.Invoke(mode); }
        return IntPtr.Zero;
    }

    public void Dispose()
    {
        if (_hook != IntPtr.Zero) { Native.UnhookWindowsHookEx(_hook); _hook = IntPtr.Zero; }
        if (_msgWindow != null)
        {
            if (_toggleRegistered) Native.UnregisterHotKey(_msgWindow.Handle, ToggleId);
            foreach (var id in _modeIds.Keys) Native.UnregisterHotKey(_msgWindow.Handle, id);
            _msgWindow.Dispose();
            _msgWindow = null;
        }
    }
}
