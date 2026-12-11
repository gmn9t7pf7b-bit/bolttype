import AppKit
import Combine
import SwiftUI

// MARK: - Indicator view

/// Which way the message pill grows: near a screen edge it grows towards the middle of the screen,
/// so error texts never run off the display (the orb itself stays where it is).
enum PillAnchor { case center, growLeft, growRight }

final class OrbLayout: ObservableObject {
    @Published var anchor: PillAnchor = .center
    /// Window width – wide enough that a 330 pt pill fits on one side of the orb.
    static let windowWidth: CGFloat = 700
}

/// Small dark-glass indicator. Round while idle/listening; grows into a pill for short messages.
struct IndicatorView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var settings: AppSettings
    @ObservedObject var layout: OrbLayout = OrbLayout()

    var body: some View {
        let d = CGFloat(settings.orbSize)
        let phase = controller.phase
        let level = CGFloat(controller.level)
        let recording = phase == .recording

        ZStack {
            if recording {
                // Iridescent halo that breathes with the voice.
                TimelineView(.animation(minimumInterval: 1.0 / 40)) { tl in
                    let rot = tl.date.timeIntervalSinceReferenceDate * 90
                    Circle()
                        .fill(DS.glowGradient(rotation: rot))
                        .frame(width: d * (1.15 + level * 0.45), height: d * (1.15 + level * 0.45))
                        .blur(radius: d * 0.22)
                        .opacity(0.35 + Double(level) * 0.55)
                }
                .transition(.opacity)
            }

            anchored(content(phase, d: d)
                .padding(.horizontal, isPill(phase) ? d * 0.34 : 0)
                .frame(minWidth: d, minHeight: d, maxHeight: d)
                .background(Glass().clipShape(Capsule(style: .continuous)))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6)
                )
                .overlay {
                    if recording {
                        TimelineView(.animation(minimumInterval: 1.0 / 40)) { tl in
                            Capsule(style: .continuous)
                                .strokeBorder(DS.glowGradient(rotation: tl.date.timeIntervalSinceReferenceDate * 120),
                                              lineWidth: 1.6)
                                .opacity(0.55 + Double(level) * 0.45)
                        }
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4), d: d)
        }
        .opacity(phase == .idle ? settings.idleOpacity : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.spring(response: 0.42, dampingFraction: 0.8), value: phase)
    }

    /// Pins the pill's edge to the orb's edge when growing to one side (Kugel bleibt an ihrem Platz).
    @ViewBuilder
    private func anchored<V: View>(_ v: V, d: CGFloat) -> some View {
        switch layout.anchor {
        case .center:
            v
        case .growLeft:
            GeometryReader { g in
                HStack(spacing: 0) { Spacer(minLength: 0); v }
                    .frame(width: g.size.width / 2 + d / 2, height: g.size.height)
            }
        case .growRight:
            GeometryReader { g in
                HStack(spacing: 0) { v; Spacer(minLength: 0) }
                    .frame(width: g.size.width / 2 + d / 2, height: g.size.height)
                    .offset(x: g.size.width / 2 - d / 2)
            }
        }
    }

    private func isPill(_ p: DictationController.Phase) -> Bool {
        switch p {
        case .clipboard, .error: return true
        default: return false
        }
    }

    @ViewBuilder
    private func content(_ phase: DictationController.Phase, d: CGFloat) -> some View {
        switch phase {
        case .idle:
            Image(systemName: "mic.fill")
                .font(.system(size: d * 0.36, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        case .recording:
            WaveformBars(level: controller.level, count: 5, height: d * 0.46,
                         barWidth: max(2, d * 0.07), spacing: max(1.5, d * 0.05))
                .transition(.scale(scale: 0.6).combined(with: .opacity))
        case .transcribing:
            ThinkingDots(size: max(3.5, d * 0.11))
                .transition(.opacity)
        case .inserted:
            Image(systemName: "checkmark")
                .font(.system(size: d * 0.36, weight: .bold))
                .foregroundStyle(DS.success)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        case .clipboard:
            HStack(spacing: 7) {
                Image(systemName: "doc.on.clipboard.fill").foregroundStyle(.white.opacity(0.9))
                Text("Kopiert").foregroundStyle(.white)
                KeyCap("⌘V", dark: true)
            }
            .font(.system(size: 12.5, weight: .semibold))
            .fixedSize()
            .transition(.opacity)
        case let .error(msg):
            HStack(spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.warning)
                Text(msg).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 12.5, weight: .medium))
            .frame(maxWidth: 300)
            .fixedSize(horizontal: true, vertical: false)
            .transition(.opacity)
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
    var hitWidth: CGFloat = 44
    var anchor: PillAnchor = .center
    var onClick: (() -> Void)?
    var onMoved: (() -> Void)?
    var onScroll: ((CGFloat) -> Void)?
    var menuProvider: (() -> NSMenu)?

    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var dragging = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        let left: CGFloat
        switch anchor {
        case .center: left = bounds.midX - hitWidth / 2
        case .growLeft: left = bounds.midX + orbRadius - hitWidth
        case .growRight: left = bounds.midX - orbRadius
        }
        let r = NSRect(x: left - 4, y: bounds.midY - orbRadius - 4, width: hitWidth + 8, height: orbRadius * 2 + 8)
        return r.contains(p) ? self : nil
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
    private let orbLayout = OrbLayout()
    private var bag = Set<AnyCancellable>()
    private var actions: [MenuAction] = []

    var onOpenSettings: (() -> Void)?

    init(controller: DictationController, settings: AppSettings) {
        self.controller = controller
        self.settings = settings
        panel = OrbPanel(side: 360)
        let host = NSHostingView(rootView: IndicatorView(controller: controller, settings: settings, layout: orbLayout))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container

        container.onClick = { [weak self] in self?.controller.toggle() }
        container.onMoved = { [weak self] in self?.savePosition() }
        container.onScroll = { [weak self] dy in
            guard let self else { return }
            self.settings.orbSize = min(max(self.settings.orbSize + Double(dy), 26), 72)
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

    func layout(center: CGPoint?) {
        let d = CGFloat(settings.orbSize)
        let w = OrbLayout.windowWidth, h = d * 2.4
        let c = clamp(center ?? defaultCenter())
        panel.setFrame(NSRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h), display: true)
        container.orbRadius = d / 2
        updateAnchor()
        updateHit(controller.phase)
    }

    /// Room to the screen edges decides which way messages grow (widest pill ≈ 330 pt).
    private func updateAnchor() {
        let c = center
        let screen = NSScreen.screens.first(where: { $0.frame.contains(c) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let v = screen.visibleFrame
        let half: CGFloat = 175
        let a: PillAnchor
        if v.maxX - c.x < half { a = .growLeft } else if c.x - v.minX < half { a = .growRight } else { a = .center }
        if orbLayout.anchor != a { orbLayout.anchor = a }
        container.anchor = a
    }

    private func updateHit(_ p: DictationController.Phase) {
        let d = CGFloat(settings.orbSize)
        switch p {
        case .clipboard: container.hitWidth = 150
        case .error: container.hitWidth = 330
        default: container.hitWidth = d
        }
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
        updateAnchor()
    }

    func resetPosition() {
        settings.orbCenter = nil
        layout(center: nil)
    }

    func show() {
        panel.orderFrontRegardless()
    }

    private func updateVisibility(_ p: DictationController.Phase) {
        updateHit(p)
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
        let sizes: [(String, Double)] = [("Klein", 30), ("Mittel", 40), ("Groß", 56)]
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
        m.addItem(item("\(Brand.name) beenden") { NSApp.terminate(nil) })
        return m
    }
}
