import AppKit
import Carbon.HIToolbox
import Combine
import Foundation

enum Provider: String, CaseIterable, Identifiable {
    case openai, groq, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .openai: return "OpenAI"
        case .groq: return "Groq"
        case .custom: return "Eigener Endpunkt (OpenAI-kompatibel)"
        }
    }

    var baseURL: String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .custom: return ""
        }
    }

    var models: [String] {
        switch self {
        case .openai: return ["gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1"]
        case .groq: return ["whisper-large-v3-turbo", "whisper-large-v3"]
        case .custom: return []
        }
    }

    var keyHint: String {
        switch self {
        case .openai: return "platform.openai.com → API keys"
        case .groq: return "console.groq.com → API Keys"
        case .custom: return "Key deines Endpunkts"
        }
    }

    var keychainAccount: String { "apikey.\(rawValue)" }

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

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    @Published var provider: Provider {
        didSet {
            d.set(provider.rawValue, forKey: "provider")
            if !provider.models.isEmpty && !provider.models.contains(model) { model = provider.models[0] }
        }
    }
    @Published var model: String { didSet { d.set(model, forKey: "model") } }
    @Published var customBaseURL: String { didSet { d.set(customBaseURL, forKey: "customBaseURL") } }
    @Published var language: String { didSet { d.set(language, forKey: "language") } }
    @Published var vocabulary: String { didSet { d.set(vocabulary, forKey: "vocabulary") } }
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
    @Published var orbSize: Double { didSet { d.set(orbSize, forKey: "orbSize2") } }
    @Published var idleOpacity: Double { didSet { d.set(idleOpacity, forKey: "idleOpacity") } }
    @Published var orbVisibility: OrbVisibility { didSet { d.set(orbVisibility.rawValue, forKey: "orbVisibility") } }
    @Published var sounds: Bool { didSet { d.set(sounds, forKey: "sounds") } }
    @Published var restoreClipboard: Bool { didSet { d.set(restoreClipboard, forKey: "restoreClipboard") } }
    @Published var mcpPort: Int { didSet { d.set(mcpPort, forKey: "mcpPort") } }

    var baseURL: String { provider == .custom ? customBaseURL : provider.baseURL }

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
        provider = Provider(rawValue: d.string(forKey: "provider") ?? "") ?? .openai
        model = d.string(forKey: "model") ?? "gpt-4o-mini-transcribe"
        customBaseURL = d.string(forKey: "customBaseURL") ?? ""
        language = d.string(forKey: "language") ?? "de"
        vocabulary = d.string(forKey: "vocabulary") ?? ""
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
        mcpPort = d.object(forKey: "mcpPort") as? Int ?? 51190
    }
}
