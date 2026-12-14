// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AircDesign
import AppKit
import AircKit
import WebKit

/// `--script fullscreen-exit` (owner P0, 2026-11-06: Airc quit right after leaving full screen). One case per launch
/// (`AIRC_FULLSCREEN_CASE`), normally under 50 s, with no screenshots, HID input or media devices. A real native full screen
/// takes the display over (it is a Space of its own), so it runs only after three minutes without the owner's keyboard
/// or mouse, stops as soon as they come back, and needs the app active (the investigator activates its scratch app).
///
/// The crash (fsexit, reproduced under LLDB): while AppKit left full screen, the windowed traffic-light layout
/// (WindowController.positionTrafficLights) resized the titlebar container AppKit was still tiling in its full-screen
/// titlebar window. `-[NSThemeFrame _updateTitlebarContainerViewFrameIfNecessary]` and `_syncToolbarPosition` then
/// called each other, once per move, until the main thread's stack overflowed (SIGSEGV, about 150 000 frames, too big
/// for macOS's crash reporter). It happens only in a real full screen, so here it shows as a run with no log; the
/// titlebar move count below shows a fight that a guard cut short.
///
/// Cases:
/// - `real`: the green button clicked after the top edge brought it down, View › Exit Full Screen and the green
///   button's menu, with the UI driver's real pointer, clicks and keys (FullscreenExitRealCheck.swift);
/// - `native`: six cycles, each left another way (Esc twice, View → Exit Full Screen, the green button, ⌃⌘F,
///   `toggleFullScreen`, FullScreenController.exit); `native-rapid`: leave while entering, enter while leaving;
/// - `native-shortcut` and `native-escape`: ten cycles of that exit path, with a 100 s budget;
/// - `native-esc`: one Esc in full screen stays (Arc); with the focus in a Chromium page, on the window, in a
///   Safari's-engine page; `webkit-esc`: the Safari's-engine part without a real full screen (daytime-safe);
/// - `native-video`, `native-split`, `native-webkit` (a Safari's-engine page), `native-switch` (tab and Space switches
///   in full screen, then leave with the video in picture in picture);
/// - `little-over-native`: a Little Arc window over the browser's full screen (it joins the active Space, as for the
///   owner), then leave;
/// - HTML5 full screen, left by the API, Esc and the page's button: `html`, `split`, `little`, `pip` (then picture in
///   picture), `switch` (left by a tab or Space switch); `webkit` and `webkit-switch` on a Safari's-engine page.
extension SnapshotRunner {
    /// Scratch identities that may activate themselves for a real full screen (scripts/tests/fullscreen-investigate.py).
    /// Never the owner's (`org.airc.Airc*`).
    static let fullscreenInvestigatorIDs = ["org.airc.fscrash", "org.airc.fsexit", "org.airc.fsfollow"]

    func fullscreenExitCheck() {
        // Real input only (the UI driver): how a person leaves; no owner-idle guard, the driver's own input is HID.
        if ProcessInfo.processInfo.environment["AIRC_FULLSCREEN_CASE"] == "real" { return fullscreenExitRealCase() }
        // fsreenter: real clicks and ⌃Tab, Chromium HTML5 full screen again after a tab switch (FullscreenReenterRealCheck).
        if ProcessInfo.processInfo.environment["AIRC_FULLSCREEN_CASE"] == "switch-real" { return fullscreenReenterRealCase() }
        let activate = ProcessInfo.processInfo.environment["AIRC_FULLSCREEN_ACTIVATE"] == "1"
        if activate {
            // Explicit opt-in for the overnight investigator, never the ship suite or owner's bundle.
            let id = Bundle.main.bundleIdentifier ?? ""
            guard Self.fullscreenInvestigatorIDs.contains(where: { id.hasPrefix($0) }),
                  !Self.screenLocked, FullscreenAttemptSafety.idle >= 180 else {
                skip("fullscreen investigator: activation denied by identity/idle/lock gate")
                return
            }
            step { [self] done in
                guard !Self.screenLocked, FullscreenAttemptSafety.idle >= 180 else { return done() }
                c.window.collectionBehavior.insert(.moveToActiveSpace)
                NSApp.activate(ignoringOtherApps: true)
                c.window.makeKeyAndOrderFront(nil)
                waitUntil({ self.c.window.isOnActiveSpace && self.c.window.isKeyWindow }, timeout: 3, then: done)
            }
        }
        step { [self] done in
            enqueueFullscreenExitChecks()
            done()
        }
    }

    private func enqueueFullscreenExitChecks() {
        let mode = ProcessInfo.processInfo.environment["AIRC_FULLSCREEN_CASE"] ?? "native"
        func permitted() -> Bool {
            if let reason = inputBlocked { skip("fullscreen exit: \(reason)"); return false }
            let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
            guard idle >= 180 else { skip("fullscreen exit: owner idle only \(Int(idle)) s (needs 180)"); return false }
            return true
        }
        // Exercise the exit-phase contract even in daytime suites, without entering a native Space.
        if mode == "native" {
            c.fullScreen.willEnter()
            c.fullScreen.willExit()
            check(c.isFullscreen, "native exit phase: keep fullscreen traffic-light layout until didExit")
            c.fullScreen.didExit()
            check(!c.isFullscreen, "native exit phase: restore windowed state after didExit")
            // AppKit gave up entering (another transition, an app that isn't active): the window stays windowed.
            c.fullScreen.willEnter()
            (c as NSWindowDelegate).windowDidFailToEnterFullScreen?(c.window)
            let (atArc, centers) = trafficLightsAtArc()
            check(!c.isFullscreen && atArc, "native failed enter: the windowed layout comes back (traffic lights \(centers))")
            if c.isFullscreen { c.fullScreen.didExit() }
            titlebarStackGuardCheck()
            privateTitlebarOwnershipCheck()
        }
        guard permitted() else { return }
        // The external debugger runner watches HID even while SIGSTOP suspends our main thread.
        if ProcessInfo.processInfo.environment["AIRC_FULLSCREEN_DEBUG_PAUSE"] == "1" {
            try? String(ProcessInfo.processInfo.processIdentifier).write(to: dir.appendingPathComponent("debug-ready"), atomically: true, encoding: .utf8)
            raise(SIGSTOP)
        }
        guard permitted() else { return }
        let safety = FullscreenAttemptSafety { [weak self] in
            self?.note("SKIP fullscreen attempt aborted: hardware activity or screen locked")
            for window in NSApp.windows {
                window.orderOut(nil)
                if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            }
            self?.finish()
        }
        // webkit-switch: the hide contract, six WebKit enter/exit animations (~0.7 s each way) and a return check per
        // case took ~36 s of 44 already; every wait inside is bounded on its own.
        // webkit (fsfollow, 2026-12-08): six element full screens of WebKit's own window, each a native Space enter
        // (1.5-3.3 s to WebKit state 2) and exit (2.4-3.3 s to state 0) plus 0.8 s of fixed waits and 0.6-1.9 s of
        // cleanup: 7-8 s a case, 45 s in all on buildmac (stage timings), so 44 s ran out in the last case's exit
        // with nothing stuck. On a slow day exits took up to 5.3 s and enters 3.3 s (8-11 s a case): 75 s.
        let attemptBudget: Double = mode == "native-shortcut" || mode == "native-escape" ? 100
            : mode == "webkit" ? 75 : mode == "webkit-switch" ? 60 : 44
        Self.fullscreenStages = []
        Self.fullscreenStage = "start"
        Self.fullscreenPending = [:]
        let deadline = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // fsfollow: no step after this one runs; a stuck step whose callback returns during the teardown used to
            // reach the trailing step below with the controller gone (EXC_BREAKPOINT on `c`).
            stepsHalted = true
            safety.stop()
            if let w = app?.controller?.window, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
            note("FAIL [independent] fullscreen exit: exceeded the \(Int(attemptBudget)) s attempt budget")
            note("fullscreen exit: stuck at \(Self.fullscreenStageDescription)")
            note("fullscreen exit: stages (s from the start) \(Self.fullscreenStagesDescription)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.parkPointerOffTrafficLights { self.finish() } }
        }
        // The shared outer watchdog remains independent of this main-queue deadline.
        DispatchQueue.main.asyncAfter(deadline: .now() + attemptBudget, execute: deadline)
        switch mode {
        case "native": fullscreenNativeCycles(permitted: permitted)
        case "native-shortcut": fullscreenNativeCycles(ways: Array(repeating: .shortcut, count: 10), permitted: permitted)
        case "native-escape": fullscreenNativeCycles(ways: Array(repeating: .escape, count: 10), permitted: permitted)
        case "native-rapid": fullscreenRapidToggles(permitted: permitted)
        default:
            #if canImport(AircCore)
            fullscreenPageChecks(mode: mode, permitted: permitted)
            #else
            skip("fullscreen exit \(mode): needs the Chromium build (DevTools user gestures, Safari's-engine pages)")
            #endif
        }
        run { [self] in
            deadline.cancel()
            safety.stop()
            Self.fullscreenStage = "done"
            note("fullscreen exit: stages (s from the start) \(Self.fullscreenStagesDescription)")
            // Never leave the display in full screen, whatever failed above.
            if let w = app?.controller?.window, w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
        }
        wait(0.3)
        step { [self] done in parkPointerOffTrafficLights(then: done) }
    }

    /// release102 (0.1.89 tail, fxwebkit "termination did not finish within 15 s"): the real pointer had rested for
    /// 16 min where this window's green button appears (an earlier check left it there; the page cases never move it),
    /// so AppKit's hover timer opened the button's tile menu, and the quit then waited in that menu's tracking loop
    /// (_NSThemeZoomWidgetCell _hoverTriggeredShowMenuForView). Same 0.1.89 app on the .129 and .149 engines: 4/4 green
    /// each with the pointer elsewhere; reproduced at will with the pointer parked on the button). After the attempt (its
    /// HID-activity safety is stopped by then): if the pointer is on the traffic lights, say so and, with the UI driver,
    /// move it to the page and press Esc (moving away alone left the open menu, and the quit, waiting).
    func parkPointerOffTrafficLights(then done: @escaping () -> Void) {
        guard let w = app?.controller?.window, w.isVisible else { return done() }
        let lights = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { w.standardWindowButton($0) }
            .compactMap { b in b.window.map { $0.convertToScreen(b.convert(b.bounds, to: nil)) } }
        guard let first = lights.first else { return done() }
        let area = lights.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: -12, dy: -12)
        let p = NSEvent.mouseLocation
        guard area.contains(p) else { return done() }
        let menus = NSApp.windows.filter { $0.isVisible && String(describing: type(of: $0)).contains("Menu") }.count
        guard UIDriverClient.available else {
            note("fullscreen exit: the pointer rests on the traffic lights at \(Int(p.x)),\(Int(p.y)) before the quit (menu windows \(menus)); no UI driver to move it")
            return done()
        }
        let middle = NSPoint(x: w.frame.width / 2, y: w.frame.height / 2)
        UIDriverClient.move(middle, in: w, steps: 10, duration: 120) { good, out in
            // Leaving doesn't close a tile menu that is already open (release102 repro: moved, and the quit still
            // waited in it); a real Esc ends its tracking. Only while we are the active app: HID keys go to the front app.
            guard NSApp.isActive else {
                self.note("fullscreen exit: the pointer rested on the traffic lights at \(Int(p.x)),\(Int(p.y)) (menu windows \(menus)); "
                          + (good ? "moved to the page" : "move not delivered: \(out.prefix(120))") + "; not active, no Esc")
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: done)
            }
            UIDriverClient.run(["--key", "esc"]) { escOK, escOut in
                self.note("fullscreen exit: the pointer rested on the traffic lights at \(Int(p.x)),\(Int(p.y)) (menu windows \(menus)); "
                          + (good ? "moved to the page" : "move not delivered: \(out.prefix(120))")
                          + (escOK ? ", Esc sent" : ", Esc not delivered: \(escOut.prefix(120))") + " before the quit")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: done)
            }
        }
    }

    /// fsfollow: where a page case is (the last stage it reached) and the WebKit scripts that haven't answered, for the
    /// attempt-budget FAIL line.
    static var fullscreenStage = "" {
        didSet { fullscreenStages.append((CACurrentMediaTime(), fullscreenStage)) }
    }
    /// Every stage with its time: where the attempt's seconds went (the note at the end, and the budget FAIL line).
    static var fullscreenStages: [(time: CFTimeInterval, stage: String)] = []
    static var fullscreenStagesDescription: String {
        guard let first = fullscreenStages.first?.time else { return "" }
        return fullscreenStages.map { String(format: "%.1f %@", $0.time - first, $0.stage) }.joined(separator: " | ")
    }
    static var fullscreenPending: [Int: (expression: String, since: CFTimeInterval)] = [:]
    static var fullscreenStageDescription: String {
        let now = CACurrentMediaTime()
        let pending = fullscreenPending.sorted { $0.key < $1.key }
            .map { String(format: "“%@” %.1f s", String($0.value.expression.prefix(60)), now - $0.value.since) }.joined(separator: ", ")
        let trail = WebKitTab.fullscreenTrail.suffix(12).map { String(format: "%+.0f %@", ($0.time - now) * 1000, $0.what) }.joined(separator: " | ")
        let windows = NSApp.windows.filter(\.isVisible).map {
            "\(type(of: $0))\($0.isKeyWindow ? " key" : "")\($0.styleMask.contains(.fullScreen) ? " fs" : "") a\(String(format: "%.2f", $0.alphaValue))"
        }.joined(separator: ", ")
        return "\(fullscreenStage); WebKit scripts unanswered [\(pending)]; windows [\(windows)]; active \(NSApp.isActive); trail (ms from now) [\(trail)]"
    }

    /// The last guard (WindowController.trafficLightsMoved): a titlebar move reported from deep in the stack, as in
    /// AppKit's fight with the layout, isn't answered there, and the next turn puts the traffic lights back. No full
    /// screen needed: the move is posted from a stack 3 MB deep.
    private func titlebarStackGuardCheck() {
        guard let container = c.window.standardWindowButton(.closeButton)?.superview?.superview,
              !c.window.styleMask.contains(.fullScreen) else { return }
        var placed = NSRect.zero
        run { [self] in
            c.positionTrafficLights()
            placed = container.frame
            var moved = placed
            moved.origin.y -= 7
            moved.size.height += 7
            // Moved quietly, then reported from deep down: turning the notifications back on posts the move.
            container.postsFrameChangedNotifications = false
            container.frame = moved
            var depth = 0
            var there = NSRect.zero
            Self.onDeepStack(3 << 20) {
                depth = Self.stackInUse
                container.postsFrameChangedNotifications = true
                there = container.frame
            }
            check(there == moved, "titlebar guard: a move reported \(depth >> 10) KB deep in the stack (of "
                  + "\(pthread_get_stacksize_np(pthread_self()) >> 10) KB) isn't answered there (\(there == moved ? "left" : "put back"))")
        }
        wait(0.3)
        run { [self] in check(container.frame == placed, "titlebar guard: the next turn puts the traffic lights back (\(container.frame == placed))") }
    }

    /// Exercise the private window's actual layout helper without entering fullscreen or moving AppKit's views.
    /// A stand-in window supplies buttons whose container can be loaned to a second, never-shown window.
    private func privateTitlebarOwnershipCheck() {
        let home = FullscreenTrafficLightWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
                                               styleMask: [.titled], backing: .buffered, defer: false)
        let away = NSWindow(contentRect: home.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        home.isReleasedWhenClosed = false
        away.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 32))
        let row = NSView(frame: container.bounds)
        container.addSubview(row)
        home.contentView?.addSubview(container)
        home.testButtons = (0..<3).map { _ in NSButton(frame: NSRect(x: 5, y: 5, width: 14, height: 14)) }
        home.testButtons.forEach { row.addSubview($0) }
        let lights = TrafficLights(window: home)
        let placed = container.frame
        away.contentView?.addSubview(container)
        container.frame = NSRect(x: placed.origin.x, y: 4, width: placed.width, height: 31)
        let loaned = container.frame
        lights.place()
        check(container.frame == loaned, "private titlebar: leave the container alone in another window")
        run { [self] in
            check(container.frame == loaned, "private titlebar: queued frame observers do not fight the borrowed container")
            home.contentView?.addSubview(container)
            lights.place()
            check(container.frame == placed, "private titlebar: restore windowed positions after the container returns")
            home.close()
            away.close()
        }
    }

    /// How much of this thread's stack is in use (it grows down from its top).
    static var stackInUse: Int {
        var here = 0
        let top = UInt(bitPattern: pthread_get_stackaddr_np(pthread_self()))
        return withUnsafeMutablePointer(to: &here) { Int(bitPattern: top &- UInt(bitPattern: $0)) }
    }

    /// Runs `body` with at least `bytes` of the stack in use.
    @inline(never) static func onDeepStack(_ bytes: Int, _ body: () -> Void) {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 1000) { pad in
            pad.initialize(repeating: 1)
            if stackInUse < bytes { onDeepStack(bytes, body) } else { body() }
            precondition(pad[999] == 1)
        }
    }

    /// AppKit enters a native full screen only for the active app (it answers willEnter, then didFailToEnter). The ship
    /// suite never activates its runs, so there this skips; the investigator activates its scratch app.
    private func appIsActive(_ what: String) -> Bool {
        if NSApp.isActive { return true }
        skip("\(what): the app isn't active (AppKit enters full screen only for the active app)")
        return false
    }

    /// The ways out of a native full screen. Each reaches AppKit's exit transition by another path.
    enum FullscreenExitWay: String, CaseIterable {
        case escape = "Esc pressed twice"
        case menu = "View menu"
        case button = "green button"
        case shortcut = "⌃⌘F"
        case toggle = "toggleFullScreen"
        case controller = "FullScreenController.exit"
    }

    /// Leaves native full screen `way`. Keys go through the app's own event queue (no HID).
    private func leaveFullScreen(_ way: FullscreenExitWay) {
        let w = c.window
        switch way {
        case .escape:
            for delay in [0, 0.12] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.postEscape(to: w) }
            }
        case .menu:
            // On macOS 26 AppKit's own copy of the item comes first; both go to the window (FullScreenMenu).
            let view = NSApp.mainMenu?.items.first { $0.submenu?.title == "View" }?.submenu
            if let view, let item = view.items.first(where: { $0.action == FullScreenMenu.action }) {
                FullScreenMenu.shared.menuNeedsUpdate(view)
                // The item has no target: it goes to the key window, which a run that wasn't activated has none of.
                let sent = NSApp.sendAction(FullScreenMenu.action, to: item.target, from: item)
                note("fullscreen exit: View → \(item.title)" + (sent ? "" : " found no key window; toggling the window"))
                if !sent { w.toggleFullScreen(nil) }
            } else {
                note("fullscreen exit: no View menu item; toggling the window")
                w.toggleFullScreen(nil)
            }
        case .button:
            // In full screen AppKit keeps the green button DISABLED while its titlebar is at rest (out of sight, or at
            // alpha 0 in the menu bar's band where the menu bar stays shown) and enables it once the pointer brings the
            // titlebar down (fsexit, 2026-11-24: `enabled false`, action _setNeedsZoom: to the window). performClick
            // on a disabled button does nothing, so a posted-only cycle sends the button's own action to its target, as
            // its click would; the `real` case clicks it with the real pointer after the top-edge reveal.
            guard let zoom = w.standardWindowButton(.zoomButton) else { return w.toggleFullScreen(nil) }
            let p = NSEvent.mouseLocation
            note("fullscreen exit: green button enabled \(zoom.isEnabled), titlebar revealed \(c.fullScreen.titlebarRevealed), "
                 + "pointer at \(Int(p.x)),\(Int(p.y)) (screen top \(Int(w.screen?.frame.maxY ?? 0)))")
            if zoom.isEnabled { zoom.performClick(nil); return }
            let sent = zoom.action.map { NSApp.sendAction($0, to: zoom.target, from: zoom) } ?? false
            note("fullscreen exit: green button disabled at rest (AppKit); sent its action \(zoom.action.map(NSStringFromSelector) ?? "nil") "
                 + "to \(zoom.target.map { "\(type(of: $0))" } ?? "nil"): \(sent)")
            if !sent { w.toggleFullScreen(nil) }
        case .shortcut:
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [.control, .command],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, characters: "f",
                                               charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        case .toggle: w.toggleFullScreen(nil)
        case .controller: c.fullScreen.exit()
        }
    }

    static func postEscape(to w: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: w.windowNumber, context: nil, characters: "\u{1b}",
                                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                NSApp.postEvent(e, atStart: false)
            }
        }
    }

    /// The traffic lights are at Arc's centres in the browser window itself (not AppKit's full-screen titlebar window).
    private func trafficLightsAtArc() -> (Bool, String) {
        let w = c.window
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { w.standardWindowButton($0) }
        let centers = buttons.map { b -> CGPoint in
            let r = b.convert(b.bounds, to: nil)
            return CGPoint(x: r.midX, y: w.frame.height - r.midY)
        }
        let ok = centers.count == 3 && buttons.allSatisfy { $0.window === w }
            && zip(centers, AircMetrics.Window.trafficLightCenters).allSatisfy { abs($0.x - $1.x) <= 0.5 && abs($0.y - $1.y) <= 0.5 }
        return (ok, centers.map { "(\(Int($0.x.rounded())),\(Int($0.y.rounded())))" }.joined(separator: " "))
    }

    /// Native full-screen cycles, one per `ways` entry. `inFullScreen` runs while the window is in full screen, before
    /// it is left (cycle number, done).
    private func fullscreenNativeCycles(_ tag: String = "native", ways: [FullscreenExitWay] = FullscreenExitWay.allCases,
                                        permitted: @escaping () -> Bool,
                                        inFullScreen: ((Int, @escaping () -> Void) -> Void)? = nil) {
        for (i, way) in ways.enumerated() {
            let name = "\(tag) fullscreen cycle \(i + 1) (\(way.rawValue))"
            var entered = false
            var moves = 0
            var observer: NSObjectProtocol?
            var transitions: [NSObjectProtocol] = []
            var seen: [String] = []
            var before = ""
            // wkfsnative: when AppKit said what, in ms from the enter request (the leave request is "leave").
            var timeline: [String] = []
            var t0 = 0.0
            var deferredBefore = 0
            var togglesBefore = 0
            var exitsBefore = 0
            var keyMonitor: Any?
            var enterDone = false
            let stamp = { (what: String) in timeline.append("\(what) +\(Int((CACurrentMediaTime() - t0) * 1000))") }
            run { [self] in
                guard permitted(), appIsActive(name) else { return }
                entered = true
                // What AppKit said, for a failed enter: the notifications seen, and the window's state before it.
                let w = c.window
                for (n, tag) in [(NSWindow.willEnterFullScreenNotification, "willEnter"), (NSWindow.didEnterFullScreenNotification, "didEnter"),
                                 (NSWindow.willExitFullScreenNotification, "willExit"), (NSWindow.didExitFullScreenNotification, "didExit")] {
                    transitions.append(NotificationCenter.default.addObserver(forName: n, object: w, queue: nil) { _ in
                        seen.append(tag)
                        stamp(tag)
                        if tag == "didEnter" { enterDone = true }
                    })
                }
                t0 = CACurrentMediaTime()
                deferredBefore = c.fullScreen.deferredToggles
                togglesBefore = BrowserHostWindow.toggles
                exitsBefore = c.fullScreen.exitRequests
                // Where each key goes while AppKit is entering or leaving (a posted ⌃⌘F or Esc mid-enter was lost).
                keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                    let ours = e.window === self?.c.window
                    stamp("key \(e.keyCode) (window \(ours ? "ours" : e.window.map { "\(type(of: $0))" } ?? "none"), key "
                          + "\(NSApp.keyWindow === self?.c.window ? "ours" : NSApp.keyWindow.map { "\(type(of: $0))" } ?? "none"))")
                    return e
                }
                before = "app active \(NSApp.isActive), key \(w.isKeyWindow), on the active Space \(w.isOnActiveSpace), "
                    + "visible \(w.occlusionState.contains(.visible)), primary \(w.collectionBehavior.contains(.fullScreenPrimary))"
                w.toggleFullScreen(nil)
            }
            step { [self] done in
                guard entered else { return done() }
                waitUntil({ self.c.window.styleMask.contains(.fullScreen) && self.c.isFullscreen }, timeout: 6, then: done)
            }
            // AIRC_FULLSCREEN_EARLY_EXIT=1 (wkfsnative's stress): leave 50 ms into the enter, before AppKit's didEnter, as
            // the busy-Mac reds did after their 1 s wait (enters of 1-7 s).
            wait(ProcessInfo.processInfo.environment["AIRC_FULLSCREEN_EARLY_EXIT"] == "1" ? 0.05 : 1)
            if let inFullScreen {
                step { done in entered ? inFullScreen(i + 1, done) : done() }
            }
            run { [self] in
                guard entered else { return }
                let inFull = c.isFullscreen && c.window.styleMask.contains(.fullScreen)
                check(inFull, "\(name): entered" + (inFull ? "" : " (AppKit: \(seen.isEmpty ? "nothing" : seen.joined(separator: " ")); \(before))"))
                seen = []
                // Every move of the titlebar container while leaving, AppKit's and ours. The crash was a fight over it
                // that never ended; a few dozen moves mean a guard had to cut one short.
                if let container = c.window.standardWindowButton(.closeButton)?.superview?.superview {
                    container.postsFrameChangedNotifications = true
                    observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: container,
                                                                      queue: nil) { _ in moves += 1 }
                }
            }
            // A key AppKit gets before its didEnter never reaches the app (wkfsnative: a posted Esc or ⌃⌘F 80-800 ms
            // before didEnter was in no key-down monitor 7 s later, with 0 exit requests), as a person's keys during
            // the animation. Esc and ⌃⌘F test Airc's keys, so they go once the enter is over; the other ways go at
            // once, and a request before didEnter waits in FullScreenController (AIRC_FULLSCREEN_EARLY_EXIT=1).
            if way == .escape || way == .shortcut {
                step { [self] done in
                    guard entered, !enterDone else { return done() }
                    let start = CACurrentMediaTime()
                    waitUntil({ enterDone }, timeout: 6) {
                        self.note("\(name): keys wait for AppKit's didEnter (\(Int((CACurrentMediaTime() - start) * 1000)) ms)")
                        done()
                    }
                }
            }
            run { [self] in
                guard entered else { return }
                stamp("leave")
                leaveFullScreen(way)
            }
            step { [self] done in
                guard entered else { return done() }
                waitUntil({ !self.c.isFullscreen && !self.c.window.styleMask.contains(.fullScreen) }, timeout: 6, then: done)
            }
            wait(0.8)
            run { [self] in
                observer.map(NotificationCenter.default.removeObserver)
                transitions.forEach(NotificationCenter.default.removeObserver)
                keyMonitor.map(NSEvent.removeMonitor)
                keyMonitor = nil
                guard entered else { return }
                if !seen.isEmpty, seen != ["willExit", "didExit"] { note("\(name): AppKit while leaving: \(seen.joined(separator: " "))") }
                note("\(name): timeline ms \(timeline.joined(separator: ", ")); requests that waited for a transition "
                     + "\(c.fullScreen.deferredToggles - deferredBefore), window toggles \(BrowserHostWindow.toggles - togglesBefore), "
                     + "exit requests \(c.fullScreen.exitRequests - exitsBefore)")
                let w = c.window
                check(!c.isFullscreen && !w.styleMask.contains(.fullScreen), "\(name): exited full screen")
                check(!w.titlebarAccessoryViewControllers.contains { $0 is FullScreenRevealAccessory },
                      "\(name): accessory removed after transition")
                check(moves < 40, "\(name): the titlebar moved \(moves) times while leaving (no fight with AppKit)")
                let (atArc, centers) = trafficLightsAtArc()
                check(atArc, "\(name): traffic lights back at Arc's centres \(centers)")
            }
            // The next cycle starts windowed and settled (didExit, not only the style mask), whatever failed.
            step { [self] done in
                guard c.window.styleMask.contains(.fullScreen) || c.isFullscreen else { return done() }
                if c.window.styleMask.contains(.fullScreen) { c.window.toggleFullScreen(nil) }
                waitUntil({ !self.c.window.styleMask.contains(.fullScreen) && !self.c.isFullscreen }, timeout: 8, then: done)
            }
        }
    }

    /// A double ⌃⌘F, or Esc Esc then ⌃⌘F: requests that land in the middle of AppKit's transitions.
    private func fullscreenRapidToggles(permitted: @escaping () -> Bool) {
        let w = { self.c.window }
        let settled = { self.c.isFullscreen == w().styleMask.contains(.fullScreen) }
        var go = false
        func settle(_ name: String) {
            wait(1.5)
            step { [self] done in waitUntil(settled, timeout: 6, then: done) }
            wait(1)
            run { [self] in
                guard go else { return }
                check(settled(), "native-rapid \(name): settled with the window and the layout agreeing "
                      + "(window \(w().styleMask.contains(.fullScreen) ? "full screen" : "windowed"), layout \(c.isFullscreen ? "full screen" : "windowed"))")
            }
            step { [self] done in
                guard w().styleMask.contains(.fullScreen) else { return done() }
                w().toggleFullScreen(nil)
                waitUntil({ !w().styleMask.contains(.fullScreen) && !self.c.isFullscreen }, timeout: 6, then: done)
            }
            wait(0.8)
            run { [self] in
                guard go else { return }
                let (atArc, centers) = trafficLightsAtArc()
                check(!w().styleMask.contains(.fullScreen) && !c.isFullscreen && atArc,
                      "native-rapid \(name): windowed and alive afterwards, traffic lights \(centers)")
            }
        }
        // 1. Leave while still entering.
        run { go = permitted() && self.appIsActive("native-rapid"); if go { w().toggleFullScreen(nil) } }
        wait(0.15)
        run { if go { w().toggleFullScreen(nil) } }
        settle("leave while entering")
        // 2. Enter again while still leaving.
        run { go = permitted() && self.appIsActive("native-rapid"); if go { w().toggleFullScreen(nil) } }
        step { [self] done in waitUntil({ !go || (w().styleMask.contains(.fullScreen) && self.c.isFullscreen) }, timeout: 6, then: done) }
        wait(1)
        run { [self] in if go { c.fullScreen.exit() } }
        wait(0.15)
        run { if go { w().toggleFullScreen(nil) } }
        settle("enter while leaving")
        // 3. Leave twice at once: Esc Esc, ⌃⌘F and the controller's exit together. Only the first counts.
        run { go = permitted() && self.appIsActive("native-rapid"); if go { w().toggleFullScreen(nil) } }
        step { [self] done in waitUntil({ !go || (w().styleMask.contains(.fullScreen) && self.c.isFullscreen) }, timeout: 6, then: done) }
        wait(1)
        run { [self] in
            guard go else { return }
            c.fullScreen.exit()
            c.fullScreen.exit()
            Self.postEscape(to: w())
            Self.postEscape(to: w())
        }
        settle("several exits at once")
    }

    #if canImport(AircCore)
    /// The cases with a loopback page: a muted synthetic video (canvas stream, no device) and a box with an Exit button.
    private func fullscreenPageChecks(mode: String, permitted: @escaping () -> Bool) {
        guard let engine = app?.engine as? ChromiumEngine else { skip("fullscreen exit \(mode): Chromium unavailable"); return }
        let webKit = mode.hasPrefix("webkit") || mode == "native-webkit"
        var server: LocalPageServer?
        var page: EngineTab?
        var little: LittleArcController?
        var entered = false
        app?.settings.values.pipAutomatic = true
        var originalTab = ""
        let originalSpace = c.currentSpaceID
        var otherSpace = ""
        var emptySpace = ""
        var webOtherTab = ""
        var otherTab = ""
        let littleJoined = LittleArcController.joinsActiveSpace
        var evaluations = 0
        let html = """
        <title>Fullscreen fixture</title><div id="box"><button id="leave" onclick="document.exitFullscreen()">Exit</button></div>
        <canvas id="canvas" width="160" height="90"></canvas><video id="video" muted playsinline></video>
        <script>
        const ctx=canvas.getContext('2d');let n=0;
        setInterval(()=>{ctx.fillStyle=`hsl(${n++%360},70%,50%)`;ctx.fillRect(0,0,160,90)},40);
        video.srcObject=canvas.captureStream(25);
        addEventListener('keydown',e=>{if(e.key==='Escape')window.__esc=(window.__esc||0)+1});
        </script>
        """
        if webKit || mode == "native-esc" { ProtectedMedia.shared.testHosts = ["localhost"] }
        step { [self] done in
            server = LocalPageServer(responses: ["/fullscreen": .init(body: html)])
            server?.start { port in
                guard let port else { self.check(false, "fullscreen: loopback fixture starts"); return done() }
                // "localhost" plays a listed service (Safari's engine); 127.0.0.1 is the same server as Chromium's site.
                let url = "http://\(webKit ? "localhost" : "127.0.0.1"):\(port)/fullscreen"
                if mode == "little" {
                    // As in the owner's build: Little Arc joins the active Space and may sit over full screen.
                    LittleArcController.joinsActiveSpace = true
                    little = self.app?.openLittleArc(url: URL(string: url), spaceID: self.c.currentSpaceID)
                    page = little?.page
                    if ProcessInfo.processInfo.environment["AIRC_FULLSCREEN_ACTIVATE"] == "1" {
                        little?.window.makeKeyAndOrderFront(nil)
                    }
                } else if let tab = try? self.c.store.openTab(url: url, inSpace: self.c.currentSpaceID, activate: false) {
                    if mode == "split" || mode == "native-split",
                       let second = try? self.c.store.openTab(url: url, inSpace: self.c.currentSpaceID, activate: false) {
                        _ = try? self.c.store.createSplit([tab.id, second.id], inSpace: self.c.currentSpaceID, focused: tab.id)
                    }
                    originalTab = tab.id
                    if mode == "switch" || mode == "native-switch" || mode == "webkit-switch" || mode == "webkit-esc" {
                        otherTab = (try? self.c.store.openTab(url: "about:blank", inSpace: originalSpace, activate: false))?.id ?? ""
                        otherSpace = (try? self.c.store.createSpace(name: "Fullscreen other", icon: nil, theme: self.c.store.selectedSpace.theme,
                            profileID: self.c.store.defaultProfile.id, after: originalSpace))?.id ?? ""
                        emptySpace = (try? self.c.store.createSpace(name: "Fullscreen empty", icon: nil, theme: self.c.store.selectedSpace.theme,
                            profileID: self.c.store.defaultProfile.id, after: otherSpace))?.id ?? ""
                        if webKit { webOtherTab = (try? self.c.store.openTab(url: url, inSpace: originalSpace, activate: false))?.id ?? "" }
                        // Both populated and empty Spaces must end the outgoing page's element presentation.
                        if !otherSpace.isEmpty { _ = try? self.c.store.openTab(url: "about:blank", inSpace: otherSpace, activate: true) }
                    }
                    self.c.reloadAll(animated: false)
                    self.c.show(tab.id, focus: true)
                    page = self.c.engineTab(for: tab.id)
                }
                self.waitUntil({ page?.title == "Fullscreen fixture" && page?.isLoading == false }, timeout: 6) {
                    if webKit {
                        self.check(ProtectedMedia.isWebKitPage(page), "fullscreen \(mode): the fixture is a Safari's-engine page")
                    }
                    done()
                }
            }
        }
        /// A script's Bool result. Chromium: DevTools with a user gesture, promises awaited. WebKit: evaluateJavaScript
        /// (WebKit counts it as a user gesture), no promises: pass a synchronous expression.
        func evaluate(_ expression: String, on target: EngineTab? = nil, _ completion: @escaping (Bool) -> Void) {
            guard let p = target ?? page else { return completion(false) }
            if ProtectedMedia.isWebKitPage(p) {
                evaluations += 1
                let id = evaluations
                Self.fullscreenPending[id] = (expression, CACurrentMediaTime())
                p.evaluate(expression) {
                    Self.fullscreenPending[id] = nil
                    completion(($0 as? Bool) ?? (($0 as? NSNumber)?.boolValue ?? false))
                }
                return
            }
            engine.devToolsCall("Runtime.evaluate", params: ["expression": expression, "userGesture": true,
                "awaitPromise": true, "returnByValue": true], in: p) { reply, _ in
                completion((reply?["result"] as? [String: Any])?["value"] as? Bool == true)
            }
        }
        /// Polls `expression` until it is true (or `timeout`), then calls `done` with the last result.
        func poll(_ expression: String, timeout: Double, on target: EngineTab? = nil, _ done: @escaping (Bool) -> Void) {
            let deadline = Date().addingTimeInterval(timeout)
            func again() {
                evaluate(expression, on: target) { ok in
                    if ok || Date() > deadline { return done(ok) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: again)
                }
            }
            again()
        }
        func playVideo(_ tag: String) {
            step { [self] done in
                if ProtectedMedia.isWebKitPage(page) {
                    evaluate("video.play();true") { _ in poll("!video.paused", timeout: 3) { ok in self.check(ok, "\(tag): muted synthetic video playing"); done() } }
                } else {
                    evaluate("video.play().then(()=>!video.paused)") { ok in self.check(ok, "\(tag): muted synthetic video playing"); done() }
                }
            }
        }
        func pictureInPicture(_ p: EngineTab?) -> Bool { p.flatMap { PiPEngineOverlay.state($0, in: engine) } != nil }
        func cleanUp() {
            run { [self] in
                if let little { little.window.performClose(nil) }
                if let page { engine.closePictureInPicture(page) }
                LittleArcController.joinsActiveSpace = littleJoined
                server?.stop()
            }
        }

        // The suite cannot activate its window. Check the real routing on an ordinary WebKit page as well:
        // reselecting preserves it, but both engine destinations and both kinds of Space ask it to leave fullscreen.
        if mode == "webkit-esc" || mode == "webkit-switch" {
            run { [self] in
                guard let wk = page as? WebKitTab else { return check(false, "WebKit hide contract: missing page") }
                let before = wk.elementFullscreenExitRequests
                c.show(originalTab, focus: false)
                check(wk.elementFullscreenExitRequests == before, "WebKit hide contract: reselect keeps the presentation")
            }
            for destination in ["webkit", "chromium", "space", "empty"] {
                var before = 0
                var chromiumBefore = 0
                run { [self] in
                    before = (page as? WebKitTab)?.elementFullscreenExitRequests ?? -1
                    chromiumBefore = HybridTesting.emptyFullscreenExits
                    switch destination {
                    case "webkit": c.show(webOtherTab, focus: false)
                    case "chromium": c.show(otherTab, focus: false)
                    case "space": c.switchToSpace(otherSpace, animated: false)
                    default: c.switchToSpace(emptySpace, animated: false)
                    }
                }
                wait(0.15) // showEmpty defers engine deactivation until the next frame.
                run { [self] in
                    check(((page as? WebKitTab)?.elementFullscreenExitRequests ?? -1) > before,
                          "WebKit hide contract: \(destination) switch requests element exit")
                    if destination == "empty" {
                        check(HybridTesting.emptyFullscreenExits > chromiumBefore,
                              "empty Space contract: Chromium also receives an explicit element exit")
                    }
                    c.switchToSpace(originalSpace, animated: false)
                    c.show(originalTab, focus: false)
                }
            }
        }

        switch mode {
        case "native-video", "native-split", "native-webkit":
            playVideo("\(mode)")
            fullscreenNativeCycles(mode, ways: [.escape, .menu, .controller], permitted: permitted)
            cleanUp()
            return
        case "native-switch":
            // In full screen: another tab, another Space and back. Automatic picture in picture needs audible
            // playback (Chrome), which a muted test video isn't, so cycle 2 opens it itself and leaves full screen
            // with the picture in picture still open.
            playVideo(mode)
            fullscreenNativeCycles(mode, ways: [.menu, .escape], permitted: permitted) { [self] cycle, done in
                let pip: (@escaping () -> Void) -> Void = { next in
                    guard cycle == 2 else { return next() }
                    evaluate("video.requestPictureInPicture().then(()=>document.pictureInPictureElement===video)") { ok in
                        self.check(ok, "native-switch cycle 2: the video in picture in picture, in full screen")
                        next()
                    }
                }
                pip { [self] in
                    c.show(otherTab, focus: false)
                    waitUntil({ pictureInPicture(page) }, timeout: 2.5) { [self] in
                        note("native-switch cycle \(cycle): another tab in full screen, picture in picture \(pictureInPicture(page) ? "open" : "not open")")
                        c.switchToSpace(otherSpace, animated: false)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                            c.switchToSpace(originalSpace, animated: false)
                            if cycle == 1 { c.show(originalTab, focus: false) }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                                check(c.isFullscreen, "native-switch cycle \(cycle): still in full screen after the tab and Space switches")
                                done()
                            }
                        }
                    }
                }
            }
            run { [self] in
                c.show(originalTab, focus: false)
                note("native-switch: back on the video tab, picture in picture \(pictureInPicture(page) ? "open" : "closed")")
            }
            wait(0.6)
            cleanUp()
            return
        case "native-esc":
            // Arc (arc_behavior_spec "Full screen"): one Esc goes to the page; only Esc twice or held leaves. One Esc
            // with the focus in a Chromium page, on no page (the window itself), and in a Safari's-engine page.
            var webTab = ""
            run { [self] in
                let url = (page?.url?.absoluteString ?? "").replacingOccurrences(of: "127.0.0.1", with: "localhost")
                webTab = (try? c.store.openTab(url: url, inSpace: c.currentSpaceID, activate: false))?.id ?? ""
                c.reloadAll(animated: false)
            }
            let places = ["a Chromium page", "the window, no page focused", "a Safari's-engine page"]
            fullscreenNativeCycles(mode, ways: [.controller, .controller, .controller], permitted: permitted) { [self] cycle, done in
                c.show(cycle == 3 ? webTab : originalTab, focus: false)
                // The page exists once its tab is shown.
                let target: EngineTab? = cycle == 3 ? c.engineTab(for: webTab) : page
                waitUntil({ target?.title == "Fullscreen fixture" && target?.isLoading == false }, timeout: 6) { [self] in
                    if cycle == 2 { c.window.makeFirstResponder(nil) } else { target?.focus() }
                    let responder = c.window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
                    evaluate("(window.__esc=0,true)", on: target) { _ in
                        let before = self.c.fullScreen.exitRequests
                        // Who leaves on one Esc: the stack AppKit posts willExit from (it does so synchronously).
                        var leaving: [String] = []
                        let watcher = NotificationCenter.default.addObserver(forName: NSWindow.willExitFullScreenNotification,
                                                                             object: self.c.window, queue: nil) { _ in
                            leaving = Thread.callStackSymbols
                        }
                        Self.postEscape(to: self.c.window)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            evaluate("window.__esc===1", on: target) { seen in
                                NotificationCenter.default.removeObserver(watcher)
                                let stayed = self.c.window.styleMask.contains(.fullScreen) && self.c.isFullscreen
                                if !stayed, !leaving.isEmpty {
                                    // The frames between the event and AppKit's transition (symbols only, no paths).
                                    let frames = leaving.compactMap { line -> String? in
                                        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                                        return parts.count > 3 ? parts[3...].joined(separator: " ") : nil
                                    }
                                    self.note("native-esc (\(places[cycle - 1])): left from: " + frames.prefix(40).joined(separator: " | "))
                                }
                                self.check(stayed, "native-esc (\(places[cycle - 1])): one Esc stays in full screen (the page saw it \(seen), "
                                           + "exit requests \(self.c.fullScreen.exitRequests - before), first responder \(responder), "
                                           + "WebKit page \(ProtectedMedia.isWebKitPage(target)))")
                                guard !stayed else { return done() }
                                // One Esc left: back into full screen for the cycle's own exit.
                                self.waitUntil({ !self.c.isFullscreen && !self.c.window.styleMask.contains(.fullScreen) }, timeout: 6) {
                                    self.c.window.toggleFullScreen(nil)
                                    self.waitUntil({ self.c.window.styleMask.contains(.fullScreen) && self.c.isFullscreen }, timeout: 6) {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: done)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            cleanUp()
            return
        case "webkit-esc":
            // No real full screen needed: in full screen's layout, one Esc that a Safari's-engine page sees but doesn't
            // use comes back up the responder chain as cancelOperation: (WebPageProxy::executeSavedCommandBySelector),
            // and the window's would leave full screen on it (native-esc's stack). It has to stop in RootView.
            step { [self] done in
                guard let page, let window = page.view.window else {
                    check(false, "webkit-esc: the Safari's-engine page has no window")
                    return done()
                }
                page.focus()
                c.fullScreen.willEnter()
                let stopped = RootView.cancelsStopped
                evaluate("(window.__esc=0,true)") { _ in
                    // A key goes to the key window; a run that isn't active has none (see "escape" below).
                    let viaApp = NSApp.keyWindow === window
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                            if viaApp { NSApp.sendEvent(e) } else { window.sendEvent(e) }
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        evaluate("window.__esc===1") { seen in
                            let n = RootView.cancelsStopped - stopped
                            self.check(seen && n > 0, "webkit-esc: one Esc the Safari's-engine page saw (\(seen)) but didn't use stops in the "
                                       + "browser window (its cancelOperation stopped \(n)×), so full screen stays")
                            self.c.fullScreen.willExit()
                            self.c.fullScreen.didExit()
                            done()
                        }
                    }
                }
            }
            cleanUp()
            return
        case "little-over-native":
            // The owner's Little Arc joins the active Space (also a full screen's) as an auxiliary window.
            fullscreenNativeCycles(mode, ways: [.menu, .controller], permitted: permitted) { [self] cycle, done in
                LittleArcController.joinsActiveSpace = true
                little = app?.openLittleArc(url: page?.url, spaceID: c.currentSpaceID)
                little?.window.makeKeyAndOrderFront(nil)
                let lp = little?.page
                waitUntil({ lp?.title == "Fullscreen fixture" && lp?.isLoading == false }, timeout: 6) {
                    let aux = little?.window.collectionBehavior.contains(.fullScreenAuxiliary) == true
                    self.note("little-over-native cycle \(cycle): Little Arc open, auxiliary \(aux), on the active Space \(little?.window.isOnActiveSpace == true)")
                    evaluate("(async()=>{await box.requestFullscreen();const a=document.fullscreenElement===box;await document.exitFullscreen();return a})()", on: lp) { ok in
                        self.check(ok, "little-over-native cycle \(cycle): HTML5 full screen in Little Arc over the browser's")
                        // Cycle 1 closes Little Arc before leaving; cycle 2 leaves with it open.
                        if cycle == 1 { little?.window.performClose(nil); little = nil }
                        self.c.window.makeKeyAndOrderFront(nil)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: done)
                    }
                }
            }
            cleanUp()
            return
        default: break
        }

        let webKitFullscreen = { (page as? WebKitTab)?.webView.fullscreenState }
        var escapeTo = ""
        var presentationWindow: NSWindow?
        // redfix: WebKit's full-screen trail and its windows from the switch on (webkit-switch timeline note).
        var trailFrom = 0, switchAt: CFTimeInterval = 0
        let exits = mode == "switch" || mode == "webkit-switch" ? ["tab", "space", "empty"] : ["api", "escape", "button"]
        for target in ["box", "video"] {
            for exit in exits {
                let name = "HTML5 \(mode)/\(target)/\(exit)"
                step { [self] done in
                    Self.fullscreenStage = "\(name): enter"
                    guard permitted() else { entered = false; return done() }
                    if ProtectedMedia.isWebKitPage(page) {
                        guard appIsActive(name) else { entered = false; return done() }
                        // The tab was shown again just before (the hide contract above, or the last case's switch
                        // back); WebKit makes its document visible a moment later, and refuses full screen in a
                        // hidden one. A page that stays hidden on its own tab fails here.
                        Self.fullscreenStage = "\(name): page visible?"
                        poll("document.visibilityState==='visible'", timeout: 3) { visible in
                            guard visible else {
                                entered = false
                                self.check(false, "\(name): the page is visible again on its tab before entering (still hidden after 3 s)")
                                return done()
                            }
                            Self.fullscreenStage = "\(name): request"
                            evaluate("video.play();window.__fs='asked';\(target).requestFullscreen().then(()=>{__fs='in'},e=>{__fs='refused: '+e.message});true") { _ in
                                poll("document.fullscreenElement===\(target)", timeout: 4) { ok in
                                    entered = ok
                                    page?.evaluate("window.__fs") { state in
                                        self.check(ok, "\(name): entered (\(state ?? "-"), WebKit full screen \(String(describing: webKitFullscreen().map { $0.rawValue })))")
                                        // WebKit's own window animates in; leave it once it is there.
                                        Self.fullscreenStage = "\(name): entered, waiting for WebKit state 2"
                                        self.waitUntil({ webKitFullscreen() == .inFullscreen }, timeout: 3) {
                                            Self.fullscreenStage = "\(name): entered, WebKit state \(webKitFullscreen().map { "\($0.rawValue)" } ?? "-")"
                                            presentationWindow = page?.view.window
                                            done()
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        // fsreenter: why a request was refused, and whether the page's view had the focus Chromium 160
                        // requires (SuppressFullscreenFromUnfocusedView: first responder of the key window).
                        let focus: String = {
                            guard let v = page?.view, let w = v.window else { return "page view has no window" }
                            let r = w.firstResponder as? NSView
                            return "page view focused \(r.map { $0 === v || $0.isDescendant(of: v) } ?? false), window key \(w.isKeyWindow)"
                        }()
                        let js = "(async()=>{try{await video.play();await \(target).requestFullscreen()}catch(e){return 'refused: '+e.message"
                            + "+' (document.hasFocus '+document.hasFocus()+', '+document.visibilityState+')'}"
                            + "return document.fullscreenElement===\(target)?'in':'another element'})()"
                        guard let p = page else { entered = false; check(false, "\(name): entered (no page)"); return done() }
                        engine.devToolsCall("Runtime.evaluate", params: ["expression": js, "userGesture": true, "awaitPromise": true,
                                                                         "returnByValue": true], in: p) { reply, _ in
                            let v = (reply?["result"] as? [String: Any])?["value"] as? String ?? "no answer"
                            entered = v == "in"
                            self.check(entered, "\(name): entered" + (entered ? "" : " (\(v); \(focus))"))
                            done()
                        }
                    }
                }
                wait(0.4)
                step { [self] done in
                    Self.fullscreenStage = "\(name): leave (\(exit))"
                    guard entered, let page else { return done() }
                    trailFrom = WebKitTab.fullscreenTrail.count
                    switchAt = CACurrentMediaTime()
                    switch exit {
                    case "tab":
                        c.show(otherTab, focus: false)
                        done()
                    case "space":
                        c.switchToSpace(otherSpace, animated: false)
                        done()
                    case "empty":
                        c.switchToSpace(emptySpace, animated: false)
                        done()
                    case "escape":
                        // Chromium: DevTools Input would go straight to the renderer, past the browser's exclusive-access
                        // Esc handler, so Esc goes through the app's event loop (no HID). WebKit: to its full-screen window.
                        guard let window = ProtectedMedia.isWebKitPage(page) ? (NSApp.keyWindow ?? page.view.window) : page.view.window else {
                            self.check(false, "\(name): page has no window")
                            return done()
                        }
                        if !ProtectedMedia.isWebKitPage(page) { page.focus() }
                        // AppKit gives a key to the key window, as a real Esc pressed in this page is. A run that isn't
                        // active has none, and a posted key doesn't reach a page whose window isn't key, whatever window
                        // it names (Little Arc's page never saw it in the ship gate). So that window gets it itself then,
                        // as AppKit delivers it once the window is key.
                        let viaApp = NSApp.keyWindow === window
                        escapeTo = viaApp ? "the app (key window)" : "its window (key window: \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "none"))"
                        for type in [NSEvent.EventType.keyDown, .keyUp] {
                            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                isARepeat: false, keyCode: 53) {
                                if viaApp { NSApp.sendEvent(event) } else { window.sendEvent(event) }
                            }
                        }
                        done()
                    default:
                        let js = exit == "button" ? "(leave.click(),true)"
                            : ProtectedMedia.isWebKitPage(page) ? "(document.exitFullscreen(),true)" : "document.exitFullscreen().then(()=>true)"
                        evaluate(js) { _ in done() }
                    }
                }
                wait(0.4)
                step { [self] done in
                    Self.fullscreenStage = "\(name): waiting for the exit"
                    guard entered else { return done() }
                    let switched = exit == "tab" || exit == "space" || exit == "empty"
                    let webKitPage = ProtectedMedia.isWebKitPage(page)
                    // WebKit's full-screen window, or any other of its full-screen windows, still on screen.
                    let browserWindow = little?.window ?? c.window
                    func strayWindow() -> Bool {
                        (presentationWindow !== browserWindow && presentationWindow?.isVisible == true)
                            || NSApp.windows.contains { $0.isVisible && $0 !== browserWindow && String(describing: type(of: $0)).contains("FullScreen") }
                    }
                    var strayGone = ""
                    func finished(_ ok: Bool) {
                        let home = page?.view.window === browserWindow
                        let fs = webKitFullscreen().map { " WebKit full screen \($0.rawValue)," } ?? ""
                        if webKitPage && switched {
                            // WebKit pauses a muted video while its page is hidden (its own media policy, not the app's;
                            // Chromium keeps playing). So here: out of full screen and hidden on another tab or Space;
                            // the video must play again once its tab is back (asserted below).
                            check(ok, "\(name): exited while hidden behind another \(exit == "tab" ? "tab" : "Space"), browser alive (\(fs) page in its window \(home))")
                        } else {
                            check(ok && (home || switched),
                                  "\(name): exited, video still playing, browser alive (\(fs) page in its window \(home))")
                        }
                        if !ok, let page {
                            page.evaluate("JSON.stringify({fullscreen:!!document.fullscreenElement,paused:video.paused,pip:!!document.pictureInPictureElement,hidden:document.hidden,escSeen:window.__esc|0})") { v in
                                self.note("fullscreen exit state: \(v ?? "unavailable")" + (exit == "escape" ? ", Esc sent through \(escapeTo)" : ""))
                            }
                        }
                        if webKitPage {
                            let stray = strayWindow()
                            check(webKitFullscreen() == .notInFullscreen && !stray && home,
                                  "\(name): WebKit returned the page and closed its fullscreen window (stray \(stray), \(strayGone))")
                        }
                        // Cleanup even on failed exit; the next request must start windowed.
                        let leave = ProtectedMedia.isWebKitPage(page) ? "(document.fullscreenElement&&document.exitFullscreen(),true)"
                            : "(async()=>{if(document.fullscreenElement)await document.exitFullscreen();return true})()"
                        Self.fullscreenStage = "\(name): cleanup"
                        evaluate(leave) { _ in
                            if switched {
                                self.c.switchToSpace(originalSpace, animated: false)
                                // A person comes back with a sidebar click or ⌃Tab, which focus the page (show's default).
                                // Chromium 160 refuses full screen from an unfocused page view, so the next case's request
                                // needs it (fsreenter). WebKit's return is asserted as it was.
                                self.c.show(originalTab, focus: !webKitPage)
                            }
                            guard mode == "pip" else {
                                let settle = {
                                    self.waitUntil({ webKitFullscreen().map { $0 == .notInFullscreen } ?? true }, timeout: 4) {
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: done)
                                    }
                                }
                                guard webKitPage && switched else { return settle() }
                                // Back on its tab: inline in the browser window, visible and playing again.
                                return self.waitUntil({ page?.view.window === browserWindow }, timeout: 3) {
                                    poll("!document.fullscreenElement && !document.hidden && !video.paused", timeout: 3) { back in
                                        self.check(back && page?.view.window === browserWindow && !strayWindow(),
                                                   "\(name): back on its tab the video plays inline in the browser window")
                                        if !back {
                                            page?.evaluate("JSON.stringify({fullscreen:!!document.fullscreenElement,paused:video.paused,hidden:document.hidden})") { v in
                                                self.note("fullscreen return state: \(v ?? "unavailable")")
                                            }
                                        }
                                        settle()
                                    }
                                }
                            }
                            evaluate("video.requestPictureInPicture().then(()=>document.pictureInPictureElement===video)") { pip in
                                self.check(pip, "HTML5 exit to explicit PiP: video entered picture in picture")
                                evaluate("(async()=>{if(document.pictureInPictureElement)await document.exitPictureInPicture();return !document.pictureInPictureElement})()") { exited in
                                    self.check(exited, "HTML5 exit to explicit PiP: closed without crashing")
                                    done()
                                }
                            }
                        }
                    }
                    if webKitPage {
                        // AppKit's exit of WebKit's full-screen window took 3.0-5.3 s on buildmac (fsfollow, 2026-12-08); the page
                        // was out and playing every time it took more than 4 s. This asserts the exit, not its speed.
                        poll(switched ? "!document.fullscreenElement && document.hidden" : "!document.fullscreenElement && !video.paused", timeout: 6) { ok in
                            Self.fullscreenStage = "\(name): page out (\(ok)), WebKit state \(webKitFullscreen().map { "\($0.rawValue)" } ?? "-")"
                            self.waitUntil({ webKitFullscreen() == .notInFullscreen }, timeout: 4) {
                                Self.fullscreenStage = "\(name): WebKit state \(webKitFullscreen().map { "\($0.rawValue)" } ?? "-")"
                                // WebKit orders its full-screen window out just after it reports notInFullscreen
                                // (~20 ms). Wait for that, bounded: a window still up after 1 s is a stuck one.
                                let zero = CACurrentMediaTime()
                                // redfix: the windows other than the browser's, as they change (class, alpha, Space, full screen).
                                var windows: [String] = [], lastWindows = ""
                                func sampleWindows() {
                                    let now = NSApp.windows.filter { $0.isVisible && $0 !== browserWindow }.map {
                                        "\(type(of: $0)) a\(String(format: "%.2f", $0.alphaValue))\($0.isOnActiveSpace ? " active" : "")\($0.styleMask.contains(.fullScreen) ? " fs" : "")"
                                    }.joined(separator: "+")
                                    if now != lastWindows {
                                        windows.append(String(format: "%+.0f %@", (CACurrentMediaTime() - zero) * 1000, now.isEmpty ? "none" : now))
                                        lastWindows = now
                                    }
                                }
                                let sampler = Timer(timeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { sampleWindows() } }
                                RunLoop.main.add(sampler, forMode: .common)
                                sampleWindows()
                                self.waitUntil({ !strayWindow() }, timeout: 1) {
                                    strayGone = strayWindow() ? "window still up 1 s after state 0"
                                        : String(format: "window gone %.0f ms after state 0", (CACurrentMediaTime() - zero) * 1000)
                                    let lingered = strayWindow()
                                    finished(ok)
                                    // Timeline (notes only): when a lingering window went after all (bounded at 5 s).
                                    self.waitUntil({ !strayWindow() }, timeout: lingered ? 4 : 0) {
                                        sampler.invalidate()
                                        let gone = strayWindow() ? "still up 5 s after state 0"
                                            : String(format: "gone %.0f ms after state 0", (CACurrentMediaTime() - zero) * 1000)
                                        let kvo = (page as? WebKitTab).map { w in
                                            WebKitTab.fullscreenTrail.dropFirst(trailFrom).filter { $0.tab == w.tabID }
                                                .map { String(format: "%+.0f %@", ($0.time - zero) * 1000, $0.what) }.joined(separator: ", ")
                                        } ?? ""
                                        self.note(String(format: "\(name): timeline (ms from state 0; switch at %+.0f): window %@; windows [%@]; webkit [%@]",
                                                         (switchAt - zero) * 1000, gone, windows.joined(separator: " | "), kvo))
                                    }
                                }
                            }
                        }
                    } else {
                        evaluate("!document.fullscreenElement && !video.paused", finished)
                    }
                }
            }
        }
        cleanUp()
    }
    #endif
}

/// Main-loop guard; the external lldb harness independently enforces the same gate during debugger stops.
private final class FullscreenTrafficLightWindow: NSWindow {
    var testButtons: [NSButton] = []
    override func standardWindowButton(_ type: NSWindow.ButtonType) -> NSButton? {
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        guard let index = types.firstIndex(of: type), index < testButtons.count else { return nil }
        return testButtons[index]
    }
}

private final class FullscreenAttemptSafety {
    static var idle: Double {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    }
    private var previous = FullscreenAttemptSafety.idle
    private var timer: Timer?
    init(abort: @escaping () -> Void) {
        timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Self.idle
            if SnapshotRunner.screenLocked || now < 180 || now + 0.1 < previous {
                stop()
                abort()
            } else { previous = now }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }
    func stop() { timer?.invalidate(); timer = nil }
    deinit { stop() }
}
#endif
