import AVFoundation
import Foundation

/// Eigene, weiche Start-/Stopp-Töne: zwei Glockennoten (Start aufsteigend E5→H5, Stopp absteigend H5→E5)
/// mit sanftem Einschwingen, leichter Schwebung und kurzem Raumhall. Wird beim Start einmal im Speicher
/// erzeugt – keine Tondateien, keine Systemtöne. Gleiche Synthese wie windows/src/BoltType/Sounds.cs.
enum Chimes {
    private static let sampleRate = 44_100.0
    private static let e5 = 659.25, b5 = 987.77

    private static let startData = render([(e5, 0, 0.8), (b5, 0.075, 1.0)])
    private static let stopData = render([(b5, 0, 0.8), (e5, 0.075, 0.85)])
    // AVAudioPlayer muss am Leben bleiben, solange er spielt.
    private static var players: [AVAudioPlayer] = []

    static func playStart() { play(startData) }
    static func playStop() { play(stopData) }

    private static func play(_ data: Data) {
        guard let p = try? AVAudioPlayer(data: data) else { return }
        players.removeAll { !$0.isPlaying }
        players.append(p)
        p.volume = 1
        p.play()
    }

    /// notes: (Frequenz, Einsatz in s, Lautstärke)
    static func render(_ notes: [(Double, Double, Double)], length: Double = 0.75, volume: Double = 0.22) -> Data {
        let n = Int(sampleRate * length)
        var buf = [Double](repeating: 0, count: n)
        // Weiche Glocke: Grundton, leicht verstimmte Kopie (Schwebung), zarte Obertöne, die schneller verklingen.
        let partials: [(ratio: Double, gain: Double, tau: Double)] = [(1.0, 1.0, 0.22), (1.0035, 0.35, 0.22), (2.0, 0.22, 0.09), (3.0, 0.06, 0.04)]
        for (f, t0, amp) in notes {
            for i in Int(t0 * sampleRate)..<n {
                let t = Double(i) / sampleRate - t0
                let a = min(1, t / 0.006)
                let attack = 0.5 - 0.5 * cos(.pi * a)
                var v = 0.0
                for p in partials { v += p.gain * sin(2 * .pi * f * p.ratio * t) * exp(-t / p.tau) }
                buf[i] += amp * attack * v
            }
        }
        // Kleiner Raum: ein paar Rückkopplungs-Echos, macht den Ton weich statt „piepsig“.
        var rev = buf
        for (d, g) in [(0.023, 0.22), (0.037, 0.17), (0.053, 0.13), (0.079, 0.09)] {
            let k = Int(d * sampleRate)
            for i in k..<n { rev[i] += g * rev[i - k] * 0.6 + g * buf[i - k] }
        }
        let peak = rev.map(abs).max() ?? 1
        var pcm = Data(capacity: n * 2)
        let fadeLen = 2000
        for i in 0..<n {
            let fade = i < n - fadeLen ? 1.0 : Double(n - i) / Double(fadeLen)
            let s = Int16(max(-1, min(1, rev[i] / peak * volume * fade)) * 32767)
            withUnsafeBytes(of: s.littleEndian) { pcm.append(contentsOf: $0) }
        }
        return wav(pcm)
    }

    private static func wav(_ pcm: Data) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let sr = UInt32(sampleRate)
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + pcm.count)); d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(sr); u32(sr * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(pcm.count)); d.append(pcm)
        return d
    }
}
