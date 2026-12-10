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
        let s = AppSettings.shared
        let c = DictationController(settings: s)
        func save(_ view: some View, _ name: String, scale: CGFloat = 2) {
            let r = ImageRenderer(content: view)
            r.scale = scale
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
            }
        }
        let bg = LinearGradient(colors: [Color(white: 0.85), Color(white: 0.55)], startPoint: .top, endPoint: .bottom)
        let states: [(String, DictationController.Phase, Float)] = [
            ("idle", .idle, 0), ("rec-quiet", .recording, 0.15), ("rec-loud", .recording, 0.85),
            ("transcribing", .transcribing, 0), ("inserted", .inserted, 0), ("clipboard", .clipboard, 0),
            ("error", .error("API-Fehler 401: Incorrect API key"), 0),
        ]
        var row: [AnyView] = []
        for (name, phase, level) in states {
            let cc = DictationController(settings: s)
            cc.debugSet(phase: phase, level: level)
            row.append(AnyView(VStack {
                OrbView(controller: cc, settings: s).frame(width: 190, height: 190)
                Text(name).font(.caption)
            }))
        }
        save(HStack(spacing: 0) { ForEach(0..<row.count, id: \.self) { row[$0] } }.padding().background(bg), "orb-states.png")

        var sess = DictationController.QuestionSession(id: UUID(), questions: [
            "Soll ich die Kugel standardmäßig unten rechts platzieren oder lieber oben in der Mitte?", "Zweite Frage"])
        sess.hint = "Nichts gehört – sprich nochmal oder tippe."
        c.debugSet(phase: .recording, level: 0.6, session: sess)
        save(QuestionCard(controller: c)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color(white: 0.97)))
            .padding(30).background(bg), "question-card.png")

        let w = NSWindow(contentViewController: NSHostingController(rootView:
            SettingsView(settings: s, controller: c, status: AppStatus()) { _ in }))
        w.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        w.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        if let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("settings.png"))
        }
    }
}
#endif
