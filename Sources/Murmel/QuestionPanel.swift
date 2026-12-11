import AppKit
import Combine
import SwiftUI

/// Floating card next to the indicator that shows Claude's question. Non-activating, so the terminal keeps focus.
final class KeyPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // .statusBar (like the orb), not .floating: apps such as Claude use floating windows too and covered the card.
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
}

struct QuestionCard: View {
    @ObservedObject var controller: DictationController
    static let width: CGFloat = 440
    static let corner: CGFloat = 26

    var body: some View {
        if let s = controller.session {
            VStack(alignment: .leading, spacing: 14) {
                header(s)

                Text(s.current)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineSpacing(2)
                    .lineLimit(14)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)

                inputRow(s)

                if !controller.liveText.isEmpty, s.typed.isEmpty {
                    Text(controller.liveText)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let hint = s.hint {
                    Label(hint, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DS.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 14) {
                    HStack(spacing: 5) { KeyCap("↩", dark: true); Text("Senden") }
                    HStack(spacing: 5) { KeyCap("esc", dark: true); Text("Überspringen") }
                    Spacer()
                    Button("Überspringen") { controller.skipQuestion() }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.55))
                        .font(.system(size: 12, weight: .medium))
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 16)
            .frame(width: Self.width)
            .background(Glass(material: .hudWindow))
            .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
            .overlay(border(s))
            .environment(\.colorScheme, .dark)
        }
    }

    private func header(_ s: DictationController.QuestionSession) -> some View {
        HStack(spacing: 9) {
            AppMark(size: 22)
            Text("Claude fragt")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
            Spacer()
            if s.questions.count > 1 {
                Text("\(s.index + 1) von \(s.questions.count)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
            }
        }
    }

    private func inputRow(_ s: DictationController.QuestionSession) -> some View {
        HStack(spacing: 10) {
            Group {
                switch s.status {
                case .listening:
                    WaveformBars(level: controller.level, count: 5, height: 16, barWidth: 3, spacing: 2.5,
                                 tint: AnyShapeStyle(DS.accent))
                case .transcribing:
                    ThinkingDots(size: 5, color: .white)
                case .paused:
                    Image(systemName: "mic.slash.fill").foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(width: 26)

            TextField("", text: Binding(
                get: { controller.session?.typed ?? "" },
                set: { controller.session?.typed = $0 }),
                prompt: Text(placeholder(s)).foregroundColor(.white.opacity(0.42)))
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.white)
                .onSubmit { controller.submitQuestion() }

            Button { controller.submitQuestion() } label: {
                Image(systemName: s.status == .paused && s.typed.isEmpty ? "mic.fill" : "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(DS.accent))
                    .opacity(s.status == .transcribing ? 0.4 : 1)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .disabled(s.status == .transcribing)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6))
    }

    private func placeholder(_ s: DictationController.QuestionSession) -> String {
        switch s.status {
        case .listening: return "Ich höre zu … oder tippe hier"
        case .transcribing: return "Wird erkannt …"
        case .paused: return "Pausiert – ↩ für neue Aufnahme"
        }
    }

    @ViewBuilder
    private func border(_ s: DictationController.QuestionSession) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.corner, style: .continuous)
        if s.status == .listening {
            TimelineView(.animation(minimumInterval: 1.0 / 40)) { tl in
                shape.strokeBorder(DS.glowGradient(rotation: tl.date.timeIntervalSinceReferenceDate * 70), lineWidth: 1.5)
                    .opacity(0.55 + Double(controller.level) * 0.45)
            }
        } else {
            shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
        }
    }
}

@MainActor
final class QuestionPanelController {
    private let panel = KeyPanel()
    private let host: NSHostingView<QuestionCard>
    private let controller: DictationController
    private weak var orb: OrbController?
    private var bag = Set<AnyCancellable>()

    init(controller: DictationController, orb: OrbController) {
        self.controller = controller
        self.orb = orb
        host = NSHostingView(rootView: QuestionCard(controller: controller))
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        controller.$session
            .sink { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
            }
            .store(in: &bag)
    }

    private func update() {
        guard controller.session != nil else {
            panel.orderOut(nil)
            return
        }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        let wasVisible = panel.isVisible
        var frame = panel.frame
        if wasVisible {
            frame.origin.y += frame.height - size.height
            frame.size = size
            frame = keepOnScreen(frame)
        } else {
            frame = NSRect(origin: position(for: size), size: size)
        }
        panel.setFrame(frame, display: true)
        if !wasVisible {
            panel.orderFrontRegardless()
            panel.makeKey()
        }
    }

    /// The card grows with live text – never let it slide off the screen it is on.
    private func keepOnScreen(_ f: NSRect) -> NSRect {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(f) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        var r = f
        r.origin.x = min(max(r.origin.x, v.minX + 12), v.maxX - r.width - 12)
        r.origin.y = min(max(r.origin.y, v.minY + 12), v.maxY - r.height - 12)
        return r
    }

    private func position(for size: NSSize) -> NSPoint {
        let center = orb?.center ?? CGPoint(x: NSScreen.main?.frame.midX ?? 600, y: NSScreen.main?.frame.midY ?? 400)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        let r: CGFloat = 34
        var x = center.x > v.midX ? center.x - r - 14 - size.width : center.x + r + 14
        var y = center.y - size.height / 2
        x = min(max(x, v.minX + 12), v.maxX - size.width - 12)
        y = min(max(y, v.minY + 12), v.maxY - size.height - 12)
        return NSPoint(x: x, y: y)
    }
}
