using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;

namespace BoltType;

internal enum InsertResult { Pasted, Clipboard }

/// <summary>Puts text where the cursor is (clipboard + Ctrl+V). If no text field has focus, the text stays in the clipboard.</summary>
internal static class TextInserter
{
    enum Focus { Editable, NotEditable, Unknown }

    static readonly HashSet<ControlType> NonText = new()
    {
        ControlType.Button, ControlType.List, ControlType.ListItem, ControlType.Tree, ControlType.TreeItem,
        ControlType.Menu, ControlType.MenuItem, ControlType.MenuBar, ControlType.TabItem, ControlType.Image,
        ControlType.Hyperlink, ControlType.CheckBox, ControlType.RadioButton, ControlType.Slider, ControlType.ScrollBar,
        ControlType.Header, ControlType.HeaderItem, ControlType.SplitButton, ControlType.ToolBar,
    };

    public static async Task<InsertResult> InsertAsync(string text, bool restoreClipboard, bool pressReturn = false)
    {
        // UI Automation can hang on unresponsive apps: ask on a worker thread, give up after 400 ms.
        var query = Task.Run(FocusState);
        var focus = await Task.WhenAny(query, Task.Delay(400)) == query ? query.Result : Focus.Unknown;

        switch (focus)
        {
            case Focus.NotEditable:
                SetClipboard(text, transient: false);
                return InsertResult.Clipboard;
            case Focus.Unknown:
                // Can't tell (e.g. terminals, some Electron apps): paste anyway and leave the text in the clipboard.
                SetClipboard(text, transient: false);
                await SendPasteAsync();
                if (pressReturn) await SendReturnAsync();
                return InsertResult.Pasted;
            default:
                var saved = restoreClipboard ? Snapshot() : null;
                SetClipboard(text, transient: restoreClipboard);
                var ours = Native.GetClipboardSequenceNumber();
                await SendPasteAsync();
                if (pressReturn) await SendReturnAsync();
                if (saved != null)
                {
                    await Task.Delay(800);
                    if (Native.GetClipboardSequenceNumber() == ours) TrySet(saved);
                }
                return InsertResult.Pasted;
        }
    }

    static Focus FocusState()
    {
        try
        {
            var el = AutomationElement.FocusedElement;
            if (el == null) return Focus.NotEditable;
            var ct = el.Current.ControlType;
            if (el.TryGetCurrentPattern(ValuePattern.Pattern, out var vp))
                return ((ValuePattern)vp).Current.IsReadOnly ? Focus.NotEditable : Focus.Editable;
            if (ct == ControlType.Edit) return Focus.Editable;
            if (NonText.Contains(ct)) return Focus.NotEditable;
            return Focus.Unknown;
        }
        catch (Exception)
        {
            return Focus.Unknown;
        }
    }

    public static void SetClipboard(string text, bool transient)
    {
        var data = new DataObject();
        data.SetText(text, TextDataFormat.UnicodeText);
        if (transient)
        {
            // Keeps the short-lived paste out of Win+V history, cloud clipboard and clipboard managers.
            data.SetData("ExcludeClipboardContentFromMonitorProcessing", new MemoryStream(new byte[] { 0 }));
            data.SetData("CanIncludeInClipboardHistory", new MemoryStream(BitConverter.GetBytes(0)));
            data.SetData("CanUploadToCloudClipboard", new MemoryStream(BitConverter.GetBytes(0)));
        }
        TrySet(data);
    }

    static void TrySet(IDataObject data)
    {
        for (int i = 0; i < 10; i++)
        {
            try { Clipboard.SetDataObject(data, true); return; }
            catch (ExternalException) { System.Threading.Thread.Sleep(30); } // clipboard busy
        }
    }

    static DataObject? Snapshot()
    {
        try
        {
            var src = Clipboard.GetDataObject();
            if (src == null) return null;
            var copy = new DataObject();
            foreach (var f in src.GetFormats(false))
            {
                try { var d = src.GetData(f, false); if (d != null) copy.SetData(f, d, false); }
                catch (Exception) { /* some formats can't be copied (z. B. Metafiles) */ }
            }
            return copy.GetFormats().Length > 0 ? copy : null;
        }
        catch (Exception) { return null; }
    }

    /// <summary>Enter a moment after Ctrl+V, so the app has inserted the text first. Injected → our own hook ignores it.</summary>
    static async Task SendReturnAsync()
    {
        await Task.Delay(120);
        const ushort VK_RETURN = 0x0D;
        var inputs = new[] { Key(VK_RETURN, false), Key(VK_RETURN, true) };
        Native.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Native.INPUT>());
    }

    static async Task SendPasteAsync()
    {
        // Wait (max. 1 s) until Alt/Shift/Win from the shortcut are released – otherwise Ctrl+Alt+V ≠ paste.
        int[] mods = { 0x10, 0x12, 0x5B, 0x5C }; // Shift, Alt, LWin, RWin
        for (int i = 0; i < 20 && mods.Any(m => (Native.GetAsyncKeyState(m) & 0x8000) != 0); i++) await Task.Delay(50);

        const ushort VK_CONTROL = 0x11, VK_V = 0x56;
        var inputs = new[] { Key(VK_CONTROL, false), Key(VK_V, false), Key(VK_V, true), Key(VK_CONTROL, true) };
        Native.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Native.INPUT>());
    }

    static Native.INPUT Key(ushort vk, bool up) => new()
    {
        type = Native.INPUT_KEYBOARD,
        U = new Native.InputUnion
        {
            ki = new Native.KEYBDINPUT { wVk = vk, wScan = (ushort)Native.MapVirtualKey(vk, 0), dwFlags = up ? Native.KEYEVENTF_KEYUP : 0 },
        },
    };
}
