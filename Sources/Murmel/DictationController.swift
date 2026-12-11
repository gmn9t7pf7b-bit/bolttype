import AppKit
import AVFoundation
import Combine

struct HistoryItem: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let date: Date
}

/// The state machine behind the orb: hold-to-talk, toggle, and questions from Claude (MCP).
@MainActor
final class DictationController: ObservableObject {
    enum Phase: Equatable { case idle, recording, transcribing, inserted, clipboard, error(String) }
    enum Mode { case hold, toggle, question }

    enum QStatus: Equatable { case listening, transcribing, paused }

    struct QuestionSession: Equatable {
        let id: UUID
        var questions: [String]
        var index = 0
        var answers: [String?] = []
        var status: QStatus = .listening
        var typed = ""
        var hint: String?
        var current: String { questions[index] }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var level: Float = 0
    @Published var session: QuestionSession?
    @Published private(set) var history: [HistoryItem] = []
    /// Live preview while speaking (only with live recognition).
    @Published private(set) var liveText = ""

    let settings: AppSettings
    private let recorder = AudioRecorder()
    private var live: LiveTranscriber?
    private var mode: Mode? {
        didSet { let r = mode == .toggle; if returnFinishes != r { returnFinishes = r } }
    }
    /// True while a toggle dictation records: Return then finishes and inserts (AppDelegate captures the key).
    @Published private(set) var returnFinishes = false
    private var holdVisible = false
    private var holdTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var lastSubmit = Date.distantPast

    private struct PendingAsk {
        let id: UUID
        let key: String?
        let questions: [String]
        let cont: CheckedContinuation<[String?], Never>
    }
    private var queue: [PendingAsk] = []
    private var current: PendingAsk?

    /// Minimum loudness (0…1, ≈ −46 dB) before audio is sent to the API – saves money on empty recordings.
    private let silenceThreshold: Float = 0.2

    init(settings: AppSettings) {
        self.settings = settings
        recorder.onLevel = { [weak self] l in
            Task { @MainActor in self?.ingest(level: l) }
        }
    }

    var isBusy: Bool { mode != nil || phase == .transcribing }

    // MARK: - Hotkey entry points

    func holdDown() {
        guard mode == nil, phase != .transcribing, session == nil else { return }
        guard beginRecording(.hold) else { return }
        holdVisible = false
        holdTask?.cancel()
        holdTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled, let self, self.mode == .hold else { return }
            self.holdVisible = true
            self.setPhase(.recording)
            self.playStart()
        }
    }

    func holdUp() {
        guard mode == .hold else { return }
        holdTask?.cancel()
        if holdVisible { finishDictation() } else { cancelRecording() }
    }

    func holdInterrupted() {
        // Another key while holding = keyboard shortcut, not dictation.
        guard mode == .hold, !holdVisible else { return }
        holdTask?.cancel()
        cancelRecording()
    }

    func toggle() {
        if session != nil { submitQuestion(); return }
        if mode == .toggle { finishDictation(); return }
        // The hold key is part of the shortcut (e.g. right ⌘ + L while right ⌘ is the hold key): the hold
        // recording already started on the modifier – turn it into a toggle recording instead of dropping the shortcut.
        // Carbon hot keys swallow the key, so `holdInterrupted` never fires in this case.
        if mode == .hold {
            holdTask?.cancel()
            mode = .toggle
            if !holdVisible {
                holdVisible = true
                setPhase(.recording)
                playStart()
            }
            return
        }
        guard mode == nil, phase != .transcribing else { return }
        if beginRecording(.toggle) {
            setPhase(.recording)
            playStart()
        }
    }

    /// Return during a shortcut dictation: finish, insert – and pass the Return on to the app (e.g. send in Claude).
    func returnPressed() {
        if mode == .toggle { finishDictation(pressReturn: true) }
    }

    func escape() {
        if session != nil { skipQuestion(); return }
        if mode == .toggle || mode == .hold {
            holdTask?.cancel()
            cancelRecording()
        }
    }

    // MARK: - Recording

    private func beginRecording(_ m: Mode) -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            flash(.error("Bitte Mikrofon erlauben und nochmal versuchen"), seconds: 4)
            return false
        default:
            flash(.error("Kein Mikrofon-Zugriff – Systemeinstellungen → Datenschutz → Mikrofon"), seconds: 5)
            return false
        }
        guard settings.provider.hasKey else {
            flash(.error("API-Key für \(settings.provider.title) fehlt (Einstellungen → Erkennung)"), seconds: 4)
            return false
        }
        startLive()
        if settings.postEnabled { PostProcessor.prewarm(config: postConfig()) }
        do {
            try recorder.start()
        } catch {
            stopLive()
            flash(.error(error.localizedDescription), seconds: 4)
            return false
        }
        resetTask?.cancel()
        mode = m
        level = 0
        return true
    }

    private func startLive() {
        stopLive()
        guard settings.useLive else { return }
        let l = LiveTranscriber(config: .init(
            provider: settings.provider, model: settings.model, language: settings.language,
            vocabulary: settings.vocabulary, apiKey: Keychain.get(settings.provider.keychainAccount) ?? ""))
        l.onPartial = { [weak self, weak l] text in
            guard let self, let l, self.live === l else { return }
            self.liveText = text
        }
        do {
            try l.start()
        } catch {
            return // falls back to the file upload after speaking
        }
        live = l
        recorder.onChunk = { [weak l] pcm in l?.send(pcm) }
    }

    /// Detaches the live session; returns it so the caller can still finish it.
    @discardableResult
    private func detachLive() -> LiveTranscriber? {
        recorder.onChunk = nil
        let l = live
        live = nil
        liveText = ""
        return l
    }

    private func stopLive() { detachLive()?.cancel() }

    private func cancelRecording() {
        stopLive()
        recorder.cancel()
        mode = nil
        level = 0
        if phase == .recording { setPhase(.idle) }
    }

    private func finishDictation(pressReturn: Bool = false) {
        guard let m = mode, m != .question else { return }
        mode = nil
        level = 0
        let l = detachLive()
        guard let r = recorder.stop() else { l?.cancel(); setPhase(.idle); return }
        playStop()
        guard r.seconds >= 0.35, r.peak >= silenceThreshold else {
            l?.cancel()
            flash(.error("Nichts gehört"), seconds: 1.5)
            return
        }
        setPhase(.transcribing)
        let started = Date()
        Task { @MainActor in
            do {
                let result = try await self.recognize(r, live: l)
                self.deliver(result, pressReturn: pressReturn)
                Timing.log("Diktat fertig nach \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            } catch {
                self.flash(.error(error.localizedDescription), seconds: 5)
            }
        }
    }

    struct Recognized {
        let text: String
        let postError: String?
    }

    /// Live result (or file upload as fallback), then optional clean-up by a text model.
    private func recognize(_ r: AudioRecorder.Result, live l: LiveTranscriber?) async throws -> Recognized {
        var raw: String
        let t0 = Date()
        if let l {
            do {
                raw = try await l.finish()
            } catch {
                raw = try await Transcriber.transcribe(r.wav, config: transcriptionConfig(fallback: true))
            }
        } else {
            raw = try await Transcriber.transcribe(r.wav, config: transcriptionConfig(fallback: settings.useLive))
        }
        raw = Transcriber.clean(raw)
        Timing.log("Erkennung: \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        guard settings.postEnabled, raw.count >= 3, !PostProcessor.canSkip(raw) else { return Recognized(text: raw, postError: nil) }
        do {
            let t1 = Date()
            let out = try await PostProcessor.process(raw, config: postConfig())
            Timing.log("Nachbearbeitung: \(Int(Date().timeIntervalSince(t1) * 1000)) ms")
            return Recognized(text: out, postError: nil)
        } catch {
            return Recognized(text: raw, postError: error.localizedDescription)
        }
    }

    private func deliver(_ result: Recognized, pressReturn: Bool = false) {
        let text = result.text
        guard !text.isEmpty else {
            flash(.error("Nichts erkannt"), seconds: 1.5)
            return
        }
        remember(text)
        let how = TextInserter.insert(text, restoreClipboard: settings.restoreClipboard, pressReturn: pressReturn)
        if let e = result.postError {
            flash(.error("Unbearbeitet eingefügt – Nachbearbeitung: \(e)"), seconds: 4)
            return
        }
        switch how {
        case .pasted: flash(.inserted, seconds: 0.9)
        case .clipboard: flash(.clipboard, seconds: 2.4)
        }
    }

    func postConfig() -> PostProcessor.Config {
        let p = settings.postProvider
        return PostProcessor.Config(
            provider: p,
            baseURL: p.openAIBase(custom: settings.customBaseURL),
            model: settings.postModel,
            prompt: settings.postPrompt,
            vocabulary: settings.vocabulary,
            apiKey: Keychain.get(p.keychainAccount) ?? ""
        )
    }

    /// `fallback`: live streaming failed, send the recording as a file with the provider's file model.
    func transcriptionConfig(fallback: Bool = false) -> TranscriptionConfig {
        TranscriptionConfig(
            provider: settings.provider,
            baseURL: settings.baseURL,
            model: fallback ? settings.provider.fallbackBatchModel : settings.model,
            language: settings.language,
            prompt: settings.vocabulary,
            apiKey: Keychain.get(settings.provider.keychainAccount) ?? ""
        )
    }

    private func ingest(level l: Float) {
        guard mode != nil else { return }
        level = l > level ? level * 0.35 + l * 0.65 : level * 0.82 + l * 0.18
    }

    private func setPhase(_ p: Phase) {
        resetTask?.cancel()
        if phase != p { phase = p }
    }

    private func flash(_ p: Phase, seconds: Double) {
        setPhase(p)
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.mode == nil, self.phase == p else { return }
            self.phase = .idle
        }
    }

    private func remember(_ text: String) {
        history.insert(HistoryItem(text: text, date: Date()), at: 0)
        if history.count > 30 { history.removeLast(history.count - 30) }
    }

    func clearHistory() { history.removeAll() }

    #if DEBUG
    func setDebug(phase: Phase, level: Float) {
        self.phase = phase
        self.level = level
        if phase == .recording { mode = .toggle }
    }
    #endif

    // MARK: - Sounds

    private func playStart() {
        guard settings.sounds, let s = NSSound(named: "Tink") else { return }
        s.volume = 0.25
        s.play()
    }

    private func playStop() {
        guard settings.sounds, let s = NSSound(named: "Pop") else { return }
        s.volume = 0.25
        s.play()
    }

    // MARK: - Questions from Claude (MCP)

    func ask(questions: [String], key: String?) async -> [String?] {
        await withCheckedContinuation { cont in
            queue.append(PendingAsk(id: UUID(), key: key, questions: questions, cont: cont))
            startNextAsk()
        }
    }

    func cancelAsk(key: String) {
        if let c = current, c.key == key {
            finishAsk()
        } else if let i = queue.firstIndex(where: { $0.key == key }) {
            let a = queue.remove(at: i)
            a.cont.resume(returning: Array(repeating: nil, count: a.questions.count))
        }
    }

    private func startNextAsk() {
        guard current == nil, !queue.isEmpty else { return }
        if mode == .hold || mode == .toggle { holdTask?.cancel(); cancelRecording() }
        let a = queue.removeFirst()
        current = a
        session = QuestionSession(id: a.id, questions: a.questions)
        listen()
        let id = a.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20 * 60 * 1_000_000_000)
            guard let self, self.current?.id == id else { return }
            self.finishAsk()
        }
    }

    private func listen() {
        guard session != nil else { return }
        session?.status = .listening
        if beginRecording(.question) {
            setPhase(.recording)
            playStart()
        } else {
            session?.status = .paused
            session?.hint = "Mikrofon nicht verfügbar – du kannst die Antwort tippen."
        }
    }

    func submitQuestion() {
        guard let s = session, s.status != .transcribing else { return }
        guard Date().timeIntervalSince(lastSubmit) > 0.35 else { return }
        lastSubmit = Date()
        let typed = s.typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty {
            stopLive()
            recorder.cancel()
            mode = nil
            answer(typed)
            return
        }
        let l = detachLive()
        guard mode == .question, let r = recorder.stop() else {
            l?.cancel()
            session?.hint = nil
            listen()
            return
        }
        mode = nil
        level = 0
        playStop()
        guard r.seconds >= 0.35, r.peak >= silenceThreshold else {
            l?.cancel()
            session?.hint = "Nichts gehört – sprich nochmal oder tippe."
            listen()
            return
        }
        session?.status = .transcribing
        session?.hint = nil
        setPhase(.transcribing)
        let id = s.id
        let index = s.index
        Task { @MainActor in
            do {
                let text = try await self.recognize(r, live: l).text
                guard self.session?.id == id, self.session?.index == index else { return }
                if text.isEmpty {
                    self.session?.hint = "Nichts erkannt – sprich nochmal oder tippe."
                    self.listen()
                } else {
                    self.answer(text)
                }
            } catch {
                guard self.session?.id == id else { return }
                self.session?.status = .paused
                self.session?.hint = error.localizedDescription + " – Enter für neuen Versuch."
                self.setPhase(.idle)
            }
        }
    }

    func skipQuestion() {
        guard session != nil else { return }
        stopLive()
        recorder.cancel()
        mode = nil
        session?.answers.append(nil)
        advance()
    }

    private func answer(_ text: String) {
        remember(text)
        session?.answers.append(text)
        advance()
    }

    private func advance() {
        guard var s = session else { return }
        if s.index + 1 < s.questions.count {
            s.index += 1
            s.typed = ""
            s.hint = nil
            session = s
            listen()
        } else {
            finishAsk()
        }
    }

    private func finishAsk() {
        stopLive()
        recorder.cancel()
        mode = nil
        level = 0
        var answers = session?.answers ?? []
        let count = current?.questions.count ?? answers.count
        while answers.count < count { answers.append(nil) }
        session = nil
        setPhase(.idle)
        current?.cont.resume(returning: answers)
        current = nil
        startNextAsk()
    }
}
