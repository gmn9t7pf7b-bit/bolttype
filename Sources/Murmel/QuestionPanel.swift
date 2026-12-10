import AppKit
import Combine
import SwiftUI

/// Floating card next to the orb that shows Claude's question. Non-activating, so the terminal keeps focus.
final class KeyPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
    }

    override var canBecomeKey: Bool { true }
}

struct MiniOrb: View {
    var level: Float
    var phase: DictationController.Phase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40, paused: !(phase == .recording || phase == .transcribing))) { tl in
            Canvas { ctx, size in
                OrbRenderer.draw(&ctx, size: size, diameter: 26, t: tl.date.timeIntervalSinceReferenceDate,
                                 level: CGFloat(level), phase: phase, idleOpacity: 1)
            }
        }
        .frame(width: 44, height: 44)
        .frame(width: 30, height: 30)
    }
}

struct QuestionCard: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        if let s = controller.session {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    MiniOrb(level: controller.level, phase: controller.phase)
                        .frame(width: 30, height: 30)
                    Text("CLAUDE FRAGT")
                        .font(.system(size: 10.5, weight: .bold))
                        .kerning(0.8)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if s.questions.count > 1 {
                        Text("\(s.index + 1) / \(s.questions.count)")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                    }
                }
                Text(s.current)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(14)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)

                statusRow(s)

                if let hint = s.hint {
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                TextField("Oder hier tippen …", text: Binding(
                    get: { controller.session?.typed ?? "" },
                    set: { controller.session?.typed = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
                    .onSubmit { controller.submitQuestion() }

                HStack {
                    Button { controller.skipQuestion() } label: {
                        HStack(spacing: 5) {
                            Text("Überspringen")
                            KeyCap("esc")
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    Spacer()
                    Button { controller.submitQuestion() } label: {
                        HStack(spacing: 6) {
                            Text(primaryTitle(s))
                            Image(systemName: "return")
                        }
                        .padding(.horizontal, 4)
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(OrbPalette.violet)
                    .disabled(s.status == .transcribing)
                }
                .font(.system(size: 12.5, weight: .medium))
            }
            .padding(18)
            .frame(width: 400)
        }
    }

    private func primaryTitle(_ s: DictationController.QuestionSession) -> String {
        if !s.typed.trimmingCharacters(in: .whitespaces).isEmpty { return "Senden" }
        switch s.status {
        case .listening: return "Fertig"
        case .transcribing: return "Erkenne …"
        case .paused: return "Nochmal aufnehmen"
        }
    }

    @ViewBuilder
    private func statusRow(_ s: DictationController.QuestionSession) -> some View {
        HStack(spacing: 8) {
            switch s.status {
            case .listening:
                LevelBars(level: controller.level)
                Text("Ich höre zu – Enter, wenn du fertig bist")
            case .transcribing:
                ProgressView().controlSize(.small)
                Text("Wird erkannt …")
            case .paused:
                Image(systemName: "pause.circle")
                Text("Pausiert")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }
}

struct KeyCap: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.5)))
    }
}

struct LevelBars: View {
    var level: Float
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    let wob = (sin(t * 9 + Double(i) * 1.3) + 1) / 2
                    let h = 3 + CGFloat(level) * 12 * CGFloat(0.4 + 0.6 * wob)
                    Capsule().fill(OrbPalette.violet).frame(width: 3, height: h)
                }
            }
            .frame(height: 16)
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
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]
        effect.addSubview(host)
        panel.contentView = effect

        controller.$session
            .map { $0 }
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
        } else {
            frame = NSRect(origin: position(for: size), size: size)
        }
        panel.setFrame(frame, display: true)
        host.frame = NSRect(origin: .zero, size: size)
        if !wasVisible {
            panel.orderFrontRegardless()
            panel.makeKey()
        }
    }

    private func position(for size: NSSize) -> NSPoint {
        let center = orb?.center ?? CGPoint(x: NSScreen.main?.frame.midX ?? 600, y: NSScreen.main?.frame.midY ?? 400)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        let r: CGFloat = 40
        var x = center.x > v.midX ? center.x - r - 12 - size.width : center.x + r + 12
        var y = center.y - size.height / 2
        x = min(max(x, v.minX + 12), v.maxX - size.width - 12)
        y = min(max(y, v.minY + 12), v.maxY - size.height - 12)
        return NSPoint(x: x, y: y)
    }
}
