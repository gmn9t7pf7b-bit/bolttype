import Foundation

struct TranscriptionConfig {
    let baseURL: String
    let model: String
    let language: String
    let prompt: String
    let apiKey: String
}

enum TranscriptionError: LocalizedError {
    case noKey, badURL, http(Int, String), badResponse

    var errorDescription: String? {
        switch self {
        case .noKey: return "Kein API-Key hinterlegt (Einstellungen → Erkennung)."
        case .badURL: return "Endpunkt ungültig – nur https erlaubt."
        case let .http(code, msg): return "API-Fehler \(code): \(msg)"
        case .badResponse: return "Unerwartete Antwort der API."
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

    static func transcribe(_ wav: Data, config: TranscriptionConfig) async throws -> String {
        guard !config.apiKey.isEmpty else { throw TranscriptionError.noKey }
        guard let url = validatedURL(config.baseURL, path: "/audio/transcriptions") else { throw TranscriptionError.badURL }

        let boundary = "murmel-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", config.model)
        if !config.language.isEmpty { field("language", config.language) }
        if !config.prompt.isEmpty { field("prompt", String(config.prompt.prefix(800))) }
        field("response_format", "json")
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let (data, resp) = try await URLSession.shared.upload(for: req, from: body)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(code) else {
            let msg = ((json?["error"] as? [String: Any])?["message"] as? String) ?? HTTPURLResponse.localizedString(forStatusCode: code)
            throw TranscriptionError.http(code, String(msg.prefix(160)))
        }
        guard let text = json?["text"] as? String else { throw TranscriptionError.badResponse }
        return clean(text)
    }

    /// Quick key check without spending money: lists models.
    static func testKey(baseURL: String, apiKey: String) async -> String {
        guard let url = validatedURL(baseURL, path: "/models") else { return TranscriptionError.badURL.localizedDescription }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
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
