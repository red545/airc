// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit
#if canImport(AircCore)
import AircCore
#endif

/// `--script littlepipreturn` (checkgaps): an automatic picture in picture opened from a Little Airc window closes
/// when that window's page is on screen again (AutoPiPReturn), as pipautoclose proves for browser windows. Chromium
/// build: the Meet-like loopback call page (PiPCheckPages.call, canvas `captureStream()` and silent WebAudio, never
/// getUserMedia) in a Little Airc window. While the window is away, the page's Media Session `enterpictureinpicture`
/// opens its Document PiP with no host request, as Chromium's automatic entry asks it; the window then comes back:
///   1. minimized, then back from the Dock (deminiaturize);
///   2. Airc hidden (⌘H), then shown again (unhide);
///   3. the window ordered out (another macOS Space, Mission Control), then on screen again and uncovered
///      (scripted runs don't follow the real occlusion state, so the check says what counts, as pipautoclose does);
///   4. a picture in picture opened by hand on the shown Little Airc page stays when the window comes back (as Chrome's
///      manual one).
///   5. a Safari-engine video (localhost listed as a protected media host, as pipreturn) in a Little Airc window,
///      minimized while playing: its system player opens as HybridEngine asks for it [posted], and closes on return.
/// The WebKit build has no automatic picture in picture: SKIP. AIRC_PIP_RETURN_CLOSE=0 shows the old
/// behaviour (red). No devices, no HID input, no screen capture.
extension SnapshotRunner {
    func littlePiPReturnScenario() {
        #if canImport(AircCore)
        guard let chromium = app?.engine as? ChromiumEngine, let app else {
            note("SKIP littlepipreturn: automatic picture in picture is the Chromium build's (the WebKit build has none)")
            return
        }
        let tag = AutoPiPReturn.enabled ? "" : " [fix off]"
        var server: LocalPageServer?, media: PiPReturnServer?
        var base = "", port: UInt16 = 0
        var little: LittleArcController?, video: LittleArcController?
        func state(_ p: EngineTab?) -> [String: Any]? { p.flatMap { PiPEngineOverlay.state($0, in: chromium) } }
        func open(_ p: EngineTab?) -> Bool { state(p)?["kind"] != nil }   // nil while closed (engine/PIP.md)
        func describe(_ l: LittleArcController?) -> String {
            guard let w = l?.window else { return "no window" }
            return "visible \(w.isVisible), minimized \(w.isMiniaturized), app hidden \(NSApp.isHidden)"
        }

        run { [self] in
            CallWindowController.followsWindowVisibility = false
            AutoPiPReturn.assumeUncovered = true
            AutoPiPReturn.events = []
            ProtectedMedia.shared.testHosts = ["localhost"]
            note("littlepipreturn: fix \(AutoPiPReturn.enabled ? "on" : "off (AIRC_PIP_RETURN_CLOSE=0)")")
        }
        step { [self] done in
            server = LocalPageServer(pages: ["/call": PiPCheckPages.call])
            server?.start { p in
                base = p.map { "http://127.0.0.1:\($0)" } ?? ""
                self.check(!base.isEmpty, "littlepipreturn: the loopback server starts")
                done()
            }
        }
        run { [self] in
            guard !base.isEmpty else { return }
            little = app.openLittleArc(url: URL(string: base + "/call?pip=document"))
            check(little != nil, "littlepipreturn: a Little Airc window opens with the call page")
        }
        step { [self] done in waitUntil({ little?.page?.title.contains("live") == true }, timeout: 15) {
            self.check(little?.page?.title.contains("live") == true && !(little?.page is WebKitTab),
                       "littlepipreturn: the call is live in the Little Airc window, a Chromium page (\(little?.page?.title ?? "no page"))")
            done()
        } }

        /// The window goes away (`away`), the page opens its Document PiP by itself, the window comes back (`back`).
        func leaveAndReturn(_ name: String, away: @escaping () -> Void, back: @escaping () -> Void) {
            run { [self] in note("littlepipreturn: \(name): leaving"); away() }
            wait(0.8)
            step { [self] done in
                guard let p = little?.page else { return done() }
                let gone = !AutoPiPReturn.onScreen(p, uncovered: false)
                // What Chromium's automatic entry does for a page that registered the action: it runs it.
                let ran = chromium.performMediaAction("enterpictureinpicture", value: 0, in: p)
                // The engine's state says open a moment before its picture-in-picture callback reaches AutoPiPReturn.
                waitUntil({ open(little?.page) && AutoPiPReturn.isAutomatic(p) }, timeout: 8) {
                    self.check(gone && ran && open(little?.page) && AutoPiPReturn.isAutomatic(p),
                               "littlepipreturn: \(name): with the window away (\(describe(little)), off screen \(gone)) the page's own "
                               + "picture in picture opens as automatic (action ran \(ran), kind \(state(little?.page)?["kind"] ?? "none"), "
                               + "automatic \(AutoPiPReturn.isAutomatic(p)))")
                    done()
                }
            }
            wait(0.6)
            run { [self] in note("littlepipreturn: \(name): back"); back() }
            step { [self] done in
                waitUntil({ !open(little?.page) }, timeout: 4) {
                    self.check(!open(little?.page), "littlepipreturn: \(name): back on screen (\(describe(little))) closes the "
                               + "automatic picture in picture\(tag)")
                    if open(little?.page), let p = little?.page { chromium.closePictureInPicture(p) }
                    done()
                }
            }
            step { [self] done in waitUntil({ !open(little?.page) }, timeout: 3) { done() } }
            wait(0.8)
        }

        // 1. Minimized, then back from the Dock.
        leaveAndReturn("minimized", away: { little?.window.miniaturize(nil) }, back: { little?.window.deminiaturize(nil) })
        step { [self] done in waitUntil({ little?.window.isMiniaturized == false && little?.window.isVisible == true }, timeout: 4) { done() } }
        // 2. Airc hidden (⌘H), then shown again without activating (scripted runs never take the front).
        leaveAndReturn("Airc hidden", away: { NSApp.hide(nil) }, back: { NSApp.unhideWithoutActivation() })
        step { [self] done in waitUntil({ !NSApp.isHidden && little?.window.isVisible == true }, timeout: 4) { done() } }
        // 3. Off screen (another macOS Space): ordered out, then on screen and uncovered again.
        leaveAndReturn("window off screen", away: {
            AutoPiPReturn.assumeUncovered = false
            little?.window.orderOut(nil)
        }, back: {
            little?.window.orderFront(nil)
            AutoPiPReturn.assumeUncovered = true
            if let w = little?.window { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: w) }
        })

        // 4. Opened by hand on the shown Little Airc page: it stays when the window comes back.
        step { [self] done in
            guard let p = little?.page else { return done() }
            _ = chromium.performMediaAction("enterpictureinpicture", value: 0, in: p)
            chromium.enterPictureInPictureForHost(p) { _, _ in }
            waitUntil({ open(little?.page) }, timeout: 8) { done() }
        }
        run { [self] in
            check(open(little?.page) && little?.page.map(AutoPiPReturn.isAutomatic) == false,
                  "littlepipreturn: by hand: the picture in picture opens on the shown Little Airc page, not automatic")
            little?.window.miniaturize(nil)
        }
        wait(1.2)
        run { little?.window.deminiaturize(nil) }
        wait(1.5)
        run { [self] in
            check(open(little?.page), "littlepipreturn: by hand: it stays open when the window comes back (\(describe(little)))")
            if let p = little?.page { chromium.closePictureInPicture(p) }
        }
        wait(1)
        // The call ends before its window closes (a playing page's close becomes the mini player, LA-1).
        run { little?.page?.load(URL(string: "about:blank")!) }
        wait(1.0)
        run { little?.closeWindow() }
        wait(1.5)

        // 5. A Safari-engine video in a Little Airc window, minimized while playing, then back.
        step { [self] done in
            let s = PiPReturnServer()
            media = s
            s.start { p in
                port = p ?? 0
                if p == nil { self.check(false, "littlepipreturn: media fixture (\(s.problem))") }
                done()
            }
        }
        run { [self] in
            guard port != 0 else { return }
            video = app.openLittleArc(url: URL(string: "http://localhost:\(port)/video"))
        }
        step { [self] done in waitUntil({ video?.page?.isLoading == false && video?.page?.title == "Video" }, timeout: 15) {
            self.check(video?.page is WebKitTab, "littlepipreturn: the Little Airc video page is a Safari-engine page (\(video?.page?.title ?? "no page"))")
            done()
        } }
        step { [self] done in
            guard let p = video?.page as? WebKitTab else { return done() }
            p.evaluate("v.play(); true") { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: done) }
        }
        run { video?.window.miniaturize(nil) }
        wait(1.0)
        step { [self] done in
            guard let p = video?.page as? WebKitTab else { return done() }
            // HybridEngine.autoPictureInPicture without its key-window gate (a background launch is never key).
            AutoPiPReturn.automaticRequest(p)
            p.requestSystemPictureInPicture(automatic: true) { r in self.note("littlepipreturn: WebKit automatic entry: \(r) [posted]"); done() }
        }
        step { [self] done in
            waitUntil({ (video?.page as? WebKitTab).map(SystemPictureInPicture.isOpen) == true }, timeout: 6) {
                self.check((video?.page as? WebKitTab).map(SystemPictureInPicture.isOpen) == true,
                           "littlepipreturn: Safari-engine page: with its Little Airc window minimized the system picture in picture opens [posted]")
                done()
            }
        }
        wait(0.6)
        run { video?.window.deminiaturize(nil) }
        step { [self] done in
            waitUntil({ (video?.page as? WebKitTab).map(SystemPictureInPicture.isOpen) == false }, timeout: 5) {
                let still = (video?.page as? WebKitTab).map(SystemPictureInPicture.isOpen) == true
                self.check(!still, "littlepipreturn: Safari-engine page: the window back on screen (\(describe(video))) closes the "
                           + "automatic picture in picture\(tag) [posted]")
                if still, let p = video?.page as? WebKitTab { p.closeSystemPictureInPicture(pause: true) }
                done()
            }
        }
        wait(1)
        run { [self] in
            video?.page.map { $0.evaluate("v.pause(); true") { _ in } }
            note("littlepipreturn: events \(AutoPiPReturn.events)")
            AutoPiPReturn.assumeUncovered = nil
            video?.closeWindow()
            server?.stop(); media?.stop()
            note("littlepipreturn: done")
        }
        #else
        note("SKIP littlepipreturn: Chromium only")
        #endif
    }
}
#endif
