import AppKit
import Carbon.HIToolbox

private var murmelHotkeyAction: (() -> Void)?

/// Hold-to-talk (single modifier key) + toggle shortcut (Carbon hot key, works without extra permissions).
@MainActor
final class HotkeyManager {
    var onHoldDown: (() -> Void)?
    var onHoldUp: (() -> Void)?
    var onHoldInterrupted: (() -> Void)?
    var onToggle: (() -> Void)?
    var onEscape: (() -> Void)?

    var holdKey: HoldKey = .rightCommand {
        didSet { holdIsDown = false }
    }

    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var holdIsDown = false
    private var hotKeyRef: EventHotKeyRef?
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

    func registerToggle(_ hk: Hotkey?) {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
        guard let hk else { return }
        if !handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { murmelHotkeyAction?() }
                return noErr
            }, 1, &spec, nil, nil)
            handlerInstalled = true
        }
        murmelHotkeyAction = { [weak self] in
            MainActor.assumeIsolated { self?.onToggle?() }
        }
        let id = EventHotKeyID(signature: OSType(0x4D52_4D4C), id: 1)
        RegisterEventHotKey(hk.keyCode, hk.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    func suspendToggle() {
        if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    }
}
