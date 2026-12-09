// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit
#if canImport(AircCore)
import AircCore
#endif

/// `--script pipcontrols` (Chromium): Airc's controls in the engine's picture in picture (SB-55, engine/PIP.md "App
/// overlay"), device-free. A loopback video page with a full Media Session (metadata, position state, play, pause,
/// seek, skip and track handlers) and a Meet-like call page (a canvas `captureStream()` and silent WebAudio over two
/// local peer connections; never getUserMedia). Presses are native mouse events sent to the PiP window itself, through
/// the engine's pointer handling, never to the screen. No screen or window capture.
/// Document PiP checks exercise the engine pre-show key policy. Native input requires AIRC_REAL_CLICKS=1.
/// AIRC_PIP_FOREGROUND=1 separately qualifies deliberate foreground editing, only on an idle display.
extension SnapshotRunner {
    /// Runs on both engines, including WebKit where native Document PiP is unavailable.
    func callControlOwnershipChecks() {
        let url = URL(string: "https://meet.google.com/test")
        let view = PiPControlsView(frame: NSRect(x: 0, y: 0, width: 400, height: 240))
        var state = PiPControlsState()
        state.call = true; state.hasMicrophone = true; state.hasCamera = true; state.canLeave = true
        view.update(state)
        view.updateChat(CallChat.State(available: true, open: false, unread: 3))
        view.layoutSubtreeIfNeeded()
        check(!view.mic.isHidden && !view.camera.isHidden && !view.leave.isHidden && !view.chat.isHidden,
              "callcontrols: tile owns one native microphone/camera/leave set")
        view.fullPage = true
        view.layoutSubtreeIfNeeded()
        check(view.mic.isHidden && view.camera.isHidden && view.leave.isHidden && view.chat.isHidden,
              "callcontrols: full page has no native call-control set")
        check(!view.close.isHidden && !view.hide.isHidden && !view.back.isHidden,
              "callcontrols: full page retains only browser navigation")
        for surface in [CallChat.Surface.fullPage, .documentPiP] {
            check(CallChat.pageOwnsControls(on: surface, url: url), "callcontrols: page owns controls on \(surface)")
        }
        for surface in [CallChat.Surface.tile, .sidebar, .hiddenTab] {
            check(!CallChat.pageOwnsControls(on: surface, url: url), "callcontrols: Airc owns controls on \(surface)")
        }
    }

    func pipControlsScenario() {
        run { [self] in callControlOwnershipChecks() }
        #if canImport(AircCore)
        guard let chromium = app?.engine as? ChromiumEngine else {
            note("SKIP pipcontrols: the engine's picture in picture is Chromium's (WebKit uses the system's)")
            return
        }
        if PiPCheckContext.geometryOnly,
           !(c.window.responds(to: NSSelectorFromString("aircProductionPiPConfiguration"))
             && ProcessInfo.processInfo.arguments.contains("--airc-test=parityp16a")) {
            note("SKIP pipmeet: geometry mode requires the guarded test framework and --airc-test=parityp16a")
            return
        }
        guard PiPCheckContext.geometryOnly || PiPCheckContext.ownerIdle >= 120 else {
            note("SKIP pipcontrols: owner HID idle must be at least 120 seconds")
            return
        }
        let x = PiPCheckContext()
        run { [self] in
            note("pipfocus: start active=\(NSApp.isActive), foregroundSelf=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier)")
            x.safetyTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
                guard !PiPCheckContext.geometryOnly && PiPCheckContext.ownerIdle < 120 else { return }
                timer.invalidate()
                self?.note("SKIP pipcontrols: stopped because owner HID activity resumed")
                self?.finish()
            }
            x.foregroundPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            x.keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    x.backgroundKeyEvents += 1
                }
            }
        }
        step { [self] done in
            x.server = LocalPageServer(pages: ["/video": PiPCheckPages.video, "/call": PiPCheckPages.call])
            x.server?.start { port in
                x.base = port.map { "http://127.0.0.1:\($0)" } ?? ""
                self.check(!x.base.isEmpty, "pipcontrols: the loopback server starts")
                done()
            }
        }
        run { [self] in
            check(PiPEngineOverlay.available, "pipcontrols: the framework hosts app overlays (setPictureInPictureOverlayProvider:)")
            do {
                let home = c.currentSpaceID
                x.video = try c.store.openTab(url: x.base + "/video", inSpace: home).id
                x.call = try c.store.openTab(url: x.base + "/call", inSpace: home).id
                x.meet = try c.store.openTab(url: x.base + "/call?pip=document", inSpace: home).id
                x.other = try c.store.openTab(url: "data:text/html,<title>Elsewhere</title>", inSpace: home).id
                c.reloadAll(animated: false)
                c.show(x.video, focus: false)
            } catch { check(false, "pipcontrols: setup (\(error))") }
        }
        if !PiPCheckContext.geometryOnly && ProcessInfo.processInfo.environment["AIRC_PIP_DOCUMENT_ONLY"] != "1" {
            pipVideo(x, chromium)
            pipCallVideo(x, chromium)
        }
        if script != "pipcontrols-media2" {
            let env = ProcessInfo.processInfo.environment
            let guarded = c.window.responds(to: NSSelectorFromString("aircProductionPiPConfiguration"))
                && ProcessInfo.processInfo.arguments.contains("--airc-test=parityp16a")
            if guarded || (env["AIRC_REAL_CLICKS"] == "1" && env["AIRC_SHIP_GATE"] != "1") {
                pipDocument(x, chromium)
            } else {
                note("SKIP pipcontrols: Document PiP requires the guarded test framework and --airc-test=parityp16a, or an attended run")
            }
        }
        if PiPCheckContext.geometryOnly { pipVideoGeometry(x, chromium) }
        run { [self] in
            NSApp.appearance = nil
            note("pipcontrols: done")
            x.server?.stop()
            x.safetyTimer?.invalidate()
            if let observer = x.keyObserver { NotificationCenter.default.removeObserver(observer) }
        }
        #else
        note("SKIP pipcontrols: Chromium only")
        #endif
    }
}

#if canImport(AircCore)
final class PiPCheckContext {
    var server: LocalPageServer?
    var base = ""
    var video = "", call = "", meet = "", other = ""
    var foregroundPID: pid_t?
    /// pfgflakes: the app macOS kept in front when it declined the hand-off to Finder (a system dialog such as
    /// UserNotificationCenter, 9 Dec): the Document PiP lines can't judge "the foreground app is unchanged" then.
    var handoffDeclined: String?
    var safetyTimer: Timer?
    var keyObserver: NSObjectProtocol?
    var backgroundKeyEvents = 0
    /// pfgflakes: how long Chromium's own title/scrim/controls showed after the last PiP window appeared (ms; nil:
    /// still shown when the 0.5 s settle ended). Chromium queues the app's forced-hidden state while its window moves
    /// (placement), so they show until 100 ms after the last placement move; queued engine fix pipChromeHideNow.
    static var chromeShownMs: Double?
    static var geometryOnly: Bool { ProcessInfo.processInfo.environment["AIRC_PIPMEET_GEOMETRY"] == "1" }
    /// How long the owner has left the HID alone. The check's own UI-driver input (a real click on Play) is HID input
    /// too: when the last HID event came no later than the driver's command ended, it was ours, and the owner's idle
    /// time runs on from what it was before that command.
    static var ownerIdle: TimeInterval {
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        let now = ProcessInfo.processInfo.systemUptime
        if let d = driverInput, now - idle <= d.end + 0.5 { return d.idleBefore + (now - d.start) }
        return idle
    }
    /// The last driver command: when it started and ended (systemUptime), and the owner's idle time just before it.
    static var driverInput: (start: TimeInterval, end: TimeInterval, idleBefore: TimeInterval)?
}

extension SnapshotRunner {
    // MARK: Helpers

    private func page(_ id: String) -> EngineTab? { c.engineTab(for: id) }

    private func pipState(_ id: String, _ chromium: ChromiumEngine) -> [String: Any]? {
        page(id).flatMap { PiPEngineOverlay.state($0, in: chromium) }
    }

    private func pipWindow(_ id: String, _ chromium: ChromiumEngine) -> NSWindow? { pipState(id, chromium)?["window"] as? NSWindow }

    private func controls(_ id: String) -> PiPControlsView? { page(id).flatMap { PiPOverlays.shared.controls(for: $0) } }

    /// pfgflakes: the app in front is still the one the background setup handed to (Finder), or macOS declined that
    /// hand-off (another app or a system dialog in front: not judged here, the setup's FAIL-ENV says so).
    private func foregroundKept(_ x: PiPCheckContext) -> Bool {
        x.handoffDeclined != nil || NSWorkspace.shared.frontmostApplication?.processIdentifier == x.foregroundPID
    }

    /// pfgflakes: "visible true, opacity 0.42, HID idle 3.1 s, pointer over the PiP false".
    private func fadeState(_ id: String) -> String {
        let v = controls(id)
        let over = v?.window.map { $0.frame.contains(NSEvent.mouseLocation) } ?? false
        return String(format: "visible %@, opacity %.2f, HID idle %.1f s, pointer over the PiP %@", (v?.controlsVisible == true) ? "true" : "false",
                      Double(v?.content.layer?.presentation()?.opacity ?? v?.content.layer?.opacity ?? -1), PiPCheckContext.ownerIdle, over ? "true" : "false")
    }

    /// The page's log and state (`state()` in both fixtures).
    private func pageState(_ id: String, _ then: @escaping ([String: Any]) -> Void) {
        guard let p = page(id) else { return then([:]) }
        p.evaluate("JSON.stringify(state())") { v in
            let s = (v as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            then(s)
        }
    }

    /// Runs `js` with a user gesture (play needs one).
    private func gesture(_ id: String, _ js: String, _ chromium: ChromiumEngine, _ done: @escaping () -> Void) {
        guard let p = page(id) else { return done() }
        chromium.devToolsCall("Runtime.evaluate", params: ["expression": js, "userGesture": true, "awaitPromise": true, "returnByValue": true],
                              in: p) { _, _ in done() }
    }

    private func event(_ type: NSEvent.EventType, _ w: NSWindow, _ p: NSPoint, _ t: TimeInterval, _ flags: NSEvent.ModifierFlags = []) {
        guard PiPCheckContext.ownerIdle >= 120 else { return }
        // Timestamps in the past: Chromium's DCHECK build checks input latency against them.
        guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: flags, timestamp: t, windowNumber: w.windowNumber,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
        w.sendEvent(e)
    }

    /// A press at `from` (window points), dragged to `to` in a few steps, then released.
    private func press(_ w: NSWindow, _ from: NSPoint, to: NSPoint? = nil, flags: NSEvent.ModifierFlags = []) {
        let t = ProcessInfo.processInfo.systemUptime - 2
        event(.leftMouseDown, w, from, t, flags)
        if let to {
            // Window coordinates move with the window: aim each step at the screen point, as the window server does.
            let s0 = w.convertPoint(toScreen: from), s1 = w.convertPoint(toScreen: to)
            for (i, f) in [0.25, 0.5, 0.75, 1.0].enumerated() {
                let s = NSPoint(x: s0.x + (s1.x - s0.x) * f, y: s0.y + (s1.y - s0.y) * f)
                event(.leftMouseDragged, w, w.convertPoint(fromScreen: s), t + 0.1 * Double(i + 1), flags)
            }
            event(.leftMouseUp, w, w.convertPoint(fromScreen: s1), t + 0.6, flags)
        } else {
            event(.leftMouseUp, w, from, t + 0.08, flags)
        }
    }

    /// The centre of `v` in its window's coordinates.
    private func centre(_ v: NSView) -> NSPoint { v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil) }

    /// Clicks one of the PiP's controls (shown first), then checks the page's log for `expect`.
    private func clickControl(_ x: PiPCheckContext, _ tab: @escaping () -> String, _ chromium: ChromiumEngine, _ name: String,
                              _ button: @escaping (PiPControlsView) -> NSView, expect: @escaping ([String: Any]) -> Bool) {
        step { [self] done in
            let id = tab()
            guard let v = controls(id), let w = v.window else { check(false, "pipcontrols: \(name): no controls"); return done() }
            v.pointerMoved()
            self.whenStill(w) {
                v.pointerMoved()
                let b = button(v)
                let before = w.frame
                self.press(w, self.centre(b))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.pageState(id) { s in
                        // Not dragged: the top-left corner stays (Chromium may still fit the size to the video's).
                        let held = abs(before.minX - w.frame.minX) < 1 && abs(before.maxY - w.frame.maxY) < 1
                        let log = (s["log"] as? [String] ?? []).suffix(3).joined(separator: ", ")
                        self.check(expect(s) && held && !NSApp.isActive,
                                   "pipcontrols: \(name) (a native click on the PiP) reaches the page without moving the window or activating Airc "
                                   + "(log …\(log), frame \(NSStringFromRect(before)) → \(NSStringFromRect(w.frame)), active \(NSApp.isActive))")
                        done()
                    }
                }
            }
        }
    }

    /// The page's last seek went `by` seconds from where its clock was (within a second).
    private func seeked(_ s: [String: Any], by: Double) -> Bool {
        guard let last = (s["log"] as? [String] ?? []).last(where: { $0.hasPrefix("seekto:") }) else { return false }
        let parts = last.split(separator: ":").compactMap { Double($0) }
        return parts.count == 2 && abs(parts[0] - parts[1] - by) < 1
    }

    /// Once the window has held still for 0.35 s (a spring settled; the PiP floats over the owner's screen, so a
    /// press there may have moved it), at most 3 s.
    private func whenStill(_ w: NSWindow, _ then: @escaping () -> Void) {
        let deadline = CACurrentMediaTime() + 3
        var last = w.frame, since = CACurrentMediaTime()
        func poll() {
            let t = CACurrentMediaTime()
            if w.frame != last { last = w.frame; since = t }
            if t - since >= 0.35 || t > deadline { return then() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: poll)
        }
        poll()
    }

    private func logged(_ s: [String: Any], _ prefix: String) -> Bool {
        (s["log"] as? [String] ?? []).contains { $0.hasPrefix(prefix) }
    }


    /// Sizes the PiP window (keeps its top-left) and lets it lay out.
    private func resizePiP(_ tab: @escaping () -> String, _ chromium: ChromiumEngine, to size: NSSize) {
        step { [self] done in
            let id = tab()
            guard let w = pipWindow(id, chromium) else { return done() }
            let f = w.frame, v = w.screen?.visibleFrame.insetBy(dx: 20, dy: 20) ?? .infinite
            // Keeps the top-left, but stays on the screen.
            let x = min(max(f.minX, v.minX), v.maxX - size.width), y = min(max(f.maxY - size.height, v.minY), v.maxY - size.height)
            w.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
            // Chromium's compositor draws the new size a few frames later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: done)
        }
    }

    private func openPiP(_ tab: @escaping () -> String, _ chromium: ChromiumEngine, kind: String) {
        step { [self] done in
            let id = tab()
            guard let p = page(id) else { check(false, "pipcontrols: no page for \(kind) PiP"); return done() }
            if kind == "document" {
                // As Meet's automatic entry does: the Media Session's enterpictureinpicture action, which the page
                // answers with its own Document PiP.
                let sent = chromium.performMediaAction("enterpictureinpicture", value: 0, in: p)
                self.note("pipcontrols: enterpictureinpicture sent \(sent)")
            } else {
                chromium.enterPictureInPictureForHost(p) { route, opened in
                    self.note("pipcontrols: host entry \(kind): \(route) \(opened)")
                }
            }
            let asked = CACurrentMediaTime()
            waitUntil({ (self.pipState(id, chromium)?["kind"] as? String) == kind && self.pipWindow(id, chromium)?.isVisible == true }, timeout: 6) {
                // pfgflakes: Chromium's own controls/title/scrim over the 0.5 s settle, sampled every 10 ms.
                let seen = CACurrentMediaTime()
                var timeline: [String] = []
                var last: String?
                PiPCheckContext.chromeShownMs = nil
                var hiddenAt: Double?
                func sample() {
                    let st = self.pipState(id, chromium)
                    let v = "chrome \((st?["chromeControls"] as? Bool).map { $0 ? "shown" : "hidden" } ?? "-") overlay \(st?["appOverlay"] is NSView)"
                    let ms = (CACurrentMediaTime() - seen) * 1000
                    if (st?["chromeControls"] as? Bool) == false { if hiddenAt == nil { hiddenAt = ms } } else { hiddenAt = nil }
                    PiPCheckContext.chromeShownMs = hiddenAt
                    if v != last { timeline.append(String(format: "%.0f ms %@", ms, v)); last = v }
                    if CACurrentMediaTime() - seen < 0.5 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: sample) } else {
                        self.note(String(format: "pipcontrols: %@ PiP visible %.0f ms after the ask; ", kind, (seen - asked) * 1000) + timeline.joined(separator: ", "))
                        done()
                    }
                }
                sample()
            }
        }
    }

    /// Play on the video page as a person does: a real click on its Play button with the UI driver when real input is
    /// on (AIRC_REAL_CLICKS=1, a dedicated session), otherwise Play with a DevTools user gesture (posted). Labelled.
    private func startVideo(_ tab: @escaping () -> String, _ chromium: ChromiumEngine) {
        step { [self] done in
            let id = tab()
            guard let p = page(id) else { check(false, "pipcontrols: no video page to play"); return done() }
            func gestured() {
                chromium.devToolsCall("Runtime.evaluate", params: ["expression": "start().then(String, e => 'rejected ' + e.name + ': ' + e.message)",
                                                                   "userGesture": true, "awaitPromise": true, "returnByValue": true], in: p) { r, e in
                    let value = ((r?["result"] as? [String: Any])?["value"] as? String) ?? e ?? "no reply"
                    self.check(value == "true", "pipcontrols: Play (a DevTools user gesture) starts the video (\(value)) [posted]")
                    done()
                }
            }
            guard ProcessInfo.processInfo.environment["AIRC_REAL_CLICKS"] == "1" else { return gestured() }
            p.evaluate("(function () { var r = document.getElementById('play').getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()") { v in
                let xy = (v as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
                let view = p.view
                guard xy.count == 2, let w = view.window, let primary = NSScreen.screens.first, UIDriverClient.available,
                      ProcessInfo.processInfo.environment["AIRC_UI_DEDICATED_SESSION"] == "1", NSApp.isActive, w.isKeyWindow, w.isOnActiveSpace else {
                    self.note("FAIL-ENV pipcontrols: no real click on Play (driver \(UIDriverClient.available), active \(NSApp.isActive), key \(view.window?.isKeyWindow == true)); Play with a DevTools gesture instead")
                    return gestured()
                }
                let local = NSPoint(x: xy[0], y: view.isFlipped ? xy[1] : view.bounds.height - xy[1])
                let screen = w.convertPoint(toScreen: view.convert(local, to: nil))
                // The driver refuses an empty --mods: a plain click passes none.
                let idleBefore = PiPCheckContext.ownerIdle, start = ProcessInfo.processInfo.systemUptime
                PiPCheckContext.driverInput = (start, .greatestFiniteMagnitude, idleBefore)
                UIDriverClient.run(["--click", String(Double(screen.x)), String(Double(primary.frame.maxY - screen.y))]) { ok, out in
                    PiPCheckContext.driverInput = (start, ProcessInfo.processInfo.systemUptime, idleBefore)
                    self.waitUntil({ MediaLibrary.shared.media?.sessions[id]?.session.playback == .playing }, timeout: 8) {
                        self.pageState(id) { st in
                            self.check(ok && (st["starts"] as? Int ?? 0) >= 1 && st["paused"] as? Bool == false,
                                       "pipcontrols: a real click on Play starts the video (driver \(ok ? "ok" : out), starts \(st["starts"] ?? "-"), paused \(st["paused"] ?? "-")) [real click]")
                            done()
                        }
                    }
                }
            }
        }
    }

    /// A tab just shown: its call's videos start playing (a hidden tab holds them back).
    private func waitForPlaying(_ tab: @escaping () -> String) {
        step { [self] done in
            let id = tab()
            var playing = false
            func poll(_ n: Int) {
                pageState(id) { s in
                    playing = (s["playing"] as? Bool) == true
                    if playing || n > 20 { self.note("pipcontrols: call videos playing \(playing)"); return done() }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { poll(n + 1) }
                }
            }
            poll(0)
        }
    }

    private func closePiP(_ tab: @escaping () -> String, _ chromium: ChromiumEngine) {
        step { [self] done in
            let id = tab()
            if let p = page(id) { chromium.closePictureInPicture(p) }
            waitUntil({ self.pipState(id, chromium) == nil }, timeout: 4, then: done)
        }
    }

    /// Programmatic video placement/aspect regression, without native input.
    private func pipVideoGeometry(_ x: PiPCheckContext, _ chromium: ChromiumEngine) {
        let id = { x.video }
        // End the call fixture first: hiding a live call would correctly ask
        // its handler for another Document PiP and replace the video under test.
        run { [self] in c.closeTab(x.meet); c.show(x.video, focus: false) }
        step { [self] done in waitUntil({ self.page(x.video)?.title.contains("ready") == true }, timeout: 12) { done() } }
        step { [self] done in gesture(x.video, "start()", chromium, done) }
        wait(0.6)
        openPiP(id, chromium, kind: "video")
        run { [self] in
            guard let w = pipWindow(x.video, chromium) else { return check(false, "pipmeet: video window missing") }
            check(abs(w.frame.width / w.frame.height - 16 / 9) < 0.02 && abs(w.frame.width - 300) < 2,
                  "pipmeet: video keeps natural aspect and remembered video size after Document PiP")
            if let area = w.screen?.visibleFrame { w.setFrameOrigin(NSPoint(x: area.minX + 60, y: area.minY + 60)) }
            captureOwnWindow(w, name: "video")
        }
        wait(0.3)
        closePiP(id, chromium)
        openPiP(id, chromium, kind: "video")
        run { [self] in
            guard let w = pipWindow(x.video, chromium), let area = w.screen?.visibleFrame else { return }
            check(abs(w.frame.minX - area.minX - 60) < 2 && abs(w.frame.minY - area.minY - 60) < 2,
                  "pipmeet: video remembers its moved corner on reentry")
        }
        closePiP(id, chromium)
    }

    /// Background cases establish their own precondition after the shared
    /// foreground preflight. Finder belongs to the dedicated agent session.
    /// Nothing reactivates it during the case: any PiP focus theft stays a FAIL.
    private func prepareBackgroundPiP(_ x: PiPCheckContext) {
        guard !PiPCheckContext.geometryOnly else { return }
        step { [self] done in
            // An `open -g` launch can still start active: macOS hands it the activation of the UI-lock holder that
            // just quit. Hand it to Finder then too (NSRunningApplication, no AppleEvents), and say so.
            let dedicated = ProcessInfo.processInfo.environment["AIRC_UI_DEDICATED_SESSION"] == "1"
            guard dedicated || NSApp.isActive else { return done() }
            if !dedicated { note("pipcontrols background setup: Airc started active in a background launch (inherited activation); handing it to Finder") }
            guard let other = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.finder" }) else {
                note("FAIL-ENV pipcontrols background setup: agent Finder is unavailable")
                return done()
            }
            let wasActive = NSApp.isActive
            other.activate(options: [.activateIgnoringOtherApps])
            waitUntil({ !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == other.processIdentifier }, timeout: 3) {
                let ready = !NSApp.isActive && NSWorkspace.shared.frontmostApplication?.processIdentifier == other.processIdentifier
                note("\(ready ? "PASS" : "FAIL-ENV") pipcontrols background setup: Airc inactive \(!NSApp.isActive), agent Finder frontmost \(NSWorkspace.shared.frontmostApplication?.processIdentifier == other.processIdentifier)")
                // pfgflakes: who is in front instead, and whether Airc was active when it asked (an inactive app's
                // activate() is only a request macOS may decline).
                let front = NSWorkspace.shared.frontmostApplication
                note("pipcontrols background setup: frontmost \(front?.bundleIdentifier ?? front?.localizedName ?? "none") pid \(front?.processIdentifier ?? -1), Airc was active when it asked \(wasActive), dedicated \(dedicated)")
                x.foregroundPID = other.processIdentifier
                x.handoffDeclined = ready ? nil : (front?.bundleIdentifier ?? front?.localizedName ?? "none")
                if let d = x.handoffDeclined {
                    note("FAIL-ENV pipcontrols background setup: macOS kept \(d) in front instead of Finder; until the next hand-off the PiP lines judge only that Airc stays inactive and never takes key, not which app is in front")
                }
                x.backgroundKeyEvents = 0
                done()
            }
        }
    }

    // MARK: Video

    private func pipVideo(_ x: PiPCheckContext, _ chromium: ChromiumEngine) {
        let id = { x.video }
        step { [self] done in waitUntil({ self.page(id())?.title.contains("ready") == true }, timeout: 12) { done() } }
        run { [self] in
            check(page(id())?.title.contains("ready") == true, "pipcontrols: the video page loads (\(page(id())?.title ?? "no page"))")
            // The suite launches media checks with --autoplay-policy=no-user-gesture-required; a person's Airc doesn't.
            // The fixture needs neither: its clip is made on the Play gesture.
            note("pipcontrols: autoplay policy flag \(ProcessInfo.processInfo.arguments.contains("--autoplay-policy=no-user-gesture-required") ? "on (suite launch)" : "off (as a person's Airc)")")
        }
        startVideo(id, chromium)
        step { [self] done in
            waitUntil({ MediaLibrary.shared.media?.sessions[id()]?.session.playback == .playing }, timeout: 8) {
                guard MediaLibrary.shared.media?.sessions[id()]?.session.playback != .playing, let p = self.page(id()) else { return done() }
                p.evaluate("JSON.stringify({paused: v.paused, ready: v.readyState, err: v.error && v.error.message, starts: starts, probe: probe()})") { v in
                    self.note("pipcontrols: the video didn't start: \(v.map { String(describing: $0) } ?? "nil")")
                    done()
                }
            }
        }
        // Then the person switches to another app: the PiP checks run with Airc in the background.
        prepareBackgroundPiP(x)
        run { [self] in
            let s = MediaLibrary.shared.media?.sessions[id()]?.session
            check(s?.playback == .playing && s?.duration == 600 && ["play", "pause", "seekto", "previoustrack", "nexttrack"].allSatisfy { s?.actions.contains($0) == true },
                  "pipcontrols: the video page's Media Session reaches the app (\(s.map { "\($0.playback) \($0.duration ?? -1) \($0.actions.sorted())" } ?? "none"))")
            check(!NSApp.isActive, "pipcontrols: Airc is inactive before the PiP checks")
        }
        openPiP(id, chromium, kind: "video")
        run { [self] in
            let st = pipState(id(), chromium)
            let v = controls(id())
            check(st?["appOverlay"] is PiPControlsView && (st?["appOverlay"] as AnyObject?) === v,
                  "pipcontrols: the video PiP hosts Airc's controls (\(st.map { String(describing: $0["appOverlay"] ?? "-") } ?? "no PiP"))")
            // pfgflakes: sampled every 10 ms from the moment the window showed (openPiP); the line says how long they showed.
            let shown = PiPCheckContext.chromeShownMs.map { String(format: "%.0f ms", $0) } ?? "still shown at 500 ms"
            check((st?["chromeControls"] as? Bool) == false, "pipcontrols: Chromium's own controls, title and scrim are hidden (shown for \(shown) after the PiP appeared)")
            if let ms = PiPCheckContext.chromeShownMs, ms > 0 {
                note(String(format: "pipcontrols: Chromium's title/scrim/controls showed for %.0f ms after the PiP appeared (Chromium queues the forced hide while the window moves; queued engine fix pipChromeHideNow)", ms))
            }
            check(v?.controlsVisible == true, "pipcontrols: the controls show as the PiP arrives")
            check(v?.state.clock?.duration == 600 && v?.state.playing == true && v?.state.hasNext == true && v?.state.hasPrevious == true,
                  "pipcontrols: the controls follow the session (playing, 10:00, previous and next)")
            check(!NSApp.isActive, "pipcontrols: opening the PiP doesn't activate Airc")
        }
        run { [self] in controls(id())?.hide.action?() }
        step { [self] done in
            pageState(id()) { s in
                self.check(self.pipWindow(id(), chromium)?.isVisible == false && s["paused"] as? Bool == false,
                           "pipcontrols: minus hides the window while video playback continues")
                self.check(MediaLibrary.shared.media?.players.contains { $0.tabID == id() } == true,
                           "pipcontrols: hidden player stays reachable in the tray even while its tab is selected")
                if let media = MediaLibrary.shared.media, let player = media.sessions[id()] { media.activatePlayer(player) }
                self.check(self.pipWindow(id(), chromium)?.isVisible == true && !NSApp.isActive,
                           "pipcontrols: tray row restores the same player without activation")
                done()
            }
        }
        run { [self] in
            controls(id())?.hide.action?()
            page(id())?.evaluate("navigator.mediaSession.metadata = new MediaMetadata({title:'Another video'}); true", completion: nil)
        }
        step { [self] done in
            waitUntil({ self.pipWindow(id(), chromium)?.isVisible == true }, timeout: 3) {
                self.check(self.pipWindow(id(), chromium)?.isVisible == true, "pipcontrols: a new playback resets hidden state")
                self.page(id())?.evaluate("meta(); true", completion: nil)
                done()
            }
        }
        // Shown on arrival, gone after about 2 s of no movement; back on hover; gone again.
        wait(PiPLayout.introHold + 0.8)
        // pfgflakes: the state behind each line, and the person's HID idle (another hand on the Mac wakes the controls).
        run { [self] in check(controls(id())?.controlsVisible == false && (controls(id())?.content.layer?.opacity ?? 1) == 0,
                              "pipcontrols: the controls fade out after a still moment (\(fadeState(id())))") }
        run { [self] in controls(id())?.pointerMoved() }
        wait(0.4)
        run { [self] in check(controls(id())?.controlsVisible == true && (controls(id())?.content.layer?.opacity ?? 0) == 1,
                              "pipcontrols: moving over the PiP brings them back") }
        wait(PiPLayout.hideAfter + 0.6)
        run { [self] in check(controls(id())?.controlsVisible == false, "pipcontrols: and they go again \(PiPLayout.hideAfter) s after the pointer stops (\(fadeState(id())))") }

        // Regular size: every control.
        resizePiP(id, chromium, to: NSSize(width: 480, height: 270))
        run { [self] in
            let v = controls(id())
            check(v?.sizeClass == .regular && v?.skipBack.isHidden == false && v?.back.title == "Back to Tab" && v?.scrubber.showsTimes == true,
                  "pipcontrols: a 480 × 270 PiP is regular: skip buttons, the Back to Tab pill, times (\(v?.sizeClass.rawValue ?? "-"))")
            check(v.map { pipLayoutOK($0) } == true, "pipcontrols: regular layout keeps every control inside the window, clear of the 8 pt resize edge, none overlapping")
        }

        run { [self] in
            guard let v = controls(id()), let w = v.window else { return }
            w.makeFirstResponder(v)
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) {
                v.keyDown(with: event)
            }
        }
        wait(0.3)
        step { [self] done in pageState(id()) { s in self.check(s["paused"] as? Bool == true, "media2: Space pauses focused Mini Player"); done() } }
        run { [self] in controls(id())?.actions.playPause() }
        wait(0.3)
        run { [self] in controls(id())?.minimize.action?() }
        wait(0.8)
        run { [self] in
            check(controls(id())?.miniPlayer.state.isMinimized == true && (pipWindow(id(), chromium)?.frame.height ?? 999) < 60,
                  "media2: engine PiP collapses to pill")
            if let mini = controls(id())?.miniPlayer { mini.performMenu(mini.contextMenu().item(at: 2)!) }
        }
        wait(0.8)
        run { [self] in
            check(controls(id())?.miniPlayer.state.isMinimized == false && (pipWindow(id(), chromium)?.frame.height ?? 0) > 100,
                  "media2: Picture in Picture menu restores native surface")
        }
        clickControl(x, id, chromium, "Pause", { $0.play }, expect: { self.logged($0, "pause") && ($0["paused"] as? Bool) == true })
        step { [self] done in waitUntil({ self.controls(id())?.state.playing == false }, timeout: 2) { done() } }
        run { [self] in check(controls(id())?.play.symbol == "play.fill", "pipcontrols: the button turns into Play") }
        clickControl(x, id, chromium, "Play", { $0.play }, expect: { self.logged($0, "play") && ($0["paused"] as? Bool) == false })
        // Exactly 15 s from where the page's clock is (its log: "seekto:<to>:<where it was>").
        clickControl(x, id, chromium, "Skip ahead 15 s", { $0.skipAhead }, expect: { self.seeked($0, by: 15) })
        clickControl(x, id, chromium, "Skip back 15 s", { $0.skipBack }, expect: { self.seeked($0, by: -15) })
        clickControl(x, id, chromium, "Next track", { $0.next }, expect: { self.logged($0, "nexttrack") })
        clickControl(x, id, chromium, "Previous track", { $0.previous }, expect: { self.logged($0, "previoustrack") })
        step { [self] done in
            guard let v = controls(id()), let w = v.window, let p = page(id()) else { return done() }
            let was = p.isMuted
            v.pointerMoved()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.press(w, self.centre(v.mute))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self.check(p.isMuted != was && v.mute.symbol == (p.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"),
                               "pipcontrols: Mute mutes the tab and shows it (\(p.isMuted))")
                    self.press(w, self.centre(v.mute))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        self.check(p.isMuted == was, "pipcontrols: and unmutes it")
                        done()
                    }
                }
            }
        }
        // The scrubber: a drag from a fifth to half seeks there, paused while it drags and playing on after.
        step { [self] done in
            guard let v = controls(id()), let w = v.window else { return done() }
            v.pointerMoved()
            page(id())?.evaluate("log.length = 0") { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                let s = v.scrubber, y = s.bounds.height - PiPLayout.draggableHeight / 2
                let from = s.convert(NSPoint(x: s.bounds.width * 0.2, y: y), to: nil), to = s.convert(NSPoint(x: s.bounds.width * 0.5, y: y), to: nil)
                let before = w.frame
                self.press(w, from, to: to)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.pageState(id()) { st in
                        let log = st["log"] as? [String] ?? []
                        let seeks = log.filter { $0.hasPrefix("seekto:") }.compactMap { $0.split(separator: ":").dropFirst().first.flatMap { Double($0) } }
                        self.check((seeks.last.map { abs($0 - 300) < 6 } ?? false) && log.first == "pause" && log.last == "play" && NSEqualRects(before, w.frame),
                                   "pipcontrols: dragging the scrubber seeks (to 5:00), paused during the drag, and the window holds still (log \(log))")
                        done()
                    }
                }
            }
        }
        // Background drag over the overlay still snaps (pipwindow), and ⌘ places freely.
        step { [self] done in
            guard let v = controls(id()), let w = v.window, let area = w.screen?.visibleFrame.insetBy(dx: 20, dy: 20) else { return done() }
            v.setControls(visible: false)
            let start = NSPoint(x: 40, y: w.frame.height * 0.5)
            let screenStart = w.convertPoint(toScreen: start)
            // Aim at the middle of the screen's left half, a little above centre: the nearest corner is top-left.
            let target = NSPoint(x: area.minX + area.width * 0.2, y: area.minY + area.height * 0.7)
            self.press(w, start, to: w.convertPoint(fromScreen: NSPoint(x: screenStart.x + target.x - w.frame.minX, y: screenStart.y + target.y - w.frame.minY)))
            self.waitUntil({ abs(w.frame.minX - area.minX) < 2 && abs(w.frame.maxY - area.maxY) < 2 }, timeout: 2) {
                self.check(abs(w.frame.minX - area.minX) < 2 && abs(w.frame.maxY - area.maxY) < 2 && !NSApp.isActive,
                           "pipcontrols: a background drag over the controls moves the PiP and it springs to the nearest corner (\(w.frame))")
                let free = NSPoint(x: area.minX + 160, y: area.maxY - w.frame.height - 140)
                let s0 = w.convertPoint(toScreen: start)
                self.press(w, start, to: w.convertPoint(fromScreen: NSPoint(x: s0.x + free.x - w.frame.minX, y: s0.y + free.y - w.frame.minY)), flags: .command)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.check(abs(w.frame.minX - free.x) < 2 && abs(w.frame.minY - free.y) < 2, "pipcontrols: with ⌘ it stays where it's dropped (\(w.frame))")
                    done()
                }
            }
        }

        // Compact: fewer, smaller controls.
        resizePiP(id, chromium, to: NSSize(width: 300, height: 169))
        run { [self] in
            let v = controls(id())
            check(v?.sizeClass == .compact && v?.skipBack.isHidden == true && v?.back.title == nil && v?.scrubber.showsTimes == false && v?.play.isHidden == false,
                  "pipcontrols: a 300 × 169 PiP is compact: no skips, Back to Tab as a glyph, no times (\(v?.sizeClass.rawValue ?? "-"))")
            check(v.map { pipLayoutOK($0) } == true, "pipcontrols: compact layout keeps every control inside the window, clear of the edge, none overlapping")
        }
        resizePiP(id, chromium, to: NSSize(width: 400, height: 225))

        // Back to Tab: the tab comes forward and the PiP goes; the video plays on.
        step { [self] done in
            c.show(x.other, focus: false)
            guard let v = controls(id()), let w = v.window else { return done() }
            v.pointerMoved()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                v.miniPlayer.performMenu(v.miniPlayer.contextMenu().item(at: 0)!)
                self.waitUntil({ self.pipState(id(), chromium) == nil && self.c.shownTabID == id() }, timeout: 3) {
                    self.pageState(id()) { s in
                        self.check(self.pipState(id(), chromium) == nil && self.c.shownTabID == id() && (s["paused"] as? Bool) == false,
                                   "pipcontrols: Back to Tab shows the tab, closes the PiP, and the video plays on (shown \(self.c.shownTabID ?? "-"))")
                        done()
                    }
                }
            }
        }
        // ✕: the PiP goes and the video pauses.
        openPiP(id, chromium, kind: "video")
        step { [self] done in
            guard let v = controls(id()), let w = v.window else { check(false, "pipcontrols: no PiP for ✕"); return done() }
            v.pointerMoved()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                v.miniPlayer.performMenu(v.miniPlayer.contextMenu().item(at: 3)!)
                self.waitUntil({ self.pipState(id(), chromium) == nil }, timeout: 3) {
                    self.pageState(id()) { s in
                        self.check(self.pipState(id(), chromium) == nil && (s["paused"] as? Bool) == true,
                                   "pipcontrols: ✕ closes the PiP and pauses the video (log \(s["log"] ?? "-"))")
                        done()
                    }
                }
            }
        }
    }

    /// Every visible control lies inside the window, 8 pt clear of its edge (the engine's resize band), and no two
    /// overlap.
    private func pipLayoutOK(_ v: PiPControlsView) -> Bool {
        let shown: [NSView] = [v.hide, v.minimize, v.close, v.back, v.mute, v.previous, v.skipBack, v.play, v.skipAhead, v.next, v.mic, v.camera, v.chat, v.leave]
            .filter { !$0.isHidden }
        let frames = shown.map { $0.convert($0.bounds, to: v) }
        let inside = v.bounds.insetBy(dx: 7.5, dy: 7.5)
        guard frames.allSatisfy({ inside.contains($0) }) else { return false }
        for (i, a) in frames.enumerated() { for b in frames[(i + 1)...] where a.intersects(b) { return false } }
        let bar = v.scrubber.isHidden ? nil : v.scrubber.convert(v.scrubber.bounds, to: v)
        return bar.map { b in frames.allSatisfy { !$0.intersects(NSRect(x: b.minX, y: b.maxY - PiPLayout.draggableHeight, width: b.width, height: PiPLayout.draggableHeight)) } } ?? true
    }

    // MARK: A call in the video PiP

    private func pipCallVideo(_ x: PiPCheckContext, _ chromium: ChromiumEngine) {
        prepareBackgroundPiP(x)
        let id = { x.call }
        run { [self] in c.show(x.call, focus: false) }
        step { [self] done in
            waitUntil({ MediaLibrary.shared.media?.sessions[id()]?.session.isCall == true && self.page(id())?.title.contains("live") == true }, timeout: 10) { done() }
        }
        waitForPlaying(id)
        openPiP(id, chromium, kind: "video")
        run { [self] in
            let v = controls(id())
            check(v?.state.call == true && v?.mic.isHidden == false && v?.camera.isHidden == false && v?.leave.isHidden == false
                  && v?.play.isHidden == true && v?.scrubber.isHidden == true && v?.mute.isHidden == true,
                  "pipcontrols: a call's PiP has the meeting controls (microphone, camera, leave), no playback ones")
        }
        resizePiP(id, chromium, to: NSSize(width: 400, height: 225))
        clickControl(x, id, chromium, "Microphone", { $0.mic }, expect: { self.logged($0, "mic:false") })
        step { [self] done in waitUntil({ self.controls(id())?.state.microphoneOn == false }, timeout: 2) { done() } }
        run { [self] in check(controls(id())?.mic.symbol == "mic.slash.fill", "pipcontrols: the microphone shows muted") }
        clickControl(x, id, chromium, "Camera", { $0.camera }, expect: { self.logged($0, "cam:false") })
        clickControl(x, id, chromium, "Leave", { $0.leave }, expect: { self.logged($0, "hangup") })
        closePiP(id, chromium)
    }

    // MARK: Document PiP (Meet's own window)

    private func pipDocument(_ x: PiPCheckContext, _ chromium: ChromiumEngine) {
        prepareBackgroundPiP(x)
        let id = { x.meet }
        func bar() -> PiPTopBarView? { page(id()).flatMap { PiPOverlays.shared.topBar(for: $0) } }
        run { [self] in c.show(x.meet, focus: false) }
        step { [self] done in waitUntil({ self.page(id())?.title.contains("live") == true }, timeout: 10) { done() } }
        waitForPlaying(id)
        if ProcessInfo.processInfo.environment["AIRC_PIPMEET"] == "1" {
            // Reproduce the old full-page route explicitly before checking the
            // registered-site route. Also qualify full-page fallback sizing.
            run { [self] in MediaLibrary.shared.calls.open(x.meet, .left) }
            wait(1.5)
            run { [self] in
                if let w = MediaLibrary.shared.calls.window {
                    note("pipmeet: full-page fallback frame=\(w.frame), page=\(page(x.meet)?.view.frame ?? .zero)")
                    captureOwnWindow(w, name: "fallback-large")
                    check(w.frame.size == CallPanel.defaultSize, "pipmeet: full-page fallback defaults to 800×600")
                    if let panel = w as? CallPanel, let web = page(x.meet)?.view {
                        let frame = web.convert(web.bounds, to: panel.view)
                        check(frame.minY >= PiPControlsView.fullPageBarHeight && frame.maxY <= panel.view.bounds.maxY,
                              "pipmeet: fallback page lies entirely below permanent bar")
                        check(panel.view.mic.isHidden && panel.view.camera.isHidden && panel.view.leave.isHidden,
                              "pipmeet: site owns the only call controls")
                    }
                    w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 720, height: 520)), display: true)
                    MediaLibrary.shared.calls.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: w))
                }
                MediaLibrary.shared.calls.returnPage(showing: true)
                c.show(x.meet, focus: false)
            }
            wait(0.5)
            run { [self] in MediaLibrary.shared.calls.open(x.meet, .left) }
            wait(0.5)
            run { [self] in
                check(MediaLibrary.shared.calls.window?.frame.size == NSSize(width: 720, height: 520), "pipmeet: fallback remembers user resize")
                if let panel = MediaLibrary.shared.calls.window as? CallPanel {
                    captureOwnWindow(panel, name: "fallback-resized")
                    panel.savedFrame = NSRect(origin: panel.frame.origin, size: NSSize(width: 360, height: 240))
                    panel.present(near: c.window)
                    check(panel.frame.width >= 640 && panel.frame.height >= 480,
                          "pipmeet: legacy video-sized fallback is enlarged")
                    if let area = panel.screen?.visibleFrame {
                        check(area.contains(panel.frame), "pipmeet: migrated fallback fits available display")
                    }
                }
                MediaLibrary.shared.calls.returnPage(showing: true)
                c.show(x.meet, focus: false)
            }
            wait(0.5)
            run { [self] in c.show(x.other, focus: false) }
            wait(3.5)
            run { [self] in
                check(pipState(x.meet, chromium)?["kind"] as? String == "document" && !MediaLibrary.shared.calls.isShowing,
                      "pipmeet: registered site action wins over the full-page fallback when native auto-entry is gated")
                if let w = pipWindow(x.meet, chromium) {
                    captureOwnWindow(w, name: "site-route")
                } else if let w = MediaLibrary.shared.calls.window {
                    note("pipmeet: fallback frame=\(w.frame), page=\(page(x.meet)?.view.frame ?? .zero)")
                    captureOwnWindow(w, name: "fallback")
                }
                if let p = page(x.meet) { chromium.closePictureInPicture(p) }
                MediaLibrary.shared.calls.returnPage(showing: true)
                c.show(x.meet, focus: false)
            }
            wait(0.5)
        }
        run { [self] in
            if let p = page(x.meet) {
                chromium.setPictureInPictureFrame(p.profile, frame: NSRect(x: 40, y: 40, width: 300, height: 169))
            }
        }
        openPiP(id, chromium, kind: "document")
        documentGeometry(x, chromium, name: "requested", requested: true)
        // Geometry-only evidence is safe while the owner is active: no native
        // input, key-window requests or app activation. Normal-level test windows.
        if PiPCheckContext.geometryOnly {
            resizePiP(id, chromium, to: NSSize(width: 460, height: 320))
            documentGeometry(x, chromium, name: "resized", requested: false)
            run { [self] in
                if let p = page(x.meet) {
                    check(chromium.pictureInPictureFrame(p.profile).size == NSSize(width: 300, height: 169),
                          "pipmeet: Document PiP resize leaves video placement untouched")
                }
            }
            closePiP(id, chromium)
            documentClamp(id, chromium)
            return
        }
        run { [self] in
            let st = pipState(id(), chromium)
            if let w = pipWindow(id(), chromium) {
                check(!NSApp.isActive && !w.isKeyWindow && x.backgroundKeyEvents == 0 && foregroundKept(x),
                      "pipcontrols: opening Document PiP preserves inactive app and keyboard focus")
                note("pipfocus: Document window class=\(w.classForCoder), active=\(NSApp.isActive), key=\(w.isKeyWindow), canKey=\(w.canBecomeKey), foregroundSelf=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier), independence=\(w.responds(to: NSSelectorFromString("activationIndependence")) ? String(describing: w.value(forKey: "activationIndependence") ?? "missing") : "unsupported")")
            }
            check(st?["appOverlay"] is PiPTopBarView, "pipcontrols: Meet's own Document PiP gets Airc's top bar")
            check(controls(id()) == nil && bar() != nil, "callcontrols: Document PiP has only the site call controls below the browser bar")
            check(bar()?.barHeight == 34, "pipcontrols: the bar covers Chromium's 34 pt bar exactly (\(bar()?.barHeight ?? -1))")
        }
        step { [self] done in
            pageState(id()) { s in
                self.check((s["doc"] as? Bool) == true, "pipcontrols: the page moved its call into the Document PiP")
                done()
            }
        }
        run {
            if let w = bar()?.window, let area = w.screen?.visibleFrame {
                w.setFrameOrigin(NSPoint(x: area.minX + 140, y: area.minY + 140))
            }
        }
        // The bar drags the window (⌘: where it's dropped); its background click reaches nothing.
        step { [self] done in
            guard let b = bar(), let w = b.window else { check(false, "pipcontrols: no top bar"); return done() }
            self.whenStill(w) {
            let p = b.convert(NSPoint(x: b.bounds.midX - 30, y: b.barHeight / 2), to: nil)
            let before = w.frame
            self.press(w, p)
            check(!NSApp.isActive && !w.isKeyWindow && NSEqualRects(before, w.frame)
                  && foregroundKept(x),
                  "pipcontrols: top-bar background click leaves focus and frame unchanged")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                let s0 = w.convertPoint(toScreen: p)
                self.press(w, p, to: w.convertPoint(fromScreen: NSPoint(x: s0.x - 60, y: s0.y - 40)), flags: .command)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    self.pageState(id()) { s in
                        self.check(abs(w.frame.minX - (before.minX - 60)) < 2 && abs(w.frame.minY - (before.minY - 40)) < 2 && (s["doc"] as? Bool) == true
                                   && !NSApp.isActive && !w.isKeyWindow && foregroundKept(x),
                                   "pipcontrols: the top bar drags the Document PiP; its click closes nothing (\(NSStringFromRect(before)) → "
                                   + "\(NSStringFromRect(w.frame)), doc \(s["doc"] ?? "-"), active \(NSApp.isActive), log \(s["events"] ?? "-"))")
                        done()
                    }
                }
            }
            }
        }
        // Exercise the off-Space path without moving the owner's Space. Chromium
        // directly clears this ivar on Space change; simulate that reset, then
        // demand key through both the native ordering and website paths.
        run { [self] in
            guard let w = pipWindow(id(), chromium) else { return }
            w.setValue(false, forKey: "preventKeyWindow")
            _ = w.perform(NSSelectorFromString("orderFrontKeepWindowKeyState"))
            w.makeKeyAndOrderFront(nil)
            check(!w.canBecomeKey && !w.isKeyWindow, "pipcontrols: background key guard survives Chromium's temporary flag reset and native ordering")
        }
        step { [self] done in
            gesture(id(), "pipWin.focus(); pipWin.document.getElementById('edit').focus()", chromium, done)
        }
        wait(0.4)
        run { [self] in
            check(pipWindow(id(), chromium)?.isKeyWindow == false && !NSApp.isActive && x.backgroundKeyEvents == 0
                  && foregroundKept(x),
                  "pipcontrols: later site focus requests preserve foreground and never acquire background key")
        }
        resizePiP(id, chromium, to: NSSize(width: 460, height: 320))
        run { [self] in
            check(pipWindow(id(), chromium)?.frame.size == NSSize(width: 460, height: 320)
                  && pipWindow(id(), chromium)?.isKeyWindow == false && !NSApp.isActive,
                  "pipcontrols: Document PiP resizes while remaining non-key")
        }
        documentGeometry(x, chromium, name: "resized", requested: false)
        run { [self] in
            if let p = page(x.meet) {
                check(chromium.pictureInPictureFrame(p.profile).size == NSSize(width: 300, height: 169),
                      "pipmeet: Document PiP resize does not overwrite saved video size")
            }
        }
        documentControlPress(x, chromium, element: "mute")
        wait(0.5)
        step { [self] done in
            pageState(id()) { s in
                self.check(self.logged(s, "page-mute") && !NSApp.isActive && self.pipWindow(id(), chromium)?.isKeyWindow == false,
                           "pipcontrols: native site button works without acquiring keyboard focus")
                done()
            }
        }
        // Back to Tab: the call's tab, the PiP closes and the call goes on.
        step { [self] done in
            c.show(x.other, focus: false)
            guard let b = bar(), let w = b.window else { return done() }
            self.press(w, self.centre(b.back))
            self.waitUntil({ self.pipState(id(), chromium) == nil && self.c.shownTabID == id() }, timeout: 3) {
                self.pageState(id()) { s in
                    self.check(self.pipState(id(), chromium) == nil && self.c.shownTabID == id() && (s["ended"] as? Bool) == false && (s["doc"] as? Bool) == false,
                               "pipcontrols: Back to Tab in the top bar shows the call's tab, closes the PiP, the call goes on (\(s["events"] ?? "-"))")
                    done()
                }
            }
        }
        prepareBackgroundPiP(x)
        openPiP(id, chromium, kind: "document")
        step { [self] done in
            guard let b = bar(), let w = b.window else { check(false, "pipcontrols: no top bar for ✕"); return done() }
            self.press(w, self.centre(b.close))
            self.waitUntil({ self.pipState(id(), chromium) == nil }, timeout: 3) {
                self.pageState(id()) { s in
                    self.check(self.pipState(id(), chromium) == nil && (s["ended"] as? Bool) == false && !NSApp.isActive,
                               "pipcontrols: ✕ in the top bar closes the PiP; the call goes on in its tab, Airc stays inactive")
                    done()
                }
            }
        }
        documentClamp(id, chromium)
        if ProcessInfo.processInfo.environment["AIRC_PIP_FOREGROUND"] == "1" {
            openPiP(id, chromium, kind: "document")
            run {
                guard PiPCheckContext.ownerIdle >= 120 else { return }
                NSApp.activate(ignoringOtherApps: true)
            }
            wait(0.5)
            documentControlPress(x, chromium, element: "edit")
            wait(0.5)
            run { [self] in
                guard let w = pipWindow(id(), chromium) else { check(false, "pipcontrols: no foreground PiP"); return }
                check(NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier && w.isKeyWindow,
                      "pipcontrols: deliberate foreground site press grants key")
                guard PiPCheckContext.ownerIdle >= 120 else { return }
                if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: w.windowNumber, context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40) {
                    w.sendEvent(e)
                }
            }
            wait(0.4)
            step { [self] done in
                pageState(id()) { s in
                    self.check(s["edit"] as? String == "k", "pipcontrols: foreground editable site control receives native keyboard input")
                    done()
                }
            }
            closePiP(id, chromium)
        }
    }

    private func documentClamp(_ id: @escaping () -> String, _ chromium: ChromiumEngine) {
        step { [self] done in gesture(id(), "pipWidth=80;pipHeight=40", chromium, done) }
        openPiP(id, chromium, kind: "document")
        step { [self] done in
            page(id())?.evaluate("JSON.stringify(pipGeometry())") { value in
                self.note("pipmeet: minimum clamp \(value ?? "missing")")
                if let json = value as? String, let g = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Double] {
                    self.check(g["width"] == 240 && g["height"] == 52, "pipmeet: Chromium clamps tiny requested viewport to 240×52")
                } else { self.check(false, "pipmeet: no clamped geometry") }
                done()
            }
        }
        closePiP(id, chromium)
        step { [self] done in gesture(id(), "pipWidth=640;pipHeight=400", chromium, done) }
    }

    private func documentGeometry(_ x: PiPCheckContext, _ chromium: ChromiumEngine, name: String, requested: Bool) {
        step { [self] done in
            guard let w = pipWindow(x.meet, chromium), let p = page(x.meet) else { return done() }
            p.evaluate("JSON.stringify(pipGeometry())") { result in
                self.note("pipmeet: \(name) window=\(w.frame) content=\(w.contentView?.bounds ?? .zero) geometry=\(result ?? "missing")")
                func tree(_ v: NSView, _ depth: Int) {
                    self.note("pipmeet: \(String(repeating: " ", count: depth))\(v.classForCoder) frame=\(v.frame) hidden=\(v.isHidden)")
                    for child in v.subviews { tree(child, depth + 1) }
                }
                if let root = w.contentView { tree(root, 0) }
                if let json = result as? String, let g = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Double],
                   let iw = g["width"], let ih = g["height"] {
                    self.check(abs(iw - w.frame.width) < 2 && abs(ih + 34 - w.frame.height) < 2,
                               "pipmeet: viewport equals visible content below top bar")
                    if requested {
                        self.check(iw == 640 && ih == 400, "pipmeet: requested 640×400 viewport survives video placement")
                    }
                    self.check((g["right"] ?? .infinity) <= iw && (g["bottom"] ?? .infinity) <= ih,
                               "pipmeet: right-most page control entirely visible")
                    self.check((g["tiles"] ?? 0) >= (requested ? 6 : 2), "pipmeet: responsive participant grid")
                } else { self.check(false, "pipmeet: missing document geometry") }
                if let web = self.pipState(x.meet, chromium)?["documentView"] as? NSView,
                   let b = PiPOverlays.shared.topBar(for: p) {
                    let content = web.convert(web.bounds, to: b)
                    self.note("pipmeet: native web bounds=\(web.bounds) visible=\(web.visibleRect) in overlay=\(content)")
                    self.check(web.visibleRect.contains(web.bounds) && abs(content.minY - b.barHeight) < 1 && abs(content.width - b.bounds.width) < 1 && content.maxY <= b.bounds.maxY,
                               "pipmeet: entire native viewport visible, begins below top bar")
                } else { self.check(false, "pipmeet: native document view diagnostic unavailable") }
                if let b = PiPOverlays.shared.topBar(for: p) {
                    self.check(!b.isHiddenOrHasHiddenAncestor && b.alphaValue == 1 && b.window === w && b.superview?.subviews.last === b && b.bounds.size == w.contentView?.bounds.size,
                               "pipmeet: top bar present above native content")
                }
                self.captureOwnWindow(w, name: name)
                done()
            }
        }
    }

    private func documentControlPress(_ x: PiPCheckContext, _ chromium: ChromiumEngine, element: String) {
        step { [self] done in
            guard let p = page(x.meet), let w = pipWindow(x.meet, chromium) else { return done() }
            p.evaluate("JSON.stringify((()=>{let r=pipWin.document.getElementById('\(element)').getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})())") { result in
                if let json = result as? String, let xy = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Double], xy.count == 2 {
                    // The web viewport begins below Chromium's 34 pt top bar.
                    self.press(w, NSPoint(x: xy[0], y: w.frame.height - 34 - xy[1]))
                } else { self.check(false, "pipcontrols: missing site control geometry") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: done)
            }
        }
    }
}

/// The fixtures. Silent: the video's sound and the call's are WebAudio at zero gain.
enum PiPCheckPages {
    static let video = """
    <!doctype html><meta charset="utf-8"><title>PiP video (loading)</title>
    <body style="margin:0;background:#16222e;color:#fff;font:16px system-ui"><button id="play" onclick="start()" style="position:fixed;left:16px;top:16px;z-index:1;width:120px;height:44px;font:600 16px system-ui">Play</button><video id="v" playsinline loop style="width:100vw"></video><canvas id="c" width="640" height="360" hidden></canvas>
    <script>
    var log = [], v = document.getElementById('v'), ms = navigator.mediaSession, track = 1, pos = 42, posAt = performance.now(), src;
    function meta(){ ms.metadata = new MediaMetadata({title: 'Fixture Film ' + track, artist: 'Airc', album: 'Loopback'}); }
    // The session's clock: where it was set, running while playing.
    function now(){ return ms.playbackState === 'playing' ? Math.min(600, pos + (performance.now() - posAt) / 1000) : pos; }
    function at(p){ pos = Math.max(0, Math.min(600, p)); posAt = performance.now(); ms.setPositionState({duration: 600, playbackRate: 1, position: pos}); }
    // A two-second clip from a canvas and silent WebAudio (no devices), looping; the session says it's ten minutes.
    // Made on the first Play, as a person's click: without the click's user activation Chromium's autoplay policy keeps
    // the AudioContext suspended, the WebM muxer waits for audio, and the clip is a bare header (no supported source).
    async function record(){
      var c = document.getElementById('c'), x = c.getContext('2d'), n = 0;
      var t = setInterval(function(){ x.fillStyle = 'hsl(' + (n * 5 % 360) + ',40%,32%)'; x.fillRect(0, 0, 640, 360);
        x.fillStyle = '#fff'; x.font = '600 44px system-ui'; x.fillText('Airc PiP ' + (n++), 40, 200); }, 50);
      var ac = new AudioContext(), o = ac.createOscillator(), g = ac.createGain(), d = ac.createMediaStreamDestination();
      g.gain.value = 0; o.connect(g).connect(d); o.start(); await ac.resume(); var audio = ac.state;
      var s = c.captureStream(20); s.addTrack(d.stream.getAudioTracks()[0]);
      var r = new MediaRecorder(s, {mimeType: 'video/webm;codecs=vp8,opus'}), chunks = [];
      r.ondataavailable = function(e){ chunks.push(e.data); }; r.start();
      await new Promise(function(f){ setTimeout(f, 2000); }); await new Promise(function(f){ r.onstop = f; r.stop(); });
      clearInterval(t); s.getTracks().forEach(function(k){ k.stop(); }); o.stop(); ac.close();
      var blob = new Blob(chunks, {type: 'video/webm'});
      rec = {chunks: chunks.length, bytes: blob.size, type: r.mimeType, audio: audio};
      src = URL.createObjectURL(blob);
    }
    var rec = null;
    // What this engine can make and play (logged by the check when the clip won't play).
    function probe(){ var t = ['video/webm; codecs="vp8, opus"', 'video/webm; codecs="vp9"', 'video/webm', 'video/mp4; codecs="avc1.42E01E"', 'audio/webm; codecs="opus"'];
      return {rec: rec, canPlay: t.map(function(k){ return k + '=' + v.canPlayType(k); }), mse: t.map(function(k){ return k + '=' + (window.MediaSource ? MediaSource.isTypeSupported(k) : 'none'); }),
              recorder: ['video/webm;codecs=vp8,opus', 'video/webm;codecs=vp9', 'video/mp4'].map(function(k){ return k + '=' + MediaRecorder.isTypeSupported(k); })}; }
    window.start = async function(){ starts++; if (!src) await (recording = recording || record()); v.src = src; await v.play(); ms.playbackState = 'playing'; at(pos); document.title = 'PiP video (playing)'; return true; };
    meta();
    ms.setActionHandler('play', function(){ log.push('play'); var p = now(); v.play(); ms.playbackState = 'playing'; at(p); });
    ms.setActionHandler('pause', function(){ log.push('pause'); var p = now(); v.pause(); ms.playbackState = 'paused'; at(p); });
    ms.setActionHandler('seekto', function(d){ log.push('seekto:' + d.seekTime.toFixed(2) + ':' + now().toFixed(2)); at(d.seekTime); });
    ms.setActionHandler('seekbackward', function(d){ log.push('seekbackward:' + (d.seekOffset || 0)); at(now() - (d.seekOffset || 10)); });
    ms.setActionHandler('seekforward', function(d){ log.push('seekforward:' + (d.seekOffset || 0)); at(now() + (d.seekOffset || 10)); });
    ms.setActionHandler('previoustrack', function(){ log.push('previoustrack'); track = Math.max(1, track - 1); meta(); });
    ms.setActionHandler('nexttrack', function(){ log.push('nexttrack'); track++; meta(); });
    var starts = 0, recording = null;
    function state(){ return {log: log, paused: v.paused, track: track, position: now(), starts: starts}; }
    document.title = 'PiP video (ready)';
    </script>
    """

    /// `?pip=document`: like Meet, the page opens its own Document PiP from the Media Session's enterpictureinpicture
    /// action and moves its call into it; without it, the host's picture in picture takes the call's video.
    static let call = """
    <!doctype html><meta charset="utf-8"><title>PiP call (connecting)</title>
    <style>body{margin:0;background:#193349;color:#fff;font:14px system-ui}#tiles{display:grid;grid-template-columns:1fr 1fr;gap:6px;padding:6px}
    video{width:100%;border-radius:8px;background:#000}#bar{display:flex;gap:8px;padding:8px}button{font:inherit}</style>
    <div id="tiles"><video id="v" autoplay playsinline></video><video id="me" autoplay muted playsinline></video>
    <div id="bar"><button id="mute">Mute</button><button id="leave">Leave</button><input id="edit" aria-label="Message" style="width:80px"></div></div><audio id="r" loop></audio>
    <script>
    var log = [], events = log, stream, a, b, mic = true, cam = true, ended = false, pipWin = null;
    var documentPiP = new URLSearchParams(location.search).get('pip') === 'document', tiles = document.getElementById('tiles');
    function synthetic(){
      var c = document.createElement('canvas'); c.width = 320; c.height = 180; var x = c.getContext('2d'), n = 0;
      setInterval(function(){ x.fillStyle = 'hsl(' + (200 + n++ % 60) + ',40%,34%)'; x.fillRect(0, 0, 320, 180);
        x.fillStyle = '#fff'; x.font = '600 18px system-ui'; x.fillText('Airc call ' + n, 18, 96); }, 66);
      var ac = new AudioContext(), o = ac.createOscillator(), g = ac.createGain(), d = ac.createMediaStreamDestination();
      g.gain.value = 0; o.connect(g); g.connect(d); o.start();
      var s = c.captureStream(15); d.stream.getAudioTracks().forEach(function(t){ s.addTrack(t); }); return s;
    }
    // The far end's audio, as a call plays it: a generated silent WAV (a playing element makes the session active).
    function silentWav(){
      var n = 8000, buf = new ArrayBuffer(44 + n * 2), d = new DataView(buf), w = function(o, s){ for (var i = 0; i < s.length; i++) d.setUint8(o + i, s.charCodeAt(i)); };
      w(0, 'RIFF'); d.setUint32(4, 36 + n * 2, true); w(8, 'WAVEfmt '); d.setUint32(16, 16, true); d.setUint16(20, 1, true); d.setUint16(22, 1, true);
      d.setUint32(24, 8000, true); d.setUint32(28, 16000, true); d.setUint16(32, 2, true); d.setUint16(34, 16, true); w(36, 'data'); d.setUint32(40, n * 2, true);
      return URL.createObjectURL(new Blob([buf], {type: 'audio/wav'}));
    }
    function report(){ try { navigator.mediaSession.setMicrophoneActive(mic); navigator.mediaSession.setCameraActive(cam); } catch (e) {} }
    // Held from the start: the tiles move into the Document PiP, out of this document.
    var remote = document.getElementById('v'), local = document.getElementById('me');
    var documentPiPStyle = 'video{max-height:90px}#tiles{height:100vh;box-sizing:border-box;grid-template-columns:repeat(3,1fr);grid-template-rows:44px 1fr 1fr 44px}#heading{grid-column:1/-1;display:flex;justify-content:space-between}#bar{grid-column:1/-1;display:flex;justify-content:space-between;margin:0;padding:4px;gap:4px}#bar input{min-width:0}#leave{order:9;background:#d43b32;color:white;border:0;border-radius:16px;padding:8px 16px}.participant{background:#325367;border-radius:10px;display:grid;place-items:center}@media(max-width:500px){#tiles{grid-template-columns:repeat(2,1fr)}.participant:nth-of-type(n+4){display:none}}';
    if (documentPiP) {
      var responsive = document.createElement("style"); responsive.textContent = documentPiPStyle; document.head.append(responsive);
      var heading = document.createElement('div'); heading.id = 'heading'; heading.innerHTML = '<span>Team call</span><span>Hand raised</span><span>6 people</span>'; tiles.prepend(heading);
      for (var i = 3; i <= 6; i++) { var tile = document.createElement('div'); tile.className = 'participant'; tile.textContent = 'Participant ' + i; tiles.insertBefore(tile, document.getElementById('bar')); }
    }
    function pipGeometry(){
      var r = pipWin.document.getElementById('leave').getBoundingClientRect();
      return {width:pipWin.innerWidth,height:pipWin.innerHeight,right:r.right,bottom:r.bottom,
        tiles:[...tiles.querySelectorAll('video,.participant')].filter(t=>t.getBoundingClientRect().height>0).length};
    }
    function state(){ var v = remote, me = local;
      return {log: log, events: log.slice(-6), mic: mic, cam: cam, ended: ended, doc: !!pipWin && !pipWin.closed,
      playing: !v.paused && v.readyState > 2 && !me.paused && me.readyState > 2,
      edit: tiles.querySelector('#edit').value, peers: [a && a.connectionState, b && b.connectionState]}; }
    async function start(){
      stream = synthetic();
      a = new RTCPeerConnection(); b = new RTCPeerConnection();
      a.onicecandidate = function(e){ e.candidate && b.addIceCandidate(e.candidate); };
      b.onicecandidate = function(e){ e.candidate && a.addIceCandidate(e.candidate); };
      b.ontrack = function(e){ document.getElementById('v').srcObject = e.streams[0]; };
      document.getElementById('me').srcObject = stream;
      stream.getTracks().forEach(function(t){ a.addTrack(t, stream); });
      await a.setLocalDescription(await a.createOffer()); await b.setRemoteDescription(a.localDescription);
      await b.setLocalDescription(await b.createAnswer()); await a.setRemoteDescription(b.localDescription);
      var ms = navigator.mediaSession;
      ms.setActionHandler('togglemicrophone', function(){ mic = !mic; stream.getAudioTracks().forEach(function(t){ t.enabled = mic; }); log.push('mic:' + mic); report(); });
      ms.setActionHandler('togglecamera', function(){ cam = !cam; stream.getVideoTracks().forEach(function(t){ t.enabled = cam; }); log.push('cam:' + cam); report(); });
      ms.setActionHandler('hangup', function(){
        ended = true; log.push('hangup'); stream.getTracks().forEach(function(t){ t.stop(); }); a.close(); b.close(); document.getElementById('r').pause();
        ['togglemicrophone', 'togglecamera', 'hangup'].forEach(function(k){ try { ms.setActionHandler(k, null); } catch (e) {} });
      });
      if (documentPiP) ms.setActionHandler('enterpictureinpicture', async function(){
        log.push('enterpictureinpicture');
        try {
          pipWin = await documentPictureInPicture.requestWindow({width: window.pipWidth || 640, height: window.pipHeight || 400, preferInitialWindowPlacement: true});
          pipWin.document.head.append(document.querySelector('style').cloneNode(true));
          pipWin.document.body.style.cssText = 'margin:0;background:#193349;color:#fff;font:14px system-ui';
          pipWin.document.body.append(tiles);
          var style = pipWin.document.createElement('style'); style.textContent = documentPiPStyle;
          pipWin.document.head.append(style); log.push('document-enter');
          pipWin.addEventListener('pagehide', function(){ document.body.prepend(tiles); log.push('document-exit'); }, {once: true});
        } catch (e) { log.push('pip-error:' + e.name); }
      });
      document.getElementById('mute').onclick = function(){ navigator.mediaSession && log.push('page-mute'); };
      var r = document.getElementById('r'); r.src = silentWav(); r.play().catch(function(e){ log.push('audio:' + e.name); });
      report(); log.push('started'); document.title = 'PiP call (live)';
    }
    start().catch(function(e){ log.push('error:' + e.name); document.title = 'PiP call (error ' + e.name + ')'; });
    </script>
    """
}
#endif
#endif
