// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircDesign
import AircKit

extension SnapshotRunner {
    /// `frames`, AIRC_FRAMES_ONLY=hidesink: exercise real per-page compositor
    /// teardown with 32 loaded tabs, two profiles, repeated switches and close.
    /// Own-window pictures use the existing device-free flicker probe.
    func compositorHideScenario() {
        var server: LocalPageServer?
        var port: UInt16 = 0
        var spaces: [String] = []
        var ids: [String] = []
        var phases: [[String: Any]] = []
        func phase(_ name: String) {
            phases.append(["phase": name, "time": Date().timeIntervalSince1970])
            if let data = try? JSONSerialization.data(withJSONObject: phases, options: [.prettyPrinted]) {
                try? data.write(to: self.dir.appendingPathComponent("compositor-phases.json"))
            }
            self.note("compositor: " + name)
        }
        step { [self] done in
            var pages: [String: String] = [:]
            for i in 0..<32 {
                pages["/tab\(i)"] = AgentPaneFlickerProbe.page + "<script>window.__hidesink=\(i)</script>"
            }
            server = LocalPageServer(pages: pages)
            server?.start { p in port = p ?? 0; self.check(port != 0, "compositor: local fixture starts"); done() }
        }
        run { [self] in
            do {
                WindowController.unloadOverride = 86400
                c.applyUnloadSetting()
                let second = try c.profiles.createProfile(name: "Compositor Two", emoji: "", color: nil)
                let space = try c.store.createSpace(name: "Compositor Two", icon: nil,
                    theme: DesignTheme.preset("sky")!.model, profileID: second.id, after: c.currentSpaceID)
                spaces = [c.currentSpaceID, space.id]
                for i in 0..<32 {
                    let tab = try c.store.openTab(url: "http://127.0.0.1:\(port)/tab\(i)",
                        inSpace: spaces[i % 2], activate: false, title: "Compositor \(i)")
                    ids.append(tab.id)
                }
                c.reloadAll(animated: false)
            } catch { check(false, "compositor: setup failed: \(error)") }
        }
        step { [self] done in
            c.profiles.loadAll {
                for id in ids { _ = self.c.loadPageInBackground(id) }
                phase("loaded")
                done()
            }
        }
        step { [self] done in
            waitUntil({ ids.count == 32 && ids.allSatisfy { self.c.engineTab(for: $0)?.isLoading == false } }, timeout: 40) {
                check(ids.count == 32 && ids.allSatisfy { self.c.engineTab(for: $0)?.isLoading == false },
                      "compositor: all 32 pages loaded in two profiles")
                done()
            }
        }
        // Warm every view once, then retain the same pages for three cycles.
        for i in 0..<32 {
            run { [self] in
                guard ids.count == 32 else { return }
                c.switchToSpace(spaces[i % 2], animated: false)
                c.show(ids[i], focus: false)
            }
            wait(0.25)
        }
        wait(5)
        run { phase("warm") }
        for cycle in 0..<3 {
            var probe: AgentPaneFlickerProbe?
            run { [self] in
                guard ids.count == 32, AgentPaneFlickerProbe.available,
                      let rect = AgentPaneFlickerProbe.rect(of: c.card, margin: 0) else {
                    check(false, "compositor: own-window capture available"); return
                }
                check(c.window.isVisible && c.window.isOnActiveSpace && c.window.occlusionState.contains(.visible),
                      "compositor: cycle \(cycle) foreground window is visible")
                let p = AgentPaneFlickerProbe(window: c.window, rect: rect, hz: 30)
                probe = p
                p.start(seconds: 30) {}
                phase("cycle\(cycle)-start")
            }
            for j in 0..<32 {
                // Permute all tabs across the two profiles. Every tab is
                // selected once each cycle.
                let i = (j * 7 + cycle) % 32
                step { [self] done in
                    guard ids.count == 32 else { return done() }
                    c.switchToSpace(spaces[i % 2], animated: false)
                    c.show(ids[i], focus: false)
                    probe?.event("tab \(i), profile \(i % 2)")
                    guard let page = c.engineTab(for: ids[i]) else {
                        check(false, "compositor: selected page exists"); return done()
                    }
                    page.evaluate("window.__hidesink") { value in
                        self.check((value as? NSNumber)?.intValue == i,
                                   "compositor: cycle \(cycle), tab \(i), profile \(i % 2) kept its document")
                        done()
                    }
                }
                wait(0.25)
            }
            run { [self] in
                check((probe?.elapsed ?? 31) < 30, "compositor: cycle \(cycle) capture covers every switch")
            }
            step { [self] done in
                waitUntil({ (probe?.elapsed ?? 31) >= 31 }, timeout: 32, then: done)
            }
            run { [self] in
                guard let p = probe else { return }
                let s = p.summary()
                p.write(to: dir, name: "compositor-cycle\(cycle)")
                note("compositor cycle \(cycle): \(s.line); \(s.ageLine)")
                check(s.frames >= 20 && s.nocapture == 0, "compositor: cycle \(cycle) captured frames")
                check(s.blank == 0 && s.black == 0 && s.other == 0,
                      "compositor: cycle \(cycle) no blank or black switch frames")
                phase("cycle\(cycle)-end")
            }
        }
        wait(10)
        run { [self] in
            phase("idle32")
            for id in ids.dropFirst(2) { c.discardScratchTab(id) }
            if ids.count == 32 {
                c.switchToSpace(spaces[0], animated: false)
                c.show(ids[0], focus: false)
            }
            phase("closed30")
        }
        wait(15)
        run { [self] in
            check(ids.dropFirst(2).allSatisfy { c.engineTab(for: $0) == nil }, "compositor: closed pages released")
            phase("idle2")
            server?.stop()
        }
    }
}
#endif
