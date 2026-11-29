// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// agentcheckfix (agentpolish's first take of its long case: "Done in 1s · 11 steps"): a follow-up after a first task that
/// only answered (no page). That run's blank tab goes when it ends (AgentMainView.dropBlankPages), but a done run keeps
/// its agent window, so the follow-up's window had no page: every tool failed at once ("The window has no tab"), and a
/// page it opened itself never reached the main view. Now the follow-up gets a page, in the main view, and acts on it
/// step by step: no failed tool, the waits take their time, the page loads from the fixture server and is the selected
/// tab (a Today row) while the agent works, and its scroll moves that page.
extension AgentPaneCheck {
    /// A tall page (room to scroll), served at /followup.html.
    static let followUpPage = "<title>Kettle shop (fixture)</title><body style=\"margin:0;font:16px sans-serif\"><h1>Kettles</h1><div style=\"height:4000px;background:linear-gradient(#f4efe6,#d9e6f2)\"></div></body>"

    func caseFollowUp(_ done: @escaping () -> Void) {
        let answer = "The Pour kettle keeps water hot for an hour; the Rapid boils fastest."
        start("fuanswer", [.text(answer)], task: "Tell me about kettles")
        untilIdle { [self] in after(1.0) { [self] in
            let w = run.runWindowID.flatMap { AgentCenter.shared.windows[$0] }
            note("agentpane \(engine): followup\(AgentBridge.followUpPageFix ? "" : " [AIRC_FOLLOWUP_FIX_OFF]"): after the answer-only task: \(run.state), agent window \(w.map { "\($0.id), \($0.tabs.count) tabs" } ?? "none")")
            check(run.state == .done && finalText == answer, "followup: an answer-only first task ends with its answer (\(run.state))")
            // The state this case is for: the done run's agent window kept, its blank page gone (dropBlankPages). That
            // drop skips a page still reporting loading, which raced the run's end (round 1: gone on WebKit, kept on
            // Chromium; a streamed answer kept it on both): if it's still there, it goes here the same way
            // (AgentWindow.closeTab on the hosted page: its row goes too), so both engines meet that state every run.
            if let w, w.tabs.count == 1, let t = w.tabs.first, t.hosted, t.tab.url.map({ $0.absoluteString == "about:blank" }) ?? true {
                note("agentpane \(engine): followup: the blank page outlived the run (loading \(t.tab.isLoading)); closed as dropBlankPages does")
                w.closeTab(t.id)
            }
            check(w != nil && w?.tabs.isEmpty == true && run.runWindowID == w?.id,
                  "followup: … the done task keeps its agent window, with no page now (\(w.map { "\($0.tabs.count) tabs" } ?? "no window"))")
            let kept = Self.modelTurns(items: run.conversationItemsForTesting)
            fake.begin("fu", [.tool("navigate", ["url": "\(base)/followup.html?fu"]), .tool("wait", ["duration": 1.5]),
                              .tool("scroll", ["coordinate": [300, 300], "scroll_direction": "down", "scroll_amount": 3]),
                              .tool("wait", ["duration": 1.0]), .text("Looked at the article.")], offset: kept)
            events = []
            let items0 = run.conversationItemsForTesting.count
            let space = c.currentSpaceID
            let rows0 = Set(c.store.todayTabs(ofSpace: space).map(\.id))
            var shown = 0, samples = 0, sampling = true, scrollY = -1
            func tick() {
                guard sampling else { return }
                if run.state.isActive {
                    samples += 1
                    if let e = AgentMainView.shared.entry(for: run), e.controller === c, c.shownTabID == e.tabID,
                       e.page?.url?.query == "fu" { shown += 1 }
                }
                after(0.05, tick)
            }
            let t0 = Date()
            tick()
            model?.text = "Now open the article and scroll down"
            model?.send()
            // The scroll's effect, read from the agent's page before the task ends (its last wait).
            runner.waitUntil({ self.events.filter { $0 == "tool wait" }.count >= 2 || !self.run.state.isActive }, timeout: 30) { [self] in
                AgentMainView.shared.entry(for: run)?.page?.evaluate("JSON.stringify(Math.round(scrollY))") { v in
                    scrollY = Int("\(v ?? "")") ?? (v as? NSNumber)?.intValue ?? -1
                }
                untilIdle(40) { [self] in
                    sampling = false
                    let secs = Date().timeIntervalSince(t0)
                    let results = run.conversationItemsForTesting.dropFirst(items0).flatMap { ($0["content"] as? [[String: Any]]) ?? [] }
                        .filter { $0["type"] as? String == "tool_result" }
                    let failed = results.filter { $0["is_error"] as? Bool == true }.map { r in
                        ((r["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: " ")
                    }
                    let actions = run.steps.filter { $0.kind == .action }.map(\.text)
                    note("agentpane \(engine): followup: \(String(format: "%.1f", secs)) s, \(results.count) tool answers, failed \(failed); events \(events.filter { $0.hasPrefix("tool ") || $0.hasPrefix("state ") }); steps \(actions.suffix(5))")
                    check(run.state == .done && finalText == "Looked at the article.", "followup: the follow-up runs to its end (\(run.state), “\(finalText)”)")
                    check(results.count == 4 && failed.isEmpty, "followup: … every one of its 4 page steps works, none fails (\(results.count) answers, failed: \(failed.prefix(2)))")
                    check(secs >= 2.4, "followup: … step by step: its waits take their time (\(String(format: "%.1f", secs)) s for 2.5 s of waits)")
                    check(fake.targets.contains { $0.hasPrefix("/followup.html") }, "followup: … its page loads (the fixture server served it)")
                    let e = AgentMainView.shared.entry(for: run)
                    // The agent's own tab (new, or the task's tab when its blank page stayed), a Today row of this Space.
                    let row = e.flatMap { x in c.store.todayTabs(ofSpace: space).first { $0.id == x.tabID } }
                    check(e?.page?.url?.query == "fu" && row != nil && e?.personOwned == false,
                          "followup: … in a tab of the person's window, the task's own Today row (\(row.map { "“\($0.title)”, \(rows0.contains($0.id) ? "the task's row from before" : "new")" } ?? "none"), page \(e?.page?.url?.path ?? "none"))")
                    check(samples > 0 && Double(shown) >= 0.6 * Double(samples),
                          "followup: … shown in the main view while it works (\(shown) of \(samples) samples)")
                    check(scrollY > 0, "followup: … and its scroll moves that page (scrollY \(scrollY))")
                    done()
                }
            }
        } }
    }
}
#endif
