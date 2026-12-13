import AVFoundation
import Foundation
import Speech

enum LocalError: LocalizedError {
    case notAllowed, unavailable(String), failed(String)
    var errorDescription: String? {
        switch self {
        case .notAllowed: return "Spracherkennung nicht erlaubt (Systemeinstellungen → Datenschutz → Spracherkennung)."
        case let .unavailable(lang): return "Erkennung auf dem Gerät für „\(lang)“ ist auf diesem Mac nicht verfügbar."
        case let .failed(m): return m
        }
    }
}

/// Speech recognition on this Mac, no internet, no costs:
/// macOS 26+ uses Apple's new SpeechAnalyzer (same engine as Apple Intelligence dictation),
/// older systems the on-device mode of the Apple dictation engine.
enum LocalRecognizer {
    static let modelID = "apple-on-device"

    static func locale(_ language: String) -> Locale {
        switch language {
        case "en": return Locale(identifier: "en-US")
        case "", "de": return Locale(identifier: "de-DE")
        default: return Locale(identifier: language)
        }
    }

    /// SpeechAnalyzer exists only in the macOS 26 SDK (Xcode 26); older SDKs build with the dictation engine only.
    static var engineName: String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return "Apple SpeechAnalyzer (macOS 26)" }
        #endif
        return "Apple Diktat-Engine (auf dem Gerät)"
    }

    /// Checks whether the language can be recognized offline here (may trigger a one-time system download on macOS 26).
    static func availability(_ language: String) async -> (ok: Bool, detail: String) {
        let loc = locale(language)
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard SpeechTranscriber.isAvailable else { return (false, "SpeechAnalyzer auf diesem Mac nicht verfügbar") }
            let supported = await SpeechTranscriber.supportedLocales
            guard supported.contains(where: { $0.identifier(.bcp47) == loc.identifier(.bcp47) }) else {
                return (false, "Sprache nicht unterstützt")
            }
            let installed = await SpeechTranscriber.installedLocales
            return (true, installed.contains(where: { $0.identifier(.bcp47) == loc.identifier(.bcp47) })
                    ? "Sprachpaket installiert" : "Sprachpaket wird beim ersten Diktat von macOS geladen")
        }
        #endif
        guard let r = SFSpeechRecognizer(locale: loc) else { return (false, "Sprache nicht unterstützt") }
        return r.supportsOnDeviceRecognition ? (true, "Offline-Erkennung verfügbar") : (false, "Offline-Erkennung für diese Sprache fehlt auf diesem Mac")
    }

    static func transcribe(_ wav: Data, language: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return try await analyzer(wav, language: language) }
        #endif
        return try await legacy(wav, language: language)
    }

    // MARK: macOS 26 – SpeechAnalyzer

    #if canImport(FoundationModels)
    @available(macOS 26, *)
    private static func analyzer(_ wav: Data, language: String) async throws -> String {
        let transcriber = SpeechTranscriber(locale: locale(language), preset: .transcription)
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await req.downloadAndInstall()
        }
        // The analyzer reads from a file: write the recording briefly to a private temp file, delete right after.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bolttype-\(UUID().uuidString).wav")
        try wav.write(to: url, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let collected: String = {
            var text = ""
            for try await r in transcriber.results { text += String(r.text.characters) }
            return text
        }()
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collected.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    #endif

    // MARK: macOS 14/15 – SFSpeechRecognizer, on-device only

    private static func authorize() async -> Bool {
        if SFSpeechRecognizer.authorizationStatus() == .authorized { return true }
        return await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
    }

    private static func legacy(_ wav: Data, language: String) async throws -> String {
        guard await authorize() else { throw LocalError.notAllowed }
        let loc = locale(language)
        guard let rec = SFSpeechRecognizer(locale: loc), rec.supportsOnDeviceRecognition else {
            throw LocalError.unavailable(loc.identifier)
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.addsPunctuation = true
        req.shouldReportPartialResults = false
        let pcm = wav.count > 44 ? wav.subdata(in: 44..<wav.count) : Data()
        let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let total = pcm.count / 2
        var offset = 0
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            while offset < total {
                let n = min(16000, total - offset)
                guard let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { break }
                buf.frameLength = AVAudioFrameCount(n)
                let dst = buf.floatChannelData![0]
                for i in 0..<n { dst[i] = Float(s[offset + i]) / 32768 }
                req.append(buf)
                offset += n
            }
        }
        req.endAudio()
        return try await withCheckedThrowingContinuation { c in
            var done = false
            let task = rec.recognitionTask(with: req) { result, error in
                guard !done else { return }
                if let result, result.isFinal {
                    done = true
                    c.resume(returning: result.bestTranscription.formattedString)
                } else if let error {
                    done = true
                    let ns = error as NSError
                    // „No speech detected“ is not an error for us.
                    if ns.code == 1110 || ns.code == 203 { c.resume(returning: "") } else { c.resume(throwing: LocalError.failed(error.localizedDescription)) }
                }
            }
            _ = task
        }
    }

    // MARK: Device check

    struct Device {
        let chip: String
        let appleSilicon: Bool
        let memoryGB: Int
        let freeDiskGB: Int
        let os: String
    }

    static var device: Device {
        func sysctl(_ name: String) -> String {
            var size = 0
            sysctlbyname(name, nil, &size, nil, 0)
            var buf = [CChar](repeating: 0, count: max(size, 1))
            sysctlbyname(name, &buf, &size, nil, 0)
            return String(cString: buf)
        }
        var arm: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.optional.arm64", &arm, &size, nil, 0)
        let free = (try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return Device(chip: sysctl("machdep.cpu.brand_string"), appleSilicon: arm == 1,
                      memoryGB: Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824),
                      freeDiskGB: Int(free / 1_000_000_000), os: "macOS \(v.majorVersion).\(v.minorVersion)")
    }

    /// Speaks a test sentence with the system voice (offline), recognizes it on the device and measures the time.
    static func benchmark(language: String) async -> (seconds: Double, audio: Double, text: String, error: String?) {
        let sentence = language == "en"
            ? "This is a short test of speech recognition on this computer. It should be fast and private."
            : "Das ist ein kurzer Test der Spracherkennung auf diesem Computer. Sie soll schnell und privat sein."
        guard let pcm = await synthesize(sentence, language: language), pcm.count > 32000 else {
            return (0, 0, "", "Testsatz konnte nicht erzeugt werden.")
        }
        let wav = AudioRecorder.wav(pcm: pcm)
        let t0 = Date()
        do {
            let text = try await transcribe(wav, language: language)
            return (Date().timeIntervalSince(t0), Double(pcm.count) / 32000, text, nil)
        } catch {
            return (0, 0, "", error.localizedDescription)
        }
    }

    @MainActor
    private static func synthesize(_ text: String, language: String) async -> Data? {
        let synth = AVSpeechSynthesizer()
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: language == "en" ? "en-US" : "de-DE")
        let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        var pcm = Data()
        var converter: AVAudioConverter?
        return await withCheckedContinuation { c in
            var finished = false
            synth.write(u) { buffer in
                guard let b = buffer as? AVAudioPCMBuffer else { return }
                if b.frameLength == 0 {
                    if !finished { finished = true; c.resume(returning: pcm) }
                    return
                }
                if converter == nil { converter = AVAudioConverter(from: b.format, to: out) }
                guard let conv = converter,
                      let ob = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * 16000 / b.format.sampleRate) + 64) else { return }
                var fed = false
                _ = conv.convert(to: ob, error: nil) { _, st in
                    if fed { st.pointee = .noDataNow; return nil }
                    fed = true
                    st.pointee = .haveData
                    return b
                }
                if let p = ob.int16ChannelData?[0], ob.frameLength > 0 {
                    pcm.append(Data(buffer: UnsafeBufferPointer(start: p, count: Int(ob.frameLength))))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                if !finished { finished = true; c.resume(returning: pcm.isEmpty ? nil : pcm) }
            }
        }
    }
}
