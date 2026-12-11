import AppKit
import AVFoundation
import Foundation

/// Mutes the Mac's sound output while recording (podcast/music off) and restores it afterwards.
/// Only touches the state if it was not muted before, so a muted Mac stays muted.
final class OutputMuter {
    private var didMute = false

    func mute() {
        guard !didMute, Self.run("output muted of (get volume settings)") == "false" else { return }
        _ = Self.run("set volume with output muted")
        didMute = true
    }

    func restore() {
        guard didMute else { return }
        didMute = false
        _ = Self.run("set volume without output muted")
    }

    private static func run(_ source: String) -> String? {
        var err: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue
    }
}

enum AudioFileError: LocalizedError {
    case unreadable, tooLong
    var errorDescription: String? {
        switch self {
        case .unreadable: return "Dieses Audioformat kann nicht gelesen werden (mp3, m4a, wav, aiff, caf gehen)."
        case .tooLong: return "Die Datei ist länger als 4 Stunden."
        }
    }
}

/// Reads any audio file macOS can decode and converts it to 16 kHz mono PCM16 (like the recorder).
enum AudioFile {
    static let maxSeconds: Double = 4 * 3600

    static func pcm16k(_ url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) { try convert(url) }.value
    }

    private static func convert(_ url: URL) throws -> Data {
        guard let file = try? AVAudioFile(forReading: url) else { throw AudioFileError.unreadable }
        let inFmt = file.processingFormat
        guard Double(file.length) / inFmt.sampleRate <= maxSeconds else { throw AudioFileError.tooLong }
        let outFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        guard let conv = AVAudioConverter(from: inFmt, to: outFmt) else { throw AudioFileError.unreadable }
        conv.downmix = true
        var out = Data()
        let chunk: AVAudioFrameCount = 32768
        var done = false
        while !done {
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: chunk) else { break }
            try file.read(into: inBuf, frameCount: chunk)
            if inBuf.frameLength == 0 { break }
            if inBuf.frameLength < chunk { done = true }
            let cap = AVAudioFrameCount(Double(inBuf.frameLength) * 16000 / inFmt.sampleRate) + 64
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: cap) else { break }
            var fed = false
            _ = conv.convert(to: outBuf, error: nil) { _, st in
                if fed { st.pointee = .noDataNow; return nil }
                fed = true
                st.pointee = .haveData
                return inBuf
            }
            if let p = outBuf.int16ChannelData?[0], outBuf.frameLength > 0 {
                out.append(Data(buffer: UnsafeBufferPointer(start: p, count: Int(outBuf.frameLength))))
            }
        }
        return out
    }
}

/// Long recordings (files, meetings): ElevenLabs takes them whole; other providers get 10-minute pieces
/// (their upload limit is 25 MB).
enum LongTranscriber {
    static let pieceBytes = 16000 * 2 * 600

    static func transcribe(pcm: Data, config: TranscriptionConfig) async throws -> String {
        if config.provider == .elevenlabs || pcm.count <= pieceBytes {
            return try await Transcriber.transcribe(AudioRecorder.wav(pcm: pcm), config: config)
        }
        var parts: [String] = []
        var start = 0
        while start < pcm.count {
            let end = min(start + pieceBytes, pcm.count)
            let piece = pcm.subdata(in: start..<end)
            parts.append(try await Transcriber.transcribe(AudioRecorder.wav(pcm: piece), config: config))
            start = end
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// Reads questions aloud: system voice (on the device) or ElevenLabs. Waits until the speech is over,
/// so the microphone never records the question itself.
@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var player: AVAudioPlayer?
    private var done: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Default ElevenLabs voice if none is set (a multilingual premade voice).
    static let defaultElevenVoice = "JBFqnCBsd6RMkjVDRZzb"

    func speak(_ text: String, settings: AppSettings) async {
        stop()
        if settings.voiceSource == .elevenlabs, let key = Keychain.get(Provider.elevenlabs.keychainAccount), !key.isEmpty,
           let audio = try? await elevenLabs(text, key: key, voice: settings.elevenVoiceID) {
            await play(audio)
            return
        }
        await system(text, language: settings.language)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        player?.stop()
        player = nil
        finish()
    }

    private func finish() {
        let c = done
        done = nil
        c?.resume()
    }

    private func system(_ text: String, language: String) async {
        let u = AVSpeechUtterance(string: text)
        let lang = language.isEmpty ? "de-DE" : (language == "de" ? "de-DE" : language == "en" ? "en-US" : language)
        // Prefer the best installed voice (premium > enhanced > default).
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == lang }
        u.voice = voices.max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: lang)
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        await withCheckedContinuation { c in
            done = c
            synth.speak(u)
        }
    }

    private func elevenLabs(_ text: String, key: String, voice: String) async throws -> Data {
        let v = voice.trimmingCharacters(in: .whitespaces)
        let id = (v.isEmpty || !v.allSatisfy { $0.isLetter || $0.isNumber }) ? Self.defaultElevenVoice : v
        guard let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(id)?output_format=mp3_44100_128") else {
            throw TranscriptionError.badURL
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue(key, forHTTPHeaderField: "xi-api-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["text": String(text.prefix(1000)), "model_id": "eleven_flash_v2_5"])
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { throw TranscriptionError.badResponse }
        return data
    }

    private func play(_ data: Data) async {
        guard let p = try? AVAudioPlayer(data: data) else { return }
        player = p
        p.delegate = self
        await withCheckedContinuation { c in
            done = c
            if !p.play() { finish() }
        }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in self.finish() }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.finish() }
    }
}
