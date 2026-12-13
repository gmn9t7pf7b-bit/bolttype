import AppKit
import os
import SwiftUI

/// Single place for the product name, so renaming the app is one edit.
/// Latency log (Konsole.app → Prozess „BoltType“, Kategorie „timing“). Only durations, never text.
enum Timing {
    private static let logger = Logger(subsystem: "com.jojuworld.murmel", category: "timing")
    static func log(_ s: String) { logger.info("\(s, privacy: .public)") }
}

enum Brand {
    static let name = "BoltType"
    /// GitHub repository whose releases carry the updates (owner/name).
    static let updateRepo = "gmn9t7pf7b-bit/bolttype"
}

/// Apple-style design tokens: dark glass, SF Pro, one iridescent accent (like the Apple Intelligence glow).
enum DS {
    static let glow: [Color] = [
        Color(red: 0.20, green: 0.62, blue: 1.00),
        Color(red: 0.55, green: 0.40, blue: 1.00),
        Color(red: 1.00, green: 0.38, blue: 0.70),
        Color(red: 1.00, green: 0.62, blue: 0.30),
        Color(red: 0.20, green: 0.62, blue: 1.00),
    ]
    static let accent = LinearGradient(colors: [Color(red: 0.24, green: 0.56, blue: 1.0), Color(red: 0.58, green: 0.38, blue: 1.0)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
    static let success = Color(red: 0.22, green: 0.86, blue: 0.47)
    static let warning = Color(red: 1.00, green: 0.66, blue: 0.20)

    static func glowGradient(rotation: Double) -> AngularGradient {
        AngularGradient(colors: glow, center: .center, angle: .degrees(rotation))
    }
}

/// Deep, opaque onyx black (Jonas: das durchscheinende Blur-Grau „sieht billig aus“).
/// Solid, so the desktop never tints it grey; a faint top sheen keeps it from looking flat.
struct Glass: View {
    var material: NSVisualEffectView.Material = .hudWindow
    static var snapshotMode = false
    var body: some View {
        ZStack {
            // Tiefes Graphit mit einem Hauch Kühle (wirkt teurer als neutrales Grau), unten fast reines Schwarz.
            LinearGradient(colors: [DS.onyxTop, DS.onyxBottom], startPoint: .top, endPoint: .bottom)
            // Weiches Licht von oben, wie auf poliertem Stein.
            RadialGradient(colors: [Color.white.opacity(0.07), .clear],
                           center: UnitPoint(x: 0.5, y: -0.15), startRadius: 0, endRadius: 140)
            LinearGradient(colors: [Color.white.opacity(0.035), .clear],
                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45))
        }
    }
}

extension DS {
    static let onyxTop = Color(red: 0.072, green: 0.074, blue: 0.084)
    static let onyxBottom = Color(red: 0.010, green: 0.010, blue: 0.013)
    /// Edelkante: oben heller Lichtrand, unten fast unsichtbar.
    static let hairline = LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.05)],
                                         startPoint: .top, endPoint: .bottom)
}

/// Real behind-window blur (the desktop shows through), always dark like the Dynamic Island / Siri.
struct GlassBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var dark = true

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        if dark { v.appearance = NSAppearance(named: .darkAqua) }
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
    }
}

/// Voice bars like Apple's dictation indicator.
struct WaveformBars: View {
    var level: Float
    var count = 5
    var height: CGFloat = 16
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2.5
    var tint: AnyShapeStyle = AnyShapeStyle(Color.white)

    private func barHeight(_ i: Int, _ t: Double) -> CGFloat {
        let center = Double(count - 1) / 2
        let weight: Double = 1 - abs(Double(i) - center) / (center + 1) * 0.6
        let phase: Double = t * (7 + Double(i) * 1.7) + Double(i) * 1.3
        let wobble: Double = 0.55 + 0.45 * (sin(phase) + 1) / 2
        let l = Double(max(level, 0.04))
        let h: Double = Double(height) * weight * (0.18 + 0.82 * l * wobble)
        return max(barWidth, CGFloat(h))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: spacing) {
                ForEach(0..<count, id: \.self) { i in
                    Capsule().fill(tint).frame(width: barWidth, height: barHeight(i, t))
                }
            }
            .frame(height: height)
        }
    }
}

/// Three softly pulsing dots ("thinking").
struct ThinkingDots: View {
    var size: CGFloat = 5
    var color: Color = .white

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: size * 0.8) {
                ForEach(0..<3, id: \.self) { i in
                    let p = (sin(t * 5 - Double(i) * 0.9) + 1) / 2
                    Circle().fill(color.opacity(0.35 + 0.65 * p))
                        .frame(width: size, height: size)
                        .offset(y: -CGFloat(p) * size * 0.5)
                }
            }
        }
    }
}

struct KeyCap: View {
    let text: String
    var dark = false
    init(_ text: String, dark: Bool = false) { self.text = text; self.dark = dark }

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(dark ? Color.white.opacity(0.75) : Color.primary.opacity(0.8))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(dark ? Color.white.opacity(0.10) : Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(dark ? Color.white.opacity(0.14) : Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

/// Small rounded-square icon like in System Settings.
struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(LinearGradient(colors: [color.opacity(0.85), color], startPoint: .top, endPoint: .bottom)))
    }
}

/// The app's mark: a waveform in a dark squircle with the iridescent glow.
struct AppMark: View {
    var size: CGFloat = 28
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.20), Color(white: 0.04)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(DS.glowGradient(rotation: 20), lineWidth: max(1, size * 0.04))
                .opacity(0.9)
            HStack(spacing: size * 0.06) {
                ForEach([0.35, 0.7, 1.0, 0.7, 0.35], id: \.self) { h in
                    Capsule().fill(Color.white).frame(width: size * 0.08, height: size * 0.5 * h)
                }
            }
        }
        .frame(width: size, height: size)
    }
}
