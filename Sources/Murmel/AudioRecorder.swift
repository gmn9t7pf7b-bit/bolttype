import AVFoundation
import Foundation

enum RecorderError: LocalizedError {
    case noInput, converter
    var errorDescription: String? {
        switch self {
        case .noInput: return "Kein Mikrofon gefunden."
        case .converter: return "Audioformat wird nicht unterstützt."
        }
    }
}

/// Records the default input as 16 kHz mono 16-bit PCM (small uploads, cheap) and reports a 0…1 level.
final class AudioRecorder {
    struct Result {
        let wav: Data
        let seconds: Double
        let peak: Float
    }

    var onLevel: ((Float) -> Void)?
    /// Converted PCM16 chunks for live streaming (called on the audio thread).
    var onChunk: ((Data) -> Void)?

    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var pcm = Data()
    private var peak: Float = 0
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
    /// 12 minutes for dictation (below the 25 MB API limit); meetings raise it.
    var maxBytes = 16000 * 2 * 60 * 12

    var isRunning: Bool { engine != nil }

    func start() throws {
        cancel()
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0 else { throw RecorderError.noInput }
        guard let converter = AVAudioConverter(from: inFmt, to: outFormat) else { throw RecorderError.converter }
        converter.downmix = true
        lock.lock(); pcm = Data(); peak = 0; lock.unlock()
        let out = outFormat
        input.installTap(onBus: 0, bufferSize: 2048, format: inFmt) { [weak self] buffer, _ in
            self?.handle(buffer, converter: converter, outFormat: out)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
    }

    private func handle(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, outFormat: AVAudioFormat) {
        var level: Float = 0
        if let ch = buffer.floatChannelData?[0] {
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = n > 0 ? sqrt(sum / Float(n)) : 0
            let db = 20 * log10(max(rms, 1e-7))
            level = min(max((db + 55) / 45, 0), 1)
        }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var fed = false
        var err: NSError?
        let status = converter.convert(to: outBuf, error: &err) { _, st in
            if fed { st.pointee = .noDataNow; return nil }
            fed = true
            st.pointee = .haveData
            return buffer
        }
        var chunk: Data?
        if status != .error, let p = outBuf.int16ChannelData?[0], outBuf.frameLength > 0 {
            chunk = Data(buffer: UnsafeBufferPointer(start: p, count: Int(outBuf.frameLength)))
        }
        lock.lock()
        if level > peak { peak = level }
        let keep = pcm.count < maxBytes
        if let chunk, keep { pcm.append(chunk) }
        lock.unlock()
        if let chunk, keep { onChunk?(chunk) }
        onLevel?(level)
    }

    func stop() -> Result? {
        guard let engine else { return nil }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        lock.lock()
        let data = pcm
        let pk = peak
        pcm = Data()
        lock.unlock()
        return Result(wav: Self.wav(pcm: data), seconds: Double(data.count) / 32000.0, peak: pk)
    }

    func peek(from offset: Int) -> Data {
        lock.lock(); defer { lock.unlock() }
        return offset < pcm.count ? pcm.subdata(in: offset..<pcm.count) : Data()
    }

    func cancel() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        lock.lock(); pcm = Data(); lock.unlock()
    }

    static func wav(pcm: Data) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + UInt32(pcm.count))
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count))
        d.append(pcm)
        return d
    }
}
