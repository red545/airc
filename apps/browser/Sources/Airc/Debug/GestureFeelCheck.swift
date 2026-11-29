// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AircDesign
import AircKit
import AppKit
import QuartzCore

/// `--script gesturefeel` (Q03, W08), both engines: interrupted motion, measured frame by frame on the display's own
/// refresh. Every case runs a short program, one action per display frame, and samples what that frame's commit puts on
/// screen, after every display-link callback of the frame has run (a run-loop observer just before Core Animation's
/// commit, so the app's own animators have all stepped, whatever order their links fire in): the Space pager's fractional page (its Core Animation presentation during a key's
/// slide), the docked sidebar's fraction (⌘S), the floating sidebar's offset (the edge reveal). Swipes are fed to the
/// pager's `track` one event per frame, as the trackpad delivers them (posted events carry no trackpad phases); the
/// reveal's pointer is handed in (a scripted run's pointer is the owner's).
///
/// What it checks, Arc's feel (docs/research/arc_behavior_spec.md §§3.3, 6):
/// - a swipe reversed at 30, 60 and 90 % of a page and let go while it moves back settles on the Space it started
///   from, in the finger's direction, never with a jump;
/// - a quick second swipe that catches the first one's settle carries on to the next Space, from where the pages are;
/// - a key slide turned round halfway (⌃→ then ⌃←), ⌘S pressed again mid-slide and the floating sidebar told to leave
///   while it slides in all *bend*: the first frame after the interruption still moves the old way (the speed it had is
///   carried into the new spring or curve) instead of snapping into reverse; a same-way interruption doesn't dip;
/// - a Space switch during ⌘S and during a released swipe's settle, a finger catching a key slide;
/// - the floating sidebar sliding away turns back when the pointer returns over it;
/// - haptics only at thresholds: none for any of the above (Arc has none for Space swipes, §3.3), exactly one per
///   crossing of the pull-to-create detent, none for jitter inside its 3 pt hysteresis;
/// - Reduce Motion: the floating reveal, a key slide, a released swipe and ⌘S don't move, they change at once.
/// Frame timing (late frames, gaps over 1.5 refresh intervals) is measured for every case and reported, not asserted.
/// Results go to `gesturefeel.json` and the log. `AIRC_GESTURE_BASELINE=1` runs the same cases with the fixes off
/// (MotionBaseline), for before/after numbers from one binary. Synthetic Spaces and rows only.
extension SnapshotRunner {
    func gestureFeelScenario() {
        let engine = app?.engine.name ?? "?"
        let clock = FrameClock()
        let haptics = GestureFeelHaptics()
        var report: [String: Any] = ["engine": engine, "baseline": MotionBaseline.on]
        var cases: [[String: Any]] = []
        var spaces: [String] = []
        let tag = "gesturefeel \(engine)\(MotionBaseline.on ? " (baseline)" : "")"
        func ok(_ pass: Bool, _ what: String) { check(pass, "\(tag): " + what) }
        var pager: SpacePagerView { c.sidebar.pager }

        // MARK: Programs

        /// One case: `frames` run one per display frame (a frame returning false runs again next frame: a wait), each
        /// followed by a sample of `read` (what that frame's commit shows), then `tail` seconds more. `verify` gets the
        /// trace.
        func program(_ name: String, read: @escaping (CFTimeInterval) -> Double, frames: [GestureFeelFrame], tail: Double = 0.6,
                     verify: @escaping (GestureFeelTrace) -> [String: Any]) {
            step { [self] done in
                guard clock.isTicking else {
                    note("FAIL-ENV \(tag): \(name): no display frames (display asleep, window off screen or covered)")
                    return done()
                }
                let trace = GestureFeelTrace()
                let tapsBefore = haptics.total + pager.detentHaptics
                var i = 0
                var finishedAt: CFTimeInterval?
                let deadline = CACurrentMediaTime() + 4
                let envBefore = framesEnvironmentProblem()
                // Each frame: the display link marks it, then once every display-link callback of that frame has run
                // (the app's animators included, in whatever order), a run-loop observer just before Core Animation's
                // commit runs the frame's action and samples what that commit will put on screen.
                var frameTime: CFTimeInterval?
                var running = true
                var observer: CFRunLoopObserver?
                clock.everyFrame { t in frameTime = t; return running }
                observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_000_000) { [self] _, _ in
                    guard running, let t = frameTime else { return }
                    frameTime = nil
                    if i < frames.count {
                        if frames[i](trace) { i += 1 }
                        if i == frames.count { finishedAt = t }
                    }
                    trace.t.append(t)
                    // Read for the time this frame's commit is shown (the next vsync).
                    trace.x.append(read(t + (clock.interval ?? 1.0 / 120)))
                    let end = finishedAt.map { t >= $0 + tail } ?? (t > deadline)
                    if end {
                        running = false
                        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
                        trace.haptics = haptics.total + pager.detentHaptics - tapsBefore
                        trace.environment = envBefore ?? framesEnvironmentProblem()
                        trace.timedOut = finishedAt == nil
                        var entry = verify(trace)
                        entry["case"] = name
                        entry["late_frames"] = trace.lateFrames(interval: clock.interval ?? 1.0 / 120)
                        entry["frames"] = trace.x.count
                        entry["haptics"] = trace.haptics
                        // The raw samples (ms from the first vsync, value), for plots and the report.
                        entry["samples"] = zip(trace.t, trace.x).map { [FrameStats.round2(($0.0 - (trace.t.first ?? 0)) * 1000), ($0.1 * 10000).rounded() / 10000] }
                        entry["marks"] = trace.marks
                        entry["environment"] = trace.environment ?? NSNull()
                        if trace.timedOut { ok(false, "\(name): the program didn't finish in 4 s") }
                        cases.append(entry)
                        note("gesturefeel: \(name) " + GestureFeelTrace.describe(entry))
                        DispatchQueue.main.async { done() }
                    }
                }
                if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
            }
        }

        func idle(_ n: Int) -> [GestureFeelFrame] { Array(repeating: { _ in true }, count: n) }
        func act(_ mark: String? = nil, _ body: @escaping () -> Void) -> GestureFeelFrame {
            { trace in if let mark { trace.mark(mark) }; body(); return true }
        }
        func until(_ mark: String? = nil, _ condition: @escaping () -> Bool, _ body: @escaping () -> Void = {}) -> GestureFeelFrame {
            { trace in
                guard condition() else { return false }
                if let mark { trace.mark(mark) }
                body()
                return true
            }
        }
        /// A finger on the trackpad: one move per frame, in points (negative toward later Spaces; worked out when the
        /// frame runs, from the sidebar's width then), then lifted.
        func swipe(_ dxs: [GestureFeelDelta], lift: NSEvent.Phase = .ended, mark: String? = nil, liftMark: String? = nil) -> [GestureFeelFrame] {
            var out: [GestureFeelFrame] = []
            for (k, dx) in dxs.enumerated() {
                let phase: NSEvent.Phase = k == 0 ? .began : .changed
                out.append(act(k == 0 ? mark : nil) { [self] in pager.track(phase: phase, momentum: [], dx: dx(), dy: 0, precise: true) })
            }
            out.append(act(liftMark) { [self] in pager.track(phase: lift, momentum: [], dx: 0, dy: 0, precise: true) })
            return out
        }
        func pages(_ fraction: CGFloat, frames n: Int, forward: Bool = true) -> [GestureFeelDelta] {
            Array(repeating: { [self] in (forward ? -1 : 1) * fraction * pager.pageWidth / CGFloat(n) / CGFloat(SwipePaging.trackingRatio) }, count: n)
        }
        func points(_ n: Int, _ dx: @escaping (CGFloat) -> CGFloat) -> [GestureFeelDelta] {
            Array(repeating: { [self] in dx(pager.pageWidth) }, count: n)
        }
        /// Back to Space `i` at rest, sidebar docked, nothing revealed, Reduce Motion off.
        func reset(_ i: Int = 0) {
            run { [self] in
                MainActor.assumeIsolated { AircMotion.reduceMotionOverride = nil }
                if c.revealController?.isRevealed == true { c.revealController?.dock() }
                c.animator.cancel("sidebar")
                c.sidebarHidden = false
                c.sidebarFraction = 1
                c.layoutRoot()
                c.switchToSpace(spaces[i], animated: false)
                c.root.layoutSubtreeIfNeeded()
            }
            wait(0.35)
        }
        var currentIndex: Int { spaces.firstIndex(of: c.currentSpaceID) ?? -1 }
        /// What the frame shows: the pager solved for the frame's display time (a Core Animation slide's presentation
        /// layer reads "now" and lags just after a slide starts), the sidebar fraction and the reveal offset as set.
        let position: (CFTimeInterval) -> Double = { [unowned self] t in self.c.sidebar.pager.onScreenPosition(at: t) }
        let positionNow: () -> Double = { position(CACurrentMediaTime()) }
        let fraction: (CFTimeInterval) -> Double = { [unowned self] _ in Double(self.c.sidebarFraction) }
        let revealOffset: (CFTimeInterval) -> Double = { [unowned self] _ in self.c.revealController?.testOffset ?? -1 }

        // MARK: Setup

        run { [self] in
            let store = c.store
            do {
                let home = store.selectedSpace.id
                try store.updateSpace(home) { $0.name = "Home" }
                let profile = store.selectedSpace.profileID
                let work = try store.createSpace(name: "Work", icon: .emoji("💼"), theme: DesignTheme.preset("sky")!.model,
                                                 profileID: profile, after: home)
                let side = try store.createSpace(name: "Side", icon: .emoji("🌱"), theme: DesignTheme.preset("mint")!.model,
                                                 profileID: profile, after: work.id)
                spaces = [home, work.id, side.id]
                for (k, s) in spaces.enumerated() {
                    try pin(Self.page("Pinned \(k)"), title: "Pinned \(k)", icon: nil, space: s)
                    for j in 1...3 { _ = try store.openTab(url: Self.page("Today \(k).\(j)"), inSpace: s, activate: false, title: "Today \(k).\(j)") }
                }
                c.reloadAll(animated: false)
                c.switchToSpace(home, animated: false)
                AppPersonalization.testHapticPerformer = haptics
                clock.start(on: c.root)
                report["haptics_setting_on"] = AppPersonalization.haptics
                report["load"] = Self.loadAverage()
                report["environment_start"] = framesEnvironment()
                note("gesturefeel: window key \(c.window.isKeyWindow), app active \(NSApp.isActive), screen locked \(Self.screenLocked), "
                     + "haptics setting \(AppPersonalization.haptics), baseline \(MotionBaseline.on)")
            } catch {
                ok(false, "seeding the Spaces and rows (\(error))")
            }
        }
        wait(1.0)
        run { [self] in report["refresh_hz"] = clock.refreshHz.map(FrameStats.round2) ?? NSNull() }

        // MARK: Swipes reversed mid-way, let go while moving back

        for f in [0.3, 0.6, 0.9] as [CGFloat] {
            reset(0)
            let out = Int((f * 24).rounded())
            // Out at a page per 24 frames, back the same speed for 6 frames, lifted while still moving back.
            program("swipe reversed at \(Int(f * 100)) %", read: position,
                    frames: swipe(pages(f, frames: out) + pages(0.25, frames: 6, forward: false), mark: "down", liftMark: "lift")) { [self] tr in
                // The reversal: the first frame that moves back.
                let reverse = (tr.marks["down"] ?? 0) + out
                tr.marks["reverse"] = reverse
                let peak = tr.x.max() ?? 0
                let lift = tr.turn(at: "lift")
                let endOK = abs((tr.x.last ?? -1) - 0) < 0.002 && currentIndex == 0
                ok(endOK, String(format: "swipe reversed at %d %% settles back on the first Space (end %.4f, Space %d)", Int(f * 100), tr.x.last ?? -1, currentIndex))
                ok(abs(peak - Double(f)) < 0.03, String(format: "swipe reversed at %d %%: the pages followed the finger out to %.3f", Int(f * 100), peak))
                if let lift {
                    ok(lift.continues, String(format: "swipe reversed at %d %%: the settle carries on in the finger's direction at release (%.2f → %.2f pages/s)",
                                              Int(f * 100), lift.vBefore, lift.vAfter))
                    ok(lift.jump < 2.2, String(format: "swipe reversed at %d %%: no jump at release (speed ratio %.2f)", Int(f * 100), lift.jump))
                    ok(lift.stepAt >= 0.6 * abs(lift.vBefore),
                       String(format: "swipe reversed at %d %%: no held frame at the lift, the frame drawn then moves on (%.2f → %.2f pages/s)",
                              Int(f * 100), lift.vBefore, lift.stepAt))
                    ok(abs(lift.vAfter) >= 0.6 * abs(lift.vBefore),
                       String(format: "swipe reversed at %d %%: no dead stop at release, the settle starts at the finger's speed (%.2f → %.2f pages/s)",
                              Int(f * 100), lift.vBefore, lift.vAfter))
                }
                ok(tr.haptics == 0, "swipe reversed at \(Int(f * 100)) %: no haptic (Arc has none for Space swipes), got \(tr.haptics)")
                return ["peak": FrameStats.round2(peak), "release": lift?.json ?? [:], "end": tr.x.last ?? -1, "space": currentIndex,
                        "reversal": tr.turn(at: "reverse")?.json ?? [:]]
            }
        }

        // MARK: Rapid double swipe

        for (name, first, gap) in [("early", 0.25 as CGFloat, 0), ("late", 0.6 as CGFloat, 6)] {
            reset(0)
            let firstFrames = Int((first * 24).rounded())
            program("double swipe, caught \(name)", read: position,
                    frames: swipe(pages(first, frames: firstFrames)) + idle(gap) + swipe(pages(0.9, frames: 20), mark: "catch")) { [self] tr in
                // The catch's first finger move shows in the sample right after it.
                let caught = tr.marks["catch"].map { k in k >= 1 && k < tr.x.count ? abs(tr.x[k] - tr.x[k - 1]) : 1 } ?? 1
                let finger = Double(0.9 / 20)
                // The settle's own motion in that frame: about the finger's speed of the frames before the lift frame.
                let speed = tr.marks["catch"].map { max(abs(tr.v($0 - 1)), abs(tr.v($0 - 2)), abs(tr.v($0 - 3))) } ?? 0
                // Caught before the half-way point the finger still drags the pages past the next Space (1:1), to the
                // one after: not stopped at the next Space because the swipe was counted from the page it caught.
                let peak = tr.x.max() ?? 0
                if name == "early" {
                    ok(peak >= 1.1, String(format: "double swipe, caught early: the pages follow the finger past the next Space (to %.3f)", peak))
                }
                // Over the catch's own frame, however long it was (a late frame carries more of the settle).
                let dt = tr.marks["catch"].map { $0 >= 1 && $0 < tr.t.count ? tr.t[$0] - tr.t[$0 - 1] : 1.0 / 120 } ?? 1.0 / 120
                ok(caught <= finger + speed * dt * 1.5 + 0.01,
                   String(format: "double swipe, caught %@: the finger picks the pages up where they are (moved %.3f, finger %.3f)", name, caught, finger))
                let endOK = abs((tr.x.last ?? -1) - 2) < 0.002 && currentIndex == 2
                ok(endOK, String(format: "double swipe, caught %@: two swipes, two Spaces (end %.4f, Space %d)", name, tr.x.last ?? -1, currentIndex))
                ok(tr.haptics == 0, "double swipe, caught \(name): no haptic, got \(tr.haptics)")
                return ["catch_step": FrameStats.round2(caught * 1000) / 1000, "end": tr.x.last ?? -1, "space": currentIndex,
                        "peak": FrameStats.round2(peak)]
            }
        }

        // MARK: Key slides interrupted

        reset(0)
        program("⌃→ turned round by ⌃← mid-slide", read: position,
                frames: [act { [self] in c.switchSpace(offset: 1) }] + [until("turn", { positionNow() >= 0.3 }) { [self] in c.switchSpace(offset: -1) }]) { [self] tr in
            let turn = tr.turn(at: "turn")
            ok(turn?.continues == true, String(format: "⌃→ turned round mid-slide bends: still moving on in the next frame (%.2f → %.2f pages/s)",
                                                turn?.vBefore ?? 0, turn?.vAfter ?? 0))
            ok(abs((tr.x.last ?? -1) - 0) < 0.002 && currentIndex == 0, String(format: "⌃→ turned round ends on the first Space (%.4f)", tr.x.last ?? -1))
            let carried = pager.lastCarriedVelocity
            if !MotionBaseline.on, let turn {
                ok(carried > 0 && abs(carried - turn.vBefore) <= max(0.5 * abs(turn.vBefore), 1),
                   String(format: "⌃← carries the slide's speed (%.2f pages/s; on screen %.2f)", carried, turn.vBefore))
            }
            ok(tr.directionChanges(after: tr.marks["turn"] ?? 0) <= 2, "⌃→ turned round: one turn, no back-and-forth (\(tr.directionChanges(after: tr.marks["turn"] ?? 0)) direction changes)")
            ok(tr.haptics == 0, "key slides: no haptic, got \(tr.haptics)")
            return ["turn": turn?.json ?? [:], "carried": FrameStats.round2(carried), "overshoot": FrameStats.round2((tr.x.max() ?? 0) - 0.3),
                    "end": tr.x.last ?? -1]
        }
        reset(0)
        program("⌃→ twice", read: position,
                frames: [act { [self] in c.switchSpace(offset: 1) }] + [until("again", { positionNow() >= 0.3 }) { [self] in c.switchSpace(offset: 1) }]) { [self] tr in
            let turn = tr.turn(at: "again")
            ok((turn?.vAfter ?? 0) >= 0.6 * (turn?.vBefore ?? 1), String(format: "⌃→ twice: no dip at the second press (%.2f → %.2f pages/s)",
                                                                       turn?.vBefore ?? 0, turn?.vAfter ?? 0))
            ok(abs((tr.x.last ?? -1) - 2) < 0.002 && currentIndex == 2, String(format: "⌃→ twice ends two Spaces on (%.4f)", tr.x.last ?? -1))
            return ["turn": turn?.json ?? [:], "end": tr.x.last ?? -1]
        }
        reset(0)
        program("finger catches a key slide", read: position,
                frames: [act { [self] in c.switchSpace(offset: 1) }] + idle(3) + swipe(pages(0.1, frames: 4), mark: "catch")) { [self] tr in
            let k = tr.marks["catch"] ?? 1
            let moved = k >= 1 && k < tr.x.count ? abs(tr.x[k] - tr.x[k - 1]) : 1
            let dt = k >= 1 && k < tr.t.count ? tr.t[k] - tr.t[k - 1] : 1.0 / 120
            ok(moved <= 0.1 / 4 + abs(tr.v(k - 1)) * dt * 1.5 + 0.01, String(format: "a finger catching a key slide holds it where it is on screen (moved %.3f)", moved))
            ok(abs((tr.x.last ?? -1).rounded() - (tr.x.last ?? -1)) < 0.002, String(format: "the caught slide settles on a page (%.4f)", tr.x.last ?? -1))
            return ["catch_step": FrameStats.round2(moved * 1000) / 1000, "end": tr.x.last ?? -1, "space": currentIndex]
        }
        reset(0)
        program("⌃→ during a released swipe's settle", read: position,
                frames: swipe(pages(0.6, frames: 14)) + [until("key", { positionNow() >= 0.75 }) { [self] in c.switchSpace(offset: 1) }]) { [self] tr in
            let turn = tr.turn(at: "key")
            ok((turn?.vAfter ?? 0) >= 0.6 * (turn?.vBefore ?? 1), String(format: "⌃→ during a swipe's settle: no dip (%.2f → %.2f pages/s)",
                                                                       turn?.vBefore ?? 0, turn?.vAfter ?? 0))
            ok(abs((tr.x.last ?? -1) - 2) < 0.002 && currentIndex == 2, String(format: "⌃→ during a swipe's settle ends on the third Space (%.4f)", tr.x.last ?? -1))
            ok(tr.jumpFree(after: tr.marks["key"] ?? 0), "⌃→ during a swipe's settle: no jump")
            return ["turn": turn?.json ?? [:], "end": tr.x.last ?? -1]
        }

        // MARK: ⌘S interrupted, and a Space switch during it

        for (name, startHidden) in [("hide turned round by ⌘S", false), ("show turned round by ⌘S", true)] {
            reset(0)
            if startHidden {
                run { [self] in c.sidebarHidden = true; c.sidebarFraction = 0; c.layoutRoot() }
                wait(0.3)
            }
            let mid: () -> Bool = startHidden ? { fraction(0) >= 0.5 } : { fraction(0) <= 0.5 }
            program(name, read: fraction, frames: [act { [self] in c.toggleSidebar() }, until("turn", mid) { [self] in c.toggleSidebar() }]) { [self] tr in
                let turn = tr.turn(at: "turn")
                let target: Double = startHidden ? 0 : 1
                ok(turn?.continues == true, String(format: "⌘S %@: bends, still moving on in the next frame (%.2f → %.2f /s)", name, turn?.vBefore ?? 0, turn?.vAfter ?? 0))
                ok(abs((tr.x.last ?? -1) - target) < 0.001, String(format: "⌘S %@: ends where the second press sent it (%.3f)", name, tr.x.last ?? -1))
                ok(tr.x.allSatisfy { $0 >= -0.0001 && $0 <= 1.0001 }, "⌘S \(name): stays between hidden and shown")
                let settle = tr.settleTime(after: tr.marks["turn"] ?? 0, target: target, tolerance: 0.002)
                ok(tr.haptics == 0, "⌘S: no haptic, got \(tr.haptics)")
                return ["turn": turn?.json ?? [:], "settle_ms": settle.map { FrameStats.round2($0 * 1000) } ?? NSNull(), "end": tr.x.last ?? -1]
            }
        }
        reset(0)
        program("⌃→ during ⌘S", read: position,
                frames: [act { [self] in c.toggleSidebar() }] + idle(3) + [act("key") { [self] in c.switchSpace(offset: 1) }]) { [self] tr in
            ok(abs((tr.x.last ?? -1) - 1) < 0.002 && currentIndex == 1 && c.sidebarFraction <= 0.001,
               String(format: "⌃→ during ⌘S: the Space changes and the sidebar still hides (page %.4f, sidebar %.3f)", tr.x.last ?? -1, Double(c.sidebarFraction)))
            return ["end": tr.x.last ?? -1, "sidebar": Double(c.sidebarFraction)]
        }

        // MARK: The floating sidebar (edge reveal) interrupted

        func hideDocked() {
            run { [self] in
                c.animator.cancel("sidebar")
                c.sidebarHidden = true
                c.sidebarFraction = 0
                c.store.updateWindowState { $0.sidebarHidden = true }
                c.layoutRoot()
                c.revealController?.layout()
            }
            wait(0.3)
        }
        reset(0)
        hideDocked()
        program("reveal sent away mid-slide", read: revealOffset,
                frames: [act { [self] in c.revealController?.reveal() }, until("turn", { revealOffset(0) <= 0.5 }) { [self] in c.revealController?.hide() }]) { [self] tr in
            let turn = tr.turn(at: "turn")
            ok(turn?.continues == true, String(format: "the reveal sent away mid-slide bends (%.2f → %.2f /s)", turn?.vBefore ?? 0, turn?.vAfter ?? 0))
            let changes = tr.directionChanges(after: tr.marks["turn"] ?? 0)
            ok(changes <= 2, "the reveal sent away: one spring, one turn (\(changes) direction changes)")
            ok(tr.jumpFree(after: tr.marks["turn"] ?? 0), "the reveal sent away: no jump while it turns and leaves")
            ok(c.revealController?.isRevealed == false, "the reveal sent away is gone at the end")
            ok(tr.haptics == 0, "the reveal: no haptic, got \(tr.haptics)")
            return ["turn": turn?.json ?? [:], "direction_changes": changes, "end": tr.x.last ?? -1]
        }
        reset(0)
        hideDocked()
        program("slide-away turned back by the pointer", read: revealOffset,
                frames: [act { [self] in c.revealController?.reveal() }, until(nil, { [self] in c.revealController?.isAtRest == true }) {},
                         act { [self] in c.revealController?.hide() },
                         until("back", { revealOffset(0) >= 0.4 }) { [self] in
                    guard let r = c.revealController else { return }
                    let shown = r.floatingFrame.intersection(c.root.bounds)
                    r.testPointerMoved(to: NSPoint(x: shown.midX, y: shown.midY))
                }]) { [self] tr in
            let turn = tr.turn(at: "back")
            let r = c.revealController
            let back = r?.isRevealed == true && r?.testConcealing == false && abs(r?.testOffset ?? 1) < 0.003
            ok(back, String(format: "the pointer back over the sliding-away panel brings it back (offset %.3f, out %@)", r?.testOffset ?? -1,
                            String(describing: r?.isRevealed)))
            if back { ok(turn?.continues == true, String(format: "it turns round from its speed (%.2f → %.2f /s)", turn?.vBefore ?? 0, turn?.vAfter ?? 0)) }
            return ["turn": turn?.json ?? [:], "came_back": back, "end": tr.x.last ?? -1]
        }

        // MARK: Haptics at the pull-to-create detent

        reset(2)
        run { [self] in haptics.reset() }
        /// Finger travel past the last Space that shows `pull` points of pull (the rubber band's inverse).
        func travel(_ pull: Double, _ w: CGFloat) -> CGFloat { CGFloat(SwipeOverscroll.fingerTravel(forPull: pull, pageWidth: Double(w))) }
        let ready = SwipeOverscroll.detent + 1.5, inside = SwipeOverscroll.detent - 1.0
        let disarmed = SwipeOverscroll.detent - SwipeOverscroll.hysteresis - 2
        var detentDeltas = points(10) { -travel(ready, $0) / 10 }
        for k in 0..<6 { detentDeltas += points(1) { (k % 2 == 0 ? 1 : -1) * (travel(ready, $0) - travel(inside, $0)) } }  // inside the hysteresis: no new tick
        detentDeltas += points(4) { (travel(ready, $0) - travel(disarmed, $0)) / 4 }    // back under it: disarmed
        detentDeltas += points(4) { -(travel(ready, $0) - travel(disarmed, $0)) / 4 }   // out again: the second crossing
        program("pull-to-create detent, jitter and a second crossing, cancelled", read: position,
                frames: swipe(detentDeltas, lift: .cancelled)) { [self] tr in
            ok(tr.haptics == 2, "the detent ticks once per crossing, not for jitter inside its hysteresis (2 expected, got \(tr.haptics))")
            ok(c.store.orderedSpaces.count == 3 && abs((tr.x.last ?? -1) - 2) < 0.002, "a cancelled pull creates nothing and springs back to the last Space")
            return ["detent_haptics": tr.haptics, "end": tr.x.last ?? -1]
        }
        run { [self] in
            // The cancelled pull left New Space alone; close anything a failure opened.
            for w in NSApp.windows { if let sheet = w.attachedSheet { w.endSheet(sheet) } }
        }

        // MARK: Reduce Motion

        reset(0)
        hideDocked()
        run { [self] in
            MainActor.assumeIsolated { AircMotion.reduceMotionOverride = true }
            c.revealController?.reveal()
            ok(abs(c.revealController?.testOffset ?? 1) < 0.001 && c.revealController?.isAtRest == true,
               String(format: "Reduce Motion: the floating sidebar is there at once, no slide (offset %.3f)", c.revealController?.testOffset ?? -1))
        }
        wait(0.3)
        reset(0)
        run { [self] in
            MainActor.assumeIsolated { AircMotion.reduceMotionOverride = true }
            c.switchSpace(offset: 1)
            let sliding = pager.strip.layer?.animation(forKey: "springPosition") != nil
            ok(!sliding && abs(pager.onScreenPosition - 1) < 0.001, String(format: "Reduce Motion: ⌃→ doesn't slide (on screen %.3f)", pager.onScreenPosition))
            c.toggleSidebar()
            ok(c.sidebarFraction == 0 && !c.animator.isRunning("sidebar"), "Reduce Motion: ⌘S doesn't slide")
        }
        wait(0.3)
        reset(0)
        run { MainActor.assumeIsolated { AircMotion.reduceMotionOverride = true } }
        program("Reduce Motion: released swipe", read: position, frames: swipe(pages(0.6, frames: 14))) { [self] tr in
            let afterLift = tr.x.suffix(from: min(tr.x.count, 16))
            ok(afterLift.allSatisfy { abs($0 - 1) < 0.001 }, "Reduce Motion: a released swipe doesn't slide, it's on the next Space at once")
            return ["end": tr.x.last ?? -1]
        }
        reset(0)

        run { [self] in
            MainActor.assumeIsolated { AircMotion.reduceMotionOverride = nil }
            AppPersonalization.testHapticPerformer = nil
            report["cases"] = cases
            report["environment_end"] = framesEnvironment()
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("gesturefeel.json"))
            }
            clock.stop()
        }
    }
}

/// One frame of a gesturefeel program: true when done (false: run it again next frame, a wait).
typealias GestureFeelFrame = (GestureFeelTrace) -> Bool
/// One finger move in points, worked out when its frame runs.
typealias GestureFeelDelta = () -> CGFloat

/// What one case showed, a sample per vsync.
final class GestureFeelTrace {
    var t: [Double] = []
    var x: [Double] = []
    /// Mark → the index of the sample taken in the frame whose action set it (its effect shows from the next sample).
    var marks: [String: Int] = [:]
    var haptics = 0
    var environment: String?
    var timedOut = false

    /// Set by a frame's action: the sample taken right after it (the frame that shows its first effect) is `k`, the one
    /// before it `k − 1`.
    func mark(_ name: String) { marks[name] = x.count }

    /// Speed over the frame that ends at sample `i`, units per second.
    func v(_ i: Int) -> Double {
        guard i >= 1, i < x.count, t[i] > t[i - 1] else { return 0 }
        return (x[i] - x[i - 1]) / (t[i] - t[i - 1])
    }

    struct Turn {
        let vBefore: Double, vAfter: Double
        /// The speed over the frame the action ran in (k − 1 → k).
        let stepAt: Double
        /// The speed in the first frame after over the larger of its neighbours' (well above 1: a snap).
        let jump: Double
        /// The first frame after still moves the way it moved before (the interrupted motion bends, doesn't snap back).
        var continues: Bool { vBefore == 0 || (vAfter * vBefore > 0) }
        var json: [String: Any] {
            ["v_before": FrameStats.round2(vBefore), "v_after": FrameStats.round2(vAfter), "jump": FrameStats.round2(jump),
             "dv": FrameStats.round2(vAfter - vBefore), "continues": continues, "v_at": FrameStats.round2(stepAt)]
        }
    }

    /// The frames around mark `name` (its action ran just before sample k): the last frame before it (k − 2 → k − 1)
    /// and the first frame drawn after it (k → k + 1; sample k still shows where the action found it, as an animation
    /// that takes over starts from where the old one is in that frame).
    func turn(at name: String) -> Turn? {
        guard let k = marks[name], k >= 2, k + 2 < x.count else { return nil }
        let before = v(k - 1), after = v(k + 1)
        return Turn(vBefore: before, vAfter: after, stepAt: abs(v(k)),
                    jump: abs(after) / max(abs(before), abs(v(k + 2)), 1e-4))
    }

    /// No frame after `k` moves more than twice as fast as both its neighbours (a snap in a smooth curve).
    func jumpFree(after k: Int) -> Bool {
        guard k + 3 < x.count else { return true }
        for i in (k + 1)..<(x.count - 1) {
            let s = abs(v(i)), n = max(abs(v(i - 1)), abs(v(i + 1)), 0.05)
            if s > 2.2 * n { return false }
        }
        return true
    }

    /// Times the motion reverses after sample `k` (ignoring creeping under 0.05 units/s).
    func directionChanges(after k: Int) -> Int {
        var last = 0.0, n = 0
        for i in max(k, 1)..<x.count {
            let s = v(i)
            guard abs(s) > 0.05 else { continue }
            if last != 0, s * last < 0 { n += 1 }
            last = s
        }
        return n
    }

    /// Seconds from sample `k` until the value stays within `tolerance` of `target`.
    func settleTime(after k: Int, target: Double, tolerance: Double) -> Double? {
        guard k < x.count else { return nil }
        var lastOutside = k
        for i in k..<x.count where abs(x[i] - target) > tolerance { lastOutside = i }
        guard lastOutside + 1 < x.count else { return nil }
        return t[lastOutside + 1] - t[k]
    }

    /// Frames the main thread missed: gaps between samples over 1.5 intervals, in whole frames.
    func lateFrames(interval: Double) -> Int {
        zip(t, t.dropFirst()).reduce(0) { n, p in
            let gap = p.1 - p.0
            return n + (gap > interval * 1.5 ? Int((gap / interval).rounded()) - 1 : 0)
        }
    }

    static func describe(_ entry: [String: Any]) -> String {
        entry.filter { $0.key != "case" && $0.key != "samples" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}

/// Counts the trackpad taps Airc asks for (installed as AppPersonalization's test performer; nothing reaches the
/// owner's trackpad). The pager's detent taps are counted by the pager itself in scripted runs.
final class GestureFeelHaptics: NSObject, NSHapticFeedbackPerformer {
    private(set) var taps: [NSHapticFeedbackManager.FeedbackPattern] = []
    var total: Int { taps.count + AppPersonalization.SilentHaptics.shared.skipped - silentAtReset }
    private var silentAtReset = AppPersonalization.SilentHaptics.shared.skipped
    func reset() { taps = []; silentAtReset = AppPersonalization.SilentHaptics.shared.skipped }
    func perform(_ pattern: NSHapticFeedbackManager.FeedbackPattern, performanceTime: NSHapticFeedbackManager.PerformanceTime) {
        taps.append(pattern)
    }
}
#endif
