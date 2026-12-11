import AppKit
import AVFoundation
import Combine

/// The state machine behind the orb: hold-to-talk, toggle, and questions from Claude (MCP).
@MainActor
final class DictationController: ObservableObject {
    enum Phase: Equatable { case idle, recording, transcribing, inserted, clipboard, error(String), notice(String) }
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
    private let store = HistoryStore()
    /// Mode of the running recording (nil = default mode).
    private var activeModeID: String?
    private var retryTasks: [UUID: Task<Void, Never>] = [:]
    private var purgeTimer: Timer?
    private let muter = OutputMuter()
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

    /// Clean-up started while the user is still speaking (at every short pause). If the final transcript
    /// matches that text, its result is used directly – the ~1–2 s text-model round trip after speaking vanishes.
    private var spec: (key: String, task: Task<String, Error>)?
    private var specTimer: Task<Void, Never>?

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
        purgeHistory()
        purgeTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.purgeHistory() }
        }
        // Failed recordings from the last run: try again in the background.
        for item in history where item.status == .failed && item.hasAudio { scheduleRetry(item.id, attempt: item.attempts) }
    }

    /// Last successful text (menu „Letzter Text“).
    var lastText: String? { history.first { $0.status == .done && !$0.text.isEmpty }?.text }

    var isBusy: Bool { mode != nil || phase == .transcribing }

    // MARK: - Hotkey entry points

    func holdDown() {
        guard mode == nil, phase != .transcribing, session == nil else { return }
        activeModeID = nil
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

    /// `modeID`: a mode's own shortcut; nil = main shortcut (default mode).
    func toggle(modeID: String? = nil) {
        if session != nil { submitQuestion(); return }
        if mode == .toggle { finishDictation(); return }
        // The hold key is part of the shortcut (e.g. right ⌘ + L while right ⌘ is the hold key): the hold
        // recording already started on the modifier – turn it into a toggle recording instead of dropping the shortcut.
        // Carbon hot keys swallow the key, so `holdInterrupted` never fires in this case.
        if mode == .hold {
            holdTask?.cancel()
            mode = .toggle
            if let modeID { activeModeID = modeID }
            if !holdVisible {
                holdVisible = true
                setPhase(.recording)
                playStart()
            }
            return
        }
        guard mode == nil, phase != .transcribing else { return }
        activeModeID = modeID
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
        let pm = settings.mode(m == .question ? nil : activeModeID)
        if pm.usesModel { PostProcessor.prewarm(config: postConfig(prompt: pm.prompt)) }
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
        if settings.muteWhileRecording { muter.mute() }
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
            self.scheduleSpeculation(text)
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
        specTimer?.cancel(); specTimer = nil
        let l = live
        live = nil
        liveText = ""
        return l
    }

    private func stopLive() { detachLive()?.cancel(); dropSpeculation() }

    // MARK: - Speculative clean-up

    static func specKey(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private func scheduleSpeculation(_ text: String) {
        specTimer?.cancel()
        let dm = settings.mode(mode == .question ? nil : activeModeID)
        guard dm.usesModel, mode != nil else { return }
        let raw = Transcriber.clean(text)
        guard raw.count >= 3, !(dm.id == "clean" && PostProcessor.canSkip(raw)) else { return }
        specTimer = Task { @MainActor [weak self] in
            // Text unchanged for 0.45 s = speaker paused.
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self, self.mode != nil else { return }
            let key = Self.specKey(raw)
            if self.spec?.key == key { return }
            self.spec?.task.cancel()
            let config = self.postConfig(prompt: dm.prompt)
            self.spec = (key, Task { try await PostProcessor.process(raw, config: config) })
        }
    }

    private func dropSpeculation() {
        specTimer?.cancel(); specTimer = nil
        spec?.task.cancel(); spec = nil
    }

    /// Hands over a matching speculative result (and clears the cache either way).
    private func takeSpeculation(for raw: String) -> Task<String, Error>? {
        specTimer?.cancel(); specTimer = nil
        defer { spec = nil }
        guard let s = spec else { return nil }
        if s.key == Self.specKey(raw) { return s.task }
        s.task.cancel()
        return nil
    }

    private func cancelRecording() {
        stopLive()
        recorder.cancel()
        muter.restore()
        mode = nil
        level = 0
        if phase == .recording { setPhase(.idle) }
    }

    private func finishDictation(pressReturn: Bool = false) {
        guard let m = mode, m != .question else { return }
        mode = nil
        level = 0
        let dm = settings.mode(activeModeID)
        let l = detachLive()
        muter.restore()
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
                let result = try await self.recognize(r, live: l, mode: dm)
                self.deliver(result, mode: dm, audio: r.wav, pressReturn: pressReturn)
                Timing.log("Diktat fertig nach \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            } catch {
                self.saveFailed(r, mode: dm, error: error.localizedDescription)
            }
        }
    }

    struct Recognized {
        let text: String
        let raw: String
        let postError: String?
    }

    /// Live result (or file upload as fallback), then optional clean-up by a text model.
    private func recognize(_ r: AudioRecorder.Result, live l: LiveTranscriber?, mode dm: DictationMode) async throws -> Recognized {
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
        let speculative = takeSpeculation(for: raw)
        let rules = settings.textRules
        let plain = TextRules.apply(raw, rules)
        // Short, clean dictations skip only the clean-up mode; translation & co. always run.
        guard dm.usesModel, raw.count >= 3, !(dm.id == "clean" && PostProcessor.canSkip(raw)) else {
            speculative?.cancel()
            return Recognized(text: plain, raw: plain, postError: nil)
        }
        do {
            let t1 = Date()
            var out: String
            if let speculative, let early = try? await speculative.value {
                out = early
            } else {
                out = try await PostProcessor.process(raw, config: postConfig(prompt: dm.prompt))
            }
            Timing.log("Nachbearbeitung: \(Int(Date().timeIntervalSince(t1) * 1000)) ms\(speculative != nil ? " (vorab beim Sprechen gestartet)" : "")")
            return Recognized(text: TextRules.apply(out, rules), raw: plain, postError: nil)
        } catch {
            return Recognized(text: plain, raw: plain, postError: error.localizedDescription)
        }
    }

    private func deliver(_ result: Recognized, mode dm: DictationMode, audio: Data?, pressReturn: Bool = false) {
        let text = result.text
        guard !text.isEmpty else {
            flash(.error("Nichts erkannt"), seconds: 1.5)
            return
        }
        remember(text, raw: result.raw == text ? nil : result.raw, modeID: dm.id,
                 audio: settings.keepAudio ? audio : nil)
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

    func postConfig(prompt: String) -> PostProcessor.Config {
        let p = settings.postProvider
        return PostProcessor.Config(
            provider: p,
            baseURL: p.openAIBase(custom: settings.customBaseURL),
            model: settings.postModel,
            prompt: prompt,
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

    // MARK: - History (encrypted on disk, see HistoryStore)

    private func remember(_ text: String, raw: String? = nil, modeID: String? = nil,
                          source: HistoryItem.Source = .dictation, audio: Data? = nil) {
        store.save(HistoryItem(text: text, raw: raw, modeID: modeID, source: source), audio: audio)
        history = store.items
    }

    /// Recognition failed: keep the recording (encrypted) and retry in the background.
    private func saveFailed(_ r: AudioRecorder.Result, mode dm: DictationMode, error: String) {
        let item = HistoryItem(text: "", modeID: dm.id, status: .failed, error: error)
        store.save(item, audio: r.wav)
        history = store.items
        flash(.error("\(error) – Aufnahme liegt im Verlauf, neuer Versuch folgt"), seconds: 5)
        scheduleRetry(item.id, attempt: 0)
    }

    private static let retryDelays: [Double] = [15, 60, 300, 900, 3600]

    private func scheduleRetry(_ id: UUID, attempt: Int) {
        guard attempt < Self.retryDelays.count else { return }
        retryTasks[id]?.cancel()
        let delay = Self.retryDelays[attempt]
        retryTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.retry(id, automatic: true)
        }
    }

    /// Transcribes a stored recording again (button in the history or automatic). Never inserts – the cursor
    /// may be somewhere else by now; the text lands in the history (and on the clipboard when started by hand).
    @discardableResult
    func retry(_ id: UUID, automatic: Bool = false) async -> Bool {
        guard var item = store.items.first(where: { $0.id == id }), let wav = store.audio(id) else { return false }
        retryTasks[id]?.cancel()
        retryTasks[id] = nil
        let dm = settings.mode(item.modeID)
        let r = AudioRecorder.Result(wav: wav, seconds: Double(max(0, wav.count - 44)) / 32000.0, peak: 1)
        item.attempts += 1
        do {
            let result = try await recognize(r, live: nil, mode: dm)
            item.text = result.text
            item.raw = result.raw == result.text ? nil : result.raw
            item.status = .done
            item.error = nil
            store.save(item)
            if !settings.keepAudio { store.dropAudio(id) }
            history = store.items
            if !automatic {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result.text, forType: .string)
            }
            if mode == nil {
                flash(.notice(automatic ? "Nachträglich erkannt – Text liegt im Verlauf" : "Erkannt und kopiert"), seconds: 3)
            }
            return true
        } catch {
            item.error = error.localizedDescription
            store.save(item)
            history = store.items
            if automatic { scheduleRetry(id, attempt: item.attempts) }
            return false
        }
    }

    func historyAudio(_ id: UUID) -> Data? { store.audio(id) }

    /// Swaps the last mode result for the word-for-word text in the history and on the clipboard.
    func copyRaw(_ id: UUID) {
        guard let item = store.items.first(where: { $0.id == id }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.raw ?? item.text, forType: .string)
    }

    func deleteHistory(_ id: UUID) {
        retryTasks[id]?.cancel()
        retryTasks[id] = nil
        store.delete(id)
        history = store.items
    }

    func clearHistory() {
        for t in retryTasks.values { t.cancel() }
        retryTasks.removeAll()
        store.clear()
        history = []
    }

    func purgeHistory() {
        store.purge(olderThan: settings.retention.seconds)
        history = store.items
        MeetingController.shared.purge() // meetings follow the same retention
    }

    // MARK: - Audio files (voice memos, WhatsApp voice messages …)

    /// Transcribes a file with the default mode; result goes to the history and the clipboard.
    func transcribeFile(_ url: URL, paragraphs: Bool = false) {
        setPhase(.transcribing)
        Task { @MainActor in
            do {
                let text = try await self.recognizeFile(url, paragraphs: paragraphs)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.flash(.clipboard, seconds: 2.4)
            } catch {
                self.flash(.error(error.localizedDescription), seconds: 5)
            }
        }
    }

    func recognizeFile(_ url: URL, paragraphs: Bool) async throws -> String {
        let pcm = try await AudioFile.pcm16k(url)
        var raw = try await LongTranscriber.transcribe(pcm: pcm, config: transcriptionConfig(fallback: settings.useLive))
        raw = Transcriber.clean(raw)
        let rules = settings.textRules
        var text = TextRules.apply(raw, rules)
        let dm = settings.defaultMode
        if dm.usesModel || paragraphs {
            var prompt = dm.usesModel ? dm.prompt : PostProcessor.defaultPrompt
            if paragraphs { prompt += "\n\nGliedere den Text zusätzlich in sinnvolle Absätze." }
            if let out = try? await PostProcessor.process(raw, config: postConfig(prompt: prompt)) {
                text = TextRules.apply(out, rules)
            }
        }
        store.save(HistoryItem(text: text, raw: nil, modeID: dm.id, source: .file))
        history = store.items
        return text
    }


    #if DEBUG
    func setDebug(phase: Phase, level: Float) {
        self.phase = phase
        self.level = level
        if phase == .recording { mode = .toggle }
    }
    #endif

    // MARK: - Sounds

    private func playStart() {
        guard settings.sounds else { return }
        Chimes.playStart()
    }

    private func playStop() {
        guard settings.sounds else { return }
        Chimes.playStop()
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

    private let speaker = Speaker()
    private var spokenIndex: (UUID, Int)?

    private func listen() {
        guard let s = session else { return }
        // Read each question aloud once (optional), then listen – the mic never records the question.
        if settings.speakQuestions, spokenIndex.map({ $0.0 != s.id || $0.1 != s.index }) ?? true {
            spokenIndex = (s.id, s.index)
            session?.status = .paused
            session?.hint = "Frage wird vorgelesen …"
            let id = s.id, index = s.index
            Task { @MainActor in
                await self.speaker.speak(s.current, settings: self.settings)
                guard self.session?.id == id, self.session?.index == index, self.session?.status == .paused else { return }
                self.session?.hint = nil
                self.listen()
            }
            return
        }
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
        speaker.stop() // Enter while the question is read aloud: skip the reading, listen now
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
                let text = try await self.recognize(r, live: l, mode: self.settings.defaultMode).text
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
        speaker.stop()
        stopLive()
        recorder.cancel()
        mode = nil
        session?.answers.append(nil)
        advance()
    }

    private func answer(_ text: String) {
        remember(text, source: .question)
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
        speaker.stop()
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
