import Foundation

/// Streams 16 kHz mono PCM over a WebSocket while the user is still talking
/// (ElevenLabs Scribe Live, OpenAI Realtime transcription, Gemini Live transcription).
///
/// Audio that arrives before the server is ready is buffered, so recording can start instantly.
/// `finish()` asks the server to finalize and returns the full text.
/// All state lives on one serial queue; audio arrives from the recorder's audio thread.
final class LiveTranscriber: @unchecked Sendable {
    struct Config {
        let provider: Provider
        let model: String
        let language: String
        let vocabulary: String
        let apiKey: String
    }

    /// Partial text (committed + current hypothesis) – called on the main queue.
    var onPartial: ((String) -> Void)?

    private let cfg: Config
    private let q = DispatchQueue(label: "murmel.live")
    private var task: URLSessionWebSocketTask?
    private let session: URLSession

    private var ready = false
    private var closed = false
    private var pending: [Data] = []
    private var pendingBytes = 0
    private var acc = Data()
    private let chunkBytes = 3200 // 100 ms at 16 kHz / 16 bit
    private let maxPendingBytes = 16000 * 2 * 120 // 2 minutes while connecting

    private var segments: [String] = []
    private var partial = ""
    private var failure: String?

    private var finishing = false
    private var finishSent = false
    private var cont: CheckedContinuation<String, Error>?
    private var idleTimer: DispatchWorkItem?

    init(config: Config) {
        cfg = config
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        session = URLSession(configuration: c)
    }

    deinit { session.invalidateAndCancel() }

    // MARK: - Lifecycle

    func start() throws {
        guard !cfg.apiKey.isEmpty else { throw TranscriptionError.noKey }
        guard Transcriber.isSafeModel(cfg.model), !cfg.model.contains("/") else { throw TranscriptionError.badModel }
        guard let req = makeRequest() else { throw TranscriptionError.badURL }
        let t = session.webSocketTask(with: req)
        t.maximumMessageSize = 4 * 1024 * 1024
        task = t
        t.resume()
        q.async {
            for m in self.openingMessages() { self.sendText(m) }
            self.receive()
        }
    }

    /// Called from the audio thread with converted PCM16 bytes.
    func send(_ pcm: Data) {
        q.async {
            guard !self.closed, !self.finishing else { return }
            self.acc.append(pcm)
            while self.acc.count >= self.chunkBytes {
                let chunk = self.acc.prefix(self.chunkBytes)
                self.acc.removeFirst(self.chunkBytes)
                self.enqueue(Data(chunk))
            }
        }
    }

    func finish() async throws -> String {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            q.async {
                if self.closed && self.cont == nil {
                    // Socket already gone: give back what we have or the error.
                    let text = self.bestText()
                    if !text.isEmpty { c.resume(returning: text) } else { c.resume(throwing: TranscriptionError.live(self.failure ?? "Live-Verbindung getrennt")) }
                    return
                }
                self.cont = c
                self.finishing = true
                if !self.acc.isEmpty { self.enqueue(self.acc); self.acc = Data() }
                if self.ready { self.sendFinish() }
                // Hard cap: never hang the UI.
                self.q.asyncAfter(deadline: .now() + 15) { self.resolve() }
            }
        }
    }

    func cancel() {
        q.async {
            self.closed = true
            self.pending.removeAll()
            self.acc = Data()
            self.task?.cancel(with: .normalClosure, reason: nil)
            self.task = nil
            if let c = self.cont { self.cont = nil; c.resume(throwing: CancellationError()) }
        }
    }

    // MARK: - Sending

    private func enqueue(_ chunk: Data) {
        if ready {
            sendText(audioMessage(chunk))
        } else if pendingBytes < maxPendingBytes {
            pending.append(chunk)
            pendingBytes += chunk.count
        }
    }

    private func becameReady() {
        guard !ready else { return }
        ready = true
        for c in pending { sendText(audioMessage(c)) }
        pending.removeAll()
        pendingBytes = 0
        if finishing { sendFinish() }
    }

    private func sendFinish() {
        guard !finishSent else { return }
        finishSent = true
        for m in finishMessages() { sendText(m) }
        armIdle()
    }

    private func sendText(_ s: String) {
        task?.send(.string(s)) { [weak self] error in
            guard let self, let error else { return }
            self.q.async { self.fail(Self.describe(error, task: self.task)) }
        }
    }

    // MARK: - Receiving

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            self.q.async {
                switch result {
                case let .success(msg):
                    var text: String?
                    switch msg {
                    case let .string(s): text = s
                    case let .data(d): text = String(data: d, encoding: .utf8)
                    @unknown default: break
                    }
                    if let text, let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                        self.handle(json)
                    }
                    if !self.closed { self.receive() }
                case let .failure(error):
                    self.fail(Self.describe(error, task: self.task))
                }
            }
        }
    }

    private func handle(_ j: [String: Any]) {
        switch cfg.provider {
        case .elevenlabs: handleElevenLabs(j)
        case .openai: handleOpenAI(j)
        case .gemini: handleGemini(j)
        default: break
        }
        if finishSent { armIdle() }
    }

    private func handleElevenLabs(_ j: [String: Any]) {
        let type = j["message_type"] as? String ?? ""
        switch type {
        case "session_started":
            becameReady()
        case "partial_transcript":
            partial = j["text"] as? String ?? ""
            publish()
        case "committed_transcript", "committed_transcript_with_timestamps":
            addSegment(j["text"] as? String ?? "")
            partial = ""
            publish()
            if finishSent { resolve() }
        default:
            if let err = j["error"] as? String {
                // Too little speech at the end is not a real error – keep what we have.
                if finishSent && (type == "insufficient_audio_activity" || type == "commit_throttled") { resolve(); return }
                fail("ElevenLabs: \(Transcriber.safeMessage(err))")
            }
        }
    }

    private func handleOpenAI(_ j: [String: Any]) {
        let type = j["type"] as? String ?? ""
        switch type {
        case "session.updated":
            becameReady()
        case "conversation.item.input_audio_transcription.delta":
            partial += j["delta"] as? String ?? ""
            publish()
        case "conversation.item.input_audio_transcription.completed":
            addSegment(j["transcript"] as? String ?? "")
            partial = ""
            publish()
            if finishSent { resolve() }
        case "conversation.item.input_audio_transcription.failed", "error":
            let msg = ((j["error"] as? [String: Any])?["message"] as? String) ?? "Fehler"
            if finishSent && msg.lowercased().contains("buffer") { resolve(); return }
            fail("OpenAI: \(Transcriber.safeMessage(msg))")
        default:
            break
        }
    }

    private func handleGemini(_ j: [String: Any]) {
        if j["setupComplete"] != nil { becameReady(); return }
        if let sc = j["serverContent"] as? [String: Any] {
            if let interim = (sc["interimInputTranscription"] as? [String: Any])?["text"] as? String {
                partial = interim
                publish()
            }
            if let final = sc["inputTranscription"] as? [String: Any] {
                addSegment(final["text"] as? String ?? "")
                partial = ""
                publish()
            }
            if (sc["turnComplete"] as? Bool) == true, finishSent { resolve() }
        }
        if let err = j["error"] as? [String: Any] {
            fail("Gemini: \(Transcriber.safeMessage((err["message"] as? String) ?? "Fehler"))")
        }
    }

    private func addSegment(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { segments.append(t) }
    }

    private func bestText() -> String {
        var parts = segments
        let p = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty { parts.append(p) }
        return parts.joined(separator: " ")
    }

    private func publish() {
        let text = bestText()
        DispatchQueue.main.async { [weak self] in self?.onPartial?(text) }
    }

    // MARK: - End

    /// After the finish request, resolve once the server has been quiet for a moment.
    private func armIdle() {
        idleTimer?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.resolve() }
        idleTimer = w
        q.asyncAfter(deadline: .now() + 3, execute: w)
    }

    private func resolve() {
        idleTimer?.cancel()
        guard let c = cont else { return }
        cont = nil
        let text = bestText()
        closed = true
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        if text.isEmpty, let f = failure { c.resume(throwing: TranscriptionError.live(f)) } else { c.resume(returning: text) }
    }

    private func fail(_ message: String) {
        guard !closed else { return }
        if failure == nil { failure = message }
        if cont != nil {
            resolve()
        } else {
            // Recording still running: stop streaming, finish() will fall back to the file upload.
            closed = true
            pending.removeAll()
            task?.cancel(with: .goingAway, reason: nil)
            task = nil
        }
    }

    private static func describe(_ error: Error, task: URLSessionWebSocketTask?) -> String {
        if let code = (task?.response as? HTTPURLResponse)?.statusCode, code >= 400 {
            switch code {
            case 401, 403: return "Live-Verbindung abgelehnt (HTTP \(code)) – API-Key prüfen."
            case 429: return "Live-Verbindung: zu viele Anfragen (HTTP 429)."
            default: return "Live-Verbindung fehlgeschlagen (HTTP \(code))."
            }
        }
        // Deliberately generic: URL errors could otherwise carry the request URL.
        return "Live-Verbindung getrennt."
    }

    // MARK: - Provider dialects

    private func makeRequest() -> URLRequest? {
        var req: URLRequest
        switch cfg.provider {
        case .elevenlabs:
            var c = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!
            var items = [
                URLQueryItem(name: "model_id", value: cfg.model),
                URLQueryItem(name: "audio_format", value: "pcm_16000"),
                URLQueryItem(name: "commit_strategy", value: "manual"),
            ]
            if !cfg.language.isEmpty { items.append(URLQueryItem(name: "language_code", value: cfg.language)) }
            c.queryItems = items
            guard let url = c.url else { return nil }
            req = URLRequest(url: url)
            req.setValue(cfg.apiKey, forHTTPHeaderField: "xi-api-key")
        case .openai:
            req = URLRequest(url: URL(string: "wss://api.openai.com/v1/realtime?intent=transcription")!)
            req.setValue("Bearer \(cfg.apiKey)", forHTTPHeaderField: "Authorization")
        case .gemini:
            // The Live API documents the key as query parameter; this URL is never logged or shown.
            var c = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
            c.queryItems = [URLQueryItem(name: "key", value: cfg.apiKey)]
            guard let url = c.url else { return nil }
            req = URLRequest(url: url)
        default:
            return nil
        }
        req.timeoutInterval = 30
        return req
    }

    private var vocabularyList: [String] {
        cfg.vocabulary.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .prefix(100).map { String($0.prefix(50)) }
    }

    private func openingMessages() -> [String] {
        switch cfg.provider {
        case .openai:
            var transcription: [String: Any] = ["model": cfg.model]
            if !cfg.language.isEmpty {
                if cfg.model == "gpt-live-transcribe" { transcription["languages"] = [cfg.language] } else { transcription["language"] = cfg.language }
            }
            if !cfg.vocabulary.isEmpty { transcription["prompt"] = "Fachbegriffe und Namen: " + String(cfg.vocabulary.prefix(800)) }
            return [json([
                "type": "session.update",
                "session": [
                    "type": "transcription",
                    "audio": ["input": [
                        "format": ["type": "audio/pcm", "rate": 16000],
                        "transcription": transcription,
                        "turn_detection": NSNull(),
                    ]],
                ],
            ])]
        case .gemini:
            var t: [String: Any] = [:]
            if let code = Self.bcp47(cfg.language) { t["languageCodes"] = [code] }
            if !vocabularyList.isEmpty { t["customVocabulary"] = vocabularyList }
            return [json([
                "setup": [
                    "model": "models/\(cfg.model)",
                    "generationConfig": ["responseModalities": ["TEXT"]],
                    "inputAudioTranscription": t,
                ],
            ])]
        default:
            return []
        }
    }

    private func audioMessage(_ chunk: Data) -> String {
        let b64 = chunk.base64EncodedString()
        switch cfg.provider {
        case .elevenlabs:
            return json(["message_type": "input_audio_chunk", "audio_base_64": b64, "commit": false, "sample_rate": 16000])
        case .openai:
            return json(["type": "input_audio_buffer.append", "audio": b64])
        default:
            return json(["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": b64]]])
        }
    }

    private func finishMessages() -> [String] {
        switch cfg.provider {
        case .elevenlabs:
            return [json(["message_type": "input_audio_chunk", "audio_base_64": "", "commit": true, "sample_rate": 16000])]
        case .openai:
            return [json(["type": "input_audio_buffer.commit"])]
        default:
            return [json(["realtimeInput": ["audioStreamEnd": true]])]
        }
    }

    private func json(_ obj: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    static func bcp47(_ lang: String) -> String? {
        switch lang {
        case "": return nil
        case "de": return "de-DE"
        case "en": return "en-US"
        default: return lang
        }
    }
}
