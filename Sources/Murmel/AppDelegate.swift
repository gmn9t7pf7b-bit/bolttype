import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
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
    private let nav = SettingsNavigation()
    private let popover = NSPopover()

    func applicationDidFinishLaunching(_ notification: Notification) {
        orb = OrbController(controller: controller, settings: settings)
        orb.onOpenSettings = { [weak self] in self?.openSettings(.general) }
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
        if (Keychain.get(settings.provider.keychainAccount) ?? "").isEmpty { openSettings(.recognition) }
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
            let img = NSImage(systemSymbolName: "waveform", accessibilityDescription: Brand.name)
            img?.isTemplate = true
            b.image = img
            b.target = self
            b.action = #selector(statusClicked)
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: MenuPopoverView(
            settings: settings, controller: controller, status: status,
            openSettings: { [weak self] pane in
                self?.popover.performClose(nil)
                self?.openSettings(pane)
            },
            close: { [weak self] in self?.popover.performClose(nil) }))
    }

    @objc private func statusClicked() {
        guard let b = statusItem.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            menuNeedsUpdate(menu)
            statusItem.menu = menu
            b.performClick(nil)
            statusItem.menu = nil
            return
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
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
        menu.addItem(.separator())
        add(settings.orbVisibility == .always ? "Anzeige nur beim Diktieren zeigen" : "Anzeige immer zeigen") { [weak self] in
            guard let self else { return }
            self.settings.orbVisibility = self.settings.orbVisibility == .always ? .active : .always
        }
        add("Anzeige-Position zurücksetzen") { [weak self] in self?.orb.resetPosition() }
        menu.addItem(.separator())
        add("Einstellungen …", key: ",") { [weak self] in self?.openSettings(.general) }
        add("\(Brand.name) beenden", key: "q") { NSApp.terminate(nil) }
    }

    // MARK: Settings window

    func openSettings(_ pane: SettingsPane = .general) {
        status.refresh()
        nav.pane = pane
        if settingsWindow == nil {
            let view = SettingsView(settings: settings, controller: controller, status: status, nav: nav) { [weak self] suspend in
                guard let self else { return }
                if suspend { self.hotkeys.suspendToggle() } else { self.hotkeys.registerToggle(self.settings.toggleHotkey) }
            }
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = Brand.name
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.toolbarStyle = .unified
            w.setContentSize(NSSize(width: 780, height: 560))
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
