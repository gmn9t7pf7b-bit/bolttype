#if DEBUG
import AppKit
import SwiftUI

extension DictationController {
    func debugSet(phase: Phase, level: Float, session: QuestionSession? = nil) {
        setDebug(phase: phase, level: level)
        self.session = session
    }
}

/// Debug builds only: `MURMEL_SNAPSHOT=/dir .build/debug/Murmel` renders the UI states to PNG files.
@MainActor
enum DebugSnapshots {
    static func run(dir: String) {
        Glass.snapshotMode = true
        let s = AppSettings.shared
        let out = URL(fileURLWithPath: dir)
        func save(_ view: some View, _ name: String, scale: CGFloat = 2) {
            let r = ImageRenderer(content: view)
            r.scale = scale
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: out.appendingPathComponent(name))
            }
        }
        func saveWindow(_ view: some View, _ name: String, size: NSSize, dark: Bool) {
            let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -5000, y: -5000), size: size),
                             styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            w.contentViewController = NSHostingController(rootView: view)
            w.setContentSize(size)
            w.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            if let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: NSBitmapImageRep.FileType.png, properties: [:])?.write(to: out.appendingPathComponent(name))
            }
            w.orderOut(nil)
        }
        let desk = LinearGradient(colors: [Color(red: 0.55, green: 0.65, blue: 0.80), Color(red: 0.85, green: 0.72, blue: 0.70)],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        let states: [(String, DictationController.Phase, Float)] = [
            ("Ruhe", .idle, 0), ("Sprechen leise", .recording, 0.2), ("Sprechen laut", .recording, 0.9),
            ("Erkennt", .transcribing, 0), ("Eingefügt", .inserted, 0), ("Zwischenablage", .clipboard, 0),
            ("Fehler", .error("API-Key fehlt"), 0),
        ]
        var cells: [AnyView] = []
        for (name, phase, level) in states {
            let cc = DictationController(settings: s)
            cc.debugSet(phase: phase, level: level)
            cells.append(AnyView(VStack(spacing: 6) {
                IndicatorView(controller: cc, settings: s).frame(width: 190, height: 100)
                Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85))
            }))
        }
        save(HStack(spacing: 0) { ForEach(0..<cells.count, id: \.self) { cells[$0] } }.padding(20).background(desk),
             "indicator-states.png")

        // Fehler-Pille am rechten/linken Bildschirmrand: wächst zur Mitte, Kugel bleibt (gestrichelt = Bildschirmrand).
        var edgeCells: [AnyView] = []
        for anchor in [PillAnchor.growLeft, .growRight] {
            let cc = DictationController(settings: s)
            cc.debugSet(phase: .error("Kein API-Key für ElevenLabs hinterlegt – Einstellungen öffnen"), level: 0)
            let l = OrbLayout(); l.anchor = anchor
            edgeCells.append(AnyView(IndicatorView(controller: cc, settings: s, layout: l)
                .frame(width: OrbLayout.windowWidth, height: 100)
                .overlay(Rectangle().stroke(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.white.opacity(0.5))
                    .frame(width: 2, height: 100).offset(x: anchor == .growLeft ? s.orbSize / 2 + 20 : -s.orbSize / 2 - 20))))
        }
        save(VStack(spacing: 10) { ForEach(0..<edgeCells.count, id: \.self) { edgeCells[$0] } }.padding(20).background(desk),
             "indicator-edges.png")

        let c = DictationController(settings: s)
        var sess = DictationController.QuestionSession(id: UUID(), questions: [
            "Soll die Anzeige standardmäßig unten rechts sitzen oder lieber oben in der Mitte?", "Zweite Frage"])
        sess.hint = nil
        c.debugSet(phase: .recording, level: 0.6, session: sess)
        save(QuestionCard(controller: c).padding(40).background(desk), "question-card.png")

        let st = AppStatus()
        let nav = SettingsNavigation()
        for dark in [false, true] {
            nav.pane = .general
            saveWindow(SettingsView(settings: s, controller: c, status: st, nav: nav) { _ in }, "settings-\(dark ? "dark" : "light").png",
                       size: NSSize(width: 780, height: 560), dark: dark)
        }
        nav.pane = .recognition
        saveWindow(SettingsView(settings: s, controller: c, status: st, nav: nav) { _ in }, "settings-recognition.png",
                   size: NSSize(width: 780, height: 560), dark: false)
        for pane in [SettingsPane.modes, .dictionary, .assistants, .history, .meetings] {
            nav.pane = pane
            saveWindow(SettingsView(settings: s, controller: c, status: st, nav: nav) { _ in }, "settings-\(pane.rawValue).png",
                       size: NSSize(width: 780, height: 720), dark: false)
        }
        saveWindow(MenuPopoverView(settings: s, controller: c, status: st, openSettings: { _ in }, close: {}),
                   "menu-popover.png", size: NSSize(width: 320, height: 300), dark: false)
    }
}
#endif
