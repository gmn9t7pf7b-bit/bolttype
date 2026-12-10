import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = AppSettings.shared
    lazy var controller = DictationController(settings: settings)
    let status = AppStatus()
    private let hotkeys = HotkeyManager()
    private var orb: OrbController!
    private var questions: QuestionPanelController!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var mcp: MCPServer?
    private var bag = Set<AnyCancellable>()
    private var trustTimer: Timer?
    private var wasTrusted = AXIsProcessTrusted()
    private var menuActions: [MenuAction] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        orb = OrbController(controller: controller, settings: settings)
        orb.onOpenSettings = { [weak self] in self?.openSettings() }
        orb.show()
        questions = QuestionPanelController(controller: controller, orb: orb)
        setupStatusItem()
        setupHotkeys()
        startMCP()

        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        }
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(opts)
        }
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkTrust() }
        }
        if (Keychain.get(settings.provider.keychainAccount) ?? "").isEmpty { openSettings() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        mcp?.stop()
    }

    private func checkTrust() {
        status.refresh()
        let trusted = AXIsProcessTrusted()
        if trusted && !wasTrusted { hotkeys.installMonitors() } // global key monitors only work once trusted
        wasTrusted = trusted
    }

    private func setupHotkeys() {
        hotkeys.onHoldDown = { [weak self] in self?.controller.holdDown() }
        hotkeys.onHoldUp = { [weak self] in self?.controller.holdUp() }
        hotkeys.onHoldInterrupted = { [weak self] in self?.controller.holdInterrupted() }
        hotkeys.onToggle = { [weak self] in self?.controller.toggle() }
        hotkeys.onEscape = { [weak self] in self?.controller.escape() }
        hotkeys.holdKey = settings.holdKey
        hotkeys.installMonitors()
        hotkeys.registerToggle(settings.toggleHotkey)
        settings.$holdKey.dropFirst().sink { [weak self] k in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hotkeys.holdKey = k } }
        }.store(in: &bag)
        settings.$toggleHotkey.dropFirst().sink { [weak self] hk in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hotkeys.registerToggle(hk) } }
        }.store(in: &bag)
    }

    private func startMCP() {
        let c = controller
        let st = status
        do {
            let server = try MCPServer(
                port: UInt16(clamping: settings.mcpPort),
                ask: { qs, key in await c.ask(questions: qs, key: key) },
                cancel: { key in await c.cancelAsk(key: key) })
            server.onState = { s in DispatchQueue.main.async { st.mcp = s } }
            try server.start()
            mcp = server
        } catch {
            status.mcp = "Fehler: \(error.localizedDescription)"
        }
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            let img = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "Murmel")
            img?.isTemplate = true
            b.image = img
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menuActions.removeAll()
        func add(_ title: String, key: String = "", _ action: @escaping () -> Void) {
            let a = MenuAction(action)
            menuActions.append(a)
            let it = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: key)
            it.target = a
            menu.addItem(it)
        }
        add(controller.isBusy ? "Diktat beenden" : "Diktat starten") { [weak self] in self?.controller.toggle() }
        if let hk = settings.toggleHotkey {
            let info = NSMenuItem(title: "Kurzbefehl: \(hk.display)  ·  Halten: \(settings.holdKey.title)", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
        }
        menu.addItem(.separator())
        if !controller.history.isEmpty {
            let sub = NSMenu()
            for item in controller.history.prefix(8) {
                let a = MenuAction {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.text, forType: .string)
                }
                menuActions.append(a)
                let title = item.text.count > 50 ? String(item.text.prefix(50)) + "…" : item.text
                let it = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: "")
                it.target = a
                sub.addItem(it)
            }
            let parent = NSMenuItem(title: "Letzte Diktate (kopieren)", action: nil, keyEquivalent: "")
            parent.submenu = sub
            menu.addItem(parent)
        }
        add(settings.orbVisibility == .always ? "Kugel nur beim Diktieren zeigen" : "Kugel immer zeigen") { [weak self] in
            guard let self else { return }
            self.settings.orbVisibility = self.settings.orbVisibility == .always ? .active : .always
        }
        add("Kugel-Position zurücksetzen") { [weak self] in self?.orb.resetPosition() }
        menu.addItem(.separator())
        add("Einstellungen …", key: ",") { [weak self] in self?.openSettings() }
        add("Murmel beenden", key: "q") { NSApp.terminate(nil) }
    }

    // MARK: Settings window

    func openSettings() {
        status.refresh()
        if settingsWindow == nil {
            let view = SettingsView(settings: settings, controller: controller, status: status) { [weak self] suspend in
                guard let self else { return }
                if suspend { self.hotkeys.suspendToggle() } else { self.hotkeys.registerToggle(self.settings.toggleHotkey) }
            }
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Murmel"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
