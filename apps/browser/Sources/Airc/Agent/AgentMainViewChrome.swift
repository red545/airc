// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import SwiftUI

/// What the main view shows over a page the Airc Agent works in (agentmainview, docs/design/agent-ux.md §5): a soft glow
/// in the Space's accent colour around the page, a slim bar at the bottom ("Airc Agent is using this tab · Take over ·
/// Stop"; agentpolish: at the top it covered the site's own header, its nav, search and cookie bars), a pulse where the agent clicks, and, while it drives, a shield that keeps the person's clicks and typing off
/// the page ("Take over to use this page"). It lies over the page inside the card, so nothing moves when it appears.
final class AgentMainChromeView: NSView {
    enum Mode: Equatable {
        case off
        case ready
        /// The agent drives the page. `waiting`: it waits for the person's OK in the pane.
        case working(waiting: Bool)
        /// The person took the tab over; Hand back gives it to the agent again.
        case takenOver
    }

    final class BarModel: ObservableObject {
        @Published var mode: Mode = .off
        @Published var hint: String?
        @Published var name = "Airc Agent"
        @Published var compact = false
        /// The buttons' frames in the bar's own space (top left), for the clicks AgentMainChromeView dispatches itself.
        var hitRects: [String: CGRect] = [:]
        @Published var pressed: String?
        /// The capsule's size (its buttons' frames in `hitRects` are in its own space).
        var capsule: CGSize = .zero
        var onRelease: () -> Void = {}
        var onTakeOver: () -> Void = {}
        var onStop: () -> Void = {}
        var onHandBack: () -> Void = {}
    }

    let bar = BarModel()
    /// The person scrolled the page while the agent drives it (allowed: the agent looks again before its next click).
    var onPersonScroll: (() -> Void)?
    /// The page's view, for scrolls the shield passes on.
    weak var page: NSView?
    private(set) var mode: Mode = .off
    private(set) var acting = false
    /// Checks: how many of the person's clicks and keys the shield kept off the page, and pulses drawn.
    private(set) var blockedClicks = 0
    private(set) var blockedKeys = 0
    private(set) var pulses = 0
    private(set) var lastPulse: CGPoint?

    private let glow = CALayer()
    private let glowRing = CAShapeLayer()
    private let edgeLine = CAShapeLayer()
    private let pulseLayer = CALayer()
    /// aidemo4: over a task's tab before its first page: the card's own fill with "Starting…" (no white page).
    private let cover = CALayer()
    private let coverText = CATextLayer()
    private(set) var starting = false
    private var barHost: AircFirstClickHostingView<AnyView>!
    private var hintWork: DispatchWorkItem?
    private var accent: NSColor = .controlAccentColor
    var cornerRadius: CGFloat = 6 { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        // The glow: a ring just outside the page whose shadow falls inward (an inner glow that never covers the middle).
        glowRing.fillRule = .evenOdd
        glowRing.shadowOffset = .zero
        glowRing.shadowOpacity = 1
        glowRing.shadowRadius = 16
        glow.addSublayer(glowRing)
        edgeLine.fillColor = nil
        edgeLine.lineWidth = 1.5
        glow.addSublayer(edgeLine)
        glow.opacity = 0
        cover.isHidden = true
        coverText.string = "Starting…"
        coverText.alignmentMode = .center
        coverText.fontSize = 13
        coverText.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        cover.addSublayer(coverText)
        layer?.addSublayer(cover)
        layer?.addSublayer(glow)
        layer?.addSublayer(pulseLayer)
        let root = AnyView(AgentMainBar(model: bar))
        barHost = AircFirstClickHostingView(rootView: root)
        // Near the window's title bar: no safe-area inset (it moved the buttons away from where they're drawn), as Watch.
        barHost.safeAreaRegions = []
        barHost.isHidden = true
        addSubview(barHost)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var palette: Palette?

    func setTheme(_ palette: Palette) {
        guard palette != self.palette else { return }
        self.palette = palette
        accent = palette.resolved.accent.nsColor
        barHost.rootView = AnyView(AgentMainBar(model: bar).aircTheme(palette.resolved).testAnchorRoot())
        barHost.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The card's own fill with a faint wash of the Space's accent (with the glow, the tab reads as the agent's,
        // starting): never the blank page's white, also in light themes, whose card fill is near-white.
        let t = palette.resolved
        cover.backgroundColor = t.accent.alpha(t.isDark ? 0.10 : 0.09).over(t.surface).cgColor
        coverText.foregroundColor = palette.resolved.surfaceTextTertiary.nsColor.cgColor
        coverText.contentsScale = window?.backingScaleFactor ?? 2
        glowRing.fillColor = accent.cgColor
        glowRing.shadowColor = accent.cgColor
        edgeLine.strokeColor = accent.withAlphaComponent(palette.isDark ? 0.75 : 0.6).cgColor
        CATransaction.commit()
    }

    func set(_ m: Mode, animated: Bool = true) {
        guard m != mode else { return }
        let was = mode
        mode = m
        // The pill's buttons replace the bar's (and back): the new ones report their frames once drawn. Other mode
        // changes keep the same buttons, whose frames are reported only when they move, so those keep theirs.
        if (was == .takenOver) != (m == .takenOver) || (was == .ready) != (m == .ready) { bar.hitRects = [:] }
        bar.mode = m
        isHidden = m == .off
        barHost.isHidden = m == .off
        if m == .off { bar.hint = nil; setActing(false) }
        let target: Float
        switch m {
        case .off, .ready: target = 0
        case .working: target = acting ? 1 : 0.7
        case .takenOver: target = 0
        }
        fade(glow, to: target, animated: animated && was != .off)
        if case .working = m {} else { glow.removeAnimation(forKey: "breathe") }
        needsLayout = true
        // The bar's SwiftUI content changes width with the mode (the compact pill after Take over) on its next update.
        DispatchQueue.main.async { [weak self] in self?.needsLayout = true }
        reclaimKeys()
    }

    /// Before the task's first page: the cover on (the card's fill and "Starting…"); off once the page has loaded.
    func setStarting(_ on: Bool) {
        guard on != starting else { return }
        starting = on
        CATransaction.begin()
        if on {
            // At once: the blank page is never seen.
            CATransaction.setDisableActions(true)
            cover.isHidden = false
            cover.opacity = 1
        } else {
            // The page's first pixels come in under a short fade.
            CATransaction.setAnimationDuration(0.15)
            CATransaction.setCompletionBlock { [weak self] in if self?.starting == false { self?.cover.isHidden = true } }
            cover.opacity = 0
        }
        CATransaction.commit()
    }

    /// The person's keys stop at the shield while the agent drives (a WebKit click by the agent can hand the page the
    /// keys: they come back here after each call).
    func reclaimKeys() {
        guard shields, let w = window else { return }
        if let r = w.firstResponder as? NSView, let page, r === page || r.isDescendant(of: page) { w.makeFirstResponder(self) }
    }

    /// While a tool call runs: the glow breathes; between calls it rests (calm, no animation while idle).
    func setActing(_ on: Bool) {
        guard on != acting else { return }
        acting = on
        guard case .working = mode else { glow.removeAnimation(forKey: "breathe"); return }
        if on, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.55
            a.toValue = 1
            a.duration = 0.9
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.add(a, forKey: "breathe")
            glow.opacity = 0.8
        } else {
            glow.removeAnimation(forKey: "breathe")
            fade(glow, to: 0.7, animated: true)
        }
    }

    private func fade(_ l: CALayer, to v: Float, animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.35 : 0)
        CATransaction.setDisableActions(!animated)
        l.opacity = v
        CATransaction.commit()
    }

    var shields: Bool { if case .working = mode { return true }; return false }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.cornerRadius = cornerRadius
        glow.frame = bounds
        pulseLayer.frame = bounds
        cover.frame = bounds
        coverText.frame = CGRect(x: 0, y: (bounds.height / 2 - 9).rounded(), width: bounds.width, height: 18)
        // CGPath's rounded rect traps when the corner is more than half the side (an empty frame before layout).
        guard bounds.width > 2 * cornerRadius + 2, bounds.height > 2 * cornerRadius + 2 else { CATransaction.commit(); return }
        let inner = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        let ring = CGMutablePath()
        ring.addRect(bounds.insetBy(dx: -60, dy: -60))
        ring.addPath(inner)
        glowRing.path = ring
        edgeLine.path = CGPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerWidth: max(0, cornerRadius - 0.75),
                               cornerHeight: max(0, cornerRadius - 0.75), transform: nil)
        CATransaction.commit()
        // A fixed height (room for the hint + bar), the bar pinned to its bottom: the bar never moves while the hint
        // comes and goes above it (a click on it must land where it was). agentpolish (agentuxreview #12): at the bottom
        // of the page, so the site's own header (nav, search, sign-in, cookie bars) stays visible and, after Take over,
        // usable; the page itself never moves or resizes.
        // With the pane open a narrow card may only fit the controls. Keep every button reachable.
        if bar.compact != (bounds.width < 520) { bar.compact = bounds.width < 520 }
        let size = barHost.fittingSize
        let w = min(bounds.width - 24, max(size.width, mode == .takenOver ? 120 : 200))
        barHost.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: max(0, bounds.height - Self.barBottomInset - Self.barHostHeight),
                               width: w, height: Self.barHostHeight)
    }

    /// The bar's room: the hint above it, the 34 pt bar at the bottom, `barBottomInset` above the card's bottom edge.
    static let barHostHeight: CGFloat = 66
    static let barBottomInset: CGFloat = 12
    static let barHeight: CGFloat = 34

    /// agentpolish (agentuxreview #12): the container for the agent's own toasts in a window (`ToastView.show(in:)`
    /// puts a toast `topInset` below its top): they come in at the bottom of the card, just above where the agent's bar
    /// sits, not over the site's header.
    /// Centred on the page itself (the card's frame also spans the Agent pane beside it).
    static func toastContainer(in c: WindowController) -> NSRect {
        let page = c.card.hostView.flatMap { v in v.window == nil ? nil : c.root.convert(v.bounds, from: v) } ?? c.card.frame
        let h = AircMetrics.Toast.topInset + AircMetrics.Toast.height + barBottomInset + barHeight + 10
        return NSRect(x: page.minX, y: page.maxY - h, width: page.width, height: h)
    }

    // MARK: The shield

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let sv = superview else { return nil }
        let p = convert(point, from: sv)
        // The bar's own strip: its clicks are dispatched here (barButton), the rest of the host's room goes to the page.
        if !barHost.isHidden, barStrip.contains(p) { return self }
        return shields && bounds.contains(p) ? self : nil
    }

    override var acceptsFirstResponder: Bool { shields || landed }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var barStrip: NSRect { NSRect(x: barHost.frame.minX, y: barHost.frame.maxY - Self.barHeight - 1, width: barHost.frame.width, height: Self.barHeight + 2) }

    /// The bar button under a point of this view (its key in BarModel.hitRects), if any.
    private func barButton(at p: NSPoint) -> String? {
        // The capsule: centred in the host, at its bottom.
        let cap = bar.capsule
        let local = CGPoint(x: p.x - barHost.frame.minX - (barHost.frame.width - cap.width) / 2, y: p.y - (barHost.frame.maxY - cap.height))
        return bar.hitRects.first { $0.value.insetBy(dx: -2, dy: -3).contains(local) }?.key
    }

    private func fire(_ key: String) {
        switch key {
        case "release": bar.onRelease()
        case "takeover": bar.onTakeOver()
        case "handback": bar.onHandBack()
        case "stop": bar.onStop()
        default: break
        }
    }

    override func mouseDown(with event: NSEvent) {
        landed = false
        let p = convert(event.locationInWindow, from: nil)
        #if AIRC_TESTING
        barTrace = "down \(Int(p.x)),\(Int(p.y)) strip \(barStrip.integral) host \(barHost.frame.integral) key \(barButton(at: p) ?? "none") rects \(bar.hitRects.mapValues { $0.integral }) mode \(mode)"
        #endif
        if !barHost.isHidden, barStrip.contains(p) {
            bar.pressed = barButton(at: p)
            return
        }
        guard shields else { return super.mouseDown(with: event) }
        blockedClicks += 1
        window?.makeFirstResponder(self)
        showHint()
    }
    override func rightMouseDown(with event: NSEvent) { if shields { blockedClicks += 1; showHint() } else { super.rightMouseDown(with: event) } }
    override func otherMouseDown(with event: NSEvent) { if shields { blockedClicks += 1; showHint() } else { super.otherMouseDown(with: event) } }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard let pressed = bar.pressed else { return }
        bar.pressed = nil
        let p = convert(event.locationInWindow, from: nil)
        if barButton(at: p) == pressed { fire(pressed) }
    }

    /// A "needs you" click landed here: Return takes over (the person chose to answer), until they click or type.
    var landed = false

    override func keyDown(with event: NSEvent) {
        if landed, event.keyCode == 36 || event.keyCode == 76 {
            landed = false
            return bar.onTakeOver()
        }
        landed = false
        guard shields else { return super.keyDown(with: event) }
        // Esc and Tab are calm: no hint for them.
        if event.keyCode == 53 || event.keyCode == 48 { return }
        blockedKeys += 1
        showHint()
    }
    override func keyUp(with event: NSEvent) {}

    /// Scrolling to look is allowed: the agent looks again before it clicks (AgentMainView.viewChanged).
    override func scrollWheel(with event: NSEvent) {
        guard shields, let page else { return super.scrollWheel(with: event) }
        let p = page.convert(event.locationInWindow, from: nil)
        (page.hitTest(page.superview.map { page.convert(p, to: $0) } ?? p) ?? page).scrollWheel(with: event)
        onPersonScroll?()
    }

    func showHint(_ text: String = "Take over to use this page") {
        hintWork?.cancel()
        withAnimation(.easeOut(duration: 0.18)) { bar.hint = text }
        let w = DispatchWorkItem { [weak self] in withAnimation(.easeIn(duration: 0.25)) { self?.bar.hint = nil } }
        hintWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: w)
        needsLayout = true
    }

    // MARK: Where the agent clicks

    /// A small pulse at a point of the page (its top-left coordinates, the agent's): the person sees what it touches.
    func pulse(at p: CGPoint) {
        guard !isHidden, bounds.contains(p) else { return }
        pulses += 1
        lastPulse = p
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let ring = CAShapeLayer()
        let r: CGFloat = 9
        ring.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
        ring.position = p
        ring.fillColor = accent.withAlphaComponent(0.18).cgColor
        ring.strokeColor = accent.cgColor
        ring.lineWidth = 2
        let dot = CAShapeLayer()
        dot.path = CGPath(ellipseIn: CGRect(x: -3.5, y: -3.5, width: 7, height: 7), transform: nil)
        dot.position = p
        dot.fillColor = accent.cgColor
        dot.strokeColor = NSColor.white.withAlphaComponent(0.9).cgColor
        dot.lineWidth = 1.5
        pulseLayer.addSublayer(ring)
        pulseLayer.addSublayer(dot)
        let d = reduce ? 0.6 : 0.65
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer(); dot.removeFromSuperlayer() }
        if !reduce {
            let s = CABasicAnimation(keyPath: "transform.scale")
            s.fromValue = 0.4
            s.toValue = 2.6
            s.duration = d
            s.timingFunction = CAMediaTimingFunction(name: .easeOut)
            ring.add(s, forKey: "s")
        }
        for (l, len) in [(ring, d), (dot, d + 0.35)] {
            let o = CABasicAnimation(keyPath: "opacity")
            o.fromValue = 1
            o.toValue = 0
            o.duration = len
            o.timingFunction = CAMediaTimingFunction(name: .easeIn)
            o.fillMode = .forwards
            o.isRemovedOnCompletion = false
            l.add(o, forKey: "o")
        }
        CATransaction.commit()
    }

    #if AIRC_TESTING
    /// Checks: the glow's resting opacity and whether it breathes.
    var glowState: (opacity: Float, breathing: Bool) { (glow.opacity, glow.animation(forKey: "breathe") != nil) }
    var barFrame: NSRect { barHost.isHidden ? .zero : barHost.frame }
    /// The last click on the chrome: where, the bar's strip and buttons then.
    var barTrace = ""
    #endif
}

/// The slim bar at the top of the page: who uses the tab, and Take over / Stop (or Hand back).
struct AgentMainBar: View {
    @ObservedObject var model: AgentMainChromeView.BarModel
    @Environment(\.aircTheme) private var theme

    var body: some View {
        VStack(spacing: 6) {
            if let h = model.hint {
                Text(h).aircFont(AircFont.caption).foregroundStyle(theme.surfaceText.color)
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Capsule(style: .continuous).fill(.regularMaterial))
                    .overlay(Capsule(style: .continuous).strokeBorder(theme.accent.color.opacity(0.5)))
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .testAnchor("agentmain.hint")
            }
            HStack(spacing: 8) {
                switch model.mode {
                case .ready:
                    Image(systemName: "sparkle").foregroundStyle(theme.accent.color)
                    Text("Ready for Airc Agent").aircFont(AircFont.caption).foregroundStyle(theme.surfaceText.color)
                    release
                case .takenOver:
                    // agentpolish: the person uses the page now: a compact pill (who waits is in its tooltip and the
                    // pane), so it covers as little of the page as it can.
                    Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.accent.color)
                        .help(title).accessibilityLabel(title)
                        .testAnchor("agentmain.bar.title")
                    Button("Hand back") { model.onHandBack() }.buttonStyle(.airc(.primary, size: .small)).testAnchor("agentmain.handback")
                        .help("Let \(model.name) go on from here")
                        .modifier(BarHit(key: "handback", pill: true, model: model))
                    Button { model.onStop() } label: { Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentmain.stop")
                        .help("Stop the task").accessibilityLabel("Stop the task")
                        .modifier(BarHit(key: "stop", pill: true, model: model))
                default:
                    Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.accent.color)
                        .help(title).accessibilityLabel(title)
                    if !model.compact {
                        Text(title).aircFont(AircFont.caption).foregroundStyle(theme.surfaceText.color).lineLimit(1)
                            .testAnchor("agentmain.bar.title")
                        Spacer(minLength: 6)
                    }
                    Button("Take over") { model.onTakeOver() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentmain.takeover")
                        .help("Use this page yourself; the agent waits until you hand it back")
                        .modifier(BarHit(key: "takeover", pill: false, model: model))
                    release
                    Button("Stop") { model.onStop() }.buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentmain.stop")
                        .help("Stop the task")
                        .modifier(BarHit(key: "stop", pill: false, model: model))
                }
            }
            .padding(.leading, 12).padding(.trailing, 5).frame(height: AgentMainChromeView.barHeight)
            // The buttons' frames are in the capsule's own space (it doesn't change when the host view resizes); the
            // chrome view places the capsule from its size (centred, at the bottom of the host).
            .coordinateSpace(name: AgentMainBar.space)
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { model.capsule = $0 }
            .background(Capsule(style: .continuous).fill(.regularMaterial))
            .overlay(Capsule(style: .continuous).strokeBorder(theme.surfaceBorder.color))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .testAnchor("agentmain.bar")
    }

    private var release: some View {
        Button("Release to me") { model.onRelease() }
            .buttonStyle(.airc(.secondary, size: .small)).testAnchor("agentmain.release")
            .help("Keep this tab and remove it from the task")
            .modifier(BarHit(key: "release", pill: false, model: model))
    }

    static let space = "agentmain.bar.space"

    /// Each button's frame in the bar's space (the chrome view dispatches the clicks: a SwiftUI host this close to the
    /// title bar didn't get them), and a pressed look while held.
    struct BarHit: ViewModifier {
        let key: String
        /// In the taken-over pill (else the working bar).
        let pill: Bool
        @ObservedObject var model: AgentMainChromeView.BarModel
        // Stop is in both the working bar and the pill (agentpolish): only the one of the shown mode writes its frame,
        // and a disappearing one never removes it (`set(_:)` clears the frames when the pill comes or goes).
        func body(content: Content) -> some View {
            content
                .opacity(model.pressed == key ? 0.6 : 1)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(AgentMainBar.space)) }) { r in
                    if (model.mode == .takenOver) == pill { model.hitRects[key] = r }
                }
        }
    }

    private var title: String {
        switch model.mode {
        case .takenOver: return "You're using this tab · \(model.name) waits"
        case .working(waiting: true): return "\(model.name) is waiting for your OK"
        default: return "\(model.name) is using this tab"
        }
    }
}
