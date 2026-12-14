// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit

/// `--script fullscreen-exit` with `AIRC_FULLSCREEN_CASE=switch-real` (fsreenter, Chromium): what a person does with a
/// video, with real input only (the build Mac's UI driver in a dedicated session). A real click on the page's own
/// full-screen button enters HTML5 full screen; a real ⌃Tab leaves it for another tab; a real ⌃Tab or a real click on
/// the tab's sidebar row comes back; and the button works again, three times in a row.
///
/// Chromium 160 refuses `requestFullscreen()` from a page whose view isn't the first responder of the key window, user
/// activation or not (blink `SuppressFullscreenFromUnfocusedView`, crbug.com/40052279). The posted `switch` case came
/// back with `show(focus: false)` and then asked through DevTools, which no person does, so every later request was
/// refused. This case asserts the person's path, plus one return that doesn't focus the page (an agent or a drag
/// shows tabs that way), where the real click on the page has to focus it on its own.
extension SnapshotRunner {
    func fullscreenReenterRealCase() {
        let label = "fullscreen re-enter real"
        #if canImport(AircCore)
        guard UIDriverClient.available, ProcessInfo.processInfo.environment["AIRC_UI_DEDICATED_SESSION"] == "1" else {
            run { [self] in note("FAIL \(label): needs the UI driver in a dedicated session (AIRC_REAL_KEYS=1, AIRC_UI_DEDICATED_SESSION=1)") }
            return
        }
        guard let engine = app?.engine as? ChromiumEngine else { skip("\(label): Chromium unavailable"); return }
        let pid = getpid()
        var server: LocalPageServer?
        var page: EngineTab?
        var pageTab = "", otherTab = ""
        let space = c.currentSpaceID
        let html = """
        <title>Fullscreen re-enter fixture</title>
        <style>body{margin:0}#go{position:fixed;left:40px;top:40px;width:200px;height:60px;font-size:18px}
        video{position:fixed;left:40px;top:140px;width:320px;height:180px;background:#000}</style>
        <button id="go" onclick="window.__fs='asked';video.requestFullscreen().then(()=>{__fs='in'},e=>{__fs='refused: '+e.message})">Full screen</button>
        <canvas id="canvas" width="160" height="90" hidden></canvas><video id="video" muted playsinline autoplay></video>
        <script>
        const ctx=canvas.getContext('2d');let n=0;
        setInterval(()=>{ctx.fillStyle=`hsl(${n++%360},70%,50%)`;ctx.fillRect(0,0,160,90)},40);
        video.srcObject=canvas.captureStream(25);
        </script>
        """
        /// A script's value (JSON-able), through DevTools without a user gesture: reading state, never acting.
        func read(_ expression: String, _ completion: @escaping (Any?) -> Void) {
            guard let p = page else { return completion(nil) }
            engine.devToolsCall("Runtime.evaluate", params: ["expression": expression, "awaitPromise": true, "returnByValue": true],
                                in: p) { reply, _ in completion((reply?["result"] as? [String: Any])?["value"]) }
        }
        func poll(_ expression: String, timeout: Double, _ done: @escaping (Bool) -> Void) {
            let deadline = Date().addingTimeInterval(timeout)
            func again() {
                read(expression) { v in
                    let ok = (v as? Bool) == true
                    if ok || Date() > deadline { return done(ok) }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: again)
                }
            }
            again()
        }
        /// Whether the page's view is the first responder of the key window (what Chromium 160 requires).
        func pageFocus() -> String {
            guard let v = page?.view, let w = v.window else { return "page view has no window" }
            let r = w.firstResponder as? NSView
            return "page view focused \(r.map { $0 === v || $0.isDescendant(of: v) } ?? false), window key \(w.isKeyWindow)"
        }
        func state(_ then: @escaping (String) -> Void) {
            read("JSON.stringify({fs:window.__fs||'-',element:!!document.fullscreenElement,hasFocus:document.hasFocus(),visibility:document.visibilityState})") {
                then("\(($0 as? String) ?? "unavailable"); \(pageFocus())")
            }
        }
        func quartz(_ windowPoint: NSPoint) -> [String] {
            let s = c.window.convertPoint(toScreen: windowPoint)
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            return [String(Double(s.x)), String(Double(top - s.y))]
        }
        /// A real click at a window point (no modifiers: the driver refuses an empty --mods, so none is passed).
        func click(_ what: String, _ at: @escaping () -> NSPoint?, _ done: @escaping (Bool) -> Void) {
            guard NSApp.isActive, c.window.isKeyWindow, let p = at() else {
                check(false, "\(label): \(what) can be clicked (active \(NSApp.isActive), key \(c.window.isKeyWindow))")
                return done(false)
            }
            UIDriverClient.run(["--click"] + quartz(p)) { ok, out in
                if !ok { self.check(false, "\(label): real click on \(what) delivered (\(out.prefix(160)))") }
                done(ok)
            }
        }
        func key(_ combo: String, _ done: @escaping (Bool) -> Void) {
            UIDriverClient.press([combo], pid: pid) { ok, out in
                if !ok { self.check(false, "\(label): real \(combo) delivered (\(out.prefix(160)))") }
                done(ok)
            }
        }
        func activate() {
            step { [self] done in
                NSApp.activate(ignoringOtherApps: true)
                c.window.makeKeyAndOrderFront(nil)
                waitUntil({ NSApp.isActive && self.c.window.isKeyWindow }, timeout: 3, then: done)
            }
        }

        step { [self] done in
            server = LocalPageServer(responses: ["/reenter": .init(body: html)])
            server?.start { port in
                guard let port, let tab = try? self.c.store.openTab(url: "http://127.0.0.1:\(port)/reenter", inSpace: space, activate: false),
                      let other = try? self.c.store.openTab(url: "about:blank", inSpace: space, activate: false) else {
                    self.check(false, "\(label): loopback fixture and tabs open")
                    return done()
                }
                pageTab = tab.id
                otherTab = other.id
                self.c.reloadAll(animated: false)
                // The other tab is the most recently used one, so ⌃Tab from the page goes there and back.
                self.c.show(otherTab, focus: true)
                self.c.show(pageTab, focus: true)
                page = self.c.engineTab(for: pageTab)
                self.waitUntil({ page?.title == "Fullscreen re-enter fixture" && page?.isLoading == false }, timeout: 8, then: done)
            }
        }
        activate()
        // Cycle 1–3: the person's path. Cycle 4: back without focusing the page; the click itself must do it.
        let returns = ["⌃Tab", "a click on its sidebar row", "⌃Tab", "show(focus: false)"]
        /// A real click on the page's own Full screen button, then the verdict: entered.
        func clickToEnter(_ name: String, _ entered: @escaping (Bool) -> Void) {
            step { [self] done in
                // The button, where it is in the window (the page view's coordinates are CSS pixels at 100 %).
                read("(()=>{const r=go.getBoundingClientRect();return JSON.stringify([r.x+r.width/2,r.y+r.height/2])})()") { v in
                    let xy = ((v as? String)?.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Double] }
                    click("the page's Full screen button", {
                        guard let xy, xy.count == 2, let view = page?.view else { return nil }
                        let local = NSPoint(x: xy[0], y: view.isFlipped ? xy[1] : view.bounds.height - xy[1])
                        return view.convert(local, to: nil)
                    }) { clicked in
                        guard clicked else { return done() }
                        poll("document.fullscreenElement===video", timeout: 4) { ok in
                            entered(ok)
                            state { s in
                                self.check(ok, "\(name): a real click on the page's Full screen button enters (\(s))")
                                // Let the presentation settle before leaving it.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: done)
                            }
                        }
                    }
                }
            }
        }
        for (i, way) in returns.enumerated() {
            let name = "\(label) cycle \(i + 1)"
            var entered = false
            clickToEnter(name) { entered = $0 }
            step { [self] done in
                guard entered else { return done() }
                key("ctrl+tab") { _ in
                    self.waitUntil({ self.c.shownTabID == otherTab }, timeout: 3) {
                        poll("!document.fullscreenElement", timeout: 4) { out in
                            self.check(self.c.shownTabID == otherTab && out,
                                       "\(name): a real ⌃Tab leaves full screen for the other tab (shown other \(self.c.shownTabID == otherTab), out \(out))")
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: done)
                        }
                    }
                }
            }
            activate()
            step { [self] done in
                let back = { (ok: Bool) in
                    self.waitUntil({ self.c.shownTabID == pageTab }, timeout: 3) {
                        poll("document.visibilityState==='visible'&&!document.fullscreenElement", timeout: 3) { visible in
                            state { s in
                                self.check(ok && self.c.shownTabID == pageTab && visible, "\(name): back on the page's tab by \(way) (\(s))")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: done)
                            }
                        }
                    }
                }
                switch way {
                case "⌃Tab": key("ctrl+tab", back)
                case "show(focus: false)":
                    // An agent's or a drag's show: the page isn't focused; the person's click below has to focus it.
                    self.c.window.makeFirstResponder(nil)
                    self.c.show(pageTab, focus: false)
                    back(true)
                default:
                    let row = { () -> NSView? in
                        let p = self.c.pageView(for: space)
                        p?.layoutSubtreeIfNeeded()
                        return p?.rows[pageTab]
                    }
                    click("the page's sidebar row", { row().map { $0.convert(NSPoint(x: min(90, $0.bounds.midX), y: $0.bounds.midY), to: nil) } }, back)
                }
            }
            // Past the double-click interval, so the next press is a click of its own.
            wait(NSEvent.doubleClickInterval + 0.1)
        }
        // After cycle 4's return the page isn't focused: the person's click on its button focuses it and enters.
        clickToEnter("\(label) after a return that didn't focus the page") { _ in }
        run { [self] in
            read("(async()=>{if(document.fullscreenElement)await document.exitFullscreen();return true})()") { _ in }
            server?.stop()
        }
        wait(0.5)
        #else
        skip("\(label): needs the Chromium build")
        #endif
    }
}
#endif
