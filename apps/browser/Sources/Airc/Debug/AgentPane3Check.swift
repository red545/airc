// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// agentux3, part of `--script agentpane2`: the live page card's frame-by-frame record while the agent works
/// (AgentPaneFlickerProbe), and "needs you" landing in one click from every entry point (AgentAttention).
/// `AIRC_AGENTPANE2_ONLY=flicker,needsyou` runs only these cases (after set-up).
extension AgentPane2Check {
    static var only: Set<String>? {
        guard let v = ProcessInfo.processInfo.environment["AIRC_AGENTPANE2_ONLY"], !v.isEmpty else { return nil }
        return Set(v.split(separator: ",").map { String($0) })
    }

    static func runs(_ name: String) -> Bool { only?.contains(name) ?? true }

    // MARK: Flicker

    /// The agent works on an animated fixture page for ~10 s (clicks, scrolls, one navigation) while the window
    /// server's pictures of the card are taken at 30 Hz; every picture must show the page (no blank or black frame),
    /// never older content after newer, and the page always at the same place.
    func caseFlicker(_ done: @escaping () -> Void) {
        k.extraPages["/flicker.html"] = AgentPaneFlickerProbe.page
        let b = k.base
        let turns: [FakeModelServer.Turn] = [
            .tool("navigate", ["url": "\(b)/flicker.html"]), .tool("wait", ["duration": 1.5]),
            .tool("left_click", ["coordinate": [200, 205]]), .tool("wait", ["duration": 1]),
            .tool("scroll", ["scroll_direction": "down", "scroll_amount": 5, "coordinate": [300, 400]]), .tool("wait", ["duration": 1]),
            .tool("left_click", ["coordinate": [300, 400]]), .tool("wait", ["duration": 1]),
            .tool("scroll", ["scroll_direction": "up", "scroll_amount": 3, "coordinate": [300, 400]]), .tool("wait", ["duration": 1]),
            .tool("navigate", ["url": "\(b)/flicker.html?again"]), .tool("wait", ["duration": 1.5]),
            // agentframes2: same-page navigations at copy cadence, so a WebKit copy during a navigation (tailreds6: a
            // picture ~0.8 s old, 1 in ~195 runs) is met in every run, not by chance.
            .tool("navigate", ["url": "\(b)/flicker.html?n3"]), .tool("wait", ["duration": 0.45]),
            .tool("navigate", ["url": "\(b)/flicker.html?n4"]), .tool("wait", ["duration": 0.55]),
            .tool("navigate", ["url": "\(b)/flicker.html?n5"]), .tool("wait", ["duration": 0.35]),
            .tool("navigate", ["url": "\(b)/flicker.html?n6"]), .tool("wait", ["duration": 0.3]),
            .tool("left_click", ["coordinate": [200, 205]]), .tool("wait", ["duration": 0.5]),
            .tool("scroll", ["scroll_direction": "down", "scroll_amount": 2, "coordinate": [300, 400]]),
            .tool("wait", ["duration": 30]), .text("Never reached."),
        ]
        k.front { [self] _ in
            // pfgflakes: the native control window comes up now, seconds before the pictures start, so it is drawing
            // (and decodable) from the first picture on. AIRC_FLICKER_CONTROL=0: none (the agent window's picture instead).
            // Chromium only (the verdict below uses it): with WebKit the control's frames and pictures cost the main
            // thread its copies (copy gaps 633-733 ms vs <= 450 without it).
            let control: NSWindow? = engine == "chromium" && ProcessInfo.processInfo.environment["AIRC_FLICKER_CONTROL"] != "0"
                ? AgentPaneFlickerProbe.NativeCounter.window(near: c.window) : nil
            // agentmainview: the card shows the agent's page while the person looks at another tab (the main view
            // shows it otherwise), and the viewport is the main view's (the points stay inside it).
            let home = c.shownTabID
            k.start("flicker", turns, task: "Click around the flicker fixture")
            wait({ self.k.events.contains("tool wait") || AgentMainView.shared.runShown(in: self.c) }, 20) { [self] in
            if let home { c.show(home) }
            wait({ self.k.events.contains("tool wait") && AgentPaneLiveView.current?.window != nil && AgentPaneLiveView.current?.mode != "none" }, 20) { [self] in
                guard let v = AgentPaneLiveView.current, let w = v.window, let rect = AgentPaneFlickerProbe.rect(of: v) else {
                    (control?.contentView as? AgentPaneFlickerProbe.NativeCounter)?.stop()
                    check(false, "flicker: the live card shows while the agent works"); return stopRun(done)
                }
                guard AgentPaneFlickerProbe.available else {
                    (control?.contentView as? AgentPaneFlickerProbe.NativeCounter)?.stop()
                    note("FAIL-ENV agentpane2 \(engine): flicker: no window-server pictures (AIRC_DISABLE_LEGACY_WINDOW_CAPTURE)"); return stopRun(done)
                }
                let probe = AgentPaneFlickerProbe(window: w, rect: rect, hz: AgentPaneFlickerProbe.defaultHz)
                // cardflicker: the agent window's own picture (its top 120 pt: marker and counter) in the same tick,
                // and the hosts on every run-loop turn, to tell a blank of the card from one of the engine's output.
                let agent = run.runWindowID.flatMap { AgentCenter.shared.windows[$0] }
                // pfgflakes: AIRC_FLICKER_FOLLOWER=0 leaves the agent window's own picture out (A/B: does capturing the
                // off-screen window that hosts the same engine context slow the card's picture?).
                // pfgflakes: the follower is a native counter window of ours (a control, drawn by our main thread's Core
                // Animation, captured in the same tick): a card stall that the control shows too is the window server's.
                // AIRC_FLICKER_CONTROL=0: the agent window's own picture instead (cardflicker's diagnosis).
                if let cw = control, let main = NSScreen.screens.first {
                    let f = cw.frame
                    probe.follower = AgentPaneFlickerProbe(window: cw, rect: CGRect(x: f.minX, y: main.frame.maxY - f.maxY, width: f.width, height: f.height), hz: probe.hz)
                } else if ProcessInfo.processInfo.environment["AIRC_FLICKER_FOLLOWER"] != "0", let aw = agent?.window, let main = NSScreen.screens.first {
                    let f = aw.frame
                    probe.follower = AgentPaneFlickerProbe(window: aw, rect: CGRect(x: f.minX, y: main.frame.maxY - f.maxY, width: f.width, height: 120), hz: probe.hz)
                }
                let trace = AgentPaneHostTrace(clock: { probe.elapsed }, agentWindow: { agent?.window }, card: { AgentPaneLiveView.current?.debugState ?? "none" })
                let previousTabs = agent?.onTabsChanged
                agent?.onTabsChanged = { previousTabs?(); trace.note("url \(agent?.activeTab?.url?.absoluteString ?? "-") loading \(agent?.activeTab?.isLoading == true)") }
                let views0 = AgentPaneLiveView.made
                probe.sampleState = { [weak self] in
                    let cur = AgentPaneLiveView.current
                    let id = cur.map { String(UInt(bitPattern: ObjectIdentifier($0).hashValue) % 10000) } ?? "nil"
                    // pfgflakes: the window's own motion (motionc holds drag-margin resets while it runs) and the held/sent counts.
                    let moving = WindowMotion.isMoving(self?.c.window)
                    return "view \(id) \(cur?.debugState ?? "none") run \(self?.run.state.isActive == true ? "active" : "idle") steps \(self?.run.steps.count ?? 0) moving \(moving) margins held \(DragMarginHold.motionHeldCount) sent \(DragMarginHold.motionReleasedCount)"
                }
                let previous = run.onEvent
                var navAt: Double?
                run.onEvent = { [weak self] e in
                    previous?(e)
                    probe.event(e)
                    trace.note("event \(e)")
                    if e == "tool navigate", navAt == nil, self?.k.events.filter({ $0 == "tool navigate" }).count ?? 0 >= 2 { navAt = probe.elapsed }
                }
                // agentmainfix: the whole counter must be on the page, or its fast bits read as a slow page.
                let viewport = agent?.size ?? .zero
                check(viewport.width >= 540, "flicker: the fixture's counter fits the agent's viewport (\(Int(viewport.width)) px wide, counter to 520)")
                note("agentpane2 \(engine): flicker: card \(NSStringFromRect(v.convert(v.bounds, to: nil))) in window #\(w.windowNumber) (key \(w.isKeyWindow)), mode \(v.mode), capture \(NSStringFromRect(rect))")
                trace.start()
                // pfgflakes: the page's own frames (rAF times the fixture keeps), read every 0.5 s: what the engine
                // drew, next to what the card showed. And the Mac's load.
                note("agentpane2 \(engine): flicker: load \(SnapshotRunner.loadAverage()) at the start")
                var pageIntervals: [Double] = []
                var pageFrames: [Double] = []
                var pageVisibility: [String] = []
                let rests0 = agent?.driver.idleRest?.rests ?? 0, wakes0 = agent?.driver.idleRest?.wakes ?? 0
                let wall0 = Date().timeIntervalSince1970 * 1000
                var pagePolling = true
                func pollPage() {
                    guard pagePolling, let tab = agent?.activeTab else { return }
                    tab.evaluate("(function(){var a=window.__fr||[];window.__fr=[];var v=window.__vis||[];window.__vis=[];return a.join(',')+'|'+v.join(',')})()") { v in
                        let parts = ((v as? String) ?? "").split(separator: "|", omittingEmptySubsequences: false)
                        let ts = (parts.first ?? "").split(separator: ",").compactMap { Double($0) }
                        if parts.count > 1 { pageVisibility += parts[1].split(separator: ",").map { s in
                            let kv = s.split(separator: ":"); return String(format: "%.2f s %@", ((Double(kv.first ?? "") ?? wall0) - wall0) / 1000, String(kv.last ?? "")) } }
                        pageFrames += ts.map { ($0 - wall0) / 1000 }
                        pageIntervals += zip(ts.dropFirst(), ts).map { $0 - $1 }
                        if pagePolling { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { pollPage() } }
                    }
                }
                pollPage()
                let watchStart = CACurrentMediaTime()
                var navigates = 0
                let countNavigates = run.onEvent
                run.onEvent = { e in countNavigates?(e); if e == "tool navigate" { navigates += 1 } }
                probe.start(seconds: 10) { [self] in
                    run.onEvent = previous
                    trace.stop()
                    agent?.onTabsChanged = previousTabs
                    let all = probe.summary()
                    let nav = navAt.map { probe.summary(from: $0, to: $0 + 1.5) }
                    let name = "agentpane2-flicker-\(engine)"
                    probe.write(to: runner.dir, name: name)
                    try? trace.text.write(to: runner.dir.appendingPathComponent("\(name)-hosts.tsv"), atomically: true, encoding: .utf8)
                    if let f = probe.follower, control != nil {
                        f.write(to: runner.dir, name: "\(name)-control")
                    } else if let f = probe.follower {
                        f.write(to: runner.dir, name: "\(name)-engine")
                        note("agentpane2 \(engine): flicker: the agent window's own picture (diagnosis, not checked): \(f.summary().line)")
                        for l in f.badLines() { note("agentpane2 \(engine): flicker engine bad frame \(l)") }
                    }
                    note("agentpane2 \(engine): flicker: \(all.line)")
                    note("agentpane2 \(engine): flicker: \(all.ageLine)")
                    note("agentpane2 \(engine): flicker: \(probe.mainGaps())")
                    var ctl: AgentPaneFlickerProbe.Summary?
                    if let control {
                        if let f = probe.follower {
                            ctl = f.summary()
                            note("agentpane2 \(engine): flicker: native control window: \(f.summary().line); \(f.summary().ageLine)")
                        }
                        (control.contentView as? AgentPaneFlickerProbe.NativeCounter)?.stop()
                    }
                    pagePolling = false
                    let pi = pageIntervals.sorted()
                    if !pi.isEmpty {
                        let sum = pi.reduce(0, +)
                        note(String(format: "agentpane2 %@: flicker: the page's own frames (rAF): %d intervals, %.1f/s, ms p50 %.1f p95 %.1f max %.0f, >25 ms %d, >50 ms %d",
                                    engine, pi.count, Double(pi.count) * 1000 / max(1, sum), pi[pi.count / 2], pi[min(pi.count - 1, pi.count * 95 / 100)], pi.last ?? 0,
                                    pi.filter { $0 > 25 }.count, pi.filter { $0 > 50 }.count))
                    }
                    note("agentpane2 \(engine): flicker: load \(SnapshotRunner.loadAverage()) at the end")
                    note("agentpane2 \(engine): flicker: idle rest during the window: rests \((agent?.driver.idleRest?.rests ?? 0) - rests0), wakes \((agent?.driver.idleRest?.wakes ?? 0) - wakes0); page visibility changes: \(pageVisibility.isEmpty ? "none" : pageVisibility.joined(separator: ", "))")
                    // Page frames (wall clock, s from the window's start) next to the card's stale stretches.
                    let pf = pageFrames.map { String(format: "%.4f", $0) }.joined(separator: "\n")
                    try? pf.write(to: runner.dir.appendingPathComponent("agentpane2-flicker-\(engine)-pageframes.txt"), atomically: true, encoding: .utf8)
                    note(String(format: "agentpane2 %@: flicker: probe start %.3f s after the window's wall-clock zero", engine, (probe.startedWall * 1000 - wall0) / 1000))
                    if let nav { note("agentpane2 \(engine): flicker: around the second navigation: \(nav.line)") }
                    note("agentpane2 \(engine): flicker: live card views made during the run: \(AgentPaneLiveView.made - views0), installs \(AgentPaneLiveView.installs)")
                    for l in probe.badLines() { note("agentpane2 \(engine): flicker bad frame \(l)") }
                    for l in probe.stateChanges() { note("agentpane2 \(engine): flicker app state \(l)") }
                    check(all.frames >= 240 && all.nocapture == 0, "flicker: ≥ 240 window-server pictures of the card in 10 s (\(all.frames), \(String(format: "%.1f", all.hz)) Hz)")
                    check(all.blank + all.black + all.other == 0, "flicker: no blank, black or missing-page frames (\(all.blank) blank, \(all.black) black, \(all.other) other)")
                    check(all.stale == 0, "flicker: never older content after newer (\(all.stale) stale frames)")
                    check(all.jump == 0, "flicker: the page never jumps in the card (\(all.jump) jumps)")
                    check(AgentPaneLiveView.made - views0 == 0, "flicker: the card's picture view is never rebuilt while the agent works (\(AgentPaneLiveView.made - views0) new)")
                    if engine == "chromium" {
                        // pfgflakes: live = the card's picture is never more than a few of the page's frames behind it. The
                        // content's age is the capture's wall clock against the counter the page drew (Date.now-based).
                        // The old rule, distinct pictures per second >= 0.7 x the picture rate, counted how the 60 Hz pictures
                        // fell against the compositor's frames: it went red on live cards (0.1.84 tail: 41.0 and 40.1
                        // updates/s with content never > 41 ms old) and green on a stale one (50.5/s with content up to
                        // 267 ms old). 37 runs before 7 Dec: live cards p95 <= 36 ms, max <= 102 ms (relative); a stall a
                        // person sees (a frozen card) is hundreds of ms. Limits: p95 4 frames, max 8 frames at 60 Hz.
                        let fresh = all.aged >= 200 && all.ageP95 <= 67 && all.ageMax <= 134
                        // The window server itself froze: our native control (another producer, same capture ticks) is as
                        // stale as the card (the build Mac since 7 Dec: both freeze 150-300 ms on the same 1 s beat). Then
                        // the card can't be judged: FAIL-ENV with both numbers, never a pass.
                        // Causal, not by size: Chromium presents the frames it queued during a freeze in order and catches up
                        // over a few hundred ms, where our layer just shows its newest value. Each stale stretch of the card
                        // (>= 3 pictures over 67 ms) must start while the control is stale too (150 ms before to 50 ms after).
                        let stretches = probe.staleStretches()
                        let unexplained = stretches.filter { s in !(probe.follower?.wasStale(from: s.start - 0.15, to: s.start + 0.05) ?? false) }
                        if v.mode == "live", !fresh, let c = ctl, c.aged >= 200, !stretches.isEmpty, unexplained.isEmpty {
                            note("FAIL-ENV agentpane2 \(engine): flicker: the window server froze our own native control window whenever the card went stale (\(stretches.count) of \(stretches.count) card stalls start while the control is stale; card content age p95 \(Int(all.ageP95)) ms, max \(Int(all.ageMax)) ms; control p95 \(Int(c.ageP95)) ms, max \(Int(c.ageMax)) ms): the card's liveness can't be judged on this Mac now")
                        } else {
                        check(v.mode == "live" && fresh,
                              "flicker: Chromium shows the page live, never more than a few frames behind (\(v.mode), content age p95 \(Int(all.ageP95)) ms, max \(Int(all.ageMax)) ms over \(all.aged) pictures; \(String(format: "%.1f", all.updates)) updates/s at \(String(format: "%.1f", all.hz)) Hz pictures\(ctl.map { "; control p95 \(Int($0.ageP95)) ms, max \(Int($0.ageMax)) ms; card stalls the control doesn't share: \(unexplained.count) of \(stretches.count)\(unexplained.isEmpty ? "" : " at " + unexplained.prefix(4).map { String(format: "%.2f s", $0.start) }.joined(separator: ", "))" } ?? ""))")
                        }
                    } else {
                        check(all.updates >= 0.8 * AgentPaneLiveView.copiesPerSecond && all.maxGap <= 2.5 * max(all.medianGap, 1000 / AgentPaneLiveView.copiesPerSecond),
                              "flicker: WebKit copies come at a steady rate (\(String(format: "%.1f updates/s, gap median %.0f ms, max %.0f ms", all.updates, all.medianGap, all.maxGap)))")
                    }
                    let navigatesInWindow = navigates
                    guard engine == "webkit" else { return stopRun(done) }
                    // A navigate step at the window's end starts its load a moment later.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                        let navigates = navigatesInWindow
                        // agentframes2: every copy that overlapped a navigation is dropped (the card keeps its last
                        // picture). The navigations themselves must be seen, and met, or the drop proves nothing.
                        let copies = WebKitAgentDriver.copyLog.filter { $0.asked >= watchStart }
                        let during = copies.filter(\.duringNavigation)
                        let shown = during.filter { !$0.dropped }.count
                        let seen = WebKitAgentDriver.navigationLog.filter { $0 >= watchStart }.count
                        note("agentpane2 \(engine): flicker: copies \(copies.count), during a navigation \(during.count), dropped \(during.count - shown); navigation starts seen \(seen) for \(navigates) navigate steps")
                        // tailreds9: the script's navigate steps come at ~6.4, 8.3, 9.0 and 9.9 s of the 10 s window, so
                        // a 4th one is in it only by ~100 ms (0.1.72 tail: 3, the 4th just after). Three always are.
                        check(seen >= navigates && navigates >= 3, "flicker: WebKit's driver sees every navigation start (\(seen) for \(navigates) navigate steps in the window)")
                        check(during.count >= 1, "flicker: copies were taken during the navigations (\(during.count)): the case meets the race")
                        check(shown == 0, "flicker: no WebKit copy taken during a navigation reaches the card (\(shown) of \(during.count) shown)")
                        stopRun(done)
                    }
                }
            }
            }
        }
    }

    func stopRun(_ done: @escaping () -> Void) {
        run.stop()
        k.untilIdle(8) { done() }
    }
}
#endif
