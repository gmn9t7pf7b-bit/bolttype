import AppKit
import AVFoundation
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

final class AppStatus: ObservableObject {
    @Published var mcp = "startet …"
    @Published var accessibility = AXIsProcessTrusted()
    @Published var mic = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    func refresh() {
        accessibility = AXIsProcessTrusted()
        mic = AVCaptureDevice.authorizationStatus(for: .audio)
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: DictationController
    @ObservedObject var status: AppStatus
    var onSuspendHotkey: (Bool) -> Void

    var body: some View {
        TabView {
            RecognitionTab(settings: settings)
                .tabItem { Label("Erkennung", systemImage: "waveform") }
            KeysTab(settings: settings, onSuspendHotkey: onSuspendHotkey)
                .tabItem { Label("Tasten", systemImage: "keyboard") }
            OrbTab(settings: settings)
                .tabItem { Label("Kugel", systemImage: "circle.circle") }
            ClaudeTab(controller: controller, status: status)
                .tabItem { Label("Claude", systemImage: "sparkles") }
            SystemTab(settings: settings, status: status)
                .tabItem { Label("System", systemImage: "lock.shield") }
            HistoryTab(controller: controller)
                .tabItem { Label("Verlauf", systemImage: "clock") }
        }
        .padding(.top, 6)
        .frame(width: 600, height: 520)
    }
}

// MARK: - Erkennung

struct RecognitionTab: View {
    @ObservedObject var settings: AppSettings
    @State private var keyInput = ""
    @State private var keyStatus = ""
    @State private var testing = false

    var body: some View {
        Form {
            Section {
                Picker("Anbieter", selection: $settings.provider) {
                    ForEach(Provider.allCases) { Text($0.title).tag($0) }
                }
                if settings.provider == .custom {
                    TextField("Basis-URL", text: $settings.customBaseURL, prompt: Text("https://…/v1"))
                    TextField("Modell", text: $settings.model)
                } else {
                    Picker("Modell", selection: $settings.model) {
                        ForEach(settings.provider.models, id: \.self) { Text($0).tag($0) }
                    }
                }
                if let price = Provider.priceHint(model: settings.model) {
                    LabeledContent("Kosten", value: price)
                }
                Picker("Sprache", selection: $settings.language) {
                    Text("Deutsch").tag("de")
                    Text("Englisch").tag("en")
                    Text("Automatisch erkennen").tag("")
                }
            } header: { Text("Spracherkennung in der Cloud") } footer: {
                Text("Leise Aufnahmen werden gar nicht erst hochgeladen – das spart Kosten.").foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    SecureField("API-Key einfügen", text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                    Button("Speichern") {
                        let k = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        keyStatus = Keychain.set(k, account: settings.provider.keychainAccount) ? "✓ Im Schlüsselbund gespeichert" : "✗ Speichern fehlgeschlagen"
                        keyInput = ""
                    }
                    .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack {
                    Text(storedKeyLabel).foregroundStyle(.secondary)
                    Spacer()
                    if hasKey {
                        Button("Testen") { test() }.disabled(testing)
                        Button("Entfernen", role: .destructive) {
                            Keychain.set(nil, account: settings.provider.keychainAccount)
                            keyStatus = "Key entfernt"
                        }
                    }
                }
                if !keyStatus.isEmpty { Text(keyStatus).font(.callout) }
            } header: { Text("API-Key (\(settings.provider.title))") } footer: {
                Text("Woher: \(settings.provider.keyHint). Der Key liegt nur im macOS-Schlüsselbund.").foregroundStyle(.secondary)
            }

            Section {
                TextField("Fachbegriffe, Namen …", text: $settings.vocabulary, axis: .vertical)
                    .lineLimit(2...4)
            } header: { Text("Eigene Wörter (optional)") } footer: {
                Text("Hilft bei Namen und Fachbegriffen, z. B. „Claude, Cloudflare, jojuworld, Noa“.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: settings.provider) { keyStatus = "" }
    }

    private var hasKey: Bool { (Keychain.get(settings.provider.keychainAccount) ?? "").isEmpty == false || keyStatus.hasPrefix("✓") }

    private var storedKeyLabel: String {
        guard let k = Keychain.get(settings.provider.keychainAccount), !k.isEmpty else { return "Noch kein Key hinterlegt" }
        return "Gespeichert: …\(k.suffix(4))"
    }

    private func test() {
        testing = true
        let key = Keychain.get(settings.provider.keychainAccount) ?? ""
        let base = settings.baseURL
        Task { @MainActor in
            keyStatus = await Transcriber.testKey(baseURL: base, apiKey: key)
            testing = false
        }
    }
}

// MARK: - Tasten

struct KeysTab: View {
    @ObservedObject var settings: AppSettings
    var onSuspendHotkey: (Bool) -> Void

    var body: some View {
        Form {
            Section {
                Picker("Taste", selection: $settings.holdKey) {
                    ForEach(HoldKey.allCases) { Text($0.title).tag($0) }
                }
            } header: { Text("Gedrückt halten, sprechen, loslassen") } footer: {
                Text("Beim Loslassen wird der Text eingefügt. Kurzes Antippen oder Tastenkürzel (z. B. ⌘C) lösen nichts aus.").foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Kurzbefehl") {
                    HotkeyRecorder(hotkey: $settings.toggleHotkey, onSuspend: onSuspendHotkey)
                }
            } header: { Text("Einmal drücken = Start, nochmal = Stopp") } footer: {
                Text("Ein Klick auf die Kugel macht dasselbe. Esc bricht eine Aufnahme ab.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct HotkeyRecorder: View {
    @Binding var hotkey: Hotkey?
    var onSuspend: (Bool) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                Text(recording ? "Kombination drücken …" : (hotkey?.display ?? "Nicht gesetzt"))
                    .frame(minWidth: 150)
            }
            if hotkey != nil, !recording {
                Button { hotkey = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Kurzbefehl entfernen")
            }
        }
        .onDisappear { stop() }
    }

    private func toggle() { recording ? stop() : start() }

    private func start() {
        recording = true
        onSuspend(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            MainActor.assumeIsolated { capture(e) }
            return nil
        }
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        if recording { onSuspend(false) }
        recording = false
    }

    private static let fKeys: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
    ]

    private func capture(_ e: NSEvent) {
        if e.keyCode == UInt16(kVK_Escape) { stop(); return }
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let fName = Self.fKeys[e.keyCode]
        guard fName != nil || !flags.subtracting(.shift).isEmpty else { NSSound.beep(); return }
        var carbon: UInt32 = 0
        var sym = ""
        if flags.contains(.control) { carbon |= UInt32(controlKey); sym += "⌃" }
        if flags.contains(.option) { carbon |= UInt32(optionKey); sym += "⌥" }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey); sym += "⇧" }
        if flags.contains(.command) { carbon |= UInt32(cmdKey); sym += "⌘" }
        let name: String
        switch Int(e.keyCode) {
        case kVK_Space: name = "Leertaste"
        case kVK_Return: name = "↩"
        case kVK_Tab: name = "⇥"
        default: name = fName ?? (e.charactersIgnoringModifiers ?? "?").uppercased()
        }
        hotkey = Hotkey(keyCode: UInt32(e.keyCode), carbonModifiers: carbon, display: sym + name)
        stop()
    }
}

// MARK: - Kugel

struct OrbTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                LabeledContent("Größe") {
                    Slider(value: $settings.orbSize, in: 28...96) { EmptyView() } minimumValueLabel: {
                        Image(systemName: "circle.fill").font(.system(size: 7))
                    } maximumValueLabel: {
                        Image(systemName: "circle.fill").font(.system(size: 14))
                    }
                }
                LabeledContent("Deckkraft in Ruhe") {
                    Slider(value: $settings.idleOpacity, in: 0.2...1)
                }
                Picker("Anzeigen", selection: $settings.orbVisibility) {
                    ForEach(OrbVisibility.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Leise Töne bei Start/Stopp", isOn: $settings.sounds)
            } header: { Text("Aussehen") } footer: {
                Text("Kugel einfach mit der Maus verschieben. Scrollen über der Kugel ändert die Größe, Rechtsklick öffnet ein Menü.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Claude

struct ClaudeTab: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var status: AppStatus
    @State private var copied = false

    static let command = "claude mcp add --scope user murmel -- /Applications/Murmel.app/Contents/MacOS/murmel-mcp"

    var body: some View {
        Form {
            Section {
                LabeledContent("MCP-Server", value: status.mcp)
                LabeledContent("Werkzeug", value: "ask_user_dictation")
            } header: { Text("Rückfragen per Sprache") } footer: {
                Text("Claude Code stellt dir über Murmel Fragen. Die Karte erscheint neben der Kugel – sprechen, Enter drücken (oder Esc zum Überspringen).").foregroundStyle(.secondary)
            }
            Section("In Claude Code eintragen (einmalig, im Terminal)") {
                Text(Self.command)
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                HStack {
                    Button(copied ? "Kopiert ✓" : "Befehl kopieren") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.command, forType: .string)
                        copied = true
                    }
                    Spacer()
                    Button("Testfrage stellen") {
                        Task { @MainActor in
                            _ = await controller.ask(questions: ["Testfrage: Wie klingt Murmel für dich?"], key: nil)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - System

struct SystemTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var status: AppStatus

    var body: some View {
        Form {
            Section {
                permissionRow("Mikrofon", ok: status.mic == .authorized,
                              detail: status.mic == .authorized ? "erlaubt" : "fehlt") {
                    if status.mic == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    } else {
                        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
                    }
                }
                permissionRow("Bedienungshilfen", ok: status.accessibility,
                              detail: status.accessibility ? "erlaubt" : "nötig für Tasten + Einfügen") {
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    AXIsProcessTrustedWithOptions(opts)
                    open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                }
            } header: { Text("Berechtigungen") }

            Section {
                Toggle("Bei Anmeldung starten", isOn: Binding(
                    get: { status.launchAtLogin },
                    set: { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {}
                        status.refresh()
                    }))
                Toggle("Zwischenablage nach dem Einfügen wiederherstellen", isOn: $settings.restoreClipboard)
            } header: { Text("Allgemein") } footer: {
                Text("Steht der Cursor in keinem Textfeld, bleibt der Text in der Zwischenablage (⌘V).").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func permissionRow(_ title: String, ok: Bool, detail: String, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(title)
            Spacer()
            Text(detail).foregroundStyle(.secondary)
            if !ok { Button("Erlauben …", action: action) }
        }
    }

    private func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }
}

// MARK: - Verlauf

struct HistoryTab: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble").font(.largeTitle).foregroundStyle(.tertiary)
                    Text("Noch keine Diktate").foregroundStyle(.secondary)
                    Text("Der Verlauf bleibt nur im Arbeitsspeicher und verschwindet beim Beenden.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(controller.history) { item in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.text).textSelection(.enabled).lineLimit(4)
                            Text(item.date, style: .time).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.text, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                            .buttonStyle(.borderless)
                            .help("Kopieren")
                    }
                    .padding(.vertical, 3)
                }
                HStack {
                    Spacer()
                    Button("Verlauf leeren") { controller.clearHistory() }.padding(10)
                }
            }
        }
    }
}
