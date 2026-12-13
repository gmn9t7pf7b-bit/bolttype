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

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, recognition, modes, dictionary, shortcuts, appearance, meetings, assistants, history
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "Allgemein"
        case .recognition: return "Erkennung"
        case .modes: return "Modi"
        case .dictionary: return "Wörterbuch"
        case .meetings: return "Meetings"
        case .shortcuts: return "Tastenkürzel"
        case .appearance: return "Anzeige"
        case .assistants: return "KI-Assistenten"
        case .history: return "Verlauf"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .recognition: return "waveform"
        case .modes: return "wand.and.stars"
        case .dictionary: return "character.book.closed.fill"
        case .meetings: return "person.2.fill"
        case .shortcuts: return "command"
        case .appearance: return "circle.circle.fill"
        case .assistants: return "sparkles"
        case .history: return "clock.fill"
        }
    }

    var color: Color {
        switch self {
        case .general: return Color(white: 0.55)
        case .recognition: return .blue
        case .modes: return .pink
        case .dictionary: return .brown
        case .meetings: return .teal
        case .shortcuts: return .indigo
        case .appearance: return .purple
        case .assistants: return .orange
        case .history: return .green
        }
    }
}

final class SettingsNavigation: ObservableObject {
    @Published var pane: SettingsPane? = .general
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: DictationController
    @ObservedObject var status: AppStatus
    @ObservedObject var nav: SettingsNavigation
    var onSuspendHotkey: (Bool) -> Void

    var body: some View {
        NavigationSplitView {
            List(selection: $nav.pane) {
                ForEach(SettingsPane.allCases) { pane in
                    Label { Text(pane.title) } icon: { SettingsIcon(symbol: pane.symbol, color: pane.color, size: 20) }
                        .tag(pane)
                        .padding(.vertical, 2)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
        } detail: {
            Group {
                switch nav.pane ?? .general {
                case .general: GeneralPane(settings: settings, controller: controller, status: status)
                case .recognition: RecognitionTab(settings: settings)
                case .modes: ModesTab(settings: settings, onSuspendHotkey: onSuspendHotkey)
                case .dictionary: DictionaryTab(settings: settings)
                case .meetings: MeetingsTab(settings: settings, controller: controller)
                case .shortcuts: KeysTab(settings: settings, onSuspendHotkey: onSuspendHotkey)
                case .appearance: OrbTab(settings: settings)
                case .assistants: AssistantsTab(settings: settings, controller: controller, status: status)
                case .history: HistoryTab(settings: settings, controller: controller)
                }
            }
            .navigationTitle((nav.pane ?? .general).title)
        }
        .frame(minWidth: 760, minHeight: 540)
    }
}

// MARK: - Allgemein

struct GeneralPane: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: DictationController
    @ObservedObject var status: AppStatus

    private var ready: Bool {
        status.accessibility && status.mic == .authorized && settings.provider.hasKey
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    AppMark(size: 58)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Brand.name).font(.system(size: 22, weight: .bold))
                        HStack(spacing: 6) {
                            Circle().fill(ready ? DS.success : DS.warning).frame(width: 7, height: 7)
                            Text(ready ? "Bereit zum Diktieren" : "Noch nicht ganz eingerichtet")
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 12.5))
                    }
                    Spacer()
                }
                .padding(.vertical, 6)
                VStack(alignment: .leading, spacing: 10) {
                    shortcutRow(keys: settings.holdKey == .none ? [] : [settings.holdKey.short], text: "halten, sprechen, loslassen")
                    if let hk = settings.toggleHotkey {
                        shortcutRow(keys: [hk.display], text: "drücken zum Starten, nochmal zum Stoppen")
                    }
                    shortcutRow(keys: ["esc"], text: "bricht eine Aufnahme ab")
                }
                .padding(.vertical, 4)
            }

            Section("Berechtigungen") {
                permissionRow("Mikrofon", symbol: "mic.fill", color: .red, ok: status.mic == .authorized,
                              detail: status.mic == .authorized ? "Erlaubt" : "Fehlt") {
                    if status.mic == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    } else {
                        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
                    }
                }
                permissionRow("Bedienungshilfen", symbol: "accessibility", color: .blue, ok: status.accessibility,
                              detail: status.accessibility ? "Erlaubt" : "Für Tasten + Einfügen") {
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    AXIsProcessTrustedWithOptions(opts)
                    open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                }
            }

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
                Toggle("Leise Töne bei Start und Stopp", isOn: $settings.sounds)
                Toggle("Musik und Ton stummschalten, während du sprichst", isOn: $settings.muteWhileRecording)
            } footer: {
                Text("Steht der Cursor in keinem Textfeld, landet der Text in der Zwischenablage (⌘V).")
                    .foregroundStyle(.secondary)
            }

            UpdateSection(settings: settings)
        }
        .formStyle(.grouped)
    }

    private func shortcutRow(keys: [String], text: String) -> some View {
        HStack(spacing: 6) {
            ForEach(keys, id: \.self) { KeyCap($0) }
            Text(text).foregroundStyle(.secondary)
        }
        .font(.system(size: 12.5))
    }

    private func permissionRow(_ title: String, symbol: String, color: Color, ok: Bool, detail: String,
                               action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: symbol, color: color, size: 22)
            Text(title)
            Spacer()
            if ok {
                Label(detail, systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(DS.success)
            } else {
                Text(detail).foregroundStyle(.secondary)
                Button("Erlauben …", action: action)
            }
        }
    }

    private func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }
}

// MARK: - Erkennung

struct RecognitionTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                Picker("Anbieter", selection: $settings.provider) {
                    ForEach(Provider.allCases) { Text($0.title).tag($0) }
                }
                if settings.provider == .custom {
                    TextField("Basis-URL", text: $settings.customBaseURL, prompt: Text("https://…/v1"))
                }
                SpeechModelPicker(settings: settings)
                LabeledContent("Art") {
                    HStack(spacing: 6) {
                        Image(systemName: settings.useLive ? "bolt.fill" : "arrow.up.circle")
                            .foregroundStyle(settings.useLive ? Color.orange : Color.secondary)
                        Text(settings.useLive ? "Live – Text ist direkt nach dem Sprechen da" : "Nach dem Sprechen hochladen")
                            .foregroundStyle(.secondary)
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
            } header: { Text("Spracherkennung") } footer: {
                Text(settings.useLive
                     ? "Live-Modelle übertragen schon beim Sprechen. Klappt die Verbindung nicht, geht die Aufnahme automatisch als Datei raus."
                     : "Die Aufnahme wird nach dem Sprechen hochgeladen. Leise Aufnahmen werden gar nicht erst geschickt – das spart Kosten.")
                    .foregroundStyle(.secondary)
            }

            if settings.provider == .local {
                LocalCheckSection(settings: settings)
            } else {
                APIKeySection(provider: settings.provider, baseURL: settings.baseURL)
            }
        }
        .formStyle(.grouped)
    }
}

/// One menu for the model: live models, file models and „Eigenes Modell …“ (free text).
struct SpeechModelPicker: View {
    @ObservedObject var settings: AppSettings
    @State private var custom = false

    private var known: [String] { settings.provider.liveModels + settings.provider.batchModels }
    private var isCustom: Bool { custom || !known.contains(settings.model) }

    var body: some View {
        LabeledContent("Modell") {
            Menu {
                if !settings.provider.liveModels.isEmpty {
                    Section("Live – Text sofort da") {
                        ForEach(settings.provider.liveModels, id: \.self) { item($0) }
                    }
                }
                if !settings.provider.batchModels.isEmpty {
                    Section("Nach dem Sprechen") {
                        ForEach(settings.provider.batchModels, id: \.self) { item($0) }
                    }
                }
                Divider()
                Button("Eigenes Modell …") { custom = true }
            } label: {
                Text(isCustom ? "Eigenes Modell" : settings.model)
            }
            .fixedSize()
        }
        if isCustom {
            TextField("Modell-ID", text: $settings.model, prompt: Text("z. B. whisper-large-v3"))
        }
    }

    private func item(_ m: String) -> some View {
        Button {
            custom = false
            settings.model = m
        } label: {
            if m == settings.model && !custom { Label(m, systemImage: "checkmark") } else { Text(m) }
        }
    }
}

// MARK: - Modi

struct ModesTab: View {
    @ObservedObject var settings: AppSettings
    var onSuspendHotkey: (Bool) -> Void
    @State private var selected: String?

    private var current: DictationMode? { settings.modes.first { $0.id == (selected ?? settings.defaultModeID) } }

    var body: some View {
        Form {
            Section {
                ForEach(settings.modes) { m in
                    Button { selected = m.id } label: { row(m) }
                        .buttonStyle(.plain)
                }
                Button {
                    let m = DictationMode(id: UUID().uuidString, name: "Neuer Modus", symbol: "sparkles",
                                          prompt: "Formuliere das Diktat als …\nGib ausschließlich den Text zurück.", hotkey: nil)
                    settings.modes.append(m)
                    selected = m.id
                } label: { Label("Neuer Modus", systemImage: "plus") }
            } header: { Text("Modi") } footer: {
                Text("Jeder Modus kann ein eigenes Kürzel haben: drücken, sprechen, nochmal drücken. Halte-Taste und Hauptkürzel nutzen den Standard-Modus.")
                    .foregroundStyle(.secondary)
            }

            if let m = current { ModeEditor(settings: settings, modeID: m.id, onSuspendHotkey: onSuspendHotkey) { selected = nil } }

            Section("Textmodell für die Modi") {
                Picker("Anbieter", selection: $settings.postProvider) {
                    ForEach(Provider.allCases.filter(\.supportsText)) { Text($0.title).tag($0) }
                }
                if settings.postProvider == .custom {
                    TextField("Basis-URL", text: $settings.customBaseURL, prompt: Text("https://…/v1"))
                }
                ModelField(model: $settings.postModel, suggestions: settings.postProvider.textModels ?? [])
            }
            APIKeySection(provider: settings.postProvider,
                          baseURL: settings.postProvider.openAIBase(custom: settings.customBaseURL))
        }
        .formStyle(.grouped)
    }

    private func row(_ m: DictationMode) -> some View {
        let isSel = m.id == (selected ?? settings.defaultModeID)
        return HStack(spacing: 10) {
            SettingsIcon(symbol: m.symbol, color: isSel ? .pink : Color(white: 0.55), size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.name).fontWeight(isSel ? .semibold : .regular)
                Text(m.usesModel ? "mit Textmodell" : "wortgenau, ohne Textmodell").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if m.id == settings.defaultModeID {
                Text("Standard").font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
            }
            if let hk = m.hotkey { KeyCap(hk.display) }
        }
        .contentShape(Rectangle())
    }
}

struct ModeEditor: View {
    @ObservedObject var settings: AppSettings
    let modeID: String
    var onSuspendHotkey: (Bool) -> Void
    var onDelete: () -> Void

    private func binding<T>(_ kp: WritableKeyPath<DictationMode, T>, _ fallback: T) -> Binding<T> {
        Binding(
            get: { settings.modes.first { $0.id == modeID }?[keyPath: kp] ?? fallback },
            set: { v in
                if let i = settings.modes.firstIndex(where: { $0.id == modeID }) { settings.modes[i][keyPath: kp] = v }
            })
    }

    var body: some View {
        Section {
            TextField("Name", text: binding(\.name, ""))
            Picker("Symbol", selection: binding(\.symbol, "sparkles")) {
                ForEach(DictationMode.symbols, id: \.self) { Label($0, systemImage: $0).labelStyle(.iconOnly).tag($0) }
            }
            LabeledContent("Eigenes Kürzel") {
                HotkeyRecorder(hotkey: binding(\.hotkey, nil), onSuspend: onSuspendHotkey)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Anweisung an das Textmodell").font(.callout)
                TextEditor(text: binding(\.prompt, ""))
                    .font(.system(size: 12.5))
                    .frame(minHeight: 150)
                Text("Leer lassen = wortgenau, ohne Textmodell. Wörterbuch, Uhrzeiten und Schreibweise gelten in jedem Modus.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if settings.defaultModeID != modeID {
                    Button("Als Standard verwenden") { settings.defaultModeID = modeID }
                }
                if let d = DictationMode.defaults.first(where: { $0.id == modeID }),
                   settings.modes.first(where: { $0.id == modeID })?.prompt != d.prompt {
                    Button("Anweisung zurücksetzen") { binding(\.prompt, "").wrappedValue = d.prompt }
                }
                Spacer()
                Button("Löschen", role: .destructive) {
                    settings.modes.removeAll { $0.id == modeID }
                    if settings.modes.isEmpty { settings.modes = DictationMode.defaults }
                    if !settings.modes.contains(where: { $0.id == settings.defaultModeID }) {
                        settings.defaultModeID = settings.modes[0].id
                    }
                    onDelete()
                }
                .disabled(settings.modes.count <= 1)
            }
        } header: { Text(settings.modes.first { $0.id == modeID }?.name ?? "Modus") }
    }
}

// MARK: - Wörterbuch

struct DictionaryTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                TextField("Fachbegriffe, Namen …", text: $settings.vocabulary, axis: .vertical)
                    .lineLimit(2...5)
            } header: { Text("Eigene Wörter") } footer: {
                Text("Mit Komma trennen, z. B. „Claude, Cloudflare, jojuworld, Noa“. Hilft der Erkennung und den Modi bei der Schreibweise.")
                    .foregroundStyle(.secondary)
            }

            Section {
                ForEach($settings.replacements) { $r in
                    HStack {
                        TextField("", text: $r.from, prompt: Text("gesprochen, z. B. n acht n"))
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("", text: $r.to, prompt: Text("geschrieben, z. B. n8n"))
                        Button { settings.replacements.removeAll { $0.id == r.id } } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Button { settings.replacements.append(Replacement(from: "", to: "")) } label: {
                    Label("Ersetzung hinzufügen", systemImage: "plus")
                }
            } header: { Text("Feste Ersetzungen") } footer: {
                Text("Ganze Wörter, Groß-/Kleinschreibung egal. Läuft auf deinem Mac, auch im Modus „Wortgenau“.")
                    .foregroundStyle(.secondary)
            }

            Section("Schreibweise") {
                Toggle(isOn: $settings.timesAsDigits) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Uhrzeiten als Ziffern")
                        Text("„sechzehn Uhr fünfundvierzig“ → „16:45 Uhr“").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker("Rechtschreibung", selection: $settings.spelling) {
                    ForEach(Spelling.allCases) { Text($0.title).tag($0) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Model as free text plus a menu with suggestions for the chosen provider.
struct ModelField: View {
    @Binding var model: String
    var suggestions: [String]

    var body: some View {
        LabeledContent("Modell") {
            HStack(spacing: 6) {
                TextField("", text: $model, prompt: Text("Modell-ID"))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 230)
                if !suggestions.isEmpty {
                    Menu {
                        ForEach(suggestions, id: \.self) { m in
                            Button { model = m } label: {
                                if m == model { Label(m, systemImage: "checkmark") } else { Text(m) }
                            }
                        }
                    } label: { Image(systemName: "chevron.up.chevron.down") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Vorschläge")
                }
            }
        }
    }
}

/// API key for one provider – stored only in the keychain; shared between recognition and post-processing.
struct APIKeySection: View {
    let provider: Provider
    let baseURL: String
    @State private var keyInput = ""
    @State private var keyStatus = ""
    @State private var testing = false
    @State private var revision = 0

    var body: some View {
        Section {
            HStack {
                SecureField("API-Key einfügen", text: $keyInput)
                    .textFieldStyle(.roundedBorder)
                Button {
                    keyInput = (NSPasteboard.general.string(forType: .string) ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                } label: { Image(systemName: "doc.on.clipboard") }
                    .help("Aus der Zwischenablage einfügen")
                Button("Speichern") {
                    let k = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    keyStatus = Keychain.set(k, account: provider.keychainAccount) ? "✓ Im Schlüsselbund gespeichert" : "✗ Speichern fehlgeschlagen"
                    keyInput = ""
                    revision += 1
                }
                .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Text(storedKeyLabel).foregroundStyle(.secondary)
                Spacer()
                if provider.hasKey {
                    Button("Testen") { test() }.disabled(testing)
                    Button("Entfernen", role: .destructive) {
                        Keychain.set(nil, account: provider.keychainAccount)
                        keyStatus = "Key entfernt"
                        revision += 1
                    }
                }
            }
            .id(revision)
            if !keyStatus.isEmpty { Text(keyStatus).font(.callout) }
        } header: { Text("API-Key (\(provider.title))") } footer: {
            Text("Woher: \(provider.keyHint). Der Key liegt nur im macOS-Schlüsselbund.").foregroundStyle(.secondary)
        }
        .onChange(of: provider) { keyStatus = ""; keyInput = "" }
    }

    private var storedKeyLabel: String {
        guard let k = Keychain.get(provider.keychainAccount), !k.isEmpty else { return "Noch kein Key hinterlegt" }
        return "Gespeichert: …\(k.suffix(4))"
    }

    private func test() {
        testing = true
        let key = Keychain.get(provider.keychainAccount) ?? ""
        let p = provider
        let base = baseURL
        Task { @MainActor in
            keyStatus = await Transcriber.testKey(provider: p, baseURL: base, apiKey: key)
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
                    Slider(value: $settings.orbSize, in: 26...72) { EmptyView() } minimumValueLabel: {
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
            } header: { Text("Aussehen") } footer: {
                Text("Die Anzeige einfach mit der Maus verschieben. Scrollen darüber ändert die Größe, Rechtsklick öffnet ein Menü.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - KI-Assistenten (MCP)

enum MCPClient: String, CaseIterable, Identifiable {
    case claude, codex, gemini, opencode, json
    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex CLI"
        case .gemini: return "Gemini CLI"
        case .opencode: return "OpenCode"
        case .json: return "Cursor, Windsurf, Claude Desktop & andere"
        }
    }
    var hint: String {
        switch self {
        case .claude, .codex, .gemini: return "Einmal im Terminal ausführen."
        case .opencode: return "In opencode.json (Projekt) oder ~/.config/opencode/opencode.json eintragen."
        case .json: return "In die MCP-Konfiguration des Programms unter „mcpServers“ eintragen (z. B. ~/.cursor/mcp.json)."
        }
    }
}

struct AssistantsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: DictationController
    @ObservedObject var status: AppStatus
    @State private var client: MCPClient = .claude
    @State private var copied = false
    @State private var sampleSpeaker: Speaker?

    static var bridgePath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/bolttype-mcp").path }
    private static func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private static func jsonQuote(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])
        return String((String(data: data ?? Data(), encoding: .utf8) ?? "[\"\"]").dropFirst().dropLast())
    }
    static var name: String { Brand.name.lowercased() }

    /// Kept for older callers (Claude Code command).
    static var command: String { snippet(.claude) }

    static func snippet(_ c: MCPClient) -> String {
        let p = bridgePath
        switch c {
        case .claude: return "claude mcp add --scope user \(name) -- \(shellQuote(p))"
        case .codex: return "codex mcp add \(name) -- \(shellQuote(p))"
        case .gemini: return "gemini mcp add --scope user \(name) \(shellQuote(p))"
        case .opencode:
            return """
            {
              "mcp": {
                "\(name)": { "type": "local", "command": [\(jsonQuote(p))], "enabled": true }
              }
            }
            """
        case .json:
            return """
            {
              "mcpServers": {
                "\(name)": { "command": \(jsonQuote(p)) }
              }
            }
            """
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("MCP-Server", value: status.mcp)
                LabeledContent("Werkzeug", value: "ask_user_dictation")
            } header: { Text("Rückfragen per Sprache") } footer: {
                Text("Dein KI-Assistent stellt dir Fragen, du antwortest per Sprache. Die Karte erscheint neben der Anzeige – sprechen, Enter drücken (oder Esc zum Überspringen). Funktioniert mit jedem Programm, das MCP kann.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Fragen vorlesen", isOn: $settings.speakQuestions)
                if settings.speakQuestions {
                    Picker("Stimme", selection: $settings.voiceSource) {
                        ForEach(VoiceSource.allCases) { Text($0.title).tag($0) }
                    }
                    if settings.voiceSource == .elevenlabs {
                        TextField("Stimmen-ID (leer = Standard)", text: $settings.elevenVoiceID)
                        if !Provider.elevenlabs.hasKey {
                            Text("Dafür braucht es einen ElevenLabs-Key (Einstellungen → Erkennung). Ohne Key liest die Systemstimme.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("Probe hören") {
                        let s = Speaker()
                        sampleSpeaker = s
                        Task { @MainActor in await s.speak("Soll ich die Änderungen jetzt committen?", settings: settings) }
                    }
                }
            } header: { Text("Vorlesen") } footer: {
                Text("Die Frage wird zuerst vorgelesen, danach hört \(Brand.name) zu. Enter überspringt das Vorlesen.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Programm", selection: $client) {
                    ForEach(MCPClient.allCases) { Text($0.title).tag($0) }
                }
                Text(Self.snippet(client))
                    .font(.system(size: 11.5, design: .monospaced))
                    .textSelection(.enabled)
                HStack {
                    Button(copied ? "Kopiert ✓" : "Kopieren") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.snippet(client), forType: .string)
                        copied = true
                    }
                    Spacer()
                    Button("Testfrage stellen") {
                        Task { @MainActor in
                            _ = await controller.ask(questions: ["Testfrage: Wie klingt \(Brand.name) für dich?"], key: nil)
                        }
                    }
                }
            } header: { Text("Einrichten") } footer: {
                Text(client.hint).foregroundStyle(.secondary)
            }
            .onChange(of: client) { copied = false }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Verlauf

@MainActor
final class HistoryPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var playing: UUID?
    private var player: AVAudioPlayer?

    func toggle(_ id: UUID, data: Data?) {
        if playing == id { stop(); return }
        stop()
        guard let data, let p = try? AVAudioPlayer(data: data) else { return }
        p.delegate = self
        player = p
        playing = id
        p.play()
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.stop() }
    }
}

struct HistoryTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var controller: DictationController
    @StateObject private var player = HistoryPlayer()
    @State private var busy: Set<UUID> = []
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                Picker("Aufbewahren", selection: $settings.retention) {
                    ForEach(HistoryRetention.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: settings.retention) { controller.purgeHistory() }
                Toggle("Aufnahmen auch bei Erfolg aufbewahren (zum Anhören)", isOn: $settings.keepAudio)
            } footer: {
                Text("Der Verlauf liegt verschlüsselt auf diesem Mac (Schlüssel im Schlüsselbund). Fehlgeschlagene Aufnahmen bleiben immer erhalten und werden im Hintergrund neu versucht.")
                    .foregroundStyle(.secondary)
            }

            Section {
                if controller.history.isEmpty {
                    Text("Noch keine Einträge").foregroundStyle(.secondary)
                }
                ForEach(controller.history) { item in row(item) }
            } header: {
                HStack {
                    Text("Einträge")
                    Spacer()
                    if !controller.history.isEmpty {
                        Button("Verlauf leeren", role: .destructive) { confirmClear = true }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { player.stop() }
        .confirmationDialog("Gesamten Verlauf löschen?", isPresented: $confirmClear) {
            Button("Löschen", role: .destructive) { player.stop(); controller.clearHistory() }
        } message: { Text("Alle Texte und Aufnahmen werden endgültig gelöscht.") }
    }

    @ViewBuilder
    private func row(_ item: HistoryItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(item))
                .foregroundStyle(item.status == .failed ? DS.warning : Color.secondary)
                .frame(width: 18)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                if item.status == .failed {
                    Text("Nicht erkannt").fontWeight(.medium)
                    if let e = item.error { Text(e).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                } else {
                    Text(item.text).textSelection(.enabled).lineLimit(5)
                }
                Text(meta(item)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                if item.hasAudio {
                    iconButton(player.playing == item.id ? "stop.fill" : "play.fill", "Anhören") {
                        player.toggle(item.id, data: controller.historyAudio(item.id))
                    }
                }
                if item.status == .failed {
                    if busy.contains(item.id) {
                        ProgressView().controlSize(.small)
                    } else {
                        iconButton("arrow.clockwise", "Erneut versuchen") {
                            busy.insert(item.id)
                            Task { @MainActor in
                                await controller.retry(item.id)
                                busy.remove(item.id)
                            }
                        }
                    }
                } else {
                    if item.raw != nil {
                        iconButton("text.quote", "Wortgenau kopieren") { controller.copyRaw(item.id) }
                    }
                    iconButton("doc.on.doc", "Kopieren") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(item.text, forType: .string)
                    }
                }
                iconButton("trash", "Löschen") {
                    if player.playing == item.id { player.stop() }
                    controller.deleteHistory(item.id)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func iconButton(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.borderless)
            .help(help)
    }

    private func icon(_ i: HistoryItem) -> String {
        if i.status == .failed { return "exclamationmark.triangle.fill" }
        switch i.source {
        case .dictation: return "text.bubble"
        case .question: return "questionmark.bubble"
        case .file: return "waveform"
        }
    }

    private func meta(_ i: HistoryItem) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.doesRelativeDateFormatting = true
        f.dateStyle = .short
        f.timeStyle = .short
        var parts = [f.string(from: i.date)]
        if let m = i.modeID, let mode = settings.modes.first(where: { $0.id == m }) { parts.append(mode.name) }
        switch i.source {
        case .question: parts.append("Antwort an KI")
        case .file: parts.append("Audiodatei")
        case .dictation: break
        }
        if i.status == .failed, i.attempts > 0 { parts.append("\(i.attempts) Versuch\(i.attempts == 1 ? "" : "e")") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Updates

struct UpdateSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var updater = Updater.shared

    var body: some View {
        Section {
            Toggle("Automatisch nach Updates suchen", isOn: $settings.checkUpdates)
            HStack {
                Text(statusText).foregroundStyle(.secondary)
                Spacer()
                switch updater.state {
                case .available:
                    Button("Jetzt installieren") { Task { await updater.install() } }
                        .buttonStyle(.borderedProminent)
                case .checking, .downloading, .installing:
                    ProgressView().controlSize(.small)
                default:
                    Button("Jetzt suchen") { Task { await updater.check(manual: true) } }
                }
            }
        } header: { Text("Updates") } footer: {
            Text("Version \(Updater.currentVersion). Updates kommen direkt aus den Veröffentlichungen des Projekts und werden vor der Installation geprüft.")
                .foregroundStyle(.secondary)
        }
    }

    private var statusText: String {
        switch updater.state {
        case .idle: return "Noch nicht gesucht"
        case .checking: return "Suche …"
        case .upToDate: return "Du hast die neueste Version"
        case let .available(v): return "Version \(v) ist da"
        case .downloading: return "Lädt …"
        case .installing: return "Installiert – \(Brand.name) startet gleich neu"
        case let .failed(m): return m
        }
    }
}

// MARK: - Erkennung auf dem Gerät

struct LocalCheckSection: View {
    @ObservedObject var settings: AppSettings
    @State private var availability: (ok: Bool, detail: String)?
    @State private var testing = false
    @State private var result: String?

    private let device = LocalRecognizer.device

    var body: some View {
        Section {
            LabeledContent("Engine", value: LocalRecognizer.engineName)
            LabeledContent("Dieser Mac", value: "\(device.chip.isEmpty ? (device.appleSilicon ? "Apple Silicon" : "Intel") : device.chip)")
            LabeledContent("Ausstattung", value: "\(device.memoryGB) GB Arbeitsspeicher · \(device.freeDiskGB) GB frei · \(device.os)")
            LabeledContent("Sprache") {
                if let a = availability {
                    Label(a.detail, systemImage: a.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(a.ok ? DS.success : DS.warning)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            HStack {
                Text(result ?? "Misst mit einem gesprochenen Testsatz, wie schnell und genau dein Mac erkennt.")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer()
                if testing { ProgressView().controlSize(.small) } else { Button("Geschwindigkeit testen") { test() } }
            }
        } header: { Text("Erkennung auf dem Gerät") } footer: {
            Text("Ton und Text verlassen den Mac nicht – keine Kosten, kein Konto. Etwas weniger genau als die Cloud-Modelle, besonders bei Namen und Fachbegriffen (dafür hilft das Wörterbuch). Die Modi mit Textmodell nutzen weiter den Anbieter unter „Modi“; für ganz offline den Modus „Wortgenau“ wählen.")
                .foregroundStyle(.secondary)
        }
        .task(id: settings.language) { availability = await LocalRecognizer.availability(settings.language) }
    }

    private func test() {
        testing = true
        result = nil
        Task { @MainActor in
            let r = await LocalRecognizer.benchmark(language: settings.language)
            if let e = r.error {
                result = "✗ \(e)"
            } else {
                let factor = r.seconds > 0 ? r.audio / r.seconds : 0
                let verdict = factor >= 4 ? "flüssig nutzbar" : factor >= 1.5 ? "nutzbar, mit kurzer Wartezeit" : "eher langsam – Cloud empfohlen"
                result = String(format: "%.0f s Sprache in %.1f s erkannt (%.0f× Echtzeit) – %@.\nErkannt: „%@“",
                                r.audio, r.seconds, factor, verdict, r.text)
            }
            testing = false
        }
    }
}
