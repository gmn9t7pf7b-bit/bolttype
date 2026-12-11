import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

enum Provider: String, CaseIterable, Identifiable {
    case local, elevenlabs, openai, gemini, groq, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .local: return "Auf dem Gerät (offline, kostenlos)"
        case .elevenlabs: return "ElevenLabs"
        case .openai: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .groq: return "Groq"
        case .custom: return "Eigener Endpunkt (OpenAI-kompatibel)"
        }
    }

    /// Models for live (streaming) recognition – empty = no live support.
    var liveModels: [String] {
        switch self {
        case .elevenlabs: return ["scribe_v3_live", "scribe_v2_realtime"]
        case .openai: return ["gpt-live-transcribe", "gpt-transcribe", "gpt-realtime-whisper"]
        case .gemini: return ["gemini-transcribe-live-1", "gemini-3.5-transcribe-live"]
        case .groq, .custom, .local: return []
        }
    }

    /// Models for normal recognition (upload after speaking).
    var batchModels: [String] {
        switch self {
        case .local: return [LocalRecognizer.modelID]
        case .elevenlabs: return ["scribe_v3", "scribe_v2"]
        case .openai: return ["gpt-transcribe", "gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1"]
        case .gemini: return ["gemini-3.5-flash-lite", "gemini-4-hydrogen"]
        case .groq: return ["whisper-large-v3-turbo", "whisper-large-v3"]
        case .custom: return []
        }
    }

    /// Text models for post-processing – nil = provider has no text models.
    var textModels: [String]? {
        switch self {
        case .elevenlabs, .local: return nil
        case .openai: return ["gpt-5.4-nano", "gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol"]
        case .gemini: return ["gemini-3.5-flash-lite", "gemini-4-hydrogen", "gemini-3.6-flash"]
        case .groq: return ["llama-3.3-70b-versatile"]
        case .custom: return []
        }
    }

    var supportsLive: Bool { !liveModels.isEmpty }
    var supportsText: Bool { textModels != nil }

    /// OpenAI-compatible base URL (transcription for OpenAI/Groq/custom, chat for all text providers).
    func openAIBase(custom: String) -> String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .custom: return custom
        case .elevenlabs, .local: return ""
        }
    }

    /// Model used when live recognition fails and the recording is sent as a file instead.
    var fallbackBatchModel: String { batchModels.first ?? "" }

    var keyHint: String {
        switch self {
        case .local: return "Kein Key nötig"
        case .elevenlabs: return "elevenlabs.io → Developers → API Keys (Recht „Speech to Text“)"
        case .openai: return "platform.openai.com → API keys"
        case .gemini: return "aistudio.google.com → Get API key"
        case .groq: return "console.groq.com → API Keys"
        case .custom: return "Key deines Endpunkts"
        }
    }

    var keychainAccount: String { "apikey.\(rawValue)" }
    var hasKey: Bool { self == .local || !(Keychain.get(keychainAccount) ?? "").isEmpty }

    static func priceHint(model: String) -> String? {
        switch model {
        case "gpt-4o-mini-transcribe": return "ca. 0,3 Cent pro Minute"
        case "gpt-4o-transcribe", "whisper-1": return "ca. 0,6 Cent pro Minute"
        case "whisper-large-v3-turbo": return "ca. 0,07 Cent pro Minute (mind. 10 s je Aufnahme)"
        case "whisper-large-v3": return "ca. 0,2 Cent pro Minute"
        default: return nil
        }
    }
}

enum HoldKey: String, CaseIterable, Identifiable {
    case none, rightCommand, rightOption, rightControl, rightShift, fn
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "Aus"
        case .rightCommand: return "Rechte ⌘ Befehlstaste"
        case .rightOption: return "Rechte ⌥ Wahltaste"
        case .rightControl: return "Rechte ⌃ Control"
        case .rightShift: return "Rechte ⇧ Umschalttaste"
        case .fn: return "fn / Globus-Taste"
        }
    }

    var short: String {
        switch self {
        case .none: return "–"
        case .rightCommand: return "rechte ⌘"
        case .rightOption: return "rechte ⌥"
        case .rightControl: return "rechte ⌃"
        case .rightShift: return "rechte ⇧"
        case .fn: return "fn"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .none: return 0xFFFF
        case .rightCommand: return 54
        case .rightOption: return 61
        case .rightControl: return 62
        case .rightShift: return 60
        case .fn: return 63
        }
    }

    /// Uses the device-dependent bits so the left/right keys are told apart.
    func isDown(_ flags: NSEvent.ModifierFlags) -> Bool {
        let raw = flags.rawValue
        switch self {
        case .none: return false
        case .rightCommand: return raw & 0x10 != 0
        case .rightOption: return raw & 0x40 != 0
        case .rightControl: return raw & 0x2000 != 0
        case .rightShift: return raw & 0x04 != 0
        case .fn: return flags.contains(.function)
        }
    }
}

struct Hotkey: Codable, Equatable {
    var keyCode: UInt32
    var carbonModifiers: UInt32
    var display: String

    static let defaultToggle = Hotkey(
        keyCode: UInt32(kVK_ANSI_D),
        carbonModifiers: UInt32(controlKey | optionKey),
        display: "⌃⌥D"
    )
}

enum OrbVisibility: String, CaseIterable, Identifiable {
    case always, active
    var id: String { rawValue }
    var title: String {
        switch self {
        case .always: return "Immer sichtbar"
        case .active: return "Nur beim Diktieren"
        }
    }
}

enum HistoryRetention: Int, CaseIterable, Identifiable {
    case day1 = 86_400, hours48 = 172_800, days7 = 604_800, days30 = 2_592_000, days90 = 7_776_000, forever = 0
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .day1: return "1 Tag"
        case .hours48: return "48 Stunden"
        case .days7: return "7 Tage"
        case .days30: return "30 Tage"
        case .days90: return "90 Tage"
        case .forever: return "Immer"
        }
    }
    var seconds: TimeInterval? { rawValue == 0 ? nil : TimeInterval(rawValue) }
}

enum VoiceSource: String, CaseIterable, Identifiable {
    case system, elevenlabs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "Systemstimme (auf dem Gerät, kostenlos)"
        case .elevenlabs: return "ElevenLabs (natürlicher, eigener Key)"
        }
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var provider: Provider {
        didSet { d.set(provider.rawValue, forKey: "sttProvider"); normalizeModel() }
    }
    @Published var model: String { didSet { d.set(model, forKey: "sttModel") } }

    // Modi (Nachbearbeitung per Textmodell)
    @Published var modes: [DictationMode] { didSet { save(modes, "modes") } }
    @Published var defaultModeID: String { didSet { d.set(defaultModeID, forKey: "defaultModeID") } }
    @Published var postProvider: Provider {
        didSet {
            d.set(postProvider.rawValue, forKey: "postProvider")
            if let list = postProvider.textModels, !list.isEmpty, !list.contains(postModel) { postModel = list[0] }
        }
    }
    @Published var postModel: String { didSet { d.set(postModel, forKey: "postModel") } }
    @Published var customBaseURL: String { didSet { d.set(customBaseURL, forKey: "customBaseURL") } }
    @Published var language: String { didSet { d.set(language, forKey: "language") } }

    // Wörterbuch
    @Published var vocabulary: String { didSet { d.set(vocabulary, forKey: "vocabulary") } }
    @Published var replacements: [Replacement] { didSet { save(replacements, "replacements") } }
    @Published var timesAsDigits: Bool { didSet { d.set(timesAsDigits, forKey: "timesAsDigits") } }
    @Published var spelling: Spelling { didSet { d.set(spelling.rawValue, forKey: "spelling") } }

    // Tasten
    @Published var holdKey: HoldKey { didSet { d.set(holdKey.rawValue, forKey: "holdKey") } }
    @Published var toggleHotkey: Hotkey? {
        didSet {
            if let hk = toggleHotkey, let data = try? JSONEncoder().encode(hk) {
                d.set(data, forKey: "toggleHotkey")
                d.set(false, forKey: "toggleHotkeyDisabled")
            } else {
                d.set(true, forKey: "toggleHotkeyDisabled")
            }
        }
    }

    // Anzeige, Allgemein
    @Published var orbSize: Double { didSet { d.set(orbSize, forKey: "orbSize2") } }
    @Published var idleOpacity: Double { didSet { d.set(idleOpacity, forKey: "idleOpacity") } }
    @Published var orbVisibility: OrbVisibility { didSet { d.set(orbVisibility.rawValue, forKey: "orbVisibility") } }
    @Published var sounds: Bool { didSet { d.set(sounds, forKey: "sounds") } }
    @Published var restoreClipboard: Bool { didSet { d.set(restoreClipboard, forKey: "restoreClipboard") } }
    @Published var muteWhileRecording: Bool { didSet { d.set(muteWhileRecording, forKey: "muteWhileRecording") } }
    @Published var mcpPort: Int { didSet { d.set(mcpPort, forKey: "mcpPort") } }

    // Verlauf
    @Published var retention: HistoryRetention { didSet { d.set(retention.rawValue, forKey: "historyRetention") } }
    @Published var keepAudio: Bool { didSet { d.set(keepAudio, forKey: "historyKeepAudio") } }

    // Rückfragen vorlesen
    @Published var speakQuestions: Bool { didSet { d.set(speakQuestions, forKey: "speakQuestions") } }
    @Published var voiceSource: VoiceSource { didSet { d.set(voiceSource.rawValue, forKey: "voiceSource") } }
    @Published var elevenVoiceID: String { didSet { d.set(elevenVoiceID, forKey: "elevenVoiceID") } }

    // Updates
    @Published var checkUpdates: Bool { didSet { d.set(checkUpdates, forKey: "checkUpdates") } }

    // Meetings
    @Published var meetingSummary: Bool { didSet { d.set(meetingSummary, forKey: "meetingSummary") } }

    var baseURL: String { provider.openAIBase(custom: customBaseURL) }
    /// Live = the chosen model is one of the provider's streaming models. No separate switch needed.
    var useLive: Bool { provider.liveModels.contains(model) }

    var defaultMode: DictationMode { modes.first { $0.id == defaultModeID } ?? modes.first ?? DictationMode.defaults[0] }
    func mode(_ id: String?) -> DictationMode { id.flatMap { i in modes.first { $0.id == i } } ?? defaultMode }
    /// For the overview: whether the default mode uses a text model.
    var postEnabled: Bool { defaultMode.usesModel }

    var textRules: TextRules.Config {
        TextRules.Config(replacements: replacements, timesAsDigits: timesAsDigits, spelling: spelling)
    }

    private func normalizeModel() {
        let all = provider.liveModels + provider.batchModels
        if !all.isEmpty && !all.contains(model) && provider != .custom { model = all[0] }
    }

    private func save<T: Encodable>(_ v: T, _ key: String) {
        if let data = try? JSONEncoder().encode(v) { d.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ d: UserDefaults, _ key: String) -> T? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    var orbCenter: CGPoint? {
        get {
            guard let a = d.array(forKey: "orbCenter") as? [Double], a.count == 2 else { return nil }
            return CGPoint(x: a[0], y: a[1])
        }
        set {
            if let p = newValue { d.set([Double(p.x), Double(p.y)], forKey: "orbCenter") } else { d.removeObject(forKey: "orbCenter") }
        }
    }

    private init() {
        provider = Provider(rawValue: d.string(forKey: "sttProvider") ?? "") ?? .elevenlabs
        model = d.string(forKey: "sttModel") ?? "scribe_v3_live"

        // Modi – migrates the old single „Nachbearbeitung“ (postEnabled + postPrompt) on first start.
        if let saved: [DictationMode] = Self.load(d, "modes"), !saved.isEmpty {
            modes = saved
            defaultModeID = d.string(forKey: "defaultModeID") ?? saved[0].id
        } else {
            var list = DictationMode.defaults
            if let old = d.string(forKey: "postPrompt"), !old.isEmpty, old != PostProcessor.defaultPrompt,
               let i = list.firstIndex(where: { $0.id == "clean" }) {
                list[i].prompt = old
            }
            modes = list
            defaultModeID = (d.object(forKey: "postEnabled") as? Bool ?? true) ? "clean" : "exact"
        }
        postProvider = Provider(rawValue: d.string(forKey: "postProvider") ?? "") ?? .openai
        postModel = d.string(forKey: "postModel") ?? "gpt-5.4-nano"
        customBaseURL = d.string(forKey: "customBaseURL") ?? ""
        language = d.string(forKey: "language") ?? "de"

        vocabulary = d.string(forKey: "vocabulary") ?? ""
        replacements = Self.load(d, "replacements") ?? []
        timesAsDigits = d.object(forKey: "timesAsDigits") as? Bool ?? true
        let region = Locale.current.region?.identifier
        spelling = Spelling(rawValue: d.string(forKey: "spelling") ?? "")
            ?? ((region == "CH" || region == "LI") ? .swiss : .standard)

        holdKey = HoldKey(rawValue: d.string(forKey: "holdKey") ?? "") ?? .rightCommand
        if d.bool(forKey: "toggleHotkeyDisabled") {
            toggleHotkey = nil
        } else if let data = d.data(forKey: "toggleHotkey"), let hk = try? JSONDecoder().decode(Hotkey.self, from: data) {
            toggleHotkey = hk
        } else {
            toggleHotkey = .defaultToggle
        }
        orbSize = d.object(forKey: "orbSize2") as? Double ?? 38
        idleOpacity = d.object(forKey: "idleOpacity") as? Double ?? 0.9
        orbVisibility = OrbVisibility(rawValue: d.string(forKey: "orbVisibility") ?? "") ?? .always
        sounds = d.object(forKey: "sounds") as? Bool ?? true
        restoreClipboard = d.object(forKey: "restoreClipboard") as? Bool ?? true
        muteWhileRecording = d.object(forKey: "muteWhileRecording") as? Bool ?? false
        mcpPort = d.object(forKey: "mcpPort") as? Int ?? 51190

        retention = HistoryRetention(rawValue: d.object(forKey: "historyRetention") as? Int ?? 86_400) ?? .day1
        keepAudio = d.object(forKey: "historyKeepAudio") as? Bool ?? false
        speakQuestions = d.object(forKey: "speakQuestions") as? Bool ?? false
        voiceSource = VoiceSource(rawValue: d.string(forKey: "voiceSource") ?? "") ?? .system
        elevenVoiceID = d.string(forKey: "elevenVoiceID") ?? ""
        checkUpdates = d.object(forKey: "checkUpdates") as? Bool ?? true
        meetingSummary = d.object(forKey: "meetingSummary") as? Bool ?? true
    }
}
