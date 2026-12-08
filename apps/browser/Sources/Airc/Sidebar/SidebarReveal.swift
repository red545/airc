// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit

/// SB-61: with the sidebar hidden, holding the pointer at the window's left edge (the right one with the sidebar on the
/// right, WIN-5) slides a floating sidebar over the page (spring 0.175 s, ζ 0.8). It leaves when the pointer moves
/// ~22 pt past it.
final class SidebarRevealController {
    private weak var controller: WindowController?
    private let edge = EdgeView()
    private let floating = NSView()
    private let floatingBackground = ThemeBackgroundView(theme: DesignTheme.default.resolved(systemIsDark: false))
    private(set) var isRevealed = false
    /// WIN-8: out and done sliding in; the traffic lights show on it then (WindowController.positionTrafficLights).
    private(set) var isAtRest = false
    /// Sliding in or away now (WindowMotion: the window's drag regions wait for it).
    var isMoving: Bool { isRevealed && !isAtRest }
    private var pending: DispatchWorkItem?
    private var monitor: Any?
    private var offset: CGFloat = 0   // 0 = shown, 1 = off to the side it comes from
    /// Out (`isRevealed`) but sliding away: the pointer coming back over the panel brings it back from where it is.
    private var isConcealing = false
    /// Menus being tracked now (the main menu, a context menu, a pop-up button's).
    private var menusOpen = 0
    private var menuObservers: [NSObjectProtocol] = []
    /// revealabels: where the panel is on screen (the frame `layout` gives it); mid-slide its view stays where it shows
    /// whole and its layer is moved by `panelShift` (WindowController.movesSidebarLayer).
    private var floatingDrawn: NSRect = .zero
    private var panelShift: CGFloat = 0
    /// A slide runs (the spring on `offset`).
    private var sliding = false
    var isShifted: Bool { panelShift != 0 }
    var shift: CGFloat { panelShift }
    #if AIRC_TESTING
    /// The checks (SidebarRightCheck.swift): the strip that reveals, and the floating panel, in the root view.
    var edgeFrame: NSRect { edge.isHidden ? .zero : edge.frame }
    var floatingFrame: NSRect { floatingDrawn }
    /// GestureFeelCheck (revealabels): how far the panel is drawn (its model layer, shift included) from where `offset`
    /// puts it, in points.
    var panelDrawnError: CGFloat? { floating.layer.map { abs($0.frame.minX - floatingDrawn.minX) } }
    /// The snapshots draw it over the page's picture while it's out.
    var floatingView: NSView? { isRevealed ? floating : nil }
    /// SidebarPolishCheck.swift: the strip itself (its mouseMoved is what arms the dwell), stand-ins for what a scripted
    /// run can't make real (it's never the key window, and the pointer is the owner's), and each dwell's verdict.
    var edgeView: NSView { edge }
    var testConditions: ((inout SidebarRevealGate.Conditions) -> Void)?
    private(set) var dwellVerdicts: [SidebarRevealGate.Refusal?] = []
    var isDwelling: Bool { pending.map { !$0.isCancelled } ?? false }
    /// GestureFeelCheck.swift: where the panel is (0 out, 1 away), whether it's sliding away, and the pointer test a
    /// scripted run feeds (its pointer is the owner's, so moves are handed in, in root-view points).
    var testOffset: Double { Double(offset) }
    var testConcealing: Bool { isConcealing }
    func testPointerMoved(to p: NSPoint) { pointerMoved(at: p) }
    #endif

    final class EdgeView: NSView {
        var onMove: (() -> Void)?
        var onExit: (() -> Void)?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        // Only a pointer that moves inside the strip reveals (a jump there does nothing).
        override func mouseMoved(with event: NSEvent) { onMove?() }
        override func mouseExited(with event: NSEvent) { onExit?() }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    init(controller: WindowController) {
        self.controller = controller
        controller.root.addSubview(edge)
        floating.wantsLayer = true
        floating.layer?.cornerRadius = AircMetrics.Sidebar.floatingRadius
        floating.layer?.cornerCurve = .continuous
        floating.layer?.masksToBounds = true
        floating.layer?.borderWidth = 0.5
        floating.addSubview(floatingBackground)
        floating.isHidden = true
        // Below the toast, like the docked sidebar: the cards and panels that go just below the toast (the downloads card,
        // the update question, a page's prompt at the URL field, Site Controls) show over the revealed sidebar, not under it.
        if controller.toast.superview === controller.root {
            controller.root.addSubview(floating, positioned: .below, relativeTo: controller.toast)
        } else {
            controller.root.addSubview(floating)
        }
        edge.onMove = { [weak self] in self?.armReveal() }
        edge.onExit = { [weak self] in self?.pending?.cancel() }
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                self?.menusOpen += 1
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.menusOpen = max(0, self.menusOpen - 1)
            },
        ]
    }

    deinit {
        menuObservers.forEach(NotificationCenter.default.removeObserver)
        // A window closed while its sidebar was revealed: its pointer monitor goes too.
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func layout() {
        guard let c = controller else { return }
        let b = c.root.bounds
        let top = c.fullScreen.topSafeInset   // WIN-3: below a notch in full screen
        edge.frame = c.mirroredForSidebar(NSRect(x: 0, y: top, width: DesignGaps.revealEdge, height: max(0, b.height - top)))
        edge.isHidden = !(c.sidebarHidden && c.sidebarFraction <= 0.001)
        let w = c.sidebarWidth
        let x = PixelSnap.round(AircMetrics.Sidebar.floatingInset - (w + AircMetrics.Sidebar.floatingInset + 4) * offset, in: c.root)
        let want = c.mirroredForSidebar(NSRect(x: x, y: top + AircMetrics.Sidebar.floatingInset, width: w,
                                               height: max(0, b.height - top - 2 * AircMetrics.Sidebar.floatingInset)))
        floatingDrawn = want
        let v = floating.frame
        if WindowController.movesSidebarLayer, sliding, isRevealed, v.size == want.size, v.minY == want.minY {
            shiftPanel(by: want.minX - v.minX)
        } else {
            placePanel(at: want)
        }
        floatingBackground.frame = floating.bounds
        if isRevealed { c.sidebar.frame = floating.bounds }
        // The downloads card and the update question sit above the sidebar's footer while it shows, this one too: they
        // follow it in and out.
        MediaLibrary.shared.layoutPrompts()
        UpdateCenter.shared.confirm?.layoutInWindow()
    }

    // MARK: Moving the panel by its layer (revealabels; see WindowController.movesSidebarLayer)

    private func shiftPanel(by d: CGFloat) {
        floating.layer?.setAffineTransform(d == 0 ? .identity : CGAffineTransform(translationX: d, y: 0))
        panelShift = d
    }

    private func placePanel(at frame: NSRect) {
        if panelShift != 0 || floating.layer?.affineTransform().isIdentity == false { shiftPanel(by: 0) }
        if floating.frame != frame { floating.frame = frame }
    }

    /// A slide starts: the view goes where the panel shows whole, its layer keeps drawing it where it is.
    private func anchorForSlide() {
        guard WindowController.movesSidebarLayer, let c = controller else { return }
        let drawn = floating.frame.minX + panelShift
        let b = c.root.bounds, top = c.fullScreen.topSafeInset, inset = AircMetrics.Sidebar.floatingInset
        let shown = c.mirroredForSidebar(NSRect(x: inset, y: top + inset, width: c.sidebarWidth, height: max(0, b.height - top - 2 * inset)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if floating.frame != shown { floating.frame = shown }
        floatingBackground.frame = floating.bounds
        shiftPanel(by: drawn - shown.minX)
        CATransaction.commit()
    }

    /// Puts the panel's view where its layer shows it (WindowController.placeShiftedSidebar).
    func placeShiftedPanel() {
        guard panelShift != 0 || floating.layer?.affineTransform().isIdentity == false else { return }
        placePanel(at: floatingDrawn)
    }

    private func armReveal() {
        guard let c = controller, c.sidebarHidden, !isRevealed, pending == nil || pending!.isCancelled else { return }
        let work = DispatchWorkItem { [weak self] in self?.dwellEnded() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + DesignGaps.revealDelay, execute: work)
    }

    /// The dwell is over: reveal only if what started it still holds (SB-61). The window may have lost key, the pointer
    /// may have left without an exit event (a jump, a window on top), ⌘S may have shown the sidebar, a sheet or menu
    /// may have come up, or a press may have turned into a drag.
    private func dwellEnded() {
        pending = nil
        guard let c = controller else { return }
        let p = c.root.convert(c.window.mouseLocationOutsideOfEventStream, from: nil)
        let now = SidebarRevealGate.Conditions(
            windowIsKey: c.window.isKeyWindow,
            sidebarHidden: c.sidebarHidden && c.sidebarFraction <= 0.001,
            alreadyRevealed: isRevealed,
            pointerInStrip: !edge.isHidden && edge.frame.insetBy(dx: -1, dy: 0).contains(p),
            sheetOrModal: c.window.attachedSheet != nil || NSApp.modalWindow != nil,
            menuOpen: menusOpen > 0,
            mouseButtonDown: NSEvent.pressedMouseButtons != 0)
        #if AIRC_TESTING
        var conditions = now
        testConditions?(&conditions)
        let refusal = SidebarRevealGate.refusal(conditions)
        dwellVerdicts.append(refusal)
        #else
        let refusal = SidebarRevealGate.refusal(now)
        #endif
        if refusal == nil { reveal() }
    }

    func reveal() {
        guard let c = controller else { return }
        // Sliding away and the pointer is back: it turns round from where it is, at the speed it has (Q03).
        if isRevealed, isConcealing { return comeBack() }
        guard !isRevealed else { return }
        pending = nil
        c.placeShiftedSidebar()
        isRevealed = true
        isConcealing = false
        let space = c.store.space(c.currentSpaceID) ?? c.store.selectedSpace
        floatingBackground.show(c.palette(for: space).resolved)
        floating.layer?.borderColor = c.palette(for: space).separator.cgColor
        floating.isHidden = false
        c.sidebar.removeFromSuperview()
        floating.addSubview(c.sidebar)
        offset = 1
        layout()
        c.positionTrafficLights()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] e in
            self?.pointerMoved(e)
            return e
        }
        slide(to: 0)
    }

    /// Springs the panel to `target` (0 out, 1 away) from where it is, at the speed it already has. Reduce Motion: no
    /// slide, it's there at once and the change cross-fades in 150 ms (as ⌘S does).
    private func slide(to target: CGFloat) {
        guard let c = controller else { return }
        let showing = target == 0
        let done: () -> Void = { [weak self] in
            guard let self else { return }
            self.endSlide()
            if showing {
                guard self.isRevealed, !self.isConcealing, self.monitor != nil else { return }
                self.isAtRest = true
                self.controller?.positionTrafficLights()
            } else {
                self.finish()
            }
        }
        if onMain({ AircMotion.prefersReducedMotion }), !MotionBaseline.on {
            c.sidebar.stopAnimatorSpring()
            sliding = false
            offset = target
            layout()
            c.root.layer?.add(AircMotion.crossfadeTransition(), forKey: kCATransition)
            done()
            return
        }
        sliding = true
        anchorForSlide()
        c.sidebar.animatorSpring(from: Double(offset), to: Double(target), spring: Spring(showing ? AircSpring.reveal : AircSpring.conceal),
                                 velocity: c.sidebar.animatorSpringVelocity) { [weak self] v in
            self?.offset = CGFloat(v)
            self?.layout()
        } completion: { done() }
    }

    /// The slide is over (or stopped): the panel's view takes its place.
    private func endSlide() {
        sliding = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeShiftedPanel()
        CATransaction.commit()
    }

    /// The pointer came back over the panel while it slid away.
    private func comeBack() {
        guard controller != nil, isRevealed, isConcealing, !MotionBaseline.on else { return }
        isConcealing = false
        pending = nil
        slide(to: 0)
    }

    private func pointerMoved(_ e: NSEvent) {
        guard let c = controller, isRevealed, e.window === c.window else { return }
        pointerMoved(at: c.root.convert(e.locationInWindow, from: nil))
    }

    private func pointerMoved(at p: NSPoint) {
        guard let c = controller, isRevealed else { return }
        if isConcealing {
            // Back over what's still showing of the panel (or the edge strip): it turns round.
            let shown = floatingDrawn.intersection(c.root.bounds)
            let strip = c.mirroredForSidebar(NSRect(x: 0, y: 0, width: DesignGaps.revealEdge, height: c.root.bounds.height))
            if (!shown.isEmpty && shown.contains(p)) || strip.contains(p) { comeBack() }
            return
        }
        // The downloads card is wider than a narrow sidebar: the pointer on it (or on the update question) keeps it out.
        let cards = [MediaLibrary.shared.promptView as NSView?, UpdateCenter.shared.confirm as NSView?].compactMap { $0 }
        let away = c.sidebarOnRight ? p.x < floatingDrawn.minX - AircMetrics.Sidebar.floatingKeepAlive
            : p.x > floatingDrawn.maxX + AircMetrics.Sidebar.floatingKeepAlive
        if away, !cards.contains(where: { $0.superview === c.root && $0.frame.contains(p) }) { hide() }
    }

    func hide() {
        guard let c = controller, isRevealed, !isConcealing else { return }
        // The pointer monitor stays while it slides away, so the pointer coming back can bring it back.
        isConcealing = true
        isAtRest = false
        c.positionTrafficLights()
        slide(to: 1)
    }

    /// ⌘S while revealed docks at once (Arc ref §2.10).
    func dock() {
        guard let c = controller, isRevealed else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        c.sidebar.stopAnimatorSpring()
        endSlide()
        finish()
        c.sidebarHidden = false
        c.sidebarFraction = 1
        c.store.updateWindowState { $0.sidebarHidden = false }
        c.layoutRoot()
        c.positionTrafficLights()
    }

    private func finish() {
        guard let c = controller else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        c.sidebar.stopAnimatorSpring()
        endSlide()
        isRevealed = false
        isConcealing = false
        isAtRest = false
        floating.isHidden = true
        c.sidebar.removeFromSuperview()
        c.root.addSubview(c.sidebar, positioned: .below, relativeTo: c.toast)
        c.layoutRoot()
        c.positionTrafficLights()
    }
}

extension NSView {
    /// A spring on one value, driven per frame. One per view: a new one replaces the running one (which never
    /// completes), so two can't fight over the value. A display link keeps its animator alive, so an animator made per
    /// call kept the old spring writing every frame next to the new one.
    func animatorSpring(from: Double, to: Double, spring: Spring, velocity: Double = 0, update: @escaping (Double) -> Void,
                        completion: (() -> Void)? = nil) {
        let a = (MotionBaseline.on ? nil : objc_getAssociatedObject(self, &animatorKey) as? FrameAnimator) ?? {
            let made = FrameAnimator(view: self)
            objc_setAssociatedObject(self, &animatorKey, made, .OBJC_ASSOCIATION_RETAIN)
            return made
        }()
        a.spring("v", from: from, to: to, velocity: velocity, spring: spring, epsilon: 0.002, update: update, completion: completion)
    }

    /// The running `animatorSpring`'s speed now (units per second); 0 when none runs.
    var animatorSpringVelocity: Double { (objc_getAssociatedObject(self, &animatorKey) as? FrameAnimator)?.velocity("v") ?? 0 }

    /// Stops the running `animatorSpring` where it is, without its completion.
    func stopAnimatorSpring() { (objc_getAssociatedObject(self, &animatorKey) as? FrameAnimator)?.cancel("v") }
}

private var animatorKey = 0

/// The sidebar's inner edge (its right one, its left one with the sidebar on the right): drag to resize (164–500), past
/// the minimum hides it (as soon as the drag goes below it, as in Arc), double-click resets (WIN-4).
final class SidebarResizeHandle: NSView {
    weak var controller: WindowController?

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let c = controller, let window else { return }
        if event.clickCount == 2 {
            c.setSidebarWidth(AircMetrics.Sidebar.defaultWidth)
            return
        }
        let startX = event.locationInWindow.x
        let startWidth = c.sidebarWidth
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if e.type == .leftMouseUp { break }
            let w = startWidth + (e.locationInWindow.x - startX) * (c.sidebarOnRight ? -1 : 1)
            if SidebarResize.hides(proposedWidth: Double(w), minWidth: Double(AircMetrics.Sidebar.minWidth)) {
                if !c.sidebarHidden { c.toggleSidebar() }
                break
            }
            c.setSidebarWidth(w)
        }
    }
}
