// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// `--script agentcopy` (agentuxreview #3–#8): the Airc Agent's words, against the FakeModelServer and the fake Codex
/// (no real model, account or key; loopback fixture pages on both engines).
/// - labels: the agent's own steps name what they act on ("Clicking ‘Compare’", "Typing in ‘Search kettles’"), a
///   password field's step never holds the value, and the same step again folds to "×2".
/// - approval: the card says what Airc will do ("Airc will press “Pay €79.00”.") and the page's total, never the word
///   the gate matched.
/// - needs you: a task that ends on a sign-in page reads "Waiting for you", not "Done"; the pane's card says "Needs you
///   · Sign in to …" and its Continue goes on in the same tab; the row says "Needs you · Sign in"; no toast over the
///   page the person is looking at.
/// - plan limit (fake Codex with Codex's own usage-limit text): one plain sentence with the reset time, no link or
///   upgrade text, no Try again before the reset, "Use … instead" whole; the row says "Plan limit until …". A Codex
///   that quits: "Codex quit unexpectedly." with Try again; the row says so.
/// - first run: one primary button, status words (no version), Return with nothing connected folds the list into the
///   one set-up card (one Sign in with ChatGPT), and the sign-in tab closes once Codex is signed in.
/// Real driver clicks and keys in a dedicated session; else posted, and said so.
extension SnapshotRunner {
    func agentCopyScenario() {
        let t = AgentCopyCheck(runner: self)
        step { done in t.setUp(done) }
        step { done in t.caseLabels(done) }
        step { done in t.caseApproval(done) }
        step { done in t.caseNeedsYou(done) }
        step { done in t.casePlanLimit(done) }
        step { done in t.caseCrash(done) }
        step { done in t.caseFirstRun(done) }
        run { t.finish() }
    }
}

final class AgentCopyCheck {
    let k: AgentPaneCheck
    var runner: SnapshotRunner { k.runner }
    var c: WindowController { k.c }
    var run: AgentRunCenter { .shared }
    var model: AgentPaneModel? { k.model }
    var root = URL(fileURLWithPath: "/nonexistent")
    var pathDir: URL { root.appendingPathComponent("bin") }

    static let form = """
        <title>Kettle search (fixture)</title><style>body{margin:0;font:16px system-ui}
        #q{position:absolute;left:40px;top:40px;width:300px;height:32px}#cmp{position:absolute;left:40px;top:120px;width:160px;height:40px}
        #pw{position:absolute;left:40px;top:200px;width:300px;height:32px}</style>
        <input id=q aria-label="Search kettles"><button id=cmp onclick="document.title='Compared'">Compare</button>
        <input id=pw type=password placeholder="Password">
        """
    static let checkout = """
        <title>Checkout · Steepwell (fixture)</title><style>body{margin:0;font:16px system-ui}.panel{position:absolute;left:40px;top:40px;width:360px}
        .sum{display:flex;justify-content:space-between}button{width:100%;height:44px;margin-top:18px}</style>
        <div class=panel><h2>Your order</h2><div><b>Pour gooseneck kettle</b><div>Slate · Qty 1</div></div>
        <div class=sum><span>Subtotal</span><span>€79.00</span></div><div class=sum><span>Delivery</span><span>Free</span></div>
        <div class="sum total"><span>Total</span><span>€79.00</span></div>
        <form action="/order" method="post" style="position:absolute;left:0;top:280px;width:360px"><button>Pay €79.00</button></form><p style="position:absolute;top:360px">Saved card ending 4242</p></div>
        """
    static let signIn = """
        <title>Sign in · Steepwell</title><style>body{margin:0;font:16px system-ui}</style><h1>Sign in to Steepwell</h1>
        <form action="/signed-in" method="post"><label>Email <input name=email></label><label>Password <input type=password name=pw></label>
        <button>Sign in</button></form>
        """
    static let codexSignIn = "<title>Sign in · Codex (fixture)</title><h1>Sign in</h1><p>The fake Codex finishes by itself.</p>"
    static let limitText = "You've hit your usage limit. Upgrade to Pro (https://example.com/pro), visit https://example.com/usage to purchase more credits or try again at 6:12 PM."

    init(runner: SnapshotRunner) {
        k = AgentPaneCheck(runner: runner)
        k.label = "agentcopy"
        k.extraPages = ["/copy-form.html": Self.form, "/copy-checkout.html": Self.checkout, "/signin.html": Self.signIn,
                        "/copy-codex-signin.html": Self.codexSignIn,
                        "/account.html": "<title>Your orders · Steepwell</title><h1>Your orders</h1><p>Pour gooseneck kettle, Slate.</p>"]
    }

    func check(_ ok: Bool, _ what: String) { k.check(ok, what) }
    func note(_ s: String) { k.note(s) }
    func after(_ s: Double, _ body: @escaping () -> Void) { k.after(s, body) }
    func wait(_ cond: @escaping () -> Bool, _ timeout: Double, _ then: @escaping () -> Void) { runner.waitUntil(cond, timeout: timeout, then: then) }

    var actions: [String] { run.steps.filter { $0.kind == .action }.map(\.text) }
    var record: AgentTaskRecord? {
        AgentTaskRecorder.shared.recordID(run).flatMap { id in AgentTaskRecorder.shared.tasks.first { $0.id == id } }
    }
    /// The task's sidebar line as the Agents folder draws it.
    var line: SidebarTaskLine? { record.flatMap { SidebarTaskList.lines([$0]).first } }

    func setUp(_ done: @escaping () -> Void) {
        k.setUp { [self] in
            root = FileManager.default.temporaryDirectory.appendingPathComponent("airc-copycli-\(getpid())", isDirectory: true)
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
            check(FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), "python3 is there for the fake CLIs")
            k.setKeys(anthropic: true)
            done()
        }
    }

    // MARK: Fakes

    func installFakes(loggedIn: Bool, turns: [[[String: Any]]]) {
        for (n, source) in [("claude", AgentCLIFakes.claude), ("codex", AgentCLIFakes.codex)] {
            let u = pathDir.appendingPathComponent(n)
            try? source.write(to: u, atomically: true, encoding: .utf8)
            chmod(u.path, 0o755)
        }
        let o: [String: Any] = ["case": "agentcopy", "loggedIn": loggedIn, "turns": turns, "loginDelay": 1.5,
                                "authUrl": "\(k.base)/copy-codex-signin.html"]
        if let d = try? JSONSerialization.data(withJSONObject: o) { try? d.write(to: pathDir.appendingPathComponent("fake-state.json"), options: .atomic) }
        AgentCLIDetector.shared.setDirForTesting(pathDir.path)
    }

    /// The pane's field, then Return: real keys, else posted.
    func typeAndReturn(_ text: String, _ done: @escaping (String) -> Void) {
        k.type(text) { [self] how in
            guard how == "real" else { model?.send(); return done("posted") }
            k.key("return") { [self] ok in
                if !ok { model?.send() }
                done(ok ? "real keys" : "posted")
            }
        }
    }

    // MARK: 3. Step labels

    func caseLabels(_ done: @escaping () -> Void) {
        k.start("labels", [.tool("navigate", ["url": "\(k.base)/copy-form.html"]), .tool("wait_for_load", [:]),
                           .tool("left_click", ["coordinate": [190, 56]]), .tool("type", ["text": "gooseneck"]),
                           .tool("left_click", ["coordinate": [120, 140]]), .tool("left_click", ["coordinate": [120, 140]]),
                           .tool("left_click", ["coordinate": [190, 216]]), .tool("type", ["text": "hunter2-fixture"]),
                           .text("Compared them.")], task: "Compare the kettles on the fixture page")
        k.untilIdle(40) { [self] in
            after(0.6) { [self] in
                let a = actions
                note("agentcopy \(k.engine): steps \(a)")
                check(run.state == .done, "the labels task runs to the end (state \(run.state))")
                check(a.contains("Clicking ‘Search kettles’") && a.contains("Typing in ‘Search kettles’"),
                      "a click and typing name the field (“Clicking ‘Search kettles’”, “Typing in ‘Search kettles’”)")
                check(a.filter { $0 == "Clicking ‘Compare’" }.count == 2, "a button's click names it (“Clicking ‘Compare’” ×2 in the run)")
                check(a.contains("Typing in ‘Password’ (hidden)"), "typing in a password field says so, hidden")
                check(!run.steps.contains { $0.text.contains("gooseneck") && $0.kind == .action } && !run.steps.contains { $0.text.contains("hunter2") },
                      "no step holds a typed value")
                let rows: [AgentPaneItem.StepRow] = (model?.items ?? []).flatMap { item -> [AgentPaneItem.StepRow] in
                    if case .summary(_, _, let r) = item { return r }
                    return []
                }
                check(rows.contains { $0.caption == "Clicking ‘Compare’ ×2" }, "… the same click twice is one row “Clicking ‘Compare’ ×2” (\(rows.map(\.caption)))")
                let entries = record?.entries?.filter { $0.kind == .step }.map(\.text) ?? []
                check(entries.contains("Clicking ‘Compare’") && !entries.contains { $0.contains("hunter2") },
                      "… the task view's record keeps the named steps, no value (\(entries.prefix(6)))")
                k.shot("agentcopy-labels")
                done()
            }
        }
    }

    // MARK: 6. The approval card

    func caseApproval(_ done: @escaping () -> Void) {
        k.start("pay", [.tool("navigate", ["url": "\(k.base)/copy-checkout.html"]), .tool("wait_for_load", [:]),
                        .tool("left_click", ["coordinate": [220, 360]]), .text("Ordered.")], task: "Buy the Pour kettle on the fixture shop")
        k.untilApproval { [self] in
            after(0.5) { [self] in
                let a = run.approval
                check(a?.risk.category == .payment, "Pay asks first (\(a?.title ?? "no card"))")
                check(a?.sentence == "Airc will press “Pay €79.00”.", "the card says what Airc will do (“\(a?.sentence ?? "-")”)")
                check(a?.summary == "Pour gooseneck kettle · Total €79.00", "… and the page's item and total (“\(a?.summary ?? "-")”)")
                let words = [a?.title, a?.sentence, a?.summary].compactMap { $0 }.joined(separator: " ")
                check(!words.contains("(“") && !words.contains("4242"), "… no matched word, no card digits (“\(words)”)")
                check(a?.risk.matched == "pay", "the matched word stays in the log only (\(a?.risk.matched ?? "-"))")
                check(k.point("agentpane.approval.sentence") != nil && k.point("agentpane.approval.summary") != nil, "… both lines on screen")
                k.shot("agentcopy-approval")
                k.press("agentpane.allow", "Allow once", fallback: { self.run.answerApproval(allow: true) }) { [self] how in
                    k.untilIdle { [self] in
                        check(run.state == .done && k.fake.targets.contains("/order"), "Allow once pays and finishes [\(how) click] (state \(run.state))")
                        done()
                    }
                }
            }
        }
    }

    // MARK: 4. Needs you

    func caseNeedsYou(_ done: @escaping () -> Void) {
        let ask = "Check my last Steepwell order"
        k.start("signin", [.tool("navigate", ["url": "\(k.base)/signin.html"]), .tool("wait_for_load", [:]), .tool("read_page", ["mode": "text"]),
                           .text("Please sign in on the page, then hand it back to me.")], task: ask)
        var toasts: [String] = []
        let watcher = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            if let t = self?.c.toast.shownText, !toasts.contains(t) { toasts.append(t) }
        }
        k.untilIdle(40) { [self] in
            wait({ self.run.need != nil }, 6) { [self] in
                after(0.8) { [self] in
                    watcher.invalidate()
                    let tab = AgentMainView.shared.entry(for: run)?.tabID
                    check(run.state == .done && run.need?.short == "Sign in", "a task that ends on a sign-in page needs you (state \(run.state), need \(run.need?.what ?? "none"))")
                    let summary = (model?.items ?? []).compactMap { if case .summary(_, let s, _) = $0 { return s }; return nil }.last ?? ""
                    check(summary.hasPrefix("Waiting for you"), "… its steps fold into “Waiting for you”, not “Done” (“\(summary)”)")
                    check(k.point("agentpane.need") != nil && k.point("agentpane.need.continue") != nil,
                          "… the pane's card “Needs you · \(run.need?.what ?? "?")” with Continue")
                    check(record?.reason == "Needs you · Sign in" && record?.needsYou == true, "… the task's record says “Needs you · Sign in” (\(record?.reason ?? "-"))")
                    check(line?.status == .needsYou && line?.subtitle == "Needs you · Sign in", "… and its row: ✋ + “Needs you · Sign in” (\(line?.subtitle ?? "-"))")
                    let shown = tab != nil && c.shownTabID == tab
                    check(shown, "the sign-in page is the tab the main view shows")
                    check(!toasts.contains { $0.contains("needs you") }, "… so no “needs you · Show” toast over it (toasts \(toasts))")
                    k.shot("agentcopy-needsyou")
                    k.fake.begin("signin2", [.tool("read_page", ["mode": "text"]), .text("Your last order is the Pour kettle.")], offset: 4)
                    // The person signs in on the page (the fixture: the signed-in page in the task's tab), then Continue.
                    if let w = run.runWindowID.flatMap({ AgentCenter.shared.windows[$0] }), let page = w.activeTab {
                        w.driver.evaluate(page, "location.href='/account.html';true") { _ in }
                    } else { check(false, "the task's page is there to sign in on") }
                    after(1.0) { [self] in
                    k.press("agentpane.need.continue", "Continue", fallback: { self.model?.continueAfterNeed() }) { [self] how in
                        k.untilIdle(40) { [self] in
                            after(0.6) { [self] in
                                check(run.state == .done && k.finalText == "Your last order is the Pour kettle.", "Continue goes on to the end [\(how) click] (“\(k.finalText)”)")
                                check(AgentMainView.shared.entry(for: run)?.tabID == tab, "… in the same tab (\(tab ?? "-") → \(AgentMainView.shared.entry(for: run)?.tabID ?? "-"))")
                                check(run.need == nil && k.point("agentpane.need") == nil && record?.needsYou == nil,
                                      "… and the card and the row's Needs you go (need \(run.need?.what ?? "none"), record \(record?.reason ?? "none"))")
                                done()
                            }
                        }
                    }
                    }
                }
            }
        }
    }

    // MARK: 5. Plan limit, a CLI that quits

    func casePlanLimit(_ done: @escaping () -> Void) {
        installFakes(loggedIn: true, turns: [[["say": "Looking."], ["fail": Self.limitText]]])
        AgentModelSettings.shared.update { $0.backend = .codex }
        AgentCLIDetector.shared.check(.codex, maxAge: 0)
        wait({ AgentCLIDetector.shared.status(.codex)?.isReady == true }, 15) { [self] in
            run.newConversation()
            let p = AgentPaneController.show(c)
            p.model.newTask()
            k.after(0.4) { [self] in
                typeAndReturn("Find a kettle") { [self] how in
                    wait({ if case .failed = self.run.state { return true }; return false }, 30) { [self] in
                        after(0.8) { [self] in
                            let prob = model?.problem
                            let m = prob?.message ?? ""
                            note("agentcopy \(k.engine): plan limit banner “\(m)” detail “\(prob?.detail ?? "")” [\(how)]")
                            check(m.hasPrefix("Your ChatGPT plan's limit is reached. It resets ") && m.contains("12"),
                                  "Codex's usage limit reads as one plain sentence with the reset time (“\(m)”) [\(how)]")
                            check(!m.contains("http") && !m.contains("Upgrade") && !m.contains("credits") && !(prob?.detail ?? "").contains("http"),
                                  "… no link, upgrade or credits text from the provider")
                            check(k.point("agentpane.error.retry") == nil, "… no Try again before it resets")
                            check(k.point("agentpane.error.settings") == nil, "… no Open Settings (the message's link has “settings” in it)")
                            let sw = k.frame("agentpane.error.switch"), banner = k.frame("agentpane.error")
                            check(sw != nil && banner != nil && banner!.insetBy(dx: -0.5, dy: -0.5).contains(sw!),
                                  "… “\(model?.problem?.switchTo?.name ?? "-") instead” whole, inside the banner (\(sw.map { "\(Int($0.width)) pt" } ?? "none"))")
                            check(line?.status == .failed && line?.subtitle?.hasPrefix("Plan limit until ") == true,
                                  "the task's row says why: “\(line?.subtitle ?? "-")”")
                            k.shot("agentcopy-planlimit")
                            done()
                        }
                    }
                }
            }
        }
    }

    func caseCrash(_ done: @escaping () -> Void) {
        installFakes(loggedIn: true, turns: [[["say": "One moment."], ["hold": 0.3], ["crash": 3]]])
        run.newConversation()
        let p = AgentPaneController.show(c)
        p.model.newTask()
        k.after(0.4) { [self] in
            typeAndReturn("Find a teapot") { [self] how in
                wait({ if case .failed = self.run.state { return true }; return false }, 30) { [self] in
                    after(0.8) { [self] in
                        let m = model?.problem?.message ?? ""
                        check(m == "Codex quit unexpectedly.", "a Codex that quits says so plainly (“\(m)”) [\(how)]")
                        check(k.point("agentpane.error.retry") != nil, "… with Try again")
                        check(line?.subtitle == "Codex quit unexpectedly", "… and the row says why (“\(line?.subtitle ?? "-")”)")
                        AgentModelSettings.shared.update { $0.backend = .apiKey }
                        done()
                    }
                }
            }
        }
    }

    // MARK: 7. First run

    func caseFirstRun(_ done: @escaping () -> Void) {
        run.newConversation()
        k.setKeys(anthropic: false)
        installFakes(loggedIn: false, turns: [[["say": "Found a kettle for you."]]])
        AgentModelSettings.shared.update { $0.backend = .codex }
        AgentPaneProvider.refresh()
        AgentCLIDetector.shared.check(.codex, maxAge: 0)
        AgentCLIDetector.shared.check(.claudeCode, maxAge: 0)
        let p = AgentPaneController.show(c)
        p.model.newTask()
        wait({ (self.model?.providers.prefix(2).allSatisfy { $0.status != "Checking…" && $0.fix != "Check" }) == true }, 15) { [self] in
            after(0.5) { [self] in
                let rows = model?.providers ?? []
                check(model?.mode == .connect, "nothing signed in: the pane shows Connect your AI (\(String(describing: model?.mode)))")
                check(rows.filter(\.primary).count == 1 && rows.first?.primary == true, "one primary button, on “Use your ChatGPT subscription” (\(rows.map { "\($0.name): \($0.primary)" }))")
                check(rows.prefix(2).allSatisfy { $0.status == "Signed out" }, "… status words, no version (\(rows.prefix(2).map(\.status)))")
                check(!rows.contains { $0.status.contains(where: \.isNumber) }, "… no digits in any status")
                check(rows.first?.title == "Use your ChatGPT subscription", "… it still leads with “Use your ChatGPT subscription”")
                k.shot("agentcopy-connect")
                let tabsBefore = Set(c.store.state.tabs.keys)
                typeAndReturn("Find a kettle under 80") { [self] how in
                    wait({ self.model?.setup != nil }, 5) { [self] in
                        after(0.5) { [self] in
                            check(model?.setup?.kind == .codex && model?.setup?.step == .signIn, "Return with nothing connected opens Codex's sign-in card [\(how)]")
                            check(k.point("agentpane.provider.cli-codex") == nil && k.point("agentpane.connect.others") != nil,
                                  "… the list folds away, “Other ways to connect” instead (one Sign in with ChatGPT)")
                            check(k.point("agentpane.setup.signin") != nil, "… the card's Sign in with ChatGPT")
                            k.shot("agentcopy-firstrun-setup")
                            k.press("agentpane.setup.signin", "Sign in with ChatGPT", fallback: { self.model?.signIn() }) { [self] how in
                                wait({ self.c.store.state.tabs.values.contains { !tabsBefore.contains($0.id) && $0.url.hasSuffix("/copy-codex-signin.html") } }, 8) { [self] in
                                    let tab = c.store.state.tabs.values.first { !tabsBefore.contains($0.id) && $0.url.hasSuffix("/copy-codex-signin.html") }
                                    check(tab != nil, "Sign in with ChatGPT opens Codex's sign-in page in a tab [\(how) click]")
                                    wait({ self.run.state == .done }, 40) { [self] in
                                        after(0.6) { [self] in
                                            check(run.state == .done && k.finalText == "Found a kettle for you.", "signed in: the typed task runs by itself (“\(k.finalText)”)")
                                            check(tab.map { c.store.tab($0.id) == nil } == true, "… and the sign-in tab is gone from Today")
                                            check(c.shownTabID != tab?.id, "… the main view shows another tab (\(c.shownTabID ?? "-"))")
                                            AgentModelSettings.shared.update { $0.backend = .apiKey }
                                            done()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func finish() {
        AgentCLIDetector.shared.setDirForTesting(nil)
        if root.path.contains("airc-copycli-") { try? FileManager.default.removeItem(at: root) }
        k.finish()
    }
}
#endif
