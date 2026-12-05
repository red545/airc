// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircDesign
import AircKit

/// `--script littleflow` (both engines): where links from other apps go, and Little Airc growing into the main window.
/// Links "from another app" go through the app's own entry point (`openFromOtherApp`, with a made-up sending app's
/// bundle ID), and once as a real GURL Apple event to this process; never through Launch Services.
///   - routing: the default is unchanged (Little Airc); "Open links from other apps in: Main window" turns Little Airc
///     off; local links (127.0.0.1) can go to the main window; an app's own choice wins over both, either way; a real
///     Apple event with no path ("http://127.0.0.1:<port>") still finds its sending app; the sender is remembered for
///     Add App (never Airc itself);
///   - expand, posted: the green button (performClick), Window › Zoom, a double-click on the row (as System Settings
///     says), a live resize past the threshold (the delegate's live-resize calls with a real frame change; the hint
///     shows), and ⌘O each move the page into the main window in the Little Airc's Space in one step: on Chromium the
///     same live page (its script state kept); a ghost grows into the main window when it's on screen. A resize that
///     stays below the threshold, and the green button with the setting off, keep Little Airc;
///   - expand, real input (AIRC_REAL_KEYS=1, the stable UI driver, AIRC_UI_DEDICATED_SESSION=1): a real click on the
///     green button, a real ⌘O, and a real drag of the window's corner almost to the screen's.
extension SnapshotRunner {
    func littleFlowScenario() {
        var server: LocalPageServer?
        var base = ""
        var saved: AppSettings.Values?
        var target = ""
        let chromium = c.app?.engine.name.hasPrefix("Chromium") == true
        let page = "<title>flow</title><input id=f><script>window.__token=Math.random().toString(36).slice(2)</script>"
        let engine = chromium ? "C" : "W"

        waitForPage()
        step { [self] done in
            server = LocalPageServer(pages: ["/": page, "/flow": page])
            server?.start { port in
                base = port.map { "http://127.0.0.1:\($0)" } ?? ""
                if base.isEmpty { self.check(false, "littleflow: the loopback server starts") }
                done()
            }
        }
        closeLittleArcs()
        run { [self] in
            c.app?.settingsWindow?.window.orderOut(nil)
            saved = c.app?.settings.values
            // The Space a Little Airc window expands into: another one than the shown Space when there is one, so the
            // move shows it goes to the Little Airc's own Space (and profile), not just the window's current one.
            target = c.store.orderedSpaces.first { $0.id != c.currentSpaceID }?.id ?? c.currentSpaceID
            note("littleflow [\(engine)]: Spaces \(c.store.orderedSpaces.count), expanding into \(target == c.currentSpaceID ? "the shown Space" : "another Space")")
        }

        // MARK: Routing

        func reset(_ v: inout AppSettings.Values) {
            v.externalLinks = .littleArc
            v.appLinkRoutes = []
            v.localLinks = .asOthers
            v.linkRules = []
        }
        func routeCase(_ tag: String, source: String?, expect: ExternalLinkTarget, _ what: String, url: (() -> String)? = nil,
                       appleEvent: Bool = false, setup: @escaping (inout AppSettings.Values) -> Void) {
            closeLittleArcs()
            var link = ""
            run { [self] in
                guard let s = c.app?.settings else { return }
                var v = s.values
                reset(&v)
                setup(&v)
                s.values = v
                link = url?() ?? base + "/flow?case=" + tag
                if appleEvent {
                    if let failure = Self.sendGetURLEvent(URL(string: link)!) { check(false, "littleflow [\(engine)] \(tag): the Apple event is sent (\(failure))") }
                } else {
                    c.app?.openFromOtherApp([URL(string: link)!], source: source)
                }
            }
            step { [self] done in
                func inLittle() -> Bool { c.app?.littleArcs.contains { $0.page?.url?.absoluteString.hasPrefix(link) == true } == true }
                func inMain() -> Bool {
                    c.store.orderedSpaces.contains { s in c.store.todayTabs(ofSpace: s.id).contains { $0.url.hasPrefix(link) } }
                }
                waitUntil({ inLittle() || inMain() }, timeout: 8) {
                    // A moment more: the other place must stay empty.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        let little = inLittle(), main = inMain()
                        let ok = expect == .littleArc ? little && !main : main && !little && self.c.app?.littleArcs.isEmpty == true
                        self.check(ok, "littleflow [\(engine)] \(tag): \(what) (Little Airc \(little), main window tab \(main))")
                        done()
                    }
                }
            }
        }
        let tool = "com.example.devtool", mailer = "com.example.mailer"
        routeCase("default", source: tool, expect: .littleArc, "with nothing set, a link from another app opens in Little Airc, as before") { _ in }
        routeCase("local", source: tool, expect: .recentSpace, "Local and development links: Main window sends a 127.0.0.1 link to the main window") {
            $0.localLinks = .recentSpace
        }
        routeCase("app-little", source: tool, expect: .littleArc, "an app's own choice (Little Airc) wins over the local-links choice") {
            $0.localLinks = .recentSpace
            $0.appLinkRoutes = [AppLinkRoute(bundleID: tool, name: "Devtool", target: .littleArc)]
        }
        routeCase("app-main", source: mailer, expect: .recentSpace, "an app set to Main window opens its links in the main window") {
            $0.appLinkRoutes = [AppLinkRoute(bundleID: "COM.EXAMPLE.MAILER", name: "Mailer", target: .recentSpace)]
        }
        routeCase("off", source: tool, expect: .recentSpace, "Open links from other apps in: Main window turns Little Airc off for links") {
            $0.externalLinks = .recentSpace
        }
        routeCase("off-app-little", source: mailer, expect: .littleArc, "with Little Airc off, an app set to Little Airc still opens there") {
            $0.externalLinks = .recentSpace
            $0.appLinkRoutes = [AppLinkRoute(bundleID: mailer, name: "Mailer", target: .littleArc)]
        }
        routeCase("other-app", source: "com.example.chat", expect: .littleArc, "another app keeps the default when only some apps are set") {
            $0.appLinkRoutes = [AppLinkRoute(bundleID: mailer, name: "Mailer", target: .recentSpace)]
        }
        // A real Apple event (this process is its sender) with no path: the engine hands the link back as ".../", and
        // the sending app is still found.
        routeCase("appleevent", source: nil, expect: .recentSpace, "a real Apple event finds its sending app's choice (the link has no path)",
                  url: { base }, appleEvent: true) {
            $0.appLinkRoutes = [AppLinkRoute(bundleID: Bundle.main.bundleIdentifier ?? "-", name: "Airc", target: .recentSpace)]
        }
        run { [self] in
            let recent = c.app?.settings.values.recentLinkSources ?? []
            check(recent.prefix(3) == ["com.example.chat", mailer, tool] && !recent.contains(Bundle.main.bundleIdentifier ?? "-"),
                  "littleflow [\(engine)]: the apps that sent links are remembered for Add App, newest first, never Airc itself (\(recent.prefix(4)))")
        }

        // MARK: Expand

        var little: LittleArcController?
        var moved: EngineTab?
        var token = ""
        var ghosts = 0
        func openLittle(_ tag: String) {
            closeLittleArcs()
            run { [self] in
                guard let s = c.app?.settings else { return }
                var v = s.values
                reset(&v)
                s.values = v
                little = c.app?.openLittleArc(url: URL(string: base + "/flow?x=" + tag), spaceID: target)
                little?.window.makeKeyAndOrderFront(nil)
            }
            step { [self] done in
                waitUntil({ little?.page?.title == "flow" && little?.page?.isLoading == false }, timeout: 8) {
                    guard let p = little?.page else {
                        self.check(false, "littleflow [\(engine)] \(tag): the Little Airc window opens with its page")
                        return done()
                    }
                    moved = p
                    ghosts = LittleArcController.ghostsShown
                    p.evaluate("window.__token") { v in token = v as? String ?? ""; done() }
                }
            }
        }
        func expectMoved(_ tag: String, _ how: String, via: String? = nil) {
            step { [self] done in
                waitUntil({ self.c.app?.littleArcs.isEmpty == true }, timeout: 4) {
                    let tab = self.c.store.todayTabs(ofSpace: target).first { $0.url.contains("x=" + tag) }
                    let shown = tab != nil && self.c.shownTabID == tab?.id && self.c.currentSpaceID == target
                    let closed = self.c.app?.littleArcs.isEmpty == true
                    // `via` may list alternatives ("a|b"): any one of them in the recorded expand reason.
                    let viaOK = via.map { v in v.split(separator: "|").contains { little?.expandState.lastExpandVia?.contains($0) == true } } ?? true
                    let ghostExpected = self.c.window.isVisible && self.c.window.isOnActiveSpace && !LittleArcController.startsHidden
                        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    let ghost = LittleArcController.ghostsShown > ghosts
                    let head = "littleflow [\(engine)] \(tag): \(how) moves the page into the main window, in the Little Airc's Space, in one step"
                    let tail = "tab \(tab != nil), shown \(shown), Little Airc closed \(closed), via \(little?.expandState.lastExpandVia ?? "-"), "
                        + "ghost \(ghost)\(ghostExpected ? "" : " (not expected: main window off screen or motion reduced)")"
                    guard chromium, let tab, let p = self.c.engineTab(for: tab.id) else {
                        self.check(tab != nil && shown && closed && viaOK && (ghost || !ghostExpected),
                                   head + (chromium ? "" : " (WebKit opens the page again)") + " (" + tail + ")")
                        return done()
                    }
                    p.evaluate("window.__token") { v in
                        let same = p === moved && (v as? String) == token && !token.isEmpty
                        self.check(same && shown && closed && viaOK && (ghost || !ghostExpected),
                                   head + ", the same live page (same page \(p === moved), script state kept \((v as? String) == token)) (" + tail + ")")
                        done()
                    }
                }
            }
        }

        openLittle("green")
        run { little?.window.standardWindowButton(.zoomButton)?.performClick(nil) }
        expectMoved("green", "the green button (posted)", via: "green button")

        openLittle("zoom")
        run { little?.window.performZoom(nil) }
        // In a key window NSWindow.performZoom clicks the zoom button (the green button's action); otherwise AppKit asks
        // windowShouldZoom. Both expand; the reason says which path ran (release090 gate: "the green button" when key).
        expectMoved("zoom", "Window › Zoom (posted)", via: "Zoom|green button")

        // System Settings' title-bar double-click (read here as the app reads it).
        let dblAction = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        let dblZooms = !["Minimize", "None", "Do Nothing"].contains(dblAction)
        openLittle("double")
        run { [self] in
            guard let l = little, dblZooms else { return }
            // The second press of a double-click, handed to the row (a first press would start the window drag loop).
            let p = l.bar.convert(NSPoint(x: l.bar.bounds.midX - 40, y: 6), to: nil)
            if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: l.window.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1) {
                l.bar.mouseDown(with: e)
            }
            note("littleflow [\(engine)]: title-bar double-click is \(dblAction)")
        }
        if dblZooms {
            expectMoved("double", "a double-click on the row (posted to the row; System Settings: \(dblAction))", via: "double-click")
        } else {
            run { [self] in note("SKIP littleflow [\(engine)] double: System Settings' title-bar double-click is \(dblAction)") }
        }

        // Live resize, below the threshold: Little Airc stays.
        openLittle("small")
        step { [self] done in
            guard let l = little, let visible = l.window.screen?.visibleFrame else { return done() }
            let n = Notification(name: NSWindow.willStartLiveResizeNotification, object: l.window)
            l.windowWillStartLiveResize(n)
            l.window.setFrame(NSRect(x: visible.minX + 40, y: visible.maxY - 560, width: 760, height: 520), display: true)
            l.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: l.window))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                self.check(self.c.app?.littleArcs.count == 1 && l.page != nil,
                           "littleflow [\(engine)] small: a live resize that stays below the threshold keeps Little Airc (windows \(self.c.app?.littleArcs.count ?? 0))")
                done()
            }
        }
        // Past the threshold: the hint while dragging, then the move on letting go.
        openLittle("resize")
        step { [self] done in
            guard let l = little, let visible = l.window.screen?.visibleFrame else { return done() }
            l.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: l.window))
            l.window.setFrame(visible, display: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let hint = !l.toast.isHidden
                self.check(hint, "littleflow [\(engine)] resize: past the threshold a hint says letting go opens it in the Space (shown \(hint))")
                l.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: l.window))
                done()
            }
        }
        expectMoved("resize", "a live resize almost as big as the screen (delegate calls, real frame)", via: "dragging")

        openLittle("cmdo")
        run {
            guard let l = little else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: l.window.windowNumber, context: nil, characters: "o", charactersIgnoringModifiers: "o",
                                            isARepeat: false, keyCode: 31) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
        }
        expectMoved("cmdo", "⌘O (posted)")

        // The setting off: the green button zooms as before, and Little Airc stays.
        openLittle("off")
        step { [self] done in
            c.app?.settings.values.littleArcExpandsOnEnlarge = false
            guard let l = little else { return done() }
            l.window.standardWindowButton(.zoomButton)?.performClick(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.check(self.c.app?.littleArcs.count == 1 && l.page != nil,
                           "littleflow [\(engine)] off: with \"Make Little Airc a tab when you enlarge it\" off, the green button keeps Little Airc "
                           + "(windows \(self.c.app?.littleArcs.count ?? 0))")
                self.c.app?.settings.values.littleArcExpandsOnEnlarge = true
                done()
            }
        }

        // MARK: Real input

        if UIDriverClient.available, ProcessInfo.processInfo.environment["AIRC_UI_DEDICATED_SESSION"] == "1" {
            func activate() {
                step { [self] done in
                    NSApp.activate(ignoringOtherApps: true)
                    little?.window.makeKeyAndOrderFront(nil)
                    waitUntil({ NSApp.isActive && little?.window.isKeyWindow == true }, timeout: 3) {
                        if little?.window.isKeyWindow != true { self.note("FAIL-ENV littleflow [\(engine)] real: Little Airc isn't the key window") }
                        done()
                    }
                }
            }
            func quartz(_ p: NSPoint) -> (String, String) {
                let top = NSScreen.screens.first?.frame.maxY ?? 0
                return (String(Double(p.x.rounded())), String(Double((top - p.y).rounded())))
            }
            openLittle("real-green")
            activate()
            step { [self] done in
                guard let b = little?.window.standardWindowButton(.zoomButton), let w = b.window else { return done() }
                let (x, y) = quartz(w.convertPoint(toScreen: b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)))
                UIDriverClient.run(["--click", x, y]) { ok, out in
                    if !ok { self.note("FAIL-ENV littleflow [\(engine)] real-green: the driver refused (\(out))") }
                    done()
                }
            }
            expectMoved("real-green", "a real click on the green button", via: "green button")

            openLittle("real-cmdo")
            activate()
            step { [self] done in
                guard let k = UIDriverClient.keys(typing: "o")?.first, !k.contains("+") else {
                    note("FAIL-ENV littleflow [\(engine)] real-cmdo: no key types “o” in \(UIDriverClient.layoutName)")
                    return done()
                }
                UIDriverClient.run(["--key", "cmd+" + k, "--pid", "\(getpid())"]) { ok, out in
                    if !ok { self.note("FAIL-ENV littleflow [\(engine)] real-cmdo: the driver refused (\(out))") }
                    done()
                }
            }
            expectMoved("real-cmdo", "a real ⌘O")

            openLittle("real-drag")
            activate()
            step { [self] done in
                guard let l = little, let visible = l.window.screen?.visibleFrame else { return done() }
                l.window.setFrame(NSRect(x: visible.minX + 8, y: visible.maxY - 448, width: 640, height: 440), display: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let f = l.window.frame
                    let (x1, y1) = quartz(NSPoint(x: f.maxX - 2, y: f.minY + 2))
                    let (x2, y2) = quartz(NSPoint(x: visible.maxX - 4, y: visible.minY + 4))
                    UIDriverClient.run(["--drag", x1, y1, x2, y2]) { ok, out in
                        if !ok { self.note("FAIL-ENV littleflow [\(engine)] real-drag: the driver refused (\(out))") }
                        done()
                    }
                }
            }
            expectMoved("real-drag", "a real drag of the corner almost to the screen's", via: "dragging")
        } else {
            run { [self] in note("SKIP littleflow [\(engine)] real input: needs AIRC_REAL_KEYS=1, the stable UI driver and AIRC_UI_DEDICATED_SESSION=1") }
        }

        closeLittleArcs()
        run { [self] in
            if let saved { c.app?.settings.values = saved }
            server = nil
        }
    }
}
#endif
