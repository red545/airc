// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit
#if canImport(AircCore)
import AircCore
#endif

/// `--script pipautoclose` (fbdec9): an automatic picture in picture closes when its tab is on screen again, as in Arc
/// and Chrome (AutoPiPReturn). Chromium build: a Meet-like loopback call page (canvas `captureStream()`, silent WebAudio,
/// never getUserMedia) whose Media Session `enterpictureinpicture` handler opens Document PiP. Native automatic entry is
/// gated for it (no capture), so Airc's call route asks the page itself, as for Meet. The call's tab comes back
/// through the sidebar (a tab switch), an Airc Space switch, its window back on screen (a macOS Space switch or a
/// refocus; the check sets the window's on-screen state, scripted runs don't follow the real one) and a split pane.
/// A picture in picture opened by hand on the shown page stays. A Safari-engine page (localhost listed as a protected
/// media host, as pipreturn) left while playing gets the system player as HybridEngine asks for it ([posted]: without
/// the key-window gate) and comes back as a split pane. AIRC_PIP_RETURN_CLOSE=0 shows the old behaviour (red).
/// With the dedicated UI driver, also switch tabs by clicking their rows. No devices or screen capture.
extension SnapshotRunner {
    func pipAutoCloseScenario() {
        #if canImport(AircCore)
        guard let chromium = app?.engine as? ChromiumEngine else {
            note("SKIP pipautoclose: automatic picture in picture is the Chromium build's (the WebKit build has none)")
            return
        }
        let tag = AutoPiPReturn.enabled ? "" : " [fix off]"
        var server: LocalPageServer?, media: PiPReturnServer?
        var base = "", port: UInt16 = 0
        var meet = "", other = "", third = "", spaced = "", video = "", home = "", second = ""
        func page(_ id: String) -> EngineTab? { c.engineTab(for: id) }
        func state(_ id: String) -> [String: Any]? { page(id).flatMap { PiPEngineOverlay.state($0, in: chromium) } }
        func open(_ id: String) -> Bool { state(id)?["kind"] != nil }   // nil while closed (engine/PIP.md)
        func separate() { for s in c.store.splits(ofSpace: c.currentSpaceID) { try? c.store.separateSplit(s.id) } }
        func clickTab(_ tab: @escaping () -> String, _ label: String) {
            step { [self] done in
                let id = tab()
                guard realPointerInput, let list = c.pageView(for: c.currentSpaceID), let row = todayRow(id, in: list) else {
                    check(false, "pipautoclose: \(label): missing driver or row"); return done()
                }
                let point = row.convert(NSPoint(x: 90, y: row.bounds.midY), to: nil)
                eventsRealClick(point) { ok, _ in
                    self.waitUntil({ self.c.shownTabID == id }, timeout: 3) {
                        self.check(ok && self.c.shownTabID == id, "pipautoclose: \(label): clicked the sidebar row [real]")
                        done()
                    }
                }
            }
        }

        run { [self] in
            CallWindowController.followsWindowVisibility = false
            AutoPiPReturn.assumeUncovered = realPointerInput ? nil : true
            AutoPiPReturn.events = []
            ProtectedMedia.shared.testHosts = ["localhost"]
            home = c.currentSpaceID
            note("pipautoclose: fix \(AutoPiPReturn.enabled ? "on" : "off (AIRC_PIP_RETURN_CLOSE=0)")")
        }
        step { [self] done in
            server = LocalPageServer(pages: ["/call": PiPCheckPages.call])
            server?.start { p in
                base = p.map { "http://127.0.0.1:\($0)" } ?? ""
                self.check(!base.isEmpty, "pipautoclose: the loopback server starts")
                done()
            }
        }
        run { [self] in
            do {
                meet = try c.store.openTab(url: base + "/call?pip=document", inSpace: home).id
                other = try c.store.openTab(url: "data:text/html,<title>Elsewhere</title>", inSpace: home).id
                third = try c.store.openTab(url: "data:text/html,<title>Beside</title>", inSpace: home).id
                c.reloadAll(animated: false)
                c.show(meet, focus: false)
            } catch { check(false, "pipautoclose: setup (\(error))") }
        }
        step { [self] done in waitUntil({ page(meet)?.title.contains("live") == true }, timeout: 12) { done() } }
        step { [self] done in waitUntil({ MediaLibrary.shared.media?.sessions[meet]?.session.isCall == true }, timeout: 8) {
            self.check(MediaLibrary.shared.media?.sessions[meet]?.session.actions.contains("enterpictureinpicture") == true,
                       "pipautoclose: the call page registers enterpictureinpicture (\(MediaLibrary.shared.media?.sessions[meet]?.session.actions.sorted() ?? []))")
            done()
        } }

        /// Leaves the call (`away`), waits for its Document PiP, brings it back (`back`) and checks the PiP closed.
        func leaveAndReturn(_ name: String, away: @escaping () -> Void, back: @escaping () -> Void, after: (() -> Void)? = nil) {
            run { [self] in note("pipautoclose: \(name): leaving"); away() }
            step { [self] done in
                waitUntil({ open(meet) }, timeout: 6) {
                    self.check(open(meet) && state(meet)?["kind"] as? String == "document" && !MediaLibrary.shared.calls.isShowing,
                               "pipautoclose: \(name): leaving opens the site's Document PiP (kind \(state(meet)?["kind"] ?? "none"), call window \(MediaLibrary.shared.calls.isShowing))")
                    done()
                }
            }
            wait(0.6)
            run { [self] in note("pipautoclose: \(name): back"); back() }
            step { [self] done in
                waitUntil({ !open(meet) }, timeout: 3) {
                    self.check(!open(meet), "pipautoclose: \(name): back on the tab closes the automatic picture in picture\(tag)")
                    if open(meet), let p = page(meet) { chromium.closePictureInPicture(p) }
                    done()
                }
            }
            step { [self] done in waitUntil({ !open(meet) }, timeout: 3) { after?(); done() } }
            wait(0.8)
        }

        // 1. The sidebar: another tab, then the call's tab again.
        leaveAndReturn("tab switch", away: { [self] in c.show(other, focus: false) }, back: { [self] in c.show(meet, focus: false) })
        if UIDriverClient.requested {
            clickTab({ other }, "leave call")
            step { [self] done in waitUntil({ open(meet) }, timeout: 6) {
                self.check(state(meet)?["kind"] as? String == "document", "pipautoclose: call opens Document PiP [real]")
                done()
            } }
            clickTab({ meet }, "return to call")
            step { [self] done in waitUntil({ !open(meet) }, timeout: 3) {
                self.check(!open(meet), "pipautoclose: returning to the call closes Document PiP [real]")
                done()
            } }
        }
        // 2. An Airc Space switch and back.
        run { [self] in
            do {
                second = try c.store.createSpace(name: "Auto PiP", after: home).id
                spaced = try c.store.openTab(url: "data:text/html,<title>Other Space</title>", inSpace: second).id
            } catch { check(false, "pipautoclose: second Space (\(error))") }
        }
        leaveAndReturn("Space switch", away: { [self] in c.switchToSpace(second, animated: false); c.show(spaced, focus: false) },
              back: { [self] in c.switchToSpace(home, animated: false); c.show(meet, focus: false) })
        // 3. The window leaves the screen (another macOS Space, covered, hidden) with the call on it, and comes back.
        leaveAndReturn("window off screen", away: { [self] in
            AutoPiPReturn.assumeUncovered = false
            MediaLibrary.shared.calls.windowVisibility(false)
        }, back: { [self] in
            AutoPiPReturn.assumeUncovered = true
            MediaLibrary.shared.calls.windowVisibility(true)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: c.window)
        })
        // The site can beat Airc's delayed call request. The tab is still selected and attached to its window,
        // but the window is covered. Run the page's registered Media Session action just as Chromium would.
        var cover: NSWindow?
        if realPointerInput {
            run {
                AutoPiPReturn.assumeUncovered = nil
                let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 500, height: 400),
                                 styleMask: [.titled, .resizable], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.collectionBehavior = [.fullScreenPrimary]
                cover = w
                w.makeKeyAndOrderFront(nil)
                w.toggleFullScreen(nil)
            }
            step { [self] done in waitUntil({ !self.c.window.isOnActiveSpace }, timeout: 6) {
                self.check(!self.c.window.isOnActiveSpace, "pipautoclose: another test window occupies a different macOS Space")
                done()
            } }
        }
        leaveAndReturn("site opens before call fallback", away: { [self] in
            if cover == nil { AutoPiPReturn.assumeUncovered = false }
            MediaLibrary.shared.calls.windowVisibility(false)
            let ran = page(meet).map { chromium.performMediaAction("enterpictureinpicture", value: 0, in: $0) } == true
            check(ran, "pipautoclose: dispatch the site's Media Session action while the call is off screen")
        }, back: { [self] in
            check(open(meet) && (cover == nil || !c.window.isOnActiveSpace),
                  "pipautoclose: the call stays in Document PiP until the window returns")
            if let cover { cover.toggleFullScreen(nil); return }
            AutoPiPReturn.assumeUncovered = true
            MediaLibrary.shared.calls.windowVisibility(true)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: c.window)
        })
        if realPointerInput {
            step { [self] done in waitUntil({ self.c.window.isOnActiveSpace && cover?.styleMask.contains(.fullScreen) == false }, timeout: 6) {
                cover?.orderOut(nil); cover = nil
                self.c.window.makeKeyAndOrderFront(nil)
                self.check(self.c.window.isOnActiveSpace && self.c.shownTabID == meet, "pipautoclose: back on the call's macOS Space")
                MediaLibrary.shared.calls.windowVisibility(true)
                done()
            } }
        }
        // 4. Back as a split pane beside another tab.
        leaveAndReturn("split pane", away: { [self] in c.show(other, focus: false) }, back: { [self] in
            do {
                _ = try c.store.createSplit([meet, third], inSpace: home, focused: third)
                c.show(third, focus: false)
            } catch { check(false, "pipautoclose: split (\(error))") }
        }, after: { separate() })
        // 5. Opened by hand on the shown page: it stays when the tab comes back, as Chrome's manual one.
        run { [self] in separate(); c.show(meet, focus: false) }
        wait(0.8)
        step { [self] done in
            guard let p = page(meet) else { return done() }
            _ = chromium.performMediaAction("enterpictureinpicture", value: 0, in: p)
            chromium.enterPictureInPictureForHost(p) { _, _ in }
            waitUntil({ open(meet) }, timeout: 6) { done() }
        }
        run { [self] in check(open(meet), "pipautoclose: by hand: the picture in picture opens on the shown tab"); c.show(other, focus: false) }
        wait(1.5)
        run { [self] in c.show(meet, focus: false) }
        wait(1.5)
        run { [self] in
            check(open(meet), "pipautoclose: by hand: it stays open when its tab comes back")
            if let p = page(meet) { chromium.closePictureInPicture(p) }
        }
        wait(1)

        // 6. A Safari-engine video left while playing, back as a split pane. The call goes first (leaving it would ask
        // for its Document PiP again).
        run { [self] in separate(); c.show(other, focus: false); c.closeTab(meet) }
        wait(2)
        step { [self] done in
            let s = PiPReturnServer()
            media = s
            s.start { p in
                port = p ?? 0
                if p == nil { self.check(false, "pipautoclose: media fixture (\(s.problem))") }
                done()
            }
        }
        run { [self] in
            guard port != 0 else { return }
            do {
                video = try c.store.openTab(url: "http://localhost:\(port)/video", inSpace: home).id
                c.reloadAll(animated: false)
                c.show(video, focus: false)
            } catch { check(false, "pipautoclose: video setup (\(error))") }
        }
        step { [self] done in waitUntil({ page(video)?.isLoading == false && page(video)?.title == "Video" }, timeout: 15) {
            self.check(page(video) is WebKitTab, "pipautoclose: the video page is a Safari-engine page")
            done()
        } }
        step { [self] done in
            guard let p = page(video) as? WebKitTab else { return done() }
            p.evaluate("v.play(); true") { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: done) }
        }
        if UIDriverClient.requested {
            clickTab({ other }, "leave WebKit video")
            step { [self] done in
                waitUntil({ (page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == true }, timeout: 5) {
                    self.check((page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == true,
                               "pipautoclose: leaving WebKit video opens system PiP [real]")
                    done()
                }
            }
            clickTab({ video }, "return to WebKit video")
            step { [self] done in
                waitUntil({ (page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == false }, timeout: 4) {
                    self.check((page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == false,
                               "pipautoclose: returning to WebKit video closes system PiP [real]")
                    done()
                }
            }
        }
        run { [self] in c.show(other, focus: false) }
        wait(0.4)
        step { [self] done in
            guard let p = page(video) as? WebKitTab else { return done() }
            // HybridEngine.autoPictureInPicture without its key-window gate (a background launch is never key).
            p.requestSystemPictureInPicture(automatic: true) { r in self.note("pipautoclose: WebKit automatic entry: \(r) [posted]"); done() }
        }
        step { [self] done in
            waitUntil({ (page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == true }, timeout: 5) {
                self.check((page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == true,
                           "pipautoclose: WebKit split pane: leaving the playing tab opens the system picture in picture [posted]")
                done()
            }
        }
        run { [self] in
            do {
                _ = try c.store.createSplit([video, third], inSpace: home, focused: third)
                c.show(third, focus: false)
            } catch { check(false, "pipautoclose: WebKit split (\(error))") }
        }
        step { [self] done in
            waitUntil({ (page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == false }, timeout: 4) {
                let still = (page(video) as? WebKitTab).map(SystemPictureInPicture.isOpen) == true
                self.check(!still, "pipautoclose: WebKit split pane: back as a split pane closes the automatic picture in picture\(tag) [posted]")
                if still, let p = page(video) as? WebKitTab { p.closeSystemPictureInPicture(pause: true) }
                done()
            }
        }
        wait(1)
        run { [self] in
            separate()
            note("pipautoclose: events \(AutoPiPReturn.events)")
            AutoPiPReturn.assumeUncovered = nil
            server?.stop(); media?.stop()
            note("pipautoclose: done")
        }
        #else
        note("SKIP pipautoclose: Chromium only")
        #endif
    }
}
#endif
