// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import Combine
import CoreImage

/// Header row (SB-1): sidebar toggle next to the traffic lights; back, forward, reload and the Airc Agent ✦ right-aligned.
/// With the sidebar on the right (WIN-5) the traffic lights stay over the page, so the toggle starts the row where it does
/// in full screen.
final class SidebarHeaderView: NSView {
    weak var controller: WindowController? {
        didSet { agentPill.controller = controller; agentPill.refresh(); agent.controller = controller; agent.refresh() }
    }
    /// The Airc Agent button (owner 2026-11-20: in the toolbar row, not the bottom bar), last in the row.
    let agent = AgentToolbarButton()
    /// "✦ Claude is using Airc" (Agent/AgentControlPill.swift): coloured here with the header, placed by SidebarView in
    /// its own row right under the header (the header row has no room beside the traffic lights).
    let agentPill = AgentControlPill()
    let toggle = GlyphButton(symbol: "sidebar.left", size: 14)
    let back = GlyphButton(symbol: "arrow.left", size: 14)
    let forward = GlyphButton(symbol: "arrow.right", size: 14)
    let reload = GlyphButton(symbol: "arrow.clockwise", size: 14)
    var fullscreen = false { didSet { needsLayout = true } }
    var onRight = false {
        didSet {
            guard onRight != oldValue else { return }
            toggle.symbol = onRight ? "sidebar.right" : "sidebar.left"
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        for b in [toggle, back, forward, reload, agent.glyph] { addSubview(b) }
        toggle.toolTip = "Hide sidebar (⌘S)"
        back.toolTip = "Back"
        forward.toolTip = "Forward"
        reload.toolTip = "Reload"
        toggle.action = { [weak self] in self?.controller?.toggleSidebar() }
        back.action = { [weak self] in self?.controller?.goBack() }
        forward.action = { [weak self] in self?.controller?.goForward() }
        reload.action = { [weak self] in self?.controller?.reloadOrStop() }
        // SB-1: right-click or a long press shows where Back and Forward go.
        back.menuProvider = { [weak self] in self?.controller?.historyMenu(forward: false) }
        forward.menuProvider = { [weak self] in self?.controller?.historyMenu(forward: true) }
        back.longPressMenu = true
        forward.longPressMenu = true
        back.commandAction = { [weak self] in self?.controller?.openHistoryInBackground(offset: -1) }
        forward.commandAction = { [weak self] in self?.controller?.openHistoryInBackground(offset: 1) }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView

    func configure(palette: Palette, canGoBack: Bool, canGoForward: Bool, loading: Bool, hasPage: Bool) {
        for b in [toggle, back, forward, reload] {
            b.tint = palette.glyph
            b.hoverFill = palette.hover
        }
        agent.configure(palette: palette)
        agentPill.tint = palette.glyph
        agentPill.fill = palette.tileFill
        agentPill.hoverFill = palette.hover
        agentPill.theme = palette.resolved
        back.isEnabled = canGoBack
        forward.isEnabled = canGoForward
        reload.isEnabled = hasPage
        reload.symbol = loading ? "xmark" : "arrow.clockwise"
    }

    override func layout() {
        super.layout()
        let s = AircMetrics.Sidebar.headerButton
        let y = AircMetrics.Sidebar.headerCenterY - s / 2
        let tx = fullscreen || onRight ? DesignGaps.toggleXFullscreen : AircMetrics.Sidebar.toggleX
        toggle.frame = NSRect(x: tx, y: y, width: s, height: s)
        let shown = Self.shownButtons(width: bounds.width, toggleMaxX: toggle.frame.maxX)
        let all: [(HeaderButton, NSView)] = [(.back, back), (.forward, forward), (.reload, reload), (.agent, agent.glyph)]
        // Right-aligned on the 34 pt pitch, in row order, the last one ending 6 pt from the edge (Arc ref §2.1).
        var x = bounds.width - DesignGaps.headerButtonEndInset - s
        for (kind, view) in all.reversed() {
            view.isHidden = !shown.contains(kind)
            guard !view.isHidden else { continue }
            view.frame = NSRect(x: x, y: y, width: s, height: s)
            x -= AircMetrics.Sidebar.headerButtonPitch
        }
        agent.layoutDot()
    }

    enum HeaderButton: CaseIterable { case back, forward, reload, agent }

    /// Which buttons right of the toggle fit a sidebar `width` wide. A narrow sidebar drops them in Arc's order (Arc ref
    /// §2.1: reload goes first, then forward), then Back; the Airc Agent goes last (owner 2026-11-20: it must be easy to
    /// find). At the default 228 pt: ← → ✦; all four from 251 pt.
    static func shownButtons(width: CGFloat, toggleMaxX: CGFloat) -> [HeaderButton] {
        let room = width - DesignGaps.headerButtonEndInset - (toggleMaxX + 2)
        var shown: [HeaderButton] = HeaderButton.allCases
        for drop in [HeaderButton.reload, .forward, .back, .agent] {
            let need = AircMetrics.Sidebar.headerButton + CGFloat(max(0, shown.count - 1)) * AircMetrics.Sidebar.headerButtonPitch
            if room >= need { break }
            shown.removeAll { $0 == drop }
        }
        return shown
    }
}

/// Pages one SpacePageView per Space horizontally (SP-21): finger tracking, rubber band at the ends,
/// a critically damped settle (0.19 s), at most one Space per swipe.
final class SpacePagerView: NSView {
    weak var controller: WindowController?
    let strip = FlippedView()
    private(set) var pages: [SpacePageView] = []
    /// Fractional page index under the sidebar.
    private(set) var position: Double = 0
    private var tracking = false
    private var startPage = 0
    private var rawPosition: Double = 0
    private var samples: [(t: CFTimeInterval, p: Double)] = []
    private var ignoringGesture = false
    lazy var animator = FrameAnimator(view: self)
    /// Pull-to-create (Arc, SP-21): a swipe past the last Space reveals a "+"; pulled 22.7 pt out (`SwipeOverscroll`)
    /// it fills, pops 1.13× over 120 ms with a haptic, and letting go opens Create a Space.
    private let createIndicator = CALayer()
    private let createPlus = CAShapeLayer()
    private var createReady = false
    /// SP-25, the mirror image (Arc: "swipe past the first Space opens the Library"): the Library's glyph past the
    /// first Space, ready at the same pull; letting go opens the Library.
    private let libraryIndicator = CALayer()
    private let libraryGlyph = CALayer()
    private var libraryReady = false
    #if AIRC_TESTING
    /// SidebarPolishCheck.swift: the pull on screen past an end after the last tracked event, and what's ready.
    var pullState: (end: SwipeOverscroll.End?, points: Double, createReady: Bool, libraryReady: Bool) {
        let pull = SwipeOverscroll.pull(position: rawPosition, pageCount: pages.count, pageWidth: Double(pageWidth))
        return (pull?.end, pull?.points ?? 0, createReady, libraryReady)
    }
    /// The detent haptics a scripted run skips (it never touches the owner's trackpad), counted instead.
    private(set) var detentHaptics = 0
    #endif

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        addSubview(strip)
        createIndicator.bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        createIndicator.cornerRadius = 16
        createIndicator.opacity = 0
        createIndicator.actions = ["position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]
        let plus = CGMutablePath()
        plus.move(to: CGPoint(x: 10, y: 16)); plus.addLine(to: CGPoint(x: 22, y: 16))
        plus.move(to: CGPoint(x: 16, y: 10)); plus.addLine(to: CGPoint(x: 16, y: 22))
        createPlus.path = plus
        createPlus.lineWidth = 2
        createPlus.lineCap = .round
        createPlus.frame = createIndicator.bounds
        createPlus.actions = ["strokeColor": NSNull()]
        createIndicator.addSublayer(createPlus)
        layer?.addSublayer(createIndicator)
        libraryIndicator.bounds = createIndicator.bounds
        libraryIndicator.cornerRadius = 16
        libraryIndicator.opacity = 0
        libraryIndicator.actions = createIndicator.actions
        libraryGlyph.frame = libraryIndicator.bounds
        libraryGlyph.actions = ["backgroundColor": NSNull()]
        // The footer's Library glyph, tinted through a mask like the "+" stroke.
        let mask = CALayer()
        mask.frame = libraryGlyph.bounds
        mask.contentsGravity = .center
        if let symbol = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) {
            mask.contents = symbol
            mask.contentsScale = 2
        }
        libraryGlyph.mask = mask
        libraryIndicator.addSublayer(libraryGlyph)
        layer?.addSublayer(libraryIndicator)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        libraryGlyph.mask?.contentsScale = window?.backingScaleFactor ?? 2
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView

    var pageWidth: CGFloat { max(bounds.width, 1) }
    var currentPage: Int { Int(position.rounded()) }
    var isTrackingOrSettling: Bool { tracking || animator.isRunning("settle") || CACurrentMediaTime() < coreSettleEnd }
    /// When a Core Animation settle (a click or key to a neighbouring Space) began and ends.
    private var coreSettleBegan: CFTimeInterval = 0
    private var coreSettleEnd: CFTimeInterval = 0

    /// Speed pass (§2.12): only the current page and its two neighbours are in the window. AppKit walks the whole
    /// view tree on every layout pass (`_findAnySubviewNeedingAutoLayoutEngine`), hidden views included, so the other
    /// Spaces' pages are detached: built and kept up to date, just not attached. Neighbours stay attached because
    /// attaching a page costs about 3 ms (each NSTextField re-resolves its appearance when it enters a window), which
    /// a switch to a neighbour can't afford in its first frame. Pages are attached or detached at idle (`settleTree`),
    /// never inside a switch, except a page that has to show right now. `held` keeps a page attached while it slides
    /// out (a Core Animation settle) or while a finger may bring it in (tracking).
    private var held: Set<ObjectIdentifier> = []
    private var treeSettleQueued = false

    func setPages(_ newPages: [SpacePageView]) {
        for p in pages where !newPages.contains(where: { $0 === p }) { p.removeFromSuperview() }
        pages = newPages
        for (i, p) in pages.enumerated() {
            p.scrollView.pager = self
            // A new page is sized now, so it renders at the sidebar's width while detached.
            if p.frame.size != pageSize { p.frame = pageFrame(i) }
        }
        needsLayout = true
    }

    private var pageSize: NSSize { NSSize(width: pageWidth, height: bounds.height) }
    private func pageFrame(_ i: Int) -> NSRect { NSRect(origin: NSPoint(x: CGFloat(i) * pageWidth, y: 0), size: pageSize) }

    override func layout() {
        super.layout()
        // Attached pages follow the sidebar's size every pass; detached ones when they come back (`attach`).
        for (i, p) in pages.enumerated() where p.superview === strip { p.frame = pageFrame(i) }
        // swipelabels: the strip keeps its origin here (`apply` places it): setting x 0 and back moved every view in it.
        let x = Self.movesStripLayer ? strip.frame.minX : 0
        strip.frame = NSRect(x: x, y: 0, width: pageWidth * CGFloat(max(pages.count, 1)), height: bounds.height)
        apply(position)
    }

    /// Shows fractional page `p`.
    func apply(_ p: Double) {
        position = p
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let x = PixelSnap.round(-CGFloat(p) * pageWidth, in: self)
        if Self.movesStripLayer, tracking || animator.isRunning("settle") { shiftStrip(to: x) } else { placeStrip(at: x) }
        updateAttachedPages()
        CATransaction.commit()
        controller?.pagerDidMove(to: p)
    }

    // MARK: Moving the strip (swipelabels)

    /// swipelabels: while a finger or the released settle moves the pages frame by frame, the strip's layer moves
    /// (a translation) and its view stays put; the view takes the place when the motion ends. Moving the view itself
    /// (`setFrameOrigin`) tells every view in the strip that its place in the window changed
    /// (`NSViewHierarchyNoteGeometryInWindowDidChange`), and AppKit's text fields then redraw their text: about 13
    /// labels on every frame of a swipe, each commit waiting for the render server to hand back their backing stores
    /// (motionc: 55–66 % of a swipe's late frames). A layer move redraws nothing, as a Core Animation slide doesn't.
    /// While the strip is shifted, its views are where the swipe started as far as AppKit knows; a hit test for anything
    /// but a scroll event (a click, a drag, a hover check) places it first (`hitTest`). Test builds: `AIRC_SWIPELABELS=0` moves the view every
    /// frame, as before.
    private(set) var stripShift: CGFloat = 0

    static let movesStripLayer: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_SWIPELABELS"] != "0"
        #else
        return true
        #endif
    }()

    private func shiftStrip(to x: CGFloat) {
        let d = x - strip.frame.minX
        // Set every frame: AppKit may sync the layer's geometry from the view in between (a layout pass).
        strip.layer?.setAffineTransform(d == 0 ? .identity : CGAffineTransform(translationX: d, y: 0))
        stripShift = d
    }

    private func placeStrip(at x: CGFloat) {
        if stripShift != 0 || strip.layer?.affineTransform().isIdentity == false {
            strip.layer?.setAffineTransform(.identity)
            stripShift = 0
        }
        strip.setFrameOrigin(NSPoint(x: x, y: 0))
    }

    /// Puts the strip's view where its layer shows it (once, when a per-frame motion ends).
    func placeShiftedStrip() {
        guard stripShift != 0 || strip.layer?.affineTransform().isIdentity == false else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeStrip(at: strip.frame.minX + stripShift)
        CATransaction.commit()
    }

    /// A click, drag or hover check mid-motion finds the rows where they are on screen. Not for scroll events: AppKit
    /// hit-tests the window for each one of a swipe, and any view of the strip routes them to the pager anyway.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if stripShift != 0, NSApp.currentEvent?.type != .scrollWheel { placeShiftedStrip() }
        return super.hitTest(point)
    }

    #if AIRC_TESTING
    /// GestureFeelCheck: how far the strip is drawn (its model layer, shift included) from where `position` puts it, in
    /// points; nil while a Core Animation slide runs (it draws from its presentation layer).
    var stripDrawnError: CGFloat? {
        guard let l = strip.layer, l.animation(forKey: "springPosition") == nil else { return nil }
        return abs(l.frame.minX - PixelSnap.round(-CGFloat(position) * pageWidth, in: self))
    }
    #endif

    /// Attaches the pages under the sidebar at the current position (one at rest, two mid-slide) and the held ones.
    /// Everything else waits for `settleTree`.
    private func updateAttachedPages() {
        var settled = true
        let current = Int(position.rounded())
        for (i, page) in pages.enumerated() {
            let onScreen = abs(Double(i) - position) < 0.999
            if onScreen || held.contains(ObjectIdentifier(page)) { attach(i); continue }
            let wanted = abs(i - current) <= 1
            if wanted != (page.superview === strip) { settled = false }
        }
        if !settled { queueTreeSettle() }
    }

    private func queueTreeSettle() {
        guard !treeSettleQueued else { return }
        treeSettleQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.treeSettleQueued = false
            self?.settleTree()
        }
    }

    /// At idle: attaches the current page's neighbours and detaches pages further away, one page per run-loop turn so
    /// no single turn holds the main thread for long.
    private func settleTree() {
        // Nor during the window's own animations (⌘S hide/show, the Library): a 3 ms attach would drop their frame.
        let windowAnimating = controller.map { $0.animator.isRunning("sidebar") || $0.animator.isRunning("library") } ?? false
        if isTrackingOrSettling || !held.isEmpty || windowAnimating { return queueTreeSettle() }
        // Nor right after a slide: queued as a swipe began, this came due as its spring ended and attached a page (~3–5
        // ms) in the spring's last frame (P02b: a late frame 34 frames after release). Pages wait until the pager has
        // been still for a moment.
        if Self.waitsForStillness, CACurrentMediaTime() - settledAt < 0.3 { return queueTreeSettle() }
        // Not while the person is doing something: a change to the view tree makes AppKit redo the window's tracking
        // areas, which can end a press in progress (a click whose mouse-up hasn't arrived yet) or a hover.
        let sinceInput = ProcessInfo.processInfo.systemUptime - (NSApp.currentEvent?.timestamp ?? 0)
        if sinceInput < 0.5 || NSEvent.pressedMouseButtons != 0 { return queueTreeSettle() }
        let current = Int(position.rounded())
        for (i, page) in pages.enumerated() {
            let wanted = abs(i - current) <= 1
            if wanted, page.superview !== strip {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                attach(i)
                CATransaction.commit()
            } else if !wanted, page.superview != nil {
                page.removeFromSuperview()
            } else {
                continue
            }
            DispatchQueue.main.async { [weak self] in self?.settleTree() }
            return
        }
    }

    private func attach(_ i: Int) {
        let page = pages[i]
        let f = pageFrame(i)
        if page.frame != f { page.frame = f }
        if page.superview !== strip { strip.addSubview(page) }
        if page.isHidden { page.isHidden = false }
    }

    /// Keeps pages `indices` attached until `release()`.
    private func hold(_ indices: [Int]) {
        for i in indices where pages.indices.contains(i) { held.insert(ObjectIdentifier(pages[i])) }
    }

    private func release() {
        guard !held.isEmpty else { return }
        held = []
        settledAt = CACurrentMediaTime()
        queueTreeSettle()
    }

    /// When the last slide or swipe let go of its pages (`release`).
    private var settledAt: CFTimeInterval = 0

    /// Test builds can settle the tree as soon as nothing moves, as before (`AIRC_SWIPE_BASELINE=1`, P02b).
    private static let waitsForStillness: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_SWIPE_BASELINE"] != "1"
        #else
        return true
        #endif
    }()

    /// Test builds can stamp a finger's moves after they were drawn, as before (`AIRC_MOTIONC_STAMP=0`, motionc).
    private static let stampsWhenHandled: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_MOTIONC_STAMP"] != "0"
        #else
        return true
        #endif
    }()

    /// The page views attached now (`--script frames` census and tests).
    var attachedPages: [SpacePageView] { pages.filter { $0.superview === strip } }

    /// Clicks and shortcuts slide the new page in on the same spring. A slide that interrupts another one (a second ⌃→,
    /// ⌃← halfway back, a click during a released swipe's settle) starts at the speed the pages already have on screen
    /// (Q03), so they bend round instead of stopping dead and restarting; `velocity` (pages per second) is a released
    /// swipe's own.
    func go(to page: Int, animated: Bool, velocity: Double = 0, lead: Double = 0, completion: (() -> Void)? = nil) {
        let target = Double(max(0, min(page, pages.count - 1)))
        guard animated else {
            animator.cancel("settle")
            stopCoreSettle()
            held = []
            apply(target)
            settleTarget = nil
            completion?()
            return
        }
        // A click or key to a neighbour: the colour cross-fades on its own, so nothing needs the position each frame.
        // The slide runs as a Core Animation spring in the render server, with no main-thread work per frame.
        let reduceMotion = onMain { AircMotion.prefersReducedMotion }
        let carried = velocity != 0 ? velocity : onScreenVelocity
        #if AIRC_TESTING
        lastCarriedVelocity = carried
        #endif
        if velocity == 0, abs(target - position) <= 1.001, let layer = strip.layer {
            let shown = onScreenPosition
            animator.cancel("settle")
            // The slide springs the layer's position from where it is: the view takes the shifted place first.
            placeShiftedStrip()
            // Where the slide has the pages now, solved from its spring (the presentation layer lags just after a slide
            // starts, so a quick second key read it a frame or more behind and the pages jumped).
            let from = MotionBaseline.on ? (layer.presentation()?.position ?? layer.position)
                : (layer.springState(began: coreSettleBegan)?.position ?? layer.position)
            layer.removeAnimation(forKey: "springPosition")
            // The pages sliding out (and any a carried speed swings past) stay attached until the slide ends.
            if !reduceMotion { hold(pagesSwept(from: shown, to: target, velocity: carried)) }
            apply(target)
            var duration = 0.0
            if !reduceMotion {
                let a = layer.springPosition(from: from, spring: Spring(AircSpring.settle),
                                             velocity: CGVector(dx: -CGFloat(carried) * pageWidth, dy: 0), beginsNow: true)
                duration = a?.settlingDuration ?? AircSpring.settle.settlingDuration
            }
            settleTarget = reduceMotion ? nil : Int(target)
            coreSettleBegan = CACurrentMediaTime()
            coreSettleEnd = coreSettleBegan + duration
            let end = coreSettleEnd
            DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
                if let self, self.coreSettleEnd == end, !self.tracking, !self.animator.isRunning("settle") {
                    self.settleTarget = nil
                    self.release()
                }
                completion?()
            }
            return
        }
        stopCoreSettle()
        // Reduce Motion (Q02): a longer jump or a released swipe doesn't slide either; the pages cross-fade.
        if reduceMotion {
            animator.cancel("settle")
            held = []
            apply(target)
            settleTarget = nil
            strip.layer?.superlayer?.add(AircMotion.crossfadeTransition(), forKey: kCATransition)
            completion?()
            return
        }
        // A longer jump or a released swipe: every page it passes is attached once, up front, not mid-flight.
        hold(pagesSwept(from: position, to: target, velocity: carried))
        settleTarget = Int(target)
        animator.spring("settle", from: position, to: target, velocity: carried, spring: Spring(AircSpring.settle),
                        lead: lead, epsilon: 0.0005, update: { [weak self] in self?.apply($0) }, completion: { [weak self] in
            if let self, !self.tracking { self.placeShiftedStrip(); self.settleTarget = nil; self.release() }
            completion?()
        })
    }

    /// The fractional page on screen now: the Core Animation slide's (solved from its spring), or the per-frame position.
    var onScreenPosition: Double {
        guard MotionBaseline.on, let l = strip.layer, l.animation(forKey: "springPosition") != nil else {
            return onScreenPosition(at: CACurrentMediaTime())
        }
        let dx = (l.presentation()?.position.x ?? l.position.x) - l.position.x
        return position - Double(dx / pageWidth)
    }

    /// The fractional page the slide shows at media time `t` (a frame's display time); the per-frame position when no
    /// Core Animation slide runs.
    func onScreenPosition(at t: CFTimeInterval) -> Double {
        guard let l = strip.layer, let state = l.springState(at: t, began: coreSettleBegan) else { return position }
        return position - Double((state.position.x - l.position.x) / pageWidth)
    }

    /// How fast the pages move on screen now, in pages per second (positive toward later Spaces); 0 at rest or under a
    /// finger (a finger's own speed is measured at release).
    var onScreenVelocity: Double {
        if tracking { return 0 }
        if let v = animator.velocity("settle") { return v }
        guard let l = strip.layer, CACurrentMediaTime() < coreSettleEnd else { return 0 }
        return -Double(l.springVelocity(began: coreSettleBegan).dx / pageWidth)
    }

    /// The pages a settle spring from `from` to `to` at `velocity` shows on its way, overshoot included (a slide sent
    /// back while it still moves forward carries on a little before it turns).
    private func pagesSwept(from: Double, to: Double, velocity: Double) -> [Int] {
        let spring = Spring(AircSpring.settle)
        var lo = min(from, to), hi = max(from, to)
        if velocity != 0 {
            var t = 0.0
            while t < 0.5 {
                let x = to + spring.state(at: t, x0: from - to, v0: velocity).x
                lo = min(lo, x); hi = max(hi, x)
                t += 1.0 / 240
            }
        }
        let first = max(0, Int(lo.rounded(.down))), last = min(max(pages.count - 1, 0), Int(hi.rounded(.up)))
        return first <= last ? Array(first...last) : []
    }

    /// The page a running settle (a key, a click or a released swipe) is heading for; nil at rest.
    private var settleTarget: Int?
    #if AIRC_TESTING
    /// GestureFeelCheck.swift: the speed (pages per second) the last animated `go` started with.
    private(set) var lastCarriedVelocity: Double = 0
    #endif

    /// A finger landed mid-settle: continue from where the page is on screen.
    private func stopCoreSettle() {
        guard let l = strip.layer, l.animation(forKey: "springPosition") != nil else { return }
        let shown = onScreenPosition
        l.removeAnimation(forKey: "springPosition")
        coreSettleEnd = 0
        apply(shown)
    }

    // MARK: Swipe

    override func scrollWheel(with event: NSEvent) {
        track(phase: event.phase, momentum: event.momentumPhase, dx: event.scrollingDeltaX, dy: event.scrollingDeltaY,
              precise: event.hasPreciseScrollingDeltas)
    }

    /// One scroll event of a swipe (also fed directly by `--script frames`, which can't post trackpad phases).
    func track(phase: NSEvent.Phase, momentum: NSEvent.Phase, dx: CGFloat, dy: CGFloat, precise: Bool) {
        if momentum != [] {
            return  // our spring replaces momentum
        }
        if ignoringGesture {
            if phase == .ended || phase == .cancelled { ignoringGesture = false }
            return
        }
        if phase == .began && !tracking {
            // Only a mostly horizontal swipe pages Spaces; a vertical one scrolls the list.
            guard abs(dx) > abs(dy) else {
                ignoringGesture = true
                return
            }
            // A finger that catches a settle on its way to a Space (a quick second swipe) counts from that Space, so it
            // can carry on to the next one instead of being held to the page it caught (Q03: rapid double swipe).
            let heading = settleTarget
            animator.cancel("settle")
            stopCoreSettle()
            settleTarget = nil
            controller?.pagerDidBeginTracking()
            tracking = true
            if let heading, !MotionBaseline.on, abs(Double(heading) - position) < 1 { startPage = heading }
            else { startPage = Int(position.rounded()) }
            // Both neighbours of where the pages are come in now, so the finger never waits for a page to be attached.
            // (A swipe counted from the settle's target can reach one page further; that one attaches only if the
            // finger brings it on screen: attaching it here put ~3 ms into the catch's frame.)
            let caught = Int(position.rounded())
            hold(MotionBaseline.on ? [startPage - 1, startPage, startPage + 1] : [caught - 1, caught, caught + 1])
            apply(position)
            rawPosition = position
            samples = []
        }
        guard tracking else {
            // A wheel mouse with no phases: one page per notch.
            if phase == [], !precise, abs(dx) > abs(dy) {
                controller?.switchSpace(offset: dx > 0 ? -1 : 1)
            }
            return
        }
        if phase == .changed || phase == .began {
            // motionc: the move's time is when it was handled, not after it was drawn. Drawing it can take several ms
            // (the frame's commit runs inside `apply`); stamped after that, the last move and the lift looked under a
            // third of a frame apart, the release took them for one frame (no lead) and the lift frame stood still.
            let handled = CACurrentMediaTime()
            rawPosition -= Double(dx) / Double(pageWidth) * SwipePaging.trackingRatio
            // Never more than one page away from where the swipe started.
            rawPosition = min(max(rawPosition, Double(startPage) - 1), Double(startPage) + 1)
            apply(displayed(rawPosition))
            updatePullIndicators()
            samples.append((Self.stampsWhenHandled ? handled : CACurrentMediaTime(), rawPosition))
            if samples.count > 8 { samples.removeFirst(samples.count - 8) }
        }
        if phase == .ended || phase == .cancelled {
            tracking = false
            // Only a finger lifted while the pull is still out acts: a cancelled gesture, or one pulled back under the
            // detent, just springs back. The pull can only start from the end page (a swipe moves one page at most).
            let create = createReady && phase == .ended
            let library = libraryReady && phase == .ended
            createReady = false
            libraryReady = false
            hidePullIndicators()
            if create {
                let last = max(pages.count - 1, 0)
                go(to: last, animated: true) { [weak self] in self?.release(); self?.controller?.pagerDidSettle(on: last) }
                controller?.openNewSpacePanel()
                return
            }
            if library {
                go(to: 0, animated: true) { [weak self] in self?.release(); self?.controller?.pagerDidSettle(on: 0) }
                controller?.openLibrary()
                return
            }
            // The finger's speed as it lifted, counted since it last turned round (Q03: a swipe pulled back just before
            // lifting settles at the speed it moved back with).
            let now = CACurrentMediaTime()
            let velocity = SwipeRelease.velocity(samples: samples, now: now, sinceTurn: !MotionBaseline.on)
            // The lift event comes a frame after the finger's last move: the settle starts as of that move, so the frame
            // drawn now already moves on at the finger's speed instead of standing still (Q03).
            // In whole frames: the move was drawn in one frame and the lift in a later one, however late either event
            // was handled.
            let frame = animator.frameDuration
            let lead = MotionBaseline.on ? 0 : samples.last.map { last -> Double in
                let gap = now - last.t
                return gap < 0.3 * frame ? 0 : min(3, max(1, (gap / frame).rounded())) * frame
            } ?? 0
            let target = SwipePaging.targetPage(startPage: startPage, position: rawPosition, velocity: velocity,
                                                pageWidth: Double(pageWidth), pageCount: pages.count)
            controller?.pagerWillSettle(on: target)
            go(to: target, animated: true, velocity: velocity, lead: lead) { [weak self] in
                self?.controller?.pagerDidSettle(on: target)
            }
        }
    }

    private func updatePullIndicators() {
        let pull = SwipeOverscroll.pull(position: rawPosition, pageCount: pages.count, pageWidth: Double(pageWidth))
        guard let pull, pull.points > 0, let theme = controller?.currentPalette.resolved else { return hidePullIndicators() }
        let onLast = pull.end == .last
        let indicator = onLast ? createIndicator : libraryIndicator
        let revealed = CGFloat(pull.points)
        let ready = SwipeOverscroll.isReady(points: pull.points, wasReady: onLast ? createReady : libraryReady)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        (onLast ? libraryIndicator : createIndicator).opacity = 0
        indicator.position = CGPoint(x: onLast ? pageWidth - revealed / 2 : revealed / 2, y: bounds.height * 0.42)
        indicator.opacity = Float(min(1, revealed / 24))
        indicator.backgroundColor = (ready ? theme.text : theme.hoverFill).cgColor
        if onLast {
            createPlus.strokeColor = (ready ? theme.background : theme.textSecondary).cgColor
        } else {
            libraryGlyph.backgroundColor = (ready ? theme.background : theme.textSecondary).cgColor
        }
        CATransaction.commit()
        let was = onLast ? createReady : libraryReady
        if onLast { createReady = ready; libraryReady = false } else { libraryReady = ready; createReady = false }
        guard ready, !was else { return }
        // The ready fill lands in 60 ms (the colour above), then the detent pops: 1.13× over 120 ms.
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 1.13, 1]
        pop.keyTimes = [0, 0.5, 1]
        pop.duration = 0.12
        pop.beginTime = CACurrentMediaTime() + 0.06
        indicator.add(pop, forKey: "pop")
        #if AIRC_TESTING
        if LaunchOptions.current.isScripted { detentHaptics += 1; return }
        #endif
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    private func hidePullIndicators() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        createIndicator.opacity = 0
        libraryIndicator.opacity = 0
        CATransaction.commit()
    }

    /// Rubber band past the first and last Space.
    private func displayed(_ raw: Double) -> Double {
        let last = Double(max(pages.count - 1, 0))
        let w = Double(pageWidth)
        if raw < 0 { return -SwipePaging.rubberBand(-raw * w, limit: w * 0.5) / w }
        if raw > last { return last + SwipePaging.rubberBand((raw - last) * w, limit: w * 0.5) / w }
        return raw
    }

    // Mouse buttons 4/5 over the sidebar switch Spaces (SP-20).
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 3 { controller?.switchSpace(offset: -1) }
        else if event.buttonNumber == 4 { controller?.switchSpace(offset: 1) }
        else { super.otherMouseDown(with: event) }
    }
}

/// The footer (SB-50/51): Library, one icon per Space, Send Feedback (feedback2), "+". (The Airc Agent ✦ is in the
/// header row since 2026-11-20: `SidebarHeaderView.agent`.)
final class SpaceBarView: NSView {
    weak var controller: WindowController? { didSet { if controller !== oldValue { observeFeedbackSetting() } } }
    private let library = GlyphButton(symbol: "archivebox", size: 15)
    private let plus = GlyphButton(symbol: "plus", size: 15)
    /// Send Feedback (docs/user/feedback.md): a quiet speech bubble just left of "+". Right-click › Hide; Settings ›
    /// Appearance › Sidebar brings it back. Left out while the Space icons would get narrower than 24 pt for it.
    private let feedback = GlyphButton(symbol: "bubble.left", size: 14)
    private var feedbackObserver: AnyCancellable?
    private var feedbackEnabled: Bool { controller?.app?.settings?.values.sidebarFeedbackButton ?? true }
    /// Whether the Feedback button shows now (the checks read it).
    var showsFeedback: Bool { !feedback.isHidden }
    var feedbackButton: NSView { feedback }
    private var visibleSpaces = 0
    private(set) var cells: [SpaceCell] = []
    private var spaceIDs: [String] = []
    /// While a cell is dragged, layout leaves the cells where the drag puts them.
    private var reordering = false
    private var position: Double = 0
    /// The Space icons, in order (the real-event checks drag them).
    var cellViews: [NSView] { cells.filter { !$0.isHidden } }
    /// The Library button (the checks compare the Library's back button with it).
    var libraryButton: NSView { library }
    /// The "+" button (feedbackbtn clicks it).
    var plusButton: NSView { plus }

    /// The Library button's place in a column `height` tall, from its top-left: the footer's left button. The Library's
    /// back button takes the same place, so a second click without moving the pointer goes back (Arc).
    static func libraryButtonFrame(columnHeight height: CGFloat) -> NSRect {
        let b = AircMetrics.Footer.button
        return NSRect(x: AircMetrics.Footer.buttonInset, y: height - AircMetrics.Footer.height + (AircMetrics.Footer.height - b) / 2,
                      width: b, height: b)
    }
    /// The current Space's position as the window last set it (a provisional cell overrides it while shown).
    private var spacePosition: Double = 0
    private var hasProvisional = false

    final class SpaceCell: NSView {
        let label = NSTextField(labelWithString: "")
        let dot = CALayer()
        let ring = CALayer()
        let hover = CALayer()
        /// The `tileFill` plate of the Space being created (Create a Space, visual review #12).
        let plate = CALayer()
        var spaceID = ""
        weak var controller: WindowController?
        weak var bar: SpaceBarView?
        var hasEmoji = true
        var showsProfileDot = false { didSet { if showsProfileDot != oldValue { needsLayout = true } } }
        /// Other Spaces' icons at half saturation (design.md §7 "Space bar", visual review #11), in tenths.
        private var saturationStep = 10
        func setSaturation(_ s: Double) {
            let step = Int((s * 10).rounded())
            guard step != saturationStep else { return }
            saturationStep = step
            label.contentFilters = step >= 10 ? [] : [CIFilter(name: "CIColorControls", parameters: [kCIInputSaturationKey: Double(step) / 10])!]
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            hover.cornerRadius = 6
            layer?.addSublayer(hover)
            plate.cornerRadius = 6
            plate.cornerCurve = .continuous
            plate.isHidden = true
            layer?.addSublayer(plate)
            label.font = NSFont.systemFont(ofSize: AircMetrics.Footer.spaceEmoji)
            label.alignment = .center
            label.wantsLayer = true
            label.layerUsesCoreImageFilters = true
            addSubview(label)
            dot.cornerRadius = 3.5
            layer?.addSublayer(dot)
            // SP-15: a 6 pt dot in the profile's colour at the icon's bottom right, cut out of the icon by a 1.5 pt
            // ring of the sidebar's own colour.
            ring.borderWidth = 1.5
            ring.cornerRadius = 4.5
            ring.isHidden = true
            layer?.addSublayer(ring)
        }

        required init?(coder: NSCoder) { fatalError() }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let s = min(bounds.width, 28)
            hover.frame = NSRect(x: (bounds.width - s) / 2, y: (bounds.height - 28) / 2, width: s, height: 28)
            plate.frame = hover.frame
            let small = bounds.width < 18
            label.isHidden = !hasEmoji || small
            label.frame = NSRect(x: 0, y: (bounds.height - 20) / 2, width: bounds.width, height: 20)
            // A Space without an icon shows its dot; with a profile dot, that dot alone (no stray "••").
            let d: CGFloat = (hasEmoji && !small) || showsProfileDot ? 0 : (small ? 5 : 7)
            dot.isHidden = d == 0
            dot.cornerRadius = d / 2
            dot.frame = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
            let mid = NSPoint(x: bounds.midX, y: bounds.midY)
            ring.frame = small || !hasEmoji
                ? NSRect(x: mid.x - 4.5, y: mid.y - 4.5, width: 9, height: 9)
                : NSRect(x: mid.x + 3.5, y: mid.y - 11.5, width: 9, height: 9)
            ring.opacity = showsProfileDot ? 1 : 0
            CATransaction.commit()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        var hoverColor: CGColor = NSColor.clear.cgColor
        override func mouseEntered(with event: NSEvent) { hover.backgroundColor = hoverColor }
        override func mouseExited(with event: NSEvent) { hover.backgroundColor = nil }
        override func mouseDown(with event: NSEvent) {
            if openContextMenuForControlClick(event) { return }
            controller?.switchToSpace(spaceID, animated: true)
            bar?.beginReorder(self, event: event)
        }
        override func menu(for event: NSEvent) -> NSMenu? { controller?.spaceMenu(spaceID: spaceID) }
    }

    // MARK: Reordering (Arc: drag a Space's icon along the bar)

    /// The press switched to the Space; if the pointer then moves along the bar, the icon lifts and follows it, the
    /// others make room on the row spring, and the release puts the Space there (SpacesStore.moveSpace).
    func beginReorder(_ cell: SpaceCell, event: NSEvent) {
        guard let window, !hasProvisional, cells.count > 1, let from = cells.firstIndex(where: { $0 === cell }) else { return }
        let origin = convert(event.locationInWindow, from: nil)
        let grab = origin.x - cell.frame.minX
        var order = cells
        var dragging = false
        reordering = true
        defer { reordering = false }
        tracking: while true {
            guard let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                                           inMode: .eventTracking, dequeue: true) else { break }
            if e.type == .leftMouseUp { break }
            let p = convert(e.locationInWindow, from: nil)
            if !dragging {
                guard abs(p.x - origin.x) > AircSpacing.xs else { continue }
                dragging = true
                lift(cell, true)
            }
            let slots = slotFrames(count: order.count, current: order.firstIndex { $0 === cell } ?? from)
            let lo = slots.first?.minX ?? 0, hi = slots.last?.maxX ?? bounds.width
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cell.setFrameOrigin(NSPoint(x: min(max(p.x - grab, lo), hi - cell.frame.width), y: cell.frame.minY))
            CATransaction.commit()
            // The slot under the icon's centre; the others glide to theirs.
            let mid = cell.frame.midX
            let target = slots.firstIndex { mid < $0.maxX } ?? (slots.count - 1)
            if let now = order.firstIndex(where: { $0 === cell }), now != target {
                order.remove(at: now)
                order.insert(cell, at: target)
                let moved = slotFrames(count: order.count, current: target)
                for (c, f) in zip(order, moved) where c !== cell { c.setFrameAnimated(f, animated: true) }
            }
        }
        guard dragging else { return }
        let to = order.firstIndex { $0 === cell } ?? from
        let final = slotFrames(count: order.count, current: to)
        cell.setFrameAnimated(final[to], animated: true)
        lift(cell, false)
        guard to != from else { return }
        // The cell views keep their Spaces: the bar's own order follows before the store's does.
        cells = order
        spaceIDs = order.map(\.spaceID)
        controller?.reorderSpace(cell.spaceID, to: to)
    }

    /// Where each cell goes for `count` cells with `current` the wide one (the layout's own arithmetic).
    private func slotFrames(count: Int, current: Int) -> [NSRect] {
        let region = SpaceBarLayout.region(sidebarWidth: Double(bounds.width), feedback: showsFeedback)
        let widths = SpaceBarLayout.cellWidths(count: count, current: current, span: region.span)
        var x = CGFloat(region.x) + (CGFloat(region.span) - CGFloat(widths.reduce(0, +))) / 2
        return widths.map { w in
            defer { x += CGFloat(w) }
            return NSRect(x: x, y: (bounds.height - 34) / 2, width: CGFloat(w), height: 34)
        }
    }

    /// Lifted: above the others, a touch larger (the drag ghost's lift).
    private func lift(_ cell: SpaceCell, _ up: Bool) {
        guard let layer = cell.layer else { return }
        layer.zPosition = up ? 10 : 0
        let scale: CGFloat = up ? 1.12 : 1
        // Scale about the cell's centre (its layer's anchor is the corner AppKit gives it).
        let t = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-cell.bounds.midX, -cell.bounds.midY, 0),
                                                         CATransform3DMakeScale(scale, scale, 1)),
                                    CATransform3DMakeTranslation(cell.bounds.midX, cell.bounds.midY, 0))
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = layer.presentation()?.transform ?? layer.transform
        a.toValue = t
        a.duration = AircCurve.press.duration * 2
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.transform = t
        layer.add(a, forKey: "lift")
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(library)
        addSubview(plus)
        library.toolTip = Self.libraryToolTip
        plus.toolTip = "New…"
        library.action = { [weak self] in self?.controller?.showLibrary() }
        library.onHover = { [weak self] inside in self?.controller?.recentFiles.buttonHover(inside) }
        library.contextMenuProvider = { [weak self] in self?.controller?.recentFiles.sourcesMenu() }
        plus.menuProvider = { [weak self] in self?.controller?.plusMenu() }
        addSubview(feedback)
        feedback.toolTip = "Send Feedback"
        feedback.isHidden = true
        feedback.setAccessibilityElement(true)
        feedback.setAccessibilityRole(.button)
        feedback.setAccessibilityLabel("Send Feedback")
        feedback.action = { [weak self] in
            guard let self, let c = self.controller, let app = c.app else { return }
            FeedbackSheet.show(from: c.window, app: app)
        }
        feedback.contextMenuProvider = { [weak self] in self?.feedbackMenu() }
    }

    /// Right-click on the Feedback button.
    private func feedbackMenu() -> NSMenu {
        let m = NSMenu()
        m.add("Send Feedback…") { [weak self] in self?.feedback.action?() }
        m.addItem(.separator())
        m.add("Hide Feedback Button") { [weak self] in self?.hideFeedbackButton() }
        return m
    }

    func hideFeedbackButton() {
        guard let c = controller, let settings = c.app?.settings else { return }
        settings.values.sidebarFeedbackButton = false
        c.showToast("Feedback button hidden. Turn it back on in Settings › Appearance.")
    }

    /// Every window's footer follows the setting at once.
    private func observeFeedbackSetting() {
        feedbackObserver = controller?.app?.settings?.$values.map(\.sidebarFeedbackButton).removeDuplicates()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.needsLayout = true }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView

    /// `provisional`: while Create a Space is open, its cell (icon, or "" for the dot) after the others, as current.
    func configure(spaces: [Space], profiles: [String: Profile], palette: Palette, multipleProfiles: Bool,
                   provisional: String? = nil) {
        // Create replaces the provisional dot with one real Space. Keep each existing cell
        // bound to its Space and move the provisional cell into the insertion slot. Zipping
        // by index instead changes every following emoji and its saturation filter, forcing
        // those labels to redraw in Create's first frame.
        var adoptsProvisional = hasProvisional && provisional == nil
        #if AIRC_TESTING
        if adoptsProvisional, ProcessInfo.processInfo.environment["AIRC_NEW_SPACE_BASELINE"] == "1" { adoptsProvisional = false }
        #endif
        if adoptsProvisional, spaces.count == cells.count,
           let spare = cells.first(where: { $0.spaceID.isEmpty }) {
            let existing = Dictionary(uniqueKeysWithValues: cells.filter { !$0.spaceID.isEmpty }.map { ($0.spaceID, $0) })
            let newIDs = Set(spaces.map(\.id)).subtracting(existing.keys)
            if newIDs.count == 1, Set(existing.keys).isSubset(of: Set(spaces.map(\.id))) {
                cells = spaces.map { existing[$0.id] ?? spare }
            }
        }
        var spaces = spaces
        hasProvisional = provisional != nil
        if let provisional {
            spaces.append(Space(id: "", name: "New Space", icon: provisional.isEmpty ? nil : .emoji(provisional), profileID: ""))
        }
        library.tint = palette.glyph
        plus.tint = palette.glyph
        library.hoverFill = palette.hover
        plus.hoverFill = palette.hover
        // Quieter than Library and "+": it's there when wanted, not asking for attention.
        feedback.tint = palette.textSecondary
        feedback.hoverFill = palette.hover
        spaceIDs = spaces.map(\.id)
        while cells.count < spaces.count {
            let c = SpaceCell()
            c.controller = controller
            c.bar = self
            addSubview(c)
            cells.append(c)
        }
        while cells.count > spaces.count { cells.removeLast().removeFromSuperview() }
        for (c, s) in zip(cells, spaces) {
            c.spaceID = s.id
            c.controller = controller
            // Only what changed: a Space switch re-runs this with the same Spaces and a new palette.
            let label: String, emoji: Bool
            switch s.icon {
            case .emoji(let e)?: (label, emoji) = (e, true)
            case .symbol?: (label, emoji) = ("◆", true)
            case nil: (label, emoji) = ("", false)
            }
            if c.label.stringValue != label { c.label.stringValue = label }
            if c.hasEmoji != emoji { c.hasEmoji = emoji; c.needsLayout = true }
            c.dot.backgroundColor = palette.textSecondary.cgColor
            c.hoverColor = palette.hover.cgColor
            // SP-15 / SP-12: with several profiles in use, the Space's profile and its signed-in account, refreshed
            // with every store change (a sign-in shows here without a relaunch).
            let owner = multipleProfiles ? profiles[s.profileID] : nil
            let tip = owner.map { p in "\(s.name) · \(p.name)" + (p.googleAccountLabel.map { " (\($0))" } ?? "") } ?? s.name
            if c.toolTip != tip { c.toolTip = tip }
            let isProvisional = hasProvisional && c === cells[spaces.count - 1]
            c.plate.isHidden = !isProvisional
            c.plate.backgroundColor = palette.tileFill.cgColor
            // SP-15: the profile's dot once two or more profiles have Spaces (it dims with its cell).
            if multipleProfiles, let p = profiles[s.profileID] {
                c.ring.isHidden = false
                c.ring.backgroundColor = p.color.nsColor.cgColor
                c.ring.borderColor = palette.resolved.profileDotRing.nsColor.cgColor
                c.showsProfileDot = true
            } else {
                c.ring.isHidden = true
                c.showsProfileDot = false
            }
        }
        // Hidden when there is only one Space (Arc ref §2.9).
        cells.forEach { $0.isHidden = spaces.count < 2 }
        visibleSpaces = spaces.count < 2 ? 0 : spaces.count
        needsLayout = true
        applyPosition(hasProvisional ? Double(spaces.count - 1) : spacePosition)
    }

    /// Current Space full strength, others dimmed; follows the swipe.
    func setPosition(_ p: Double) {
        spacePosition = p
        if !hasProvisional { applyPosition(p) }
    }

    private func applyPosition(_ p: Double) {
        position = p
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, c) in cells.enumerated() {
            let d = min(1, abs(Double(i) - p))
            c.alphaValue = CGFloat(1 - 0.55 * d)
            c.setSaturation(1 - 0.5 * d)
        }
        CATransaction.commit()
        if !cells.isEmpty { needsLayout = true }
    }

    override func layout() {
        super.layout()
        let b = AircMetrics.Footer.button
        let y = (bounds.height - b) / 2
        library.frame = Self.libraryButtonFrame(columnHeight: bounds.height)
        plus.frame = NSRect(x: bounds.width - AircMetrics.Footer.buttonInset - b, y: y, width: b, height: b)
        let shows = feedbackEnabled && !hasProvisional
            && SpaceBarLayout.showsFeedback(sidebarWidth: Double(bounds.width), spaces: visibleSpaces)
        feedback.isHidden = !shows
        feedback.frame = NSRect(x: plus.frame.minX - CGFloat(SpaceBarLayout.feedbackButton), y: y, width: b, height: b)
        guard !reordering else { return }
        let region = SpaceBarLayout.region(sidebarWidth: Double(bounds.width), feedback: shows)
        let widths = SpaceBarLayout.cellWidths(count: cells.count, current: Int(position.rounded()), span: region.span)
        let total = widths.reduce(0, +)
        var x = CGFloat(region.x) + (CGFloat(region.span) - CGFloat(total)) / 2
        for (c, w) in zip(cells, widths) {
            c.frame = NSRect(x: x, y: (bounds.height - 34) / 2, width: CGFloat(w), height: 34)
            x += CGFloat(w)
        }
    }
}

/// The whole sidebar column: fixed header, paging Space pages, fixed footer.
final class SidebarView: NSView {
    weak var controller: WindowController?
    let header = SidebarHeaderView()
    let pager = SpacePagerView()
    let footer = SpaceBarView()
    /// SB-54: downloads and the media tray, above the footer (Media/SidebarTray.swift).
    let tray = SidebarTrayView()
    /// "New Airc Version Available", just above the footer (Browser/UpdateButton.swift).
    let update = UpdateButtonView()
    /// The Agents folder, above the tray, while agents work in this window's profile (Sidebar/SidebarAgents.swift).
    let agents = SidebarAgentsView()
    private(set) var hovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(pager)
        addSubview(header)
        addSubview(footer)
        addSubview(tray)
        addSubview(update)
        addSubview(agents)
        addSubview(header.agentPill)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView

    /// The "✦ <app> is using Airc" row under the header, while an outside app works (else 0).
    static let agentBarHeight: CGFloat = 24
    var agentBarSpace: CGFloat { header.agentPill.isHidden ? 0 : Self.agentBarHeight + 6 }

    func connect(_ c: WindowController) {
        controller = c
        header.controller = c
        pager.controller = c
        footer.controller = c
        update.controller = c
        c.installQuotePill()   // C06: Share Quote inside the URL field (Browser/SelectionShare.swift)
        agents.connect(c)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        header.frame = NSRect(x: 0, y: 0, width: w, height: AircMetrics.Sidebar.urlFieldTop)
        footer.frame = NSRect(x: 0, y: h - AircMetrics.Footer.height, width: w, height: AircMetrics.Footer.height)
        let u = update.height
        update.frame = NSRect(x: 0, y: h - AircMetrics.Footer.height - u, width: w, height: u)
        let t = tray.height
        tray.frame = NSRect(x: 0, y: h - AircMetrics.Footer.height - u - t, width: w, height: t)
        let a = agents.height
        agents.frame = NSRect(x: 0, y: h - AircMetrics.Footer.height - u - t - a, width: w, height: a)
        // Like Chrome's "controlled by automated software" bar, in the sidebar: under the header row (next to the traffic
        // lights, never over them), above the address field.
        let bar = agentBarSpace
        header.agentPill.frame = NSRect(x: 10, y: AircMetrics.Sidebar.urlFieldTop - 2, width: max(0, w - 20), height: Self.agentBarHeight)
        let top = AircMetrics.Sidebar.urlFieldTop + bar
        pager.frame = NSRect(x: 0, y: top, width: w, height: max(0, h - top - AircMetrics.Footer.height - u - t - a))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    func setHovered(_ h: Bool) {
        hovered = h
        pager.pages.forEach { $0.sidebarHovered = h }
    }

    // Swipes anywhere over the sidebar page Spaces, not only over the list.
    override func scrollWheel(with event: NSEvent) { pager.scrollWheel(with: event) }

    override func otherMouseDown(with event: NSEvent) { pager.otherMouseDown(with: event) }

    // MARK: W07: the inactive window's sidebar dims (Arc: "the sidebar dims slightly"; its glyphs "all dim")

    private var mainObservers: [NSObjectProtocol] = []
    private var accessibilityObservers: [NSObjectProtocol] = []
    /// What the sidebar's content shows at now: 1, or `inactiveOpacity` while the window isn't main.
    private(set) var dimmedTo: CGFloat = 1
    private var opacityCache: (ResolvedTheme, Bool, CGFloat)?

    /// How far the content fades while the window isn't main. Arc only says "dims slightly"; Airc's dim starts at the ink
    /// model's inactive share (0.85, `ResolvedTheme.inactiveInkFactor`) and is clamped per Space: the lowest opacity at
    /// which every sidebar ink role (text 4.5:1, secondary ink and icons 3:1, tertiary 2.4:1, the design system's
    /// floors) still meets its floor on the window and the selected and hovered rows, however the fade composites
    /// (`ResolvedTheme.sidebarInactiveOpacity`). Saturated Spaces, whose ink sits just above its floor, therefore dim
    /// only a little; light ones dim more. Under Increase Contrast nothing dims. Text, glyphs, icons and the selected row
    /// fade together, as Arc's do; the window background goes opaque and its grain to ¼ on its own (SpaceBackgroundView).
    static func inactiveOpacity(for theme: ResolvedTheme, increaseContrast: Bool = false) -> CGFloat {
        CGFloat(theme.sidebarInactiveOpacity(increaseContrast: increaseContrast))
    }

    private var inactiveOpacity: CGFloat {
        guard let theme = controller?.currentPalette.resolved else { return CGFloat(ResolvedTheme.inactiveInkFactor) }
        let increase = AircTranslucency.systemIncreasesContrast
        if let (t, i, v) = opacityCache, t == theme, i == increase { return v }
        let v = Self.inactiveOpacity(for: theme, increaseContrast: increase)
        opacityCache = (theme, increase, v)
        return v
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        mainObservers.forEach(NotificationCenter.default.removeObserver)
        mainObservers = []
        accessibilityObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        accessibilityObservers = []
        guard let window else { return }
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            mainObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateInactiveDim(animated: true) }
            })
        }
        // Increase Contrast switched on or off while the window is in the background.
        accessibilityObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateInactiveDim(animated: false) }
        })
        updateInactiveDim(animated: false)
    }

    /// Fades the content to the window's state on the background's timing (0.2 s ease-out), at once under Reduce
    /// Motion.
    func updateInactiveDim(animated: Bool) {
        let main = window?.isMainWindow ?? true
        let target = main ? 1 : inactiveOpacity
        guard abs(target - dimmedTo) > 0.001 else { return }
        dimmedTo = target
        let views: [NSView] = [header, pager, footer, tray, update, agents, header.agentPill]
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                views.forEach { $0.animator().alphaValue = target }
            }
        } else {
            views.forEach { $0.alphaValue = target }
        }
    }
}
