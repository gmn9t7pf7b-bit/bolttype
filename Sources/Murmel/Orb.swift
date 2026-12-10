import AppKit
import Combine
import SwiftUI

// MARK: - Drawing

enum OrbPalette {
    static let violet = Color(red: 0.49, green: 0.36, blue: 1.0)
    static let pink = Color(red: 1.0, green: 0.38, blue: 0.68)
    static let cyan = Color(red: 0.26, green: 0.80, blue: 1.0)
    static let idle = [Color(red: 0.58, green: 0.52, blue: 1.0), Color(red: 0.33, green: 0.22, blue: 0.86), Color(red: 0.11, green: 0.07, blue: 0.33)]
    static let live = [Color(red: 0.40, green: 0.32, blue: 0.98), Color(red: 0.18, green: 0.11, blue: 0.52), Color(red: 0.07, green: 0.04, blue: 0.20)]
    static let green = [Color(red: 0.50, green: 0.96, blue: 0.66), Color(red: 0.12, green: 0.64, blue: 0.40), Color(red: 0.03, green: 0.26, blue: 0.16)]
    static let blue = [Color(red: 0.55, green: 0.82, blue: 1.0), Color(red: 0.16, green: 0.46, blue: 0.92), Color(red: 0.05, green: 0.16, blue: 0.40)]
    static let orange = [Color(red: 1.0, green: 0.78, blue: 0.45), Color(red: 0.92, green: 0.46, blue: 0.14), Color(red: 0.40, green: 0.15, blue: 0.03)]
}

enum OrbRenderer {
    static func draw(_ ctx: inout GraphicsContext, size: CGSize, diameter: CGFloat, t: Double, level: CGFloat,
                     phase: DictationController.Phase, idleOpacity: Double) {
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let r = diameter / 2
        switch phase {
        case .idle:
            sphere(&ctx, c: c, r: r, colors: OrbPalette.idle, alpha: idleOpacity)
        case .recording:
            recording(&ctx, c: c, r: r, t: t, level: level)
        case .transcribing:
            sphere(&ctx, c: c, r: r, colors: OrbPalette.live, alpha: 1)
            let track = Path(ellipseIn: circle(c, r * 1.22))
            ctx.stroke(track, with: .color(.white.opacity(0.12)), lineWidth: 2.5)
            var arc = Path()
            let start = t * 5.0
            arc.addArc(center: c, radius: r * 1.22, startAngle: .radians(start), endAngle: .radians(start + 1.4), clockwise: false)
            ctx.stroke(arc, with: .linearGradient(Gradient(colors: [OrbPalette.cyan, OrbPalette.pink]),
                                                  startPoint: CGPoint(x: c.x - r, y: c.y), endPoint: CGPoint(x: c.x + r, y: c.y)),
                       style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        case .inserted:
            sphere(&ctx, c: c, r: r, colors: OrbPalette.green, alpha: 1)
        case .clipboard:
            sphere(&ctx, c: c, r: r, colors: OrbPalette.blue, alpha: 1)
        case .error:
            sphere(&ctx, c: c, r: r, colors: OrbPalette.orange, alpha: 1)
        }
    }

    static func circle(_ c: CGPoint, _ r: CGFloat) -> CGRect {
        CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
    }

    static func sphere(_ ctx: inout GraphicsContext, c: CGPoint, r: CGFloat, colors: [Color], alpha: Double) {
        var g = ctx
        g.opacity = alpha
        let rect = circle(c, r)
        g.drawLayer { l in
            l.addFilter(.shadow(color: .black.opacity(0.35), radius: r * 0.28, x: 0, y: r * 0.12))
            l.fill(Path(ellipseIn: rect), with: .radialGradient(
                Gradient(colors: colors), center: CGPoint(x: c.x - r * 0.3, y: c.y - r * 0.38),
                startRadius: 0, endRadius: r * 1.55))
        }
        g.stroke(Path(ellipseIn: rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.22)), lineWidth: 1)
        highlight(&g, c: c, r: r)
    }

    static func highlight(_ g: inout GraphicsContext, c: CGPoint, r: CGFloat) {
        let hl = CGRect(x: c.x - r * 0.52, y: c.y - r * 0.80, width: r * 1.04, height: r * 0.62)
        g.fill(Path(ellipseIn: hl), with: .linearGradient(
            Gradient(colors: [.white.opacity(0.5), .white.opacity(0)]),
            startPoint: CGPoint(x: hl.midX, y: hl.minY), endPoint: CGPoint(x: hl.midX, y: hl.maxY)))
    }

    static func recording(_ ctx: inout GraphicsContext, c: CGPoint, r: CGFloat, t: Double, level L: CGFloat) {
        // Soft glow that breathes with the voice.
        let gr = r * (1.3 + L * 0.75)
        ctx.fill(Path(ellipseIn: circle(c, gr)), with: .radialGradient(
            Gradient(colors: [OrbPalette.pink.opacity(0.55 * Double(0.35 + L)), OrbPalette.violet.opacity(0)]),
            center: c, startRadius: r * 0.6, endRadius: gr))
        // Ripples.
        for i in 0..<2 {
            let p = (t * 0.7 + Double(i) * 0.5).truncatingRemainder(dividingBy: 1)
            let rr = r * (1.02 + CGFloat(p) * (0.35 + L * 0.65))
            ctx.stroke(Path(ellipseIn: circle(c, rr)),
                       with: .color(OrbPalette.violet.opacity((1 - p) * 0.55 * Double(0.25 + L))), lineWidth: 1.4)
        }
        sphere(&ctx, c: c, r: r * (1 + L * 0.06), colors: OrbPalette.live, alpha: 1)
        // Liquid colour blobs.
        var b = ctx
        b.blendMode = .plusLighter
        let colors = [OrbPalette.violet, OrbPalette.pink, OrbPalette.cyan]
        let amp = 0.04 + 0.17 * L
        for k in 0..<3 {
            let kd = Double(k)
            var path = Path()
            let steps = 72
            for j in 0...steps {
                let a = Double(j) / Double(steps) * 2 * .pi
                let w = sin(a * (2 + kd) + t * (1.4 + 0.6 * kd) + kd * 2.1) * 0.6
                    + sin(a * (3 + kd) - t * (0.9 + 0.5 * kd)) * 0.4
                let rad = r * (0.66 + 0.1 * L + amp * CGFloat(w))
                let pt = CGPoint(x: c.x + CGFloat(cos(a)) * rad, y: c.y + CGFloat(sin(a)) * rad)
                if j == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            path.closeSubpath()
            b.fill(path, with: .radialGradient(Gradient(colors: [colors[k].opacity(0.5), colors[k].opacity(0.04)]),
                                               center: c, startRadius: 0, endRadius: r * 1.05))
        }
        var h = ctx
        highlight(&h, c: c, r: r)
    }
}

// MARK: - SwiftUI view

struct OrbView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: AppSettings

    var body: some View {
        let d = CGFloat(settings.orbSize)
        let phase = controller.phase
        let animating = phase == .recording || phase == .transcribing
        ZStack {
            TimelineView(.animation(minimumInterval: 1.0 / 40, paused: !animating)) { tl in
                Canvas { ctx, size in
                    OrbRenderer.draw(&ctx, size: size, diameter: d,
                                     t: tl.date.timeIntervalSinceReferenceDate,
                                     level: CGFloat(controller.level), phase: phase,
                                     idleOpacity: settings.idleOpacity)
                }
            }
            icon(for: phase)
                .font(.system(size: d * 0.36, weight: .bold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                .transition(.scale.combined(with: .opacity))
                .id(iconID(phase))
            VStack {
                Spacer()
                if let toast = toastText(phase) {
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.black.opacity(0.72)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.12)))
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 4)
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: phase)
    }

    @ViewBuilder
    private func icon(for phase: DictationController.Phase) -> some View {
        switch phase {
        case .idle: Image(systemName: "mic.fill").opacity(0.85 * settings.idleOpacity)
        case .inserted: Image(systemName: "checkmark")
        case .clipboard: Image(systemName: "doc.on.clipboard")
        case .error: Image(systemName: "exclamationmark")
        case .recording, .transcribing: EmptyView()
        }
    }

    private func iconID(_ phase: DictationController.Phase) -> String {
        switch phase {
        case .idle: return "idle"
        case .inserted: return "ok"
        case .clipboard: return "clip"
        case .error: return "err"
        default: return "none"
        }
    }

    private func toastText(_ phase: DictationController.Phase) -> String? {
        switch phase {
        case .clipboard: return "In der Zwischenablage – ⌘V"
        case let .error(msg): return msg
        default: return nil
        }
    }
}

// MARK: - Window

final class OrbPanel: NSPanel {
    init(side: CGFloat) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: side, height: side),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Only the orb itself catches the mouse; the rest of the (transparent) window lets clicks through.
final class OrbContainerView: NSView {
    var orbRadius: CGFloat = 22
    var onClick: (() -> Void)?
    var onMoved: (() -> Void)?
    var onScroll: ((CGFloat) -> Void)?
    var menuProvider: (() -> NSMenu)?

    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var dragging = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        let dx = p.x - bounds.midX, dy = p.y - bounds.midY
        return (dx * dx + dy * dy) <= pow(orbRadius + 6, 2) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window?.frame.origin ?? .zero
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        let m = NSEvent.mouseLocation
        let dx = m.x - dragStartMouse.x, dy = m.y - dragStartMouse.y
        if !dragging, hypot(dx, dy) < 3 { return }
        dragging = true
        window?.setFrameOrigin(NSPoint(x: dragStartOrigin.x + dx, y: dragStartOrigin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        if dragging { onMoved?() } else { onClick?() }
        dragging = false
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menuProvider?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.25 : 2))
    }
}

final class MenuAction: NSObject {
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func fire() { handler() }
}

@MainActor
final class OrbController {
    let panel: OrbPanel
    private let container = OrbContainerView(frame: .zero)
    private let controller: DictationController
    private let settings: AppSettings
    private var bag = Set<AnyCancellable>()
    private var actions: [MenuAction] = []

    var onOpenSettings: (() -> Void)?

    init(controller: DictationController, settings: AppSettings) {
        self.controller = controller
        self.settings = settings
        panel = OrbPanel(side: 180)
        let host = NSHostingView(rootView: OrbView(controller: controller, settings: settings))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container

        container.onClick = { [weak self] in self?.controller.toggle() }
        container.onMoved = { [weak self] in self?.savePosition() }
        container.onScroll = { [weak self] dy in
            guard let self else { return }
            self.settings.orbSize = min(max(self.settings.orbSize + Double(dy), 28), 96)
        }
        container.menuProvider = { [weak self] in self?.makeMenu() ?? NSMenu() }

        layout(center: settings.orbCenter)

        settings.$orbSize.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.layout(center: self?.center) } }
        }.store(in: &bag)
        controller.$phase.sink { [weak self] p in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateVisibility(p) } }
        }.store(in: &bag)
        settings.$orbVisibility.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateVisibility(self?.controller.phase ?? .idle) } }
        }.store(in: &bag)
    }

    var center: CGPoint { CGPoint(x: panel.frame.midX, y: panel.frame.midY) }

    private func side() -> CGFloat { max(CGFloat(settings.orbSize) * 2.6, 190) }

    func layout(center: CGPoint?) {
        let s = side()
        let c = clamp(center ?? defaultCenter())
        panel.setFrame(NSRect(x: c.x - s / 2, y: c.y - s / 2, width: s, height: s), display: true)
        container.orbRadius = CGFloat(settings.orbSize) / 2
    }

    private func defaultCenter() -> CGPoint {
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        return CGPoint(x: v.maxX - 80, y: v.minY + 110)
    }

    private func clamp(_ c: CGPoint) -> CGPoint {
        if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: 10, dy: 10).contains(c) }) { return c }
        return defaultCenter()
    }

    private func savePosition() {
        settings.orbCenter = center
    }

    func resetPosition() {
        settings.orbCenter = nil
        layout(center: nil)
    }

    func show() {
        panel.orderFrontRegardless()
    }

    private func updateVisibility(_ p: DictationController.Phase) {
        let visible = settings.orbVisibility == .always || p != .idle || controller.session != nil
        if visible { if !panel.isVisible { panel.orderFrontRegardless() } } else { panel.orderOut(nil) }
    }

    private func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(action)
        actions.append(a)
        let it = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: "")
        it.target = a
        return it
    }

    private func makeMenu() -> NSMenu {
        actions.removeAll()
        let m = NSMenu()
        m.addItem(item(controller.isBusy ? "Diktat beenden" : "Diktat starten") { [weak self] in self?.controller.toggle() })
        m.addItem(.separator())
        let sizes: [(String, Double)] = [("Klein", 32), ("Mittel", 44), ("Groß", 64)]
        for (name, v) in sizes {
            let it = item("Größe: \(name)") { [weak self] in self?.settings.orbSize = v }
            it.state = abs(settings.orbSize - v) < 1 ? .on : .off
            m.addItem(it)
        }
        let vis = item("Nur beim Diktieren zeigen") { [weak self] in
            guard let self else { return }
            self.settings.orbVisibility = self.settings.orbVisibility == .always ? .active : .always
        }
        vis.state = settings.orbVisibility == .active ? .on : .off
        m.addItem(vis)
        m.addItem(item("Position zurücksetzen") { [weak self] in self?.resetPosition() })
        m.addItem(.separator())
        m.addItem(item("Einstellungen …") { [weak self] in self?.onOpenSettings?() })
        m.addItem(item("Murmel beenden") { NSApp.terminate(nil) })
        return m
    }
}
