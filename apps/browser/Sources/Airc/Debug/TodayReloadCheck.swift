// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit
#if canImport(AircCore)
import AircCore
#endif

/// `--script todayreload` (both engines; MEM-3, Browser/TabUnloading.swift, engine/core/airc_memory.mm): going back to a
/// Today tab must not reload it. Five Today tabs on loopback pages, each with its own document identity
/// (a random token made at load; WebKit's performance.timeOrigin drifts between reads), a scroll position, a running counter and, on one, typed form text. They are switched with
/// 1 s and 3 s dwells, then one long dwell (AIRC_TODAYRELOAD_LONG, default 70 s), at the default 30-minute unload
/// setting. On Chromium, a moderate memory-pressure signal goes to the engine every 5 s throughout, as Chromium's Mac
/// evaluator repeats it while macOS sits at "warn" (an ordinary state for hours on a busy Mac). Every return must find
/// the same document, scroll position, form text and a counter that kept its value.
/// Then (Chromium) one critical signal: exactly one hidden tab, the least recently seen, is discarded, and showing it
/// again restores its scroll position (the engine's history state). That is the documented policy: unload after the
/// timeout, or under critical pressure one tab per signal.
/// A/B: the off arm launches with `--airc-test=moderateDiscard` (+ AIRC_TODAYRELOAD_OFF=1 for the app's WebKit pages).
/// Needs the engine test gate (--data-dir X --airc-data-dir=X, X/Chromium made first). No account, camera or microphone.
extension SnapshotRunner {
    func todayReloadScenario() {
        let chromium = app?.engine.name.hasPrefix("Chromium") == true
        let env = ProcessInfo.processInfo.environment
        let longDwell = max(5, Double(env["AIRC_TODAYRELOAD_LONG"] ?? "70") ?? 70)
        let names = ["t1", "t2", "t3", "t4", "t5"]
        var server: LocalPageServer?
        var port: UInt16 = 0
        var space = ""
        var ids: [String: String] = [:]
        var baseline: [String: [String: Any]] = [:]
        var rows: [[String: Any]] = []
        var pressureTimer: Timer?
        var moderateSignals = 0
        var reloads = 0, discards = 0

        func save() {
            let report: [String: Any] = ["engine": app?.engine.name ?? "?", "long_dwell": longDwell,
                                         "moderate_signals": moderateSignals, "reloads": reloads, "discards": discards,
                                         "off_arm": env["AIRC_TODAYRELOAD_OFF"] == "1", "rows": rows]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("todayreload.json"))
            }
        }
        func sample(_ id: String, _ completion: @escaping ([String: Any]) -> Void) {
            guard let page = c.engineTab(for: id) else { return completion(["error": "no page"]) }
            page.evaluate("""
            ({origin: window.__doc, y: scrollY, ticks: window.__ticks || 0,
              text: (document.querySelector('input') || {}).value || '', title: document.title, ready: document.readyState})
            """) { completion($0 as? [String: Any] ?? ["error": "no sample"]) }
        }

        step { [self] done in
            var pages: [String: String] = [:]
            for n in names {
                pages["/\(n)"] = """
                <!doctype html><title>\(n)</title><h1>\(n)</h1><input value="">
                <div style="height:6000px;background:linear-gradient(#fff,#9cf)"></div>
                <script>window.__doc = Math.random(); window.__ticks = 0; setInterval(function(){ window.__ticks++; }, 100);</script>
                """
            }
            server = LocalPageServer(pages: pages)
            guard let server else { check(false, "todayreload: the loopback server starts"); return done() }
            server.start { p in
                if let p { port = p } else { self.check(false, "todayreload: the loopback server starts") }
                done()
            }
        }
        run { [self] in
            space = c.currentSpaceID
            WindowController.unloadOverride = nil   // the setting's default, 30 minutes
            c.applyUnloadSetting()
            for n in names {
                guard port != 0, let t = try? c.store.openTab(url: "http://127.0.0.1:\(port)/\(n)", inSpace: space, activate: false, title: n) else {
                    check(false, "todayreload: open Today tab \(n)"); continue
                }
                ids[n] = t.id
            }
            c.reloadAll(animated: false)
            check(ids.count == names.count && names.allSatisfy { c.store.tab(ids[$0])?.isToday == true },
                  "todayreload: five Today tabs (\(ids.count))")
        }
        // Load, scroll and (t3) type into each one, and record its document.
        for (i, n) in names.enumerated() {
            step { [self] done in
                guard let id = ids[n] else { return done() }
                c.show(id, focus: false)
                waitUntil({ self.c.engineTab(for: id)?.title == n && self.c.engineTab(for: id)?.isLoading == false }, timeout: 10) {
                    let typed = n == "t3" ? "document.querySelector('input').value = 'typed in t3';" : ""
                    self.c.engineTab(for: id)?.evaluate("scrollTo(0, \(1000 + i * 250)); \(typed) true") { _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            sample(id) { s in
                                baseline[n] = s
                                self.check(s["origin"] is Double && (s["y"] as? Double ?? 0) > 900,
                                           "todayreload: \(n) loaded and scrolled (\(s["y"] ?? "?"))")
                                done()
                            }
                        }
                    }
                }
            }
        }
        #if canImport(AircCore)
        if chromium {
            run {
                // What Chromium's Mac evaluator sends while macOS reports "warn".
                let t = Timer(timeInterval: 5, repeats: true) { _ in
                    if AircEngine.simulateMemoryPressure(forTesting: 1) { moderateSignals += 1 }
                }
                RunLoop.main.add(t, forMode: .common)
                pressureTimer = t
            }
        }
        #endif

        /// Show `n` after `dwell` seconds on the previous tab; compare its document with the baseline.
        func visit(_ n: String, dwell: Double, phase: String) {
            wait(dwell)
            step { [self] done in
                guard let id = ids[n], let before = baseline[n] else { return done() }
                let wasDiscarded = c.isPageUnloaded(id)
                if wasDiscarded { discards += 1 }
                let shownAt = Date()
                c.show(id, focus: false)
                waitUntil({ self.c.engineTab(for: id)?.isLoading == false && !self.c.isPageUnloaded(id) }, timeout: 10) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        sample(id) { s in
                            let same = (s["origin"] as? Double) == (before["origin"] as? Double)
                            if !same { reloads += 1 }
                            let y = s["y"] as? Double ?? -1, y0 = before["y"] as? Double ?? -2
                            let text = s["text"] as? String ?? "", text0 = before["text"] as? String ?? ""
                            let ticks = s["ticks"] as? Double ?? 0, ticks0 = before["ticks"] as? Double ?? 0
                            rows.append(["phase": phase, "tab": n, "dwell": dwell, "discarded_before_show": wasDiscarded,
                                         "same_document": same, "y": y, "y0": y0, "text": text, "ticks": ticks, "ticks0": ticks0,
                                         "moderate_signals": moderateSignals, "show_ms": Date().timeIntervalSince(shownAt) * 1000])
                            self.check(!wasDiscarded && same,
                                       "todayreload \(phase): \(n) is the same document on return (discarded \(wasDiscarded), reloaded \(!same))")
                            self.check(abs(y - y0) < 2 && text == text0 && ticks >= ticks0,
                                       "todayreload \(phase): \(n) keeps scroll \(y)/\(y0), form text '\(text)', counter \(ticks)>=\(ticks0)")
                            // After a reload, the new document is the baseline: each reload counts once.
                            baseline[n]?["ticks"] = ticks
                            if !same { baseline[n]?["origin"] = s["origin"] }
                            save()
                            done()
                        }
                    }
                }
            }
        }
        for round in 0..<2 { for n in names { visit(n, dwell: 1, phase: "1s-r\(round)") } }
        for n in names { visit(n, dwell: 3, phase: "3s") }
        // Long dwell on t5 (all others hidden that long), then back through every tab.
        visit("t1", dwell: longDwell, phase: "long")
        for n in names.dropFirst() { visit(n, dwell: 1, phase: "after-long") }
        run { [self] in
            pressureTimer?.invalidate(); pressureTimer = nil
            if chromium { check(moderateSignals >= Int(longDwell / 5), "todayreload: moderate pressure went to the engine (\(moderateSignals) signals)") }
            note("todayreload: \(reloads) reloads, \(discards) discards, \(moderateSignals) moderate signals")
            save()
        }

        #if canImport(AircCore)
        if chromium {
            // Critical pressure: exactly the least recently seen hidden tab (t1, shown before the others in after-long).
            wait(1)
            run { [self] in check(AircEngine.simulateMemoryPressure(forTesting: 2), "todayreload: critical pressure accepted") }
            step { [self] done in
                waitUntil({ self.c.isPageUnloaded(ids["t1"]) }, timeout: 8) {
                    let gone = names.filter { self.c.isPageUnloaded(ids[$0]) }
                    rows.append(["phase": "critical", "discarded": gone])
                    self.check(gone == ["t1"], "todayreload critical: one tab, the least recently seen, is discarded (\(gone))")
                    done()
                }
            }
            step { [self] done in
                guard let id = ids["t1"], let before = baseline["t1"] else { return done() }
                c.show(id, focus: false)
                waitUntil({ self.c.engineTab(for: id)?.isLoading == false && !self.c.isPageUnloaded(id) }, timeout: 10) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        sample(id) { s in
                            let y = s["y"] as? Double ?? -1, y0 = before["y"] as? Double ?? -2
                            rows.append(["phase": "critical-restore", "tab": "t1", "y": y, "y0": y0,
                                         "same_document": (s["origin"] as? Double) == (before["origin"] as? Double)])
                            self.check(abs(y - y0) < 2, "todayreload critical: the discarded tab comes back at its scroll position (\(y)/\(y0))")
                            save()
                            done()
                        }
                    }
                }
            }
        }
        #endif
        run { [self] in
            for n in names { if let id = ids[n], let iid = c.store.tab(id)?.itemID { try? c.store.deleteItem(iid) } else if let id = ids[n] { c.closeTab(id) } }
            c.reloadAll(animated: false)
            server?.stop()
            save()
        }
        wait(0.5)
    }
}
#endif
