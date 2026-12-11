import AppKit
import Carbon.HIToolbox

/// Hot key id → action (1 = Umschalt-Kürzel, 2/3 = Return/Enter während einer Umschalt-Aufnahme).
private var murmelHotkeyActions: [UInt32: () -> Void] = [:]

/// Hold-to-talk (single modifier key) + toggle shortcut (Carbon hot key, works without extra permissions).
@MainActor
final class HotkeyManager {
    var onHoldDown: (() -> Void)?
    var onHoldUp: (() -> Void)?
    var onHoldInterrupted: (() -> Void)?
    var onToggle: (() -> Void)?
    var onEscape: (() -> Void)?
    var onReturn: (() -> Void)?
    /// A mode's own shortcut (mode id).
    var onModeToggle: ((String) -> Void)?
    private var modeRefs: [EventHotKeyRef] = []

    var holdKey: HoldKey = .rightCommand {
        didSet { holdIsDown = false }
    }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var holdIsDown = false
    private var hotKeyRef: EventHotKeyRef?
    private var returnRefs: [EventHotKeyRef] = []
    private var handlerInstalled = false

    func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
            return e
        }
    }

    func removeMonitors() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func handle(_ e: NSEvent) {
        switch e.type {
        case .flagsChanged:
            guard holdKey != .none, e.keyCode == holdKey.keyCode else { return }
            let down = holdKey.isDown(e.modifierFlags)
            if down, !holdIsDown {
                holdIsDown = true
                onHoldDown?()
            } else if !down, holdIsDown {
                holdIsDown = false
                onHoldUp?()
            }
        case .keyDown:
            if e.keyCode == UInt16(kVK_Escape) { onEscape?() }
            if holdIsDown { onHoldInterrupted?() }
        default:
            break
        }
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { murmelHotkeyActions[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
        handlerInstalled = true
        murmelHotkeyActions[1] = { [weak self] in MainActor.assumeIsolated { self?.onToggle?() } }
        murmelHotkeyActions[2] = { [weak self] in MainActor.assumeIsolated { self?.onReturn?() } }
        murmelHotkeyActions[3] = murmelHotkeyActions[2]
    }

    func registerToggle(_ hk: Hotkey?) {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
        guard let hk else { return }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x4D52_4D4C), id: 1)
        RegisterEventHotKey(hk.keyCode, hk.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    /// While a toggle dictation runs, Return/Enter finishes it. Registered as hot key so the key is
    /// swallowed (no stray line break or sent chat message in the app below) – and only for that time.
    func captureReturn(_ on: Bool) {
        for r in returnRefs { UnregisterEventHotKey(r) }
        returnRefs.removeAll()
        guard on else { return }
        installHandler()
        for (n, code) in [(UInt32(2), UInt32(kVK_Return)), (3, UInt32(kVK_ANSI_KeypadEnter))] {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x4D52_4D4C), id: n)
            if RegisterEventHotKey(code, 0, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref { returnRefs.append(ref) }
        }
    }

    /// Every mode with a shortcut gets its own Carbon hot key (ids from 100).
    func registerModes(_ modes: [DictationMode]) {
        for r in modeRefs { UnregisterEventHotKey(r) }
        modeRefs.removeAll()
        for k in Array(murmelHotkeyActions.keys) where k >= 100 { murmelHotkeyActions[k] = nil }
        installHandler()
        for (i, m) in modes.enumerated() {
            guard let hk = m.hotkey else { continue }
            let n = UInt32(100 + i)
            let modeID = m.id
            murmelHotkeyActions[n] = { [weak self] in MainActor.assumeIsolated { self?.onModeToggle?(modeID) } }
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x4D52_4D4C), id: n)
            if RegisterEventHotKey(hk.keyCode, hk.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                modeRefs.append(ref)
            }
        }
    }

    /// While a shortcut is being recorded in the settings, no shortcut may fire.
    func suspendToggle() {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
        for r in modeRefs { UnregisterEventHotKey(r) }
        modeRefs.removeAll()
    }
}
