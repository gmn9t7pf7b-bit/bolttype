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
        installEditMenu()
        orb = OrbController(controller: controller, settings: settings)
        orb.onOpenSettings = { [weak self] in self?.openSettings(.general) }
        orb.show()
        questions = QuestionPanelController(controller: controller, orb: orb)
        setupStatusItem()
        setupHotkeys()
        startMCP()
        Updater.shared.start(settings: settings)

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

    /// Menu-bar apps have no main menu, so ⌘V/⌘C/⌘X/⌘A/⌘Z never reach text fields (z. B. das API-Key-Feld).
    /// An invisible Edit menu routes those shortcuts through the responder chain as usual.
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "\(Brand.name) beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Bearbeiten")
        edit.addItem(withTitle: "Widerrufen", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Wiederholen", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Ausschneiden", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Kopieren", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Einsetzen", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Alles auswählen", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Fenster")
        windowMenu.addItem(withTitle: "Schließen", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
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
        hotkeys.onModeToggle = { [weak self] id in self?.controller.toggle(modeID: id) }
        hotkeys.onEscape = { [weak self] in self?.controller.escape() }
        hotkeys.onReturn = { [weak self] in self?.controller.returnPressed() }
        controller.$returnFinishes.removeDuplicates().sink { [weak self] on in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hotkeys.captureReturn(on) } }
        }.store(in: &bag)
        hotkeys.holdKey = settings.holdKey
        hotkeys.installMonitors()
        hotkeys.registerToggle(settings.toggleHotkey)
        hotkeys.registerModes(settings.modes)
        settings.$modes.dropFirst().map { $0.map(\.hotkey) }.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hotkeys.registerModes(self?.settings.modes ?? []) } }
        }.store(in: &bag)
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
            b.image = Self.menuBarIcon()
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

    /// Own mark instead of the generic "waveform" symbol (Spokenly and Speak11 use that one):
    /// the orb as a ring with three voice bars inside, drawn as a template so it follows light/dark menu bars.
    static func menuBarIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let ring = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 1.5, width: 15, height: 15))
            ring.lineWidth = 1.7
            ring.stroke()
            let bars: [(CGFloat, CGFloat)] = [(5.5, 4.2), (8.15, 8.2), (10.8, 5.6)]
            for (x, h) in bars {
                NSBezierPath(roundedRect: NSRect(x: x, y: 9 - h / 2, width: 1.7, height: h), xRadius: 0.85, yRadius: 0.85).fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = Brand.name
        return img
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
        add("Meetings …") { MeetingWindowController.shared.show() }
        add("Audiodatei in Text umwandeln …") { [weak self] in
            let p = NSOpenPanel()
            p.allowedContentTypes = [.audio]
            NSApp.activate()
            if p.runModal() == .OK, let u = p.url { self?.controller.transcribeFile(u) }
        }
        menu.addItem(.separator())
        add(settings.orbVisibility == .always ? "Anzeige nur beim Diktieren zeigen" : "Anzeige immer zeigen") { [weak self] in
            guard let self else { return }
            self.settings.orbVisibility = self.settings.orbVisibility == .always ? .active : .always
        }
        add("Anzeige-Position zurücksetzen") { [weak self] in self?.orb.resetPosition() }
        menu.addItem(.separator())
        add("Einstellungen …", key: ",") { [weak self] in self?.openSettings(.general) }
        add("Feedback senden …") { FeedbackWindow.shared.show() }
        add("\(Brand.name) beenden", key: "q") { NSApp.terminate(nil) }
    }

    // MARK: Settings window

    func openSettings(_ pane: SettingsPane = .general) {
        status.refresh()
        nav.pane = pane
        if settingsWindow == nil {
            let view = SettingsView(settings: settings, controller: controller, status: status, nav: nav) { [weak self] suspend in
                guard let self else { return }
                if suspend {
                    self.hotkeys.suspendToggle()
                } else {
                    self.hotkeys.registerToggle(self.settings.toggleHotkey)
                    self.hotkeys.registerModes(self.settings.modes)
                }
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
        bringToFront(settingsWindow)
    }

    /// Menu-bar apps (LSUIElement) are not reliably activated by `activate(ignoringOtherApps:)` since macOS 14 –
    /// the window then opened behind the frontmost app (e.g. Claude). Lift it above everything once, activate,
    /// then drop it back to the normal level so it behaves like an ordinary window afterwards.
    func bringToFront(_ w: NSWindow?) {
        guard let w else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.level = .floating
        w.orderFrontRegardless()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak w] in w?.level = .normal }
    }
}
