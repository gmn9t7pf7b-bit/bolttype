import AppKit
import ApplicationServices

enum InsertResult { case pasted, clipboard }

/// Puts text where the cursor is. If no text field has focus, the text stays in the clipboard.
@MainActor
enum TextInserter {
    private enum Focus { case editable, notEditable, unknown }

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    private static let nonTextRoles: Set<String> = [
        "AXList", "AXOutline", "AXTable", "AXBrowser", "AXButton", "AXImage", "AXScrollArea", "AXWindow",
        "AXApplication", "AXMenu", "AXMenuBar", "AXSplitGroup", "AXToolbar", "AXCheckBox", "AXRadioButton",
        "AXRow", "AXCell", "AXWebArea", "AXStaticText", "AXLink", "AXTabGroup", "AXPopUpButton",
    ]

    static func insert(_ text: String, restoreClipboard: Bool, pressReturn: Bool = false) -> InsertResult {
        let pb = NSPasteboard.general
        guard AXIsProcessTrusted() else {
            write(text, to: pb, transient: false)
            return .clipboard
        }
        switch focusState() {
        case .notEditable:
            write(text, to: pb, transient: false)
            return .clipboard
        case .unknown:
            // Can't tell (some Electron apps): paste anyway and leave the text in the clipboard as a fallback.
            write(text, to: pb, transient: false)
            sendPaste()
            if pressReturn { sendReturnSoon() }
            return .pasted
        case .editable:
            let saved = restoreClipboard ? snapshot(pb) : nil
            write(text, to: pb, transient: restoreClipboard)
            let ourChange = pb.changeCount
            sendPaste()
            if pressReturn { sendReturnSoon() }
            if let saved {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    guard pb.changeCount == ourChange else { return }
                    pb.clearContents()
                    if !saved.isEmpty { pb.writeObjects(saved) }
                }
            }
            return .pasted
        }
    }

    private static func focusState() -> Focus {
        if let app = NSWorkspace.shared.frontmostApplication {
            // Electron/Chromium only build their accessibility tree on request.
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        let sys = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused)
        if err == .noValue { return .notEditable }
        guard err == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unknown }
        let el = focused as! AXUIElement

        var roleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
        let role = roleRef as? String ?? ""
        if textRoles.contains(role) { return .editable }

        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(el, kAXSelectedTextRangeAttribute as CFString, &settable) == .success, settable.boolValue {
            return .editable
        }
        if AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue,
           role != "AXSlider", role != "AXCheckBox" {
            return .editable
        }
        if nonTextRoles.contains(role) { return .notEditable }
        return .unknown
    }

    private static func write(_ text: String, to pb: NSPasteboard, transient: Bool) {
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if transient {
            // Lets clipboard managers ignore the short-lived paste.
            item.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        }
        pb.writeObjects([item])
    }

    private static func snapshot(_ pb: NSPasteboard) -> [NSPasteboardItem] {
        (pb.pasteboardItems ?? []).map { old in
            let copy = NSPasteboardItem()
            for t in old.types { if let data = old.data(forType: t) { copy.setData(data, forType: t) } }
            return copy
        }
    }

    /// Return a moment after ⌘V, so the app has inserted the text before it gets the Return.
    private static func sendReturnSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            let src = CGEventSource(stateID: .combinedSessionState)
            let key: CGKeyCode = 36 // kVK_Return
            CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false)?.post(tap: .cghidEventTap)
        }
    }

    private static func sendPaste() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: src, virtualKey: vKey, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
