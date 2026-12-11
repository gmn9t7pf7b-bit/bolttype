import Foundation

struct TranscriptionConfig {
    let provider: Provider
    let baseURL: String
    let model: String
    let language: String
    let prompt: String
    let apiKey: String
}

enum TranscriptionError: LocalizedError {
    case noKey, badURL, badModel, http(Int, String), badResponse, live(String)

    var errorDescription: String? {
        switch self {
        case .noKey: return "Kein API-Key hinterlegt (Einstellungen → Erkennung)."
        case .badURL: return "Endpunkt ungültig – nur https erlaubt."
        case .badModel: return "Modellname ungültig."
        case let .http(code, msg): return "API-Fehler \(code): \(msg)"
        case .badResponse: return "Unerwartete Antwort der API."
        case let .live(msg): return msg
        }
    }
}

enum Transcriber {
    static func validatedURL(_ base: String, path: String) -> URL? {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        guard let url = URL(string: b + path), let scheme = url.scheme?.lowercased(), let host = url.host else { return nil }
        if scheme == "https" { return url }
        if scheme == "http", host == "127.0.0.1" || host == "localhost" { return url }
        return nil
    }

    /// Model names end up in URL paths/query strings – allow only plain identifiers.
    static func isSafeModel(_ m: String) -> Bool {
        !m.isEmpty && m.count <= 100 && m.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.:/".contains($0)) } && !m.contains("..")
    }

    static func transcribe(_ wav: Data, config: TranscriptionConfig) async throws -> String {
        if config.provider == .local { return try await LocalRecognizer.transcribe(wav, language: config.language) }
        guard !config.apiKey.isEmpty else { throw TranscriptionError.noKey }
        guard isSafeModel(config.model) else { throw TranscriptionError.badModel }
        switch config.provider {
        case .local: return ""
        case .elevenlabs: return try await elevenLabs(wav, config)
        case .gemini: return try await gemini(wav, config)
        case .openai, .groq, .custom: return try await openAICompatible(wav, config)
        }
    }

    // MARK: OpenAI / Groq / eigener Endpunkt

    private static func openAICompatible(_ wav: Data, _ config: TranscriptionConfig) async throws -> String {
        guard let url = validatedURL(config.baseURL, path: "/audio/transcriptions") else { throw TranscriptionError.badURL }
        var form = Multipart()
        form.field("model", config.model)
        if !config.language.isEmpty { form.field("language", config.language) }
        if !config.prompt.isEmpty { form.field("prompt", String(config.prompt.prefix(800))) }
        form.field("response_format", "json")
        form.file("file", filename: "audio.wav", type: "audio/wav", data: wav)

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        let json = try await send(req, body: form.finish())
        guard let text = json["text"] as? String else { throw TranscriptionError.badResponse }
        return clean(text)
    }

    // MARK: ElevenLabs Scribe (Datei)

    private static func elevenLabs(_ wav: Data, _ config: TranscriptionConfig) async throws -> String {
        let url = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!
        var form = Multipart()
        form.field("model_id", config.model)
        if !config.language.isEmpty { form.field("language_code", config.language) }
        form.field("tag_audio_events", "false")
        form.file("file", filename: "audio.wav", type: "audio/wav", data: wav)

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue(config.apiKey, forHTTPHeaderField: "xi-api-key")
        req.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        let json = try await send(req, body: form.finish())
        guard let text = json["text"] as? String else { throw TranscriptionError.badResponse }
        return clean(text)
    }

    // MARK: Gemini (Audio an ein Gemini-Modell, wörtlich abschreiben lassen)

    private static func gemini(_ wav: Data, _ config: TranscriptionConfig) async throws -> String {
        guard !config.model.contains("/"), !config.model.contains(":"),
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(config.model):generateContent") else {
            throw TranscriptionError.badModel
        }
        var instruction = "Schreibe die Sprachaufnahme wörtlich ab. Gib nur den gesprochenen Text zurück, ohne Kommentar, ohne Anführungszeichen. Ist nichts Verständliches gesprochen, gib nichts zurück."
        if !config.language.isEmpty { instruction += " Sprache: \(config.language)." }
        if !config.prompt.isEmpty { instruction += " Mögliche Fachbegriffe/Namen: \(config.prompt.prefix(800))" }
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [
                ["text": instruction],
                ["inline_data": ["mime_type": "audio/wav", "data": wav.base64EncodedString()]],
            ]]],
            "generationConfig": ["temperature": 0],
        ]
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue(config.apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let json = try await send(req, body: try JSONSerialization.data(withJSONObject: body))
        guard let cands = json["candidates"] as? [[String: Any]], let first = cands.first else { throw TranscriptionError.badResponse }
        let parts = ((first["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        return clean(parts.compactMap { $0["text"] as? String }.joined())
    }

    // MARK: Hilfen

    static func send(_ req: URLRequest, body: Data) async throws -> [String: Any] {
        let (data, resp) = try await URLSession.shared.upload(for: req, from: body)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        guard (200..<300).contains(code) else { throw TranscriptionError.http(code, errorMessage(json, code: code)) }
        return json
    }

    /// Pulls a readable message out of the various provider error shapes (never echoes request data).
    static func errorMessage(_ json: [String: Any], code: Int) -> String {
        var msg: String?
        if let e = json["error"] as? [String: Any] { msg = e["message"] as? String }
        if msg == nil, let e = json["error"] as? String { msg = e }
        if msg == nil, let d = json["detail"] as? [String: Any] { msg = d["message"] as? String }
        if msg == nil, let d = json["detail"] as? String { msg = d }
        if msg == nil, let first = (json["detail"] as? [[String: Any]])?.first { msg = first["msg"] as? String }
        return safeMessage(msg ?? HTTPURLResponse.localizedString(forStatusCode: code))
    }

    /// Some providers echo the submitted key in auth errors – never show that on screen.
    static func safeMessage(_ raw: String) -> String {
        let l = raw.lowercased()
        if l.contains("api key") || l.contains("api_key") || l.contains("apikey") || l.contains("token") {
            return "API-Key ungültig oder ohne Berechtigung"
        }
        return String(raw.prefix(160))
    }

    /// Quick key check without spending money: lists models.
    static func testKey(provider: Provider, baseURL: String, apiKey: String) async -> String {
        var req: URLRequest
        switch provider {
        case .local:
            return "✓ Kein Key nötig"
        case .elevenlabs:
            req = URLRequest(url: URL(string: "https://api.elevenlabs.io/v1/models")!, timeoutInterval: 15)
            req.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        case .gemini:
            req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!, timeoutInterval: 15)
            req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        case .openai, .groq, .custom:
            guard let url = validatedURL(baseURL, path: "/models") else { return TranscriptionError.badURL.localizedDescription }
            req = URLRequest(url: url, timeoutInterval: 15)
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<300).contains(code) ? "✓ Key funktioniert" : "✗ Abgelehnt (HTTP \(code))"
        } catch {
            return "✗ \(error.localizedDescription)"
        }
    }

    /// Whisper-style models sometimes invent TV credits on near-silent audio.
    private static let hallucinations = [
        "untertitel im auftrag des zdf", "untertitel der amara.org-community", "untertitelung des zdf",
        "vielen dank fürs zuschauen", "vielen dank für's zuschauen", "copyright wdr", "thanks for watching",
        "thank you for watching", "bis zum nächsten mal",
    ]

    static func clean(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        if text.count < 90, hallucinations.contains(where: { lower.contains($0) }) { return "" }
        return text
    }
}

struct Multipart {
    let boundary = "murmel-\(UUID().uuidString)"
    private var body = Data()
    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    mutating func field(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func file(_ name: String, filename: String, type: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    func finish() -> Data { body + Data("--\(boundary)--\r\n".utf8) }
}
