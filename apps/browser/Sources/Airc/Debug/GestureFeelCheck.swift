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
/// Frame timing (late frames, gaps over 1.5 refresh intervals) is measured for every case and reported, not asserted;
/// a case whose turn or release lines fail with a late frame among the frames they judge is set up and measured again,
/// up to 4 times (motionc: such a frame averages the motion over two or three intervals, so it can't show the bend).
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
        /// A case's results while it may still be measured again (`program`'s attempts); nil: reported at once.
        var held: [(Bool, String)]?
        func ok(_ pass: Bool, _ what: String) {
            if held != nil { held?.append((pass, what)) } else { check(pass, "\(tag): " + what) }
        }
        var pager: SpacePagerView { c.sidebar.pager }
        /// swipelabels: the worst distance between where the strip is drawn and where the pager has it (any frame, before
        /// and after its action), the frames looked at, and the cases that ended with the strip still shifted.
        var drawnWorst: (pt: CGFloat, at: String) = (0, "")
        var drawnFrames = 0
        var endedShifted: [String] = []
        /// revealabels: the same for the docked sidebar under ⌘S and the revealed panel (frames while either slides).
        var sideWorst: (pt: CGFloat, at: String) = (0, "")
        var sideFrames = 0
        var sideEndedShifted: [String] = []

        // MARK: Programs

        /// One case: `frames` run one per display frame (a frame returning false runs again next frame: a wait), each
        /// followed by a sample of `read` (what that frame's commit shows), then `tail` seconds more. `verify` gets the
        /// trace.
        ///
        /// motionc: lines that judge the motion from one or two frames (a turn, a lift) can't tell a bend from a frame
        /// the display never got: a late frame there (a gap over 1.5 refresh intervals) averages the motion over two or
        /// three intervals, and a spring turning round passes its apex unseen. `window` names the frame gaps those lines
        /// measure (gap i: samples i − 1 → i). When a line failed and a gap in the window was late, the case is set up
        /// again (`again`, the setup that ran before it, synchronously) and measured again, up to `attempts` times;
        /// late frames stay measured and reported for every attempt (frame timing isn't asserted here). A line that
        /// fails with its frames on time, or with a late frame there on every attempt, is reported as it is.
        func program(_ name: String, read: @escaping (CFTimeInterval) -> Double, frames: [GestureFeelFrame], tail: Double = 0.6,
                     window: ((GestureFeelTrace) -> ClosedRange<Int>?)? = nil, again: (() -> Void)? = nil, attempts: Int = 4,
                     verify: @escaping (GestureFeelTrace) -> [String: Any]) {
            step { [self] done in
                var attempt = 1
                var redone: [[String: Any]] = []
                func measure() {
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
                    let profile = GestureFeelProfile.on ? GestureFeelProfile() : nil
                    profile?.start()
                    if GestureFeelProfile.samplesStacks { MainThreadSampler.shared.start() }
                    clock.everyFrame { t in frameTime = t; profile?.link(t); return running }
                    observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 1_000_000) { [self] _, _ in
                        guard running, let t = frameTime else { return }
                        frameTime = nil
                        let pre = CACurrentMediaTime()
                        // What the last commit showed (nothing moves the pages between a commit and the next frame here).
                        if let e = pager.stripDrawnError {
                            drawnFrames += 1
                            if e > drawnWorst.pt { drawnWorst = (e, "\(name), frame \(trace.t.count) before its action") }
                        }
                        if let e = c.sidebarDrawnError {
                            sideFrames += 1
                            if e > sideWorst.pt { sideWorst = (e, "\(name), frame \(trace.t.count) before its action") }
                        }
                        if i < frames.count {
                            if frames[i](trace) { i += 1 }
                            if i == frames.count { finishedAt = t }
                        }
                        let acted = CACurrentMediaTime()
                        if let e = pager.stripDrawnError, e > drawnWorst.pt { drawnWorst = (e, "\(name), frame \(trace.t.count)") }
                        if let e = c.sidebarDrawnError, e > sideWorst.pt { sideWorst = (e, "\(name), frame \(trace.t.count)") }
                        trace.t.append(t)
                        // Read for the time this frame's commit is shown (the next vsync).
                        trace.x.append(read(t + (clock.interval ?? 1.0 / 120)))
                        trace.began.append(pre)
                        trace.ended.append(CACurrentMediaTime())
                        profile?.sampled(t: t, pre: pre, acted: acted, read: trace.ended.last ?? acted)
                        let end = finishedAt.map { t >= $0 + tail } ?? (t > deadline)
                        guard end else { return }
                        running = false
                        if pager.stripShift != 0 { endedShifted.append(name) }
                        if c.sidebarLeftShifted { sideEndedShifted.append(name) }
                        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
                        profile?.stop()
                        trace.haptics = haptics.total + pager.detentHaptics - tapsBefore
                        trace.environment = envBefore ?? framesEnvironmentProblem()
                        trace.timedOut = finishedAt == nil
                        let interval = clock.interval ?? 1.0 / 120
                        held = []
                        var entry = verify(trace)
                        if trace.timedOut { ok(false, "\(name): the program didn't finish in 4 s") }
                        let results = held ?? []
                        held = nil
                        let late = window?(trace).flatMap { trace.lateGap(in: $0, interval: interval) }
                        entry["case"] = name
                        entry["late_frames"] = trace.lateFrames(interval: interval)
                        entry["overrun_frames"] = (1..<max(1, trace.t.count)).filter { trace.isLate($0, interval: interval) }.count
                        entry["frames"] = trace.x.count
                        entry["haptics"] = trace.haptics
                        // The raw samples (ms from the first vsync, value), for plots and the report.
                        entry["samples"] = zip(trace.t, trace.x).map { [FrameStats.round2(($0.0 - (trace.t.first ?? 0)) * 1000), ($0.1 * 10000).rounded() / 10000] }
                        entry["marks"] = trace.marks
                        entry["environment"] = trace.environment ?? NSNull()
                        if let late { entry["late_in_window"] = ["gap": late.index, "ms": FrameStats.round2(late.ms)] }
                        if let profile { entry["profile"] = profile.json(origin: trace.t.first ?? 0) }
                        // The case's first vsync on CACurrentMediaTime's clock (ms), to line up the sampler's stacks.
                        if profile != nil { entry["t0_ms"] = (trace.t.first ?? 0) * 1000 }
                        let failed = results.filter { !$0.0 }.map { $0.1 }
                        if !failed.isEmpty, let late, !trace.timedOut, attempt < attempts, let again {
                            entry["failed"] = failed
                            redone.append(entry)
                            note(String(format: "gesturefeel: %@: frame %d of the frames it measures was late (%.1f ms, %.1f intervals), "
                                        + "measured again (attempt %d of %d; was: %@)", name, late.index, late.ms,
                                        late.ms / 1000 / interval, attempt + 1, attempts, failed.joined(separator: "; ")))
                            attempt += 1
                            again()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { measure() }
                            return
                        }
                        for (pass, what) in results {
                            let lateNote = !pass && late != nil
                                ? String(format: " (a late frame in the frames it measures on all %d attempts)", attempt) : ""
                            check(pass, "\(tag): " + what + lateNote)
                        }
                        entry["attempts"] = attempt
                        if !redone.isEmpty { entry["redone"] = redone.map { $0.filter { $0.key != "profile" } } }
                        cases.append(entry)
                        note("gesturefeel: \(name) " + GestureFeelTrace.describe(entry.filter { $0.key != "redone" }))
                        DispatchQueue.main.async { done() }
                    }
                    if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
                }
                measure()
            }
        }

        /// The speed a released swipe's settle spring has over the frame after the lift (samples k → k + 1, units per
        /// second), started where the finger last drew the pages (sample k − 1) at `velocity`, toward `target`; the lift
        /// frame (k) shows it one frame on (the settle's lead).
        func settleSpeed(trace tr: GestureFeelTrace, at k: Int, target: Double, velocity: Double) -> Double {
            guard k >= 1, k + 1 < tr.x.count else { return velocity }
            let s = Spring(AircSpring.settle)
            let e1 = tr.t[k] - tr.t[k - 1], e2 = e1 + (tr.t[k + 1] - tr.t[k])
            let x0 = tr.x[k - 1] - target
            return (s.state(at: e2, x0: x0, v0: velocity).x - s.state(at: e1, x0: x0, v0: velocity).x) / max(e2 - e1, 1e-4)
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
        func resetNow(_ i: Int = 0) {
            MainActor.assumeIsolated { AircMotion.reduceMotionOverride = nil }
            if c.revealController?.isRevealed == true { c.revealController?.dock() }
            c.animator.cancel("sidebar")
            c.sidebarHidden = false
            c.sidebarFraction = 1
            c.layoutRoot()
            c.switchToSpace(spaces[i], animated: false)
            c.root.layoutSubtreeIfNeeded()
        }
        func reset(_ i: Int = 0) {
            run { resetNow(i) }
            wait(0.35)
        }
        /// The frame gaps around mark `name` that a turn's lines measure (the frame before it, the action's, the next).
        func around(_ name: String) -> (GestureFeelTrace) -> ClosedRange<Int>? {
            { tr in tr.marks[name].map { max(1, $0 - 1)...($0 + 1) } }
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
                    frames: swipe(pages(f, frames: out) + pages(0.25, frames: 6, forward: false), mark: "down", liftMark: "lift"),
                    // The finger's speed back (the settle's start speed) is read from the frames since the reversal.
                    window: { tr in tr.marks["lift"].map { max(1, tr.marks["reverse"] ?? $0)...($0 + 1) } },
                    again: { resetNow(0) }) { [self] tr in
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
                    // motionc: the settle starts at the finger's speed and then follows its spring, which near the
                    // page it heads for brakes at once (at 30 % it is 0.05 pages away: the spring's own second frame is
                    // under half the finger's speed). Its second frame is judged against that spring, both ways: not
                    // stopped (under 0.6 of it) and not skipped ahead (over 1.5 of it, a frame drawn further on than one
                    // frame later). The spring: from where the finger last drew the pages, at the finger's speed.
                    let spring = settleSpeed(trace: tr, at: tr.marks["lift"] ?? 0, target: 0, velocity: lift.vBefore)
                    ok(lift.vAfter * spring > 0 && abs(lift.vAfter) >= 0.6 * abs(spring),
                       String(format: "swipe reversed at %d %%: no dead stop at release, the settle starts at the finger's speed (%.2f → %.2f pages/s; its spring %.2f)",
                              Int(f * 100), lift.vBefore, lift.vAfter, spring))
                    if !MotionBaseline.on {
                        ok(abs(lift.vAfter) <= 1.5 * abs(spring) + 0.3,
                           String(format: "swipe reversed at %d %%: no skip after the release, the second frame follows the settle's spring (%.2f pages/s; its spring %.2f)",
                                  Int(f * 100), lift.vAfter, spring))
                    }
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
                frames: [act { [self] in c.switchSpace(offset: 1) }] + [until("turn", { positionNow() >= 0.3 }) { [self] in c.switchSpace(offset: -1) }],
                window: around("turn"), again: { resetNow(0) }) { [self] tr in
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
                frames: [act { [self] in c.switchSpace(offset: 1) }] + [until("again", { positionNow() >= 0.3 }) { [self] in c.switchSpace(offset: 1) }],
                window: around("again"), again: { resetNow(0) }) { [self] tr in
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
                frames: swipe(pages(0.6, frames: 14)) + [until("key", { positionNow() >= 0.75 }) { [self] in c.switchSpace(offset: 1) }],
                window: around("key"), again: { resetNow(0) }) { [self] tr in
            let turn = tr.turn(at: "key")
            ok((turn?.vAfter ?? 0) >= 0.6 * (turn?.vBefore ?? 1), String(format: "⌃→ during a swipe's settle: no dip (%.2f → %.2f pages/s)",
                                                                       turn?.vBefore ?? 0, turn?.vAfter ?? 0))
            ok(abs((tr.x.last ?? -1) - 2) < 0.002 && currentIndex == 2, String(format: "⌃→ during a swipe's settle ends on the third Space (%.4f)", tr.x.last ?? -1))
            ok(tr.jumpFree(after: tr.marks["key"] ?? 0), "⌃→ during a swipe's settle: no jump")
            return ["turn": turn?.json ?? [:], "end": tr.x.last ?? -1]
        }

        // MARK: ⌘S interrupted, and a Space switch during it

        for (name, startHidden) in [("hide turned round by ⌘S", false), ("show turned round by ⌘S", true)] {
            let setUp = { [self] in
                resetNow(0)
                if startHidden { c.sidebarHidden = true; c.sidebarFraction = 0; c.layoutRoot() }
            }
            run { setUp() }
            wait(0.35)
            let mid: () -> Bool = startHidden ? { fraction(0) >= 0.5 } : { fraction(0) <= 0.5 }
            // From the press: a late first frame can carry the slide past half-way, so the turn comes a frame early.
            program(name, read: fraction, frames: [act { [self] in c.toggleSidebar() }, until("turn", mid) { [self] in c.toggleSidebar() }],
                    window: { tr in 1...((tr.marks["turn"] ?? 1) + 1) }, again: setUp) { [self] tr in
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

        func hideDockedNow() {
            c.animator.cancel("sidebar")
            c.sidebarHidden = true
            c.sidebarFraction = 0
            c.store.updateWindowState { $0.sidebarHidden = true }
            c.layoutRoot()
            c.revealController?.layout()
        }
        func hideDocked() {
            run { hideDockedNow() }
            wait(0.3)
        }
        reset(0)
        hideDocked()
        program("reveal sent away mid-slide", read: revealOffset,
                frames: [act { [self] in c.revealController?.reveal() }, until("turn", { revealOffset(0) <= 0.5 }) { [self] in c.revealController?.hide() }],
                window: around("turn"), again: { resetNow(0); hideDockedNow() }) { [self] tr in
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
                }], window: around("back"), again: { resetNow(0); hideDockedNow() }) { [self] tr in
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
            // swipelabels: the strip moves by its layer mid-swipe; the pages must still be drawn where the pager says,
            // and its view must take that place once the motion ends.
            check(drawnFrames > 100 && drawnWorst.pt <= 0.5, String(format: "\(tag): the pages are drawn where the pager has them in every frame (worst %.2f pt%@, %d frames)",
                                                drawnWorst.pt, drawnWorst.pt > 0 ? " at " + drawnWorst.at : "", drawnFrames))
            check(endedShifted.isEmpty, "\(tag): every case ends with the strip's view in place, no layer shift left (left shifted: \(endedShifted))")
            report["strip_drawn"] = ["worst_pt": Double(drawnWorst.pt), "at": drawnWorst.at, "frames": drawnFrames, "ended_shifted": endedShifted]
            // revealabels: ⌘S and the edge reveal move the sidebar's (the panel's) layer mid-slide; it must still be drawn
            // where they have it, and its view must take that place when the slide ends.
            check(sideFrames > 40 && sideWorst.pt <= 0.5, String(format: "\(tag): the sidebar is drawn where ⌘S and the reveal have it in every frame (worst %.2f pt%@, %d frames)",
                                                sideWorst.pt, sideWorst.pt > 0 ? " at " + sideWorst.at : "", sideFrames))
            check(sideEndedShifted.isEmpty, "\(tag): every case ends with the sidebar's views in place, no layer shift left (left shifted: \(sideEndedShifted))")
            report["sidebar_drawn"] = ["worst_pt": Double(sideWorst.pt), "at": sideWorst.at, "frames": sideFrames, "ended_shifted": sideEndedShifted]
            report["cases"] = cases
            report["environment_end"] = framesEnvironment()
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("gesturefeel.json"))
            }
            if GestureFeelProfile.samplesStacks { MainThreadSampler.shared.write(to: dir) }
            clock.stop()
        }
    }
}

/// `AIRC_GESTURE_PROFILE=1` (motionc): where each frame's main-thread time goes, to tell a late frame's cause apart:
/// the display link's callback (its wall time against the vsync it's for), the case's action, the read, and the end of
/// the run-loop pass that commits it (AppKit's layout and display and the Core Animation commit run after the sample,
/// before the run loop waits); plus every busy stretch of the main thread (woke → about to wait).
final class GestureFeelProfile {
    #if AIRC_TESTING
    static let on = ProcessInfo.processInfo.environment["AIRC_GESTURE_PROFILE"] == "1"
    #else
    static let on = false
    #endif
    /// With the profile, `AIRC_FRAMES_PROBE=1` also runs P02b's main-thread sampler (FrameScenario.swift) from the first
    /// case to the end (probe-samples.txt / probe-pcs.txt; set AIRC_FRAMES_PROBE_US for its period).
    static let samplesStacks = on && FrameProbe.enabled
    private var wake = CACurrentMediaTime()
    private var busy: [(Double, Double)] = []
    private var links: [(vsync: Double, wall: Double)] = []
    private var frames: [[String: Double]] = []
    private var open: Int?
    private var observers: [CFRunLoopObserver] = []

    /// Perf.time sections that ran in each frame (before its sample), "name ms/count, …"; only frames that had any.
    private var sections: [Int: String] = [:]
    /// Layers redrawn (CPU-drawn: `-[CALayer display]`) since the previous frame's sample, by their view, per frame.
    private var redraws: [Int: [String]] = [:]
    nonisolated(unsafe) private static var displayed: [String] = []
    nonisolated(unsafe) private static var displayedIDs = Set<ObjectIdentifier>()

    /// Counts every layer redraw from now on (installed once; a no-op when the selectors aren't there).
    private static let census: Void = {
        typealias Display = @convention(c) (CALayer, Selector) -> Void
        let sel = #selector(CALayer.display)
        var classes: [AnyClass] = [CALayer.self]
        if let backing = NSClassFromString("NSViewBackingLayer"), let m = class_getInstanceMethod(backing, sel),
           let base = class_getInstanceMethod(CALayer.self, sel), method_getImplementation(m) != method_getImplementation(base) {
            classes.append(backing)
        }
        for cls in classes {
            guard let m = class_getInstanceMethod(cls, sel), String(cString: method_getTypeEncoding(m)!) == "v16@0:8" else { continue }
            let original = unsafeBitCast(method_getImplementation(m), to: Display.self)
            let block: @convention(block) (CALayer) -> Void = { layer in
                if GestureFeelProfile.counting, displayedIDs.insert(ObjectIdentifier(layer)).inserted {
                    var name = layer.delegate.map { String(describing: type(of: $0)) } ?? "layer " + String(describing: type(of: layer))
                    // A label's text and the app view it sits in (AppKit's simple label draws inside its NSTextField).
                    var v = layer.delegate as? NSView
                    var field: NSTextField?, owner: String?
                    for _ in 0..<8 {
                        guard let cur = v else { break }
                        if field == nil, let f = cur as? NSTextField { field = f }
                        let type = String(reflecting: Swift.type(of: cur))
                        if owner == nil, type.hasPrefix("Airc.") { owner = String(describing: Swift.type(of: cur)) }
                        if field != nil, owner != nil { break }
                        v = cur.superview
                    }
                    if let field { name += " \"\(String(field.stringValue.prefix(14)))\"" }
                    if let owner { name += " in " + owner }
                    displayed.append(name)
                    if tracesLayouts, name.contains("SimpleLabel") { noteStack("display " + name) }
                }
                original(layer, sel)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }()
    nonisolated(unsafe) private static var counting = false
    /// Who marked a simple label for display (its stack, a few per case): the first `invalidationLimit`.
    nonisolated(unsafe) private static var invalidations: [String] = []
    private static let invalidationLimit = 6

    /// Records the caller of the first few display invalidations of AppKit's simple labels (installed with the census).
    private static let invalidationTrace: Void = {
        func note(_ what: String, _ view: AnyObject?) {
            guard counting, invalidations.count < invalidationLimit,
                  let v = view, String(describing: type(of: v)).contains("SimpleLabel") else { return }
            let stack = Thread.callStackSymbols.dropFirst(2).prefix(70).map { line -> String in
                // "3   AppKit   0x… -[NSView …] + 12" → the symbol and image
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                return parts.count > 3 ? String(parts[1]) + " " + parts[3...].joined(separator: " ") : line
            }
            invalidations.append(what + "\n    " + stack.joined(separator: "\n    "))
        }
        typealias ViewRect = @convention(c) (NSView, Selector, NSRect) -> Void
        let vsel = #selector(NSView.setNeedsDisplay(_:))
        if let m = class_getInstanceMethod(NSView.self, vsel) {
            let original = unsafeBitCast(method_getImplementation(m), to: ViewRect.self)
            let block: @convention(block) (NSView, NSRect) -> Void = { v, r in note("view setNeedsDisplayInRect", v); original(v, vsel, r) }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
        typealias LayerFn = @convention(c) (CALayer, Selector) -> Void
        let lsel = #selector(CALayer.setNeedsDisplay as (CALayer) -> () -> Void)
        if let m = class_getInstanceMethod(CALayer.self, lsel) {
            let original = unsafeBitCast(method_getImplementation(m), to: LayerFn.self)
            let block: @convention(block) (CALayer) -> Void = { l in note("layer setNeedsDisplay", l.delegate); original(l, lsel) }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }()

    /// swipelabels: which views run `layout` and which get `needsLayout` per frame (`AIRC_GESTURE_LAYOUTS=1`;
    /// diagnosis only). Views under the Space pager are prefixed "P:".
    static let tracesLayouts = on && ProcessInfo.processInfo.environment["AIRC_GESTURE_LAYOUTS"] == "1"
    nonisolated(unsafe) private static var laidOut: [String: Int] = [:]
    nonisolated(unsafe) private static var marked: [String: Int] = [:]
    nonisolated(unsafe) private static var laidOutIDs = Set<ObjectIdentifier>()
    nonisolated(unsafe) static var layoutStacks: [String] = []
    nonisolated(unsafe) private static var layoutStackKeys = Set<String>()
    private static func layoutName(_ v: NSView) -> String {
        var cur: NSView? = v.superview
        var under = false
        for _ in 0..<40 { guard let c = cur else { break }; if c is SpacePagerView { under = true; break }; cur = c.superview }
        return (under ? "P:" : "") + String(describing: type(of: v))
    }
    private static func deepStack() -> [String] {
        Thread.callStackSymbols.dropFirst(2).prefix(70).map { line -> String in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return parts.count > 3 ? String(parts[1]) + " " + parts[3...].joined(separator: " ") : line
        }
    }
    private static func noteStack(_ what: String) {
        guard layoutStacks.count < 40 else { return }
        let stack = deepStack()
        let key = what + stack.prefix(8).joined()
        guard layoutStackKeys.insert(key).inserted else { return }
        layoutStacks.append(what + "\n    " + stack.joined(separator: "\n    "))
    }
    private static let layoutTrace: Void = {
        typealias Fn = @convention(c) (NSView, Selector) -> Void
        let lsel = #selector(NSView.layout)
        for cls in [NSView.self, NSTextField.self] as [AnyClass] {
            guard let m = class_getInstanceMethod(cls, lsel) else { continue }
            let original = unsafeBitCast(method_getImplementation(m), to: Fn.self)
            let isField = cls == NSTextField.self
            let block: @convention(block) (NSView) -> Void = { v in
                if counting, laidOutIDs.insert(ObjectIdentifier(v)).inserted {
                    let n = layoutName(v)
                    laidOut[n, default: 0] += 1
                    if isField, n.hasPrefix("P:") { noteStack("layout " + n) }
                }
                original(v, lsel)
            }
            // NSTextField's own override is found on NSTextField only when it has one.
            if isField, method_getImplementation(m) == method_getImplementation(class_getInstanceMethod(NSView.self, lsel)!) { continue }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
        typealias SetFn = @convention(c) (NSView, Selector, Bool) -> Void
        let ssel = NSSelectorFromString("setNeedsLayout:")
        if let m = class_getInstanceMethod(NSView.self, ssel) {
            let original = unsafeBitCast(method_getImplementation(m), to: SetFn.self)
            let block: @convention(block) (NSView, Bool) -> Void = { v, flag in
                if counting, flag {
                    let n = layoutName(v)
                    marked[n, default: 0] += 1
                    if n.hasPrefix("P:") { noteStack("needsLayout " + n) }
                }
                original(v, ssel, flag)
            }
            method_setImplementation(m, imp_implementationWithBlock(block))
        }
    }()
    /// Who marks a simple label's layer for display (`-[CALayer setNeedsDisplay(InRect:)]`, AppKit's backing layer
    /// overrides included).
    private static let layerInvalidationTrace: Void = {
        func isLabel(_ l: CALayer) -> Bool {
            guard let d = l.delegate else { return false }
            return String(describing: type(of: d)).contains("SimpleLabel")
        }
        var classes: [AnyClass] = [CALayer.self]
        if let b = NSClassFromString("NSViewBackingLayer") { classes.append(b) }
        typealias RectFn = @convention(c) (CALayer, Selector, CGRect) -> Void
        typealias Fn = @convention(c) (CALayer, Selector) -> Void
        let rsel = #selector(CALayer.setNeedsDisplay(_:))
        let nsel = #selector(CALayer.setNeedsDisplay as (CALayer) -> () -> Void)
        for cls in classes {
            if let m = class_getInstanceMethod(cls, rsel), cls == CALayer.self
                || method_getImplementation(m) != method_getImplementation(class_getInstanceMethod(CALayer.self, rsel)!) {
                let original = unsafeBitCast(method_getImplementation(m), to: RectFn.self)
                let block: @convention(block) (CALayer, CGRect) -> Void = { l, r in
                    if counting, isLabel(l) {
                        marked["layer.setNeedsDisplayInRect " + String(describing: type(of: l)), default: 0] += 1
                        noteStack("layer setNeedsDisplayInRect")
                    }
                    original(l, rsel, r)
                }
                method_setImplementation(m, imp_implementationWithBlock(block))
            }
            if cls != CALayer.self, let m = class_getInstanceMethod(cls, nsel),
               method_getImplementation(m) != method_getImplementation(class_getInstanceMethod(CALayer.self, nsel)!) {
                let original = unsafeBitCast(method_getImplementation(m), to: Fn.self)
                let block: @convention(block) (CALayer) -> Void = { l in
                    if counting, isLabel(l) { marked["layer.setNeedsDisplay " + String(describing: type(of: l)), default: 0] += 1; noteStack("backing layer setNeedsDisplay") }
                    original(l, nsel)
                }
                method_setImplementation(m, imp_implementationWithBlock(block))
            }
        }
    }()
    /// Per frame: "layout <class> xN" and "mark <class> xN" entries (added to that frame's redraws list).
    private static func takeLayoutCounts() -> [String] {
        var out = laidOut.sorted { $0.key < $1.key }.map { "layout \($0.key) x\($0.value)" }
        out += marked.sorted { $0.key < $1.key }.map { "mark \($0.key) x\($0.value)" }
        laidOut = [:]; marked = [:]; laidOutIDs = []
        return out
    }

    func start() {
        Perf.enabled = true
        Perf.reset()
        _ = Self.census
        if Self.tracesLayouts { _ = Self.layoutTrace; _ = Self.layerInvalidationTrace; Self.layoutStacks = []; Self.layoutStackKeys = []; _ = Self.takeLayoutCounts() }
        if ProcessInfo.processInfo.environment["AIRC_GESTURE_INVALIDATIONS"] == "1" { _ = Self.invalidationTrace }
        Self.invalidations = []
        Self.counting = true
        Self.displayed = []
        Self.displayedIDs = []
        let w = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, -2_000_000) { [weak self] _, _ in
            self?.wake = CACurrentMediaTime()
        }
        // After every other before-waiting observer (Core Animation's commit is at 2,000,000).
        let s = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex(Int32.max)) { [weak self] _, _ in
            guard let self else { return }
            let now = CACurrentMediaTime()
            self.busy.append((self.wake, now))
            if let k = self.open { self.frames[k]["committed"] = now; self.open = nil }
        }
        for o in [w, s].compactMap({ $0 }) { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes); observers.append(o) }
    }

    func stop() {
        Self.counting = false
        Perf.enabled = false
        Perf.reset()
        for o in observers { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
        observers = []
    }

    func link(_ vsync: CFTimeInterval) { links.append((vsync, CACurrentMediaTime())) }

    func sampled(t: CFTimeInterval, pre: CFTimeInterval, acted: CFTimeInterval, read: CFTimeInterval) {
        frames.append(["t": t, "link": links.last(where: { $0.vsync == t })?.wall ?? t, "pre": pre, "acted": acted, "read": read])
        open = frames.count - 1
        let s = Perf.reportTotals()
        if !s.isEmpty { sections[frames.count - 1] = s }
        Perf.reset()
        // This frame's commit runs after the sample: its redraws are counted into the next frame's list, so read
        // "redraws[k]" as what the commit of frame k − 1 drew.
        var drawn = Self.displayed
        if Self.tracesLayouts { drawn += Self.takeLayoutCounts() }
        if !drawn.isEmpty { redraws[frames.count - 1] = drawn }
        Self.displayed = []
        Self.displayedIDs = []
    }

    /// Times in ms from `origin` (the case's first vsync).
    func json(origin: Double) -> [String: Any] {
        func ms(_ v: Double) -> Double { ((v - origin) * 1000 * 100).rounded() / 100 }
        let lo = (frames.first?["t"] ?? origin) - 0.05
        return [
            "frames": frames.map { f in f.mapValues(ms) },
            "busy": busy.filter { $0.1 >= lo }.map { [ms($0.0), ms($0.1)] },
            "links": links.filter { $0.vsync >= lo }.map { [ms($0.vsync), ms($0.wall)] },
            // Perf.time sections per frame (index → "name ms/count, …").
            "sections": Dictionary(uniqueKeysWithValues: sections.map { (String($0.key), $0.value) }),
            "redraws": Dictionary(uniqueKeysWithValues: redraws.map { (String($0.key), $0.value) }),
            "invalidations": Self.invalidations,
            "layout_stacks": Self.layoutStacks,
        ]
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
    /// When each frame's sample began (its action ran from then) and ended (after its read), media time.
    var began: [Double] = []
    var ended: [Double] = []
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

    /// Gap i (samples i − 1 → i) didn't show one frame's motion on time: the vsyncs are over 1.5 intervals apart, or
    /// frame i − 1's own work (its action, a commit made in it) ran past the next vsync, or frame i's sample came over
    /// half an interval after its vsync (the main thread was busy across it). The last two keep the vsync times regular
    /// (the display link still calls back for that vsync, late), but that frame's commit missed it: the display showed
    /// the frame before for one more vsync, and the animators' own callbacks may not have run yet when it is sampled.
    func isLate(_ i: Int, interval: Double) -> Bool {
        guard i >= 1, i < t.count else { return false }
        if t[i] - t[i - 1] > interval * 1.5 { return true }
        if i - 1 < ended.count, ended[i - 1] - t[i - 1] > interval { return true }
        if i < began.count, began[i] - t[i] > interval * 0.5 { return true }
        return false
    }

    /// The worst late gap among gaps `range` (`isLate`), by how long its frame took (ms), or nil when all were on time.
    func lateGap(in range: ClosedRange<Int>, interval: Double) -> (index: Int, ms: Double)? {
        var worst: (index: Int, ms: Double)?
        for i in range where isLate(i, interval: interval) {
            let ms = max(t[i] - t[i - 1], i - 1 < ended.count ? ended[i - 1] - t[i - 1] : 0, i < began.count ? began[i] - t[i - 1] : 0) * 1000
            if ms > (worst?.ms ?? 0) { worst = (i, ms) }
        }
        return worst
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
