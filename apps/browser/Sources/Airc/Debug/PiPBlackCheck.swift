// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit

// `--script pipblack` (Chromium's own video picture in picture; the WebKit build runs the page-level part):
//
// A video in picture in picture must keep showing its picture, never the window's black background, through what a
// person does around it: switching away from its tab, pausing and playing while the tab is hidden, the page changing
// the video's source while hidden (a site's ad, then the film), the window covered and uncovered, the Mini Player
// hidden and shown again, collapsed to its pill and expanded, a Space switch, the browser window minimized, the app
// hidden, the tab's unload timer, back to the tab, and automatic picture in picture on tab switches.
//
// Each case reads the picture in picture window's own picture from the window server (our own window: no screen
// recording), scales it down and counts dark pixels in its middle. The fixture video is a slow walk of mid-bright
// colours, never dark. Loopback pages, generated silent media, no accounts, devices, input events or focus changes.

extension SnapshotRunner {
    func pipBlackScenario() {
        var server: PiPReturnServer?, port: UInt16 = 0
        var tab = "", away = "", firstSpace = "", secondSpace = "", spaced = ""
        var cover: NSWindow?
        var blackCases: [String] = []
        // AIRC_PIPBLACK_URL: the same cases on a public video page (read-only, the run's own empty profile, no account),
        // where a source change is a 90 s seek.
        let site = ProcessInfo.processInfo.environment["AIRC_PIPBLACK_URL"]
        // `pipblack`: the everyday cases and the pill; `pipblack-long`: GPU restart, long pauses, freezing, automatic picture
        // in picture (each inside the runner's 240 s); `pipblack-pill`: only the pill cases (the quick A/B).
        let long = script == "pipblack-long", pill = script == "pipblack-pill", core = !long && !pill
        let main = c
        #if canImport(AircCore)
        let chromium = app?.engine as? ChromiumEngine
        #endif
        func page() -> EngineTab? { main?.engineTab(for: tab) }
        func pipWindow() -> NSWindow? {
            #if canImport(AircCore)
            if let chromium, let p = page() { return PiPEngineOverlay.state(p, in: chromium)?["window"] as? NSWindow }
            #endif
            return nil
        }
        func evaluate(_ js: String, _ done: @escaping (Any?) -> Void) {
            guard let p = page() else { return done(nil) }
            #if canImport(AircCore)
            if let chromium {
                chromium.devToolsCall("Runtime.evaluate", params: ["expression": js, "userGesture": true, "awaitPromise": true,
                                                                   "returnByValue": true], in: p) { r, _ in
                    done((r?["result"] as? [String: Any])?["value"])
                }
                return
            }
            #endif
            p.evaluate(js) { done($0) }
        }
        let pageState = "JSON.stringify({pip: document.pictureInPictureElement === v, paused: v.paused, t: +v.currentTime.toFixed(2), " +
            "src: (v.currentSrc || '').split('/').pop(), frames: window.__frames || 0, " +
            "decoded: v.getVideoPlaybackQuality ? v.getVideoPlaybackQuality().totalVideoFrames : -1, vis: document.visibilityState})"

        // MARK: The frame scan

        func capture(_ w: NSWindow) -> CGImage? {
            guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
            typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            // kCGWindowListOptionIncludingWindow, kCGWindowImageBoundsIgnoreFraming.
            return unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue()
        }
        /// Share of dark pixels (luma < 0.2: the pill's plate measures 0.17 and reads as black; the video never goes below 0.3) in the middle 60 % and the mean luma there.
        func scan(_ image: CGImage) -> (dark: Double, luma: Double) {
            let w = 48, h = 27
            var px = [UInt8](repeating: 0, count: w * h * 4)
            px.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                ctx.interpolationQuality = .low
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            var dark = 0, n = 0, sum = 0.0
            for y in Int(Double(h) * 0.2)..<Int(Double(h) * 0.8) {
                for x in Int(Double(w) * 0.2)..<Int(Double(w) * 0.8) {
                    let i = (y * w + x) * 4
                    let l = (0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / 255
                    sum += l; n += 1
                    if l < 0.2 { dark += 1 }
                }
            }
            return n == 0 ? (1, 0) : (Double(dark) / Double(n), sum / Double(n))
        }
        func save(_ image: CGImage, _ name: String) {
            let url = dir.appendingPathComponent("pipblack-\(name).png")
            if let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, image, nil); CGImageDestinationFinalize(d)
            }
        }
        /// Samples the picture in picture window `count` times, 0.25 s apart. A sample is black when ≥ 90 % of its middle
        /// is dark. `expectOpen: false` only records.
        func scanCase(_ name: String, settle: Double = 1.5, count: Int = 8, expectOpen: Bool = true) {
            wait(settle)
            step { [self] done in
                var samples: [String] = [], black = 0, missing = 0, savedBlack = false
                var lastImage: CGImage?
                func sample(_ i: Int) {
                    guard i < count else {
                        let slug = name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-")
                        if let lastImage, !savedBlack { save(lastImage, slug) }
                        evaluate(pageState) { state in
                            let open = pipWindow()?.isVisible == true
                            let detail = "black \(black)/\(count), missing \(missing), window \(open ? "open" : "none"); samples \(samples.joined(separator: " ")); page \(state as? String ?? "?")"
                            if !expectOpen {
                                self.note("pipblack: \(name): \(detail)")
                            } else {
                                if black > 0 { blackCases.append(name) }
                                self.check(open && black == 0 && missing == 0,
                                           "pipblack: \(name): the picture in picture window shows the video, never black (\(detail))")
                            }
                            done()
                        }
                        return
                    }
                    guard let w = pipWindow(), w.isVisible, let image = capture(w) else {
                        missing += 1; samples.append("-")
                        return DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { sample(i + 1) }
                    }
                    let s = scan(image)
                    lastImage = image
                    let isBlack = s.dark >= 0.9
                    if isBlack {
                        black += 1
                        if !savedBlack {
                            savedBlack = true
                            save(image, name.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-") + "-BLACK")
                        }
                    }
                    samples.append(String(format: "%.2f", s.luma) + (isBlack ? "!" : ""))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { sample(i + 1) }
                }
                sample(0)
            }
        }
        func js(_ code: String, wait seconds: Double = 0.3) {
            step { done in evaluate(code) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: done) } }
        }
        func expectPiP(_ what: String, open: Bool = true, timeout: Double = 6) {
            step { [self] done in
                waitUntil({ (pipWindow()?.isVisible == true) == open }, timeout: timeout) {
                    evaluate(pageState) { state in
                        self.check((pipWindow()?.isVisible == true) == open, "pipblack: \(what) (page \(state as? String ?? "?"))")
                        done()
                    }
                }
            }
        }

        // MARK: Setup

        run { [self] in
            note("pipblack: engine \(app?.engine.name ?? "?")")
            // The engine's `--airc-trace=pip` lines go to stderr, which `open` drops: keep them with the run.
            if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--airc-trace") }) {
                freopen(dir.appendingPathComponent("engine-stderr.txt").path, "a", stderr)
            }
            firstSpace = main?.currentSpaceID ?? ""
        }
        step { [self] done in
            let s = PiPReturnServer()
            server = s
            s.start { p in
                port = p ?? 0
                if p == nil { self.check(false, "pipblack: fixture server and media (\(s.problem))") }
                done()
            }
        }
        run { [self] in
            guard port != 0, let main else { return }
            do {
                tab = try main.store.openTab(url: site ?? "http://127.0.0.1:\(port)/aspect", inSpace: firstSpace).id
                away = try main.store.openTab(url: "data:text/html,<title>Notes</title><p>Notes", inSpace: firstSpace).id
                secondSpace = try main.store.createSpace(name: "PiP Black", after: firstSpace).id
                spaced = try main.store.openTab(url: "data:text/html,<title>Elsewhere</title><p>Elsewhere", inSpace: secondSpace).id
                main.reloadAll(animated: false); main.show(tab, focus: false)
            } catch { check(false, "pipblack: setup \(error)") }
        }
        step { [self] done in
            waitUntil({ page()?.isLoading == false && (site == nil ? page()?.title == "Aspect" : page()?.title.isEmpty == false) },
                      timeout: site == nil ? 15 : 40) { done() }
        }
        if let site {
            run { [self] in note("pipblack: public page \(URL(string: site)?.host ?? "?")") }
            // A consent prompt is declined; then the page's main video, 60 s in.
            js("""
            (function(){ var b = Array.prototype.find.call(document.querySelectorAll('button'), function(x){ return /reject all|alle ablehnen/i.test(x.textContent || x.getAttribute('aria-label') || ''); }); if (b) b.click(); return !!b; })()
            """, wait: 4)
            js("""
            new Promise(function(resolve){ (function find(n){ var e = document.querySelector('video.html5-main-video') || document.querySelector('video');
              if (e && e.readyState > 0 || n > 60) return resolve(e); setTimeout(function(){ find(n + 1); }, 250); })(0); }).then(function(e){
              window.v = e; window.load = function(){ v.currentTime = Math.min((v.duration || 600) - 10, v.currentTime + 90); return v.play(); };
              if (!v) return 'no video'; v.muted = false; v.currentTime = 60; return v.play().then(function(){ return 'playing'; }, function(x){ return 'refused ' + x.name; }); })
            """, wait: 3)
        }
        js("""
        window.__frames = 0;
        (function count() { if (v.requestVideoFrameCallback) v.requestVideoFrameCallback(function(){ window.__frames++; count(); }); })();
        \(site == nil ? "load('/movie.mp4')" : "v.play()").then(function(){ return 'playing'; }, function(e){ return 'refused ' + e.name; })
        """, wait: 1)

        #if canImport(AircCore)
        if chromium != nil {
            js("v.requestPictureInPicture().then(function(){ return 'in'; }, function(e){ return 'refused ' + e.name; })", wait: 0.5)
            expectPiP("the video opens in Chromium's picture in picture")
            scanCase("visible tab", settle: 2.5)

            if core {
                // The tab hidden: Chromium's video stops submitting frames for a hidden page unless it knows it's in
                // picture in picture, and sends an empty (black) frame 500 ms later.
                run { main?.show(away, focus: false) }
                scanCase("tab switched away")
                js("v.pause()")
                scanCase("paused while the tab is hidden")
                js("v.play()")
                scanCase("played again while the tab is hidden")
                // A site swapping the source while the tab is hidden (an ad, then the film): a new media player.
                js("load('/clip.mp4')", wait: 1)
                scanCase("new source while hidden (clip)")
                js("load('/movie.mp4')", wait: 1)
                scanCase("new source while hidden (film)")

                // Covered by another window, then uncovered: the PiP window's compositor is suspended and resumed.
                for paused in [false, true] {
                    if paused { js("v.pause()") }
                    run {
                        guard let pip = pipWindow() else { return }
                        let w = NSWindow(contentRect: pip.frame.insetBy(dx: -20, dy: -20), styleMask: .borderless, backing: .buffered, defer: false)
                        w.isReleasedWhenClosed = false
                        w.backgroundColor = .white
                        w.isOpaque = true
                        w.level = pip.level
                        w.order(.above, relativeTo: pip.windowNumber)
                        cover = w
                    }
                    wait(2)
                    run { [self] in
                        note("pipblack: covered\(paused ? " (paused)" : ""): PiP occlusion \(pipWindow().map { $0.occlusionState.contains(.visible) ? "visible" : "occluded" } ?? "none")")
                        cover?.orderOut(nil); cover = nil
                    }
                    scanCase("covered and uncovered\(paused ? " while paused" : "")")
                    if paused { js("v.play()") }
                }

                // The Mini Player's – (the window ordered out) and back, playing and paused.
                for paused in [false, true] {
                    if paused { js("v.pause()") }
                    run {
                        guard let p = page() else { return }
                        PiPOverlays.shared.controls(for: p)?.miniPlayer.hideWindow()
                    }
                    wait(2)
                    run { if let p = page() { HiddenMiniPlayers.show(p) } }
                    scanCase("mini player hidden and shown\(paused ? " while paused" : "")")
                    if paused { js("v.play()") }
                }
            }
            if core || pill {
                // Collapsed to its pill and expanded.
                run { if let p = page() { PiPOverlays.shared.controls(for: p)?.miniPlayer.setMinimized(true, animated: false) } }
                wait(2)
                run { if let p = page() { PiPOverlays.shared.controls(for: p)?.miniPlayer.setMinimized(false, animated: false) } }
                scanCase("pill collapsed and expanded")

                // Collapsed to the pill, then the page changes the source (an ad, then the film; a vertical video): Chromium
                // refits its window to the new video, but the Mini Player is still collapsed. The window must stay the
                // pill, not become a video-sized window covered by the pill's dark plate (no picture).
                if site == nil {
                    for (what, src) in [("same shape", "/clip.mp4"), ("vertical", "/tall.mp4"), ("back to the film", "/movie.mp4")] {
                        var before = NSRect.zero
                        run {
                            before = pipWindow()?.frame ?? .zero
                            if let p = page() { PiPOverlays.shared.controls(for: p)?.miniPlayer.setMinimized(true, animated: false) }
                        }
                        wait(1)
                        js("load('\(src)')", wait: 2.5)
                        step { [self] done in
                            let f = pipWindow()?.frame ?? .zero
                            let minimized = page().flatMap { PiPOverlays.shared.controls(for: $0)?.miniPlayer.state.isMinimized } ?? false
                            var dark = -1.0
                            if let w = pipWindow(), let img = capture(w) { dark = scan(img).dark; save(img, "pill-source-\(what.replacingOccurrences(of: " ", with: "-"))") }
                            check(!minimized || f.height <= 60,
                                  String(format: "pipblack: collapsed to the pill, new source (%@): the window stays the pill, not a dark video-sized window (minimized %@, window %.0f×%.0f, dark %.2f)",
                                         what, minimized ? "yes" : "no", f.width, f.height, dark))
                            done()
                        }
                        run { if let p = page() { PiPOverlays.shared.controls(for: p)?.miniPlayer.setMinimized(false, animated: false) } }
                        scanCase("expanded after a new source while collapsed (\(what))")
                        step { [self] done in
                            let f = pipWindow()?.frame ?? .zero
                            evaluate("JSON.stringify([v.videoWidth, v.videoHeight])") { size in
                                let wh = (size as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [Double] } ?? []
                                let ratio = wh.count == 2 && wh[1] > 0 ? wh[0] / wh[1] : 0
                                let shape = f.height > 0 ? f.width / f.height : 0
                                let area = before.width * before.height > 0 ? (f.width * f.height) / (before.width * before.height) : 0
                                self.check(ratio > 0 && abs(shape / ratio - 1) < 0.06 && abs(area - 1) < 0.1,
                                           String(format: "pipblack: expanded after a new source while collapsed (%@): the window has the video's shape at the size it had (window %.0f×%.0f, before %.0f×%.0f, area ×%.2f, video %@)",
                                                  what, f.width, f.height, before.width, before.height, area, size as? String ?? "?"))
                                done()
                            }
                        }
                    }
                }

            }
            if core {
                // Another Space and back.
                run { main?.switchToSpace(secondSpace, animated: false) }
                scanCase("another Space")
                run { main?.switchToSpace(firstSpace, animated: false); main?.show(away, focus: false) }
                scanCase("back from another Space")

                // The browser window minimized, and the app hidden.
                run { main?.window.miniaturize(nil) }
                scanCase("browser window minimized", settle: 2)
                run { main?.window.deminiaturize(nil) }
                scanCase("browser window back", settle: 2)
                run { NSApp.hide(nil) }
                wait(2)
                run { NSApp.unhideWithoutActivation() }
                scanCase("app hidden and shown again")
                js("v.pause()")
                run { NSApp.hide(nil) }
                wait(2)
                run { NSApp.unhideWithoutActivation() }
                scanCase("app hidden and shown again while paused")
                js("v.play()")

                // The tab's unload timer runs out while its video is paused in picture in picture.
                js("v.pause()")
                run { if let chromium, let p = page() { chromium.setUnloadTimeout(2, for: p.profile) } }
                wait(6)
                run { [self] in
                    if let chromium, let p = page() {
                        check(!chromium.isDiscarded(p), "pipblack: a tab whose video is in picture in picture isn't unloaded by its timer (paused)")
                        chromium.setUnloadTimeout(1800, for: p.profile)
                    }
                }
                scanCase("after the unload timer, paused")
                js("v.play()")
                scanCase("after the unload timer, playing")

            }
            if long {
                run { main?.show(away, focus: false) }
                // The GPU process restarts (as after sleep and wake, a display change or a GPU process crash): our own helper,
                // stopped by its exact PID. Chromium makes a new one; the video must come back in the window, playing and paused.
                for paused in [false, true] {
                    if paused { js("v.pause()") }
                    run { [self] in note("pipblack: GPU process restart\(paused ? " (paused)" : ""): stopped \(Self.stopGPUProcess())") }
                    scanCase("GPU process restarted\(paused ? " while paused" : " while playing")", settle: 3, count: 12)
                    if paused { js("v.play()") }
                }

                // Paused in picture in picture for longer than Chromium's idle media timeout (15 s, checked every 5 s): an idle
                // paused player's pipeline is suspended. The window must keep the paused picture, and play on after it.
                js("v.pause()")
                scanCase("paused 25 s in picture in picture, tab hidden", settle: 25, count: 8)
                js("v.play()", wait: 0.1)
                scanCase("played after 25 s paused, tab hidden", settle: 1, count: 8)
                // The hidden page frozen (Chromium freezes hidden, silent pages on Energy Saver; a paused video is silent).
                for paused in [true, false] {
                    if paused { js("v.pause()") }
                    run { [self] in
                        if let chromium, let p = page(), let core = chromium.core(of: p) { core.frozen = true; note("pipblack: page frozen \(core.frozen)") }
                    }
                    scanCase("page frozen\(paused ? " while paused" : " while playing"), tab hidden", settle: 3)
                    run { if let chromium, let p = page(), let core = chromium.core(of: p) { core.frozen = false } }
                    js("v.play()", wait: 0.1)
                    scanCase("page thawed and played\(paused ? " (was paused)" : ""), tab hidden", settle: 1)
                }
                run { main?.show(tab, focus: false) }
                js("v.pause()")
                scanCase("paused 25 s in picture in picture, tab shown", settle: 25, count: 8)
                js("v.play()", wait: 0.1)
                scanCase("played after 25 s paused, tab shown", settle: 1, count: 8)

            }
            // Back to the tab: the window stays until closed; then the video plays inline.
            run { main?.show(tab, focus: false) }
            scanCase("tab shown again")
            run { if let chromium, let p = page() { chromium.closePictureInPicture(p) } }
            expectPiP("closing the picture in picture closes its window", open: false)

            if long {
                // Automatic picture in picture as YouTube gets it: a file page (Chromium's auto PiP takes https or file pages),
                // audible (a WebAudio tone at -50 dBFS; Chromium's audible threshold is -72), a Media Session enterpictureinpicture handler. Leaving the tab opens it,
                // coming back closes it. Quick switches back and forth, then left open; a new source while it's open.
                run { [self] in
                    guard let main, port != 0, site == nil else {
                        if let chromium, let p = page() { chromium.setAutoPictureInPictureEnabled(p.profile, enabled: true) }
                        main?.show(tab, focus: false)
                        return
                    }
                    let file = AppPaths.dataDirectory.appendingPathComponent("pipblack-auto.html")
                    let html = """
                    <!doctype html><meta charset="utf-8"><title>Auto</title>
                    <body style="margin:0;background:#000"><video id="v" loop playsinline style="width:100%;display:block"></video>
                    <script>
                    var v = document.getElementById('v'), base = 'http://127.0.0.1:\(port)';
                    function load(src){ v.src = base + src; return v.play(); }
                    function tone(){ var c = new AudioContext(), o = c.createOscillator(), g = c.createGain(); g.gain.value = 0.003;
                      o.connect(g); g.connect(c.destination); o.start(); return c.resume().then(function(){ return c.state; }); }
                    window.__autoEntries = 0;
                    v.addEventListener('enterpictureinpicture', function(){ window.__autoEntries++; });
                    navigator.mediaSession.metadata = new MediaMetadata({title: 'Fixture Auto', artist: 'Loopback'});
                    navigator.mediaSession.setActionHandler('enterpictureinpicture', function(){ v.requestPictureInPicture(); });
                    </script>
                    """
                    try? html.write(to: file, atomically: true, encoding: .utf8)
                    main.closeTab(tab)
                    do {
                        tab = try main.store.openTab(url: file.absoluteString, inSpace: firstSpace).id
                        main.reloadAll(animated: false); main.show(tab, focus: false)
                    } catch { check(false, "pipblack: auto setup \(error)") }
                    if let chromium, let p = page() { chromium.setAutoPictureInPictureEnabled(p.profile, enabled: true) }
                }
                step { [self] done in waitUntil({ site != nil || page()?.isLoading == false && page()?.title == "Auto" }, timeout: 15) { done() } }
                js("""
                window.__frames = 0;
                (function count() { if (v.requestVideoFrameCallback) v.requestVideoFrameCallback(function(){ window.__frames++; count(); }); })();
                Promise.all(\(site == nil ? "[tone(), load('/movie.mp4')]" : "[v.play()]")).then(function(r){ return 'playing ' + r[0]; }, function(e){ return 'refused ' + e.name; })
                """, wait: 3)
                run { main?.show(away, focus: false) }
                expectPiP("leaving the playing, audible tab opens automatic picture in picture")
                scanCase("automatic picture in picture", settle: 1.5)
                run { main?.show(tab, focus: false) }
                expectPiP("coming back to the tab closes automatic picture in picture", open: false)
                for round in 1...6 {
                    run { main?.show(away, focus: false) }
                    wait(round % 2 == 0 ? 0.15 : 0.5)
                    if round < 6 { run { main?.show(tab, focus: false) }; wait(round % 2 == 0 ? 0.15 : 0.5) }
                }
                expectPiP("after quick switches, leaving the tab has automatic picture in picture open")
                scanCase("automatic picture in picture after quick tab switches", settle: 1.5)
                js("load('/clip.mp4')", wait: 1)
                scanCase("automatic picture in picture, new source while hidden")
                js("v.pause()")
                scanCase("automatic picture in picture, paused while hidden")
                js("v.play()")
                run { main?.window.miniaturize(nil) }
                scanCase("automatic picture in picture, browser window minimized", settle: 2)
                run { main?.window.deminiaturize(nil) }
                wait(1.5)
                run { main?.show(tab, focus: false) }
                expectPiP("back to the tab: automatic picture in picture closes", open: false)
                run { [self] in
                    if let chromium, let p = page() { chromium.closePictureInPicture(p) }
                    try? FileManager.default.removeItem(at: AppPaths.dataDirectory.appendingPathComponent("pipblack-auto.html"))
                }
            }
        }
        #endif
        if app?.engine is WebKitEngine {
            run { [self] in note("pipblack: WebKit's picture in picture is the system's (PIPAgent's window): page-level only") }
            step { done in (page() as? WebKitTab)?.requestSystemPictureInPicture { _ in done() } ?? done() }
            wait(2)
            for (name, code) in [("tab switched away", ""), ("paused while hidden", "v.pause()"), ("played while hidden", "v.play()"),
                                 ("new source while hidden", "load('/clip.mp4')")] {
                if name == "tab switched away" { run { main?.show(away, focus: false) } } else { js(code, wait: 0.3) }
                wait(2)
                step { [self] done in
                    evaluate(pageState) { a in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            evaluate(pageState) { b in
                                let open = (page() as? WebKitTab).map(SystemPictureInPicture.isOpen) == true
                                self.check(open, "pipblack: WebKit \(name): the system picture in picture stays open (\(a as? String ?? "?") → \(b as? String ?? "?"))")
                                done()
                            }
                        }
                    }
                }
            }
            step { done in (page() as? WebKitTab)?.closeSystemPictureInPicture(pause: false) { done() } ?? done() }
        }
        run { [self] in
            note("pipblack: cases with black frames: \(blackCases.isEmpty ? "none" : blackCases.joined(separator: ", "))")
            server?.stop()
            for id in [tab, away, spaced] where !id.isEmpty { main?.closeTab(id) }
        }
        wait(0.5)
    }
}
extension SnapshotRunner {
    /// Our engine's GPU helper (a child of this process with --type=gpu-process), stopped with SIGKILL by exact PID.
    static func stopGPUProcess() -> String {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,args="]
        let out = Pipe()
        ps.standardOutput = out
        guard (try? ps.run()) != nil else { return "no ps" }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitUntilExit()
        let me = getpid()
        var stopped: [Int32] = []
        for line in text.split(separator: "\n") where line.contains("--type=gpu-process") {
            let f = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard f.count == 3, let pid = Int32(f[0]), let ppid = Int32(f[1]), ppid == me else { continue }
            if kill(pid, SIGKILL) == 0 { stopped.append(pid) }
        }
        return stopped.isEmpty ? "no GPU process of ours" : "pid " + stopped.map(String.init).joined(separator: ", ")
    }
}
#endif
