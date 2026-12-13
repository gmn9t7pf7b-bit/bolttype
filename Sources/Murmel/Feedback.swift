import AppKit
import SwiftUI

/// Feedback an den Entwickler: Sicherheit / Fehler / Neue Funktion.
/// Geht per HTTPS an feedback.jojuworld.com (Cloudflare Worker, Daten in der EU).
/// Mitgeschickt wird nur: Kategorie, Text, freiwillige E-Mail, App-Version, macOS-Version.
/// Keine Diktate, kein Verlauf, keine API-Keys.
enum FeedbackKategorie: String, CaseIterable, Identifiable {
    case fehler, wunsch, sicherheit
    var id: String { rawValue }
    var titel: String {
        switch self {
        case .fehler: return "Fehler"
        case .wunsch: return "Neue Funktion"
        case .sicherheit: return "Sicherheit"
        }
    }
    var beschreibung: String {
        switch self {
        case .fehler: return "Etwas funktioniert nicht."
        case .wunsch: return "Etwas fehlt dir."
        case .sicherheit: return "Eine Lücke oder ein Risiko."
        }
    }
    var symbol: String {
        switch self {
        case .fehler: return "ladybug"
        case .wunsch: return "lightbulb"
        case .sicherheit: return "lock.shield"
        }
    }
    var farbe: Color {
        switch self {
        case .fehler: return .orange
        case .wunsch: return .blue
        case .sicherheit: return .red
        }
    }
}

enum FeedbackSender {
    static let endpoint = URL(string: "https://feedback.jojuworld.com/api/feedback")!
    static let maxText = 4000

    static var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
    }
    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    /// Schickt das Feedback. Liefert nil bei Erfolg, sonst eine verständliche Fehlermeldung.
    static func send(kategorie: FeedbackKategorie, text: String, kontakt: String) async -> String? {
        var body: [String: String] = [
            "app": "bolttype",
            "kategorie": kategorie.rawValue,
            "text": String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxText)),
            "version": appVersion,
            "system": systemVersion,
        ]
        let mail = kontakt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !mail.isEmpty { body["kontakt"] = mail }

        var req = URLRequest(url: endpoint, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        // Eigene, kurzlebige Sitzung: keine Cookies, kein Cache.
        let session = URLSession(configuration: .ephemeral)
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 { return nil }
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            return msg.map { String($0.prefix(200)) } ?? "Senden hat nicht geklappt (Fehler \(code))."
        } catch {
            return "Keine Verbindung zum Feedback-Dienst. Bitte später noch einmal versuchen."
        }
    }
}

struct FeedbackView: View {
    var close: () -> Void
    @State private var kategorie: FeedbackKategorie? = nil
    @State private var text = ""
    @State private var kontakt = ""
    @State private var sendet = false
    @State private var fertig = false
    @State private var fehler: String? = nil

    private var bereit: Bool {
        kategorie != nil && text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 && !sendet
    }

    var body: some View {
        Group {
            if fertig { danke } else { formular }
        }
        .padding(20)
        .frame(width: 460)
    }

    private var danke: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 40)).foregroundStyle(.green)
            Text("Danke!").font(.system(size: 17, weight: .semibold))
            Text("Dein Feedback ist angekommen.").foregroundStyle(.secondary)
            Button("Schließen") { close() }.keyboardShortcut(.defaultAction).padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private var formular: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Feedback senden").font(.system(size: 17, weight: .semibold))
            Text("Worum geht es?").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(FeedbackKategorie.allCases) { k in
                    Button { kategorie = k } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Image(systemName: k.symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(k.farbe)
                            Text(k.titel).font(.system(size: 12.5, weight: .semibold))
                            Text(k.beschreibung).font(.system(size: 11)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(kategorie == k ? k.farbe.opacity(0.12) : Color.primary.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(kategorie == k ? k.farbe : Color.primary.opacity(0.1), lineWidth: kategorie == k ? 1.5 : 0.5))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(k.titel)
                    .accessibilityAddTraits(kategorie == k ? .isSelected : [])
                }
            }
            if kategorie == .sicherheit {
                Text("Bitte keine API-Keys oder Passwörter mitschicken – nur beschreiben, was dir aufgefallen ist.")
                    .font(.system(size: 11.5)).foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Was möchtest du mitteilen?").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 130)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                    .onChange(of: text) { _, neu in if neu.count > FeedbackSender.maxText { text = String(neu.prefix(FeedbackSender.maxText)) } }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("E-Mail für Rückfragen (freiwillig)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                TextField("name@beispiel.de", text: $kontakt).textFieldStyle(.roundedBorder)
            }
            Text("Mitgeschickt werden nur Kategorie, Text, deine E-Mail (falls angegeben), \(Brand.name)-Version \(FeedbackSender.appVersion) und \(FeedbackSender.systemVersion). Keine Diktate, kein Verlauf.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let fehler {
                Text(fehler).font(.system(size: 12)).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Abbrechen") { close() }.keyboardShortcut(.cancelAction)
                Button(sendet ? "Wird gesendet …" : "Senden") { senden() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!bereit)
            }
        }
    }

    private func senden() {
        guard let kategorie, bereit else { return }
        sendet = true; fehler = nil
        Task {
            let err = await FeedbackSender.send(kategorie: kategorie, text: text, kontakt: kontakt)
            await MainActor.run {
                sendet = false
                if let err { fehler = err } else { fertig = true }
            }
        }
    }
}

/// Eigenes kleines Fenster, jedes Mal frisch (leeres Formular).
@MainActor
final class FeedbackWindow {
    static let shared = FeedbackWindow()
    private var window: NSWindow?

    func show() {
        if let w = window, w.isVisible { lift(w); return }
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.contentViewController = NSHostingController(rootView: FeedbackView { [weak w] in w?.close() })
        w.title = "\(Brand.name) – Feedback"
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        lift(w)
    }

    /// Wie AppDelegate.bringToFront: Menüleisten-Apps kommen sonst hinter der aktiven App hoch.
    private func lift(_ w: NSWindow) {
        w.level = .floating
        w.orderFrontRegardless()
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak w] in w?.level = .normal }
    }
}
