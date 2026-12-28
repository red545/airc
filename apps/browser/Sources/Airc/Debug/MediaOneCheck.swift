// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit
import WebKit

/// Baseline control for regression attribution; never available in a public build.
enum MediaOneBaseline {
    static let enabled = ProcessInfo.processInfo.environment["AIRC_MEDIAONE_BASELINE"] == "1"
}

extension SnapshotRunner {
    /// Three generated local videos, real engine sessions and the rendered sidebar.
    /// No accounts, external requests, devices or screen capture. PiP is disabled only
    /// in this isolated fixture's settings; its separate regression checks keep it on.
    func mediaOneScenario(marketing: Bool = false) {
        var server: PiPReturnServer?, port: UInt16 = 0
        var tabs = [String](repeating: "", count: 3), other = ""
        var previousPiP = true
        var media: MediaCenter? { MediaLibrary.shared.media }
        func page(_ i: Int) -> EngineTab? { c.engineTab(for: tabs[i]) }
        func expect(_ label: String, _ predicate: @escaping () -> Bool) {
            step { [self] done in
                waitUntil(predicate, timeout: 12) {
                    self.check(predicate(), "mediaone: " + label)
                    done()
                }
            }
        }
        func evaluate(_ i: Int, _ expression: String) {
            step { [self] done in
                guard let p = page(i) else { check(false, "mediaone: missing video \(i + 1)"); return done() }
                #if canImport(AircCore)
                if let chromium = app?.engine as? ChromiumEngine, !(p is WebKitTab) {
                    chromium.devToolsCall("Runtime.evaluate", params: ["expression": expression, "userGesture": true,
                        "awaitPromise": true, "returnByValue": true], in: p) { _, error in
                        self.check(error == nil, "mediaone: video \(i + 1) command delivered")
                        done()
                    }
                    return
                }
                #endif
                guard let webkit = p as? WebKitTab else { check(false, "mediaone: unknown fixture engine"); return done() }
                webkit.webView.callAsyncJavaScript("return await (\(expression));", arguments: [:], in: nil, in: .page) { result in
                    switch result {
                    case .success: self.check(true, "mediaone: video \(i + 1) command delivered")
                    case .failure(let error): self.check(false, "mediaone: video \(i + 1) command: \(error)")
                    }
                    done()
                }
            }
        }
        func playback(_ i: Int, _ playing: Bool) {
            evaluate(i, playing ? "v.play().then(() => true)" : "(v.pause(), true)")
            expect("video \(i + 1) \(playing ? "plays" : "pauses")") {
                media?.sessions[tabs[i]]?.session.playback == (playing ? .playing : .paused)
            }
        }
        func card(_ i: Int?, _ label: String) {
            expect(label) { [self] in
                let expected = i.map { [tabs[$0]] } ?? []
                return media?.players.map(\.tabID) == expected && c.sidebar.tray.model.plan.players.map(\.tabID) == expected
            }
            wait(0.5) // Let the departing SwiftUI row's transition finish before inspecting live view anchors.
            run { [self] in
                guard let host = c.sidebar.tray.hostingView else { check(false, "mediaone: missing tray host"); return }
                let drawn = tabs.filter { id in
                    guard let view = TestAnchors.view("tray.player.\(id)", in: host) else { return false }
                    return !view.isHiddenOrHasHiddenAncestor && view.bounds.width > 0 && view.bounds.height > 0
                }
                check(drawn == (i.map { [tabs[$0]] } ?? []), "mediaone: \(label), exactly \(i == nil ? 0 : 1) rendered card")
                if let i {
                    check(media?.nowPlaying.tabID == tabs[i], "mediaone: \(label), matching system destination")
                }
                if !marketing || ProcessInfo.processInfo.environment["AIRC_UI_DEDICATED_SESSION"] == "1" {
                    check(c.window.isOnActiveSpace && c.window.occlusionState.contains(.visible), "mediaone: fixture window visible on active Space")
                }
            }
        }
        run { [self] in
            previousPiP = app?.settings.values.pipAutomatic ?? true
            app?.settings.values.pipAutomatic = false
            c.applyPictureInPictureSettings()
        }
        step { [self] done in
            server = PiPReturnServer()
            server?.start { p in
                port = p ?? 0
                self.check(port != 0, "mediaone: generated local video server ready")
                done()
            }
        }
        run { [self] in
            let reading = marketing ? MarketingDemo.site("fieldnotes", "/journal/a-quieter-web") : "data:text/html,<title>Reading</title><p>A quiet place to read.</p>"
            other = (try? c.store.openTab(url: reading, inSpace: c.currentSpaceID, title: "Reading").id) ?? ""
        }
        for i in 0..<3 {
            run { [self] in
                tabs[i] = (try? c.store.openTab(url: "http://127.0.0.1:\(port)/video?fixture=\(i + 1)", inSpace: c.currentSpaceID).id) ?? ""
                c.reloadAll(animated: false); c.show(tabs[i], focus: false)
            }
            expect("video \(i + 1) local page loaded") { page(i)?.isLoading == false && page(i)?.title == "Video" }
            run { [self] in
                #if canImport(AircCore)
                if app?.engine is ChromiumEngine {
                    check(page(i) is ChromiumTab, "mediaone: video \(i + 1) uses Chromium")
                } else {
                    check(page(i) is WebKitTab, "mediaone: video \(i + 1) uses WebKit")
                }
                #else
                check(page(i) is WebKitTab, "mediaone: video \(i + 1) uses WebKit")
                #endif
            }
            evaluate(i, """
            (() => {
              document.title = 'Local Film \(i + 1)';
              const ms = navigator.mediaSession;
              const artwork = document.createElement('canvas'); artwork.width = artwork.height = 96;
              const ctx = artwork.getContext('2d'); ctx.fillStyle = ['#647b68','#59728c','#9c7357'][\(i)];
              ctx.fillRect(0,0,96,96); ctx.fillStyle = '#fff'; ctx.font = '48px system-ui'; ctx.fillText('\(i + 1)',32,66);
              ms.metadata = new MediaMetadata({title: 'Local Film \(i + 1)', artist: 'Synthetic media',
                artwork: [{src: artwork.toDataURL(), sizes:'96x96', type:'image/png'}]});
              const position = () => { if (Number.isFinite(v.duration)) ms.setPositionState({duration:v.duration, position:v.currentTime, playbackRate:v.playbackRate}); };
              v.addEventListener('timeupdate', position); v.addEventListener('loadedmetadata', position);
              ms.setActionHandler('play', () => v.play());
              ms.setActionHandler('pause', () => v.pause());
              ms.setActionHandler('seekto', e => { v.currentTime = e.seekTime; });
              v.addEventListener('playing', () => { ms.playbackState = 'playing'; });
              v.addEventListener('pause', () => { ms.playbackState = 'paused'; });
              return true;
            })()
            """)
            playback(i, true)
            playback(i, false)
        }
        run { [self] in c.show(other, focus: false) }
        if marketing {
            expect("local reading page loaded") { [self] in c.engineTab(for: other)?.title == "A quieter web · Fieldnotes" }
        }
        step { [self] done in
            guard ProcessInfo.processInfo.environment["AIRC_UI_DEDICATED_SESSION"] == "1" else { return done() }
            // Keep the synthetic artwork visible in the proof/marketing shot. A previous
            // check may have left the real pointer over the row's Close affordance.
            let rect = c.window.contentLayoutRect
            UIDriverClient.move(NSPoint(x: rect.maxX - 40, y: rect.midY), in: c.window) { ok, _ in
                self.check(ok, "mediaone: real pointer parked away from card")
                done()
            }
        }
        run { [self] in check(tabs.allSatisfy { media?.sessions[$0]?.session.playback == .paused }, "mediaone: all three real media sessions retained") }
        if MediaOneBaseline.enabled {
            expect("baseline retains three stacked paused cards") { [self] in
                c.sidebar.tray.model.plan.players.count == 3 && media?.players.count == 3
            }
            wait(0.5)
            run { [self] in
                guard let host = c.sidebar.tray.hostingView else { check(false, "mediaone: baseline missing host"); return }
                check(tabs.allSatisfy { TestAnchors.view("tray.player.\($0)", in: host) != nil },
                      "mediaone: baseline renders all three paused cards")
            }
            capture("mediaone-baseline-three-paused")
        } else {
            card(2, "three paused tabs choose latest pause")
            if marketing {
                mkWindowShot("media-one-player")
            } else {
                capture("mediaone-three-paused")
                run { [self] in
                    guard let session = media?.sessions[tabs[0]], let media else {
                        check(false, "mediaone: missing paused session"); return
                    }
                    check(media.perform("play", session), "mediaone: resume command delivered")
                    // The WebKit action returns before the page acknowledges playback.
                    let playing = media.sessions[tabs[0]]?.session.playback == .playing
                    let expected = playing ? tabs[0] : tabs[2]
                    check(media.players.map(\.tabID) == [expected] && media.nowPlaying.tabID == expected,
                          "mediaone: a pending resume cannot promote a still-paused card")
                }
                expect("video 1 plays") { media?.sessions[tabs[0]]?.session.playback == .playing }
                card(0, "playing beats newer paused tabs")
                capture("mediaone-playing")
                playback(1, true)
                card(1, "latest of two playing tabs wins")
                playback(1, false)
                card(0, "still-playing tab beats latest pause")
                playback(0, false)
                card(0, "last pause wins when all stop")
                run { [self] in
                    if let p = media?.sessions[tabs[2]] { check(media?.perform("seekto", p, value: 3) == true, "mediaone: deliberate seek delivered") }
                    else { check(false, "mediaone: missing seek target") }
                }
                card(2, "latest deliberate interaction wins among paused tabs")
                step { [self] done in
                    guard let host = c.sidebar.tray.hostingView,
                          let point = anchorPoint("tray.player.\(tabs[2])", in: host) else {
                        check(false, "mediaone: no card to hover"); return done()
                    }
                    UIDriverClient.move(point, in: c.window) { ok, _ in
                        self.check(ok, "mediaone: real pointer reveals Close Player")
                        done()
                    }
                }
                wait(0.4)
                step { [self] done in
                    guard let host = c.sidebar.tray.hostingView else { check(false, "mediaone: no close host"); return done() }
                    clickAnchor("tray.close.\(tabs[2])", in: host, done)
                }
                card(nil, "dismissal leaves no stale card")
                run { [self] in c.show(tabs[0], focus: false); c.show(other, focus: false) }
                card(nil, "visiting an old paused tab does not resurrect it")
                evaluate(1, "(navigator.mediaSession.metadata = new MediaMetadata({title:'Updated paused film'}), true)")
                card(nil, "paused metadata refresh does not resurrect a card")
                capture("mediaone-dismissed")
                playback(0, true)
                card(0, "new playback restores one card")
                playback(0, false)
                run { [self] in c.closeTab(tabs[0]) }
                card(nil, "ending restored session does not reveal stale paused tabs")
            }
        }
        run { [self] in
            for id in tabs + [other] where !id.isEmpty { c.closeTab(id) }
            app?.settings.values.pipAutomatic = previousPiP
            c.applyPictureInPictureSettings()
            server?.stop()
            note("mediaone: done")
        }
    }
}
#endif
