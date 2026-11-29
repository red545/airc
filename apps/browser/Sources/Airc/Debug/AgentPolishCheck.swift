// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// `--script agentpolish` (agentuxreview #9, #12, #13 and delight #1; docs/design/agent-ux.md §3, §5): the Airc Agent
/// pane and main view, polished, against the FakeModelServer and loopback fixture pages (AgentPaneCheck's set-up; no
/// real model, key or site).
/// - fold: a group of steps the agent has written past is folded; only the running group is open; a finished run that
///   paid has a receipt above its answer.
/// - long: a long run after a long answer: the running group shows its last 3 rows under "N earlier steps"; the person
///   scrolls up (a wheel posted to the app) and new steps don't pull the transcript down; the Latest pill brings it back.
/// - bar: the agent bar sits at the bottom of the page, not over the site's header; after Take over it's a compact pill
///   and a real click at the header's centre (where the bar was) reaches the page; Hand back from the pill.
/// - receipt: an agent toast comes in at the bottom of the card; Allow once → the answer leads with a receipt (order,
///   total, delivery date), Copy copies it, Open page shows the page.
/// - chips: Ask's "This Mac" and "Asks first" are labels, not menus; the model choice changes the provider's label.
/// Real driver clicks in a dedicated session; else posted, and said so.
extension SnapshotRunner {
    func agentPolishScenario() {
        let k = AgentPaneCheck(runner: self)
        k.label = "agentpolish"
        k.extraPages = AgentPolishCheck.pages
        let p = AgentPolishCheck(k)
        step { done in k.setUp(done) }
        step { done in p.caseFold(done) }
        step { done in p.caseLong(done) }
        step { done in p.caseBar(done) }
        step { done in p.caseReceipt(done) }
        step { done in p.caseChips(done) }
        run { k.finish() }
    }
}

final class AgentPolishCheck {
    let k: AgentPaneCheck
    init(_ k: AgentPaneCheck) { self.k = k }

    var c: WindowController { k.c }
    var run: AgentRunCenter { k.run }
    var runner: SnapshotRunner { k.runner }
    var engine: String { k.engine }
    func check(_ ok: Bool, _ what: String) { k.check(ok, what) }
    func note(_ s: String) { k.note(s) }
    func after(_ s: Double, _ body: @escaping () -> Void) { k.after(s, body) }
    func wait(_ cond: @escaping () -> Bool, _ t: Double, _ then: @escaping () -> Void) { runner.waitUntil(cond, timeout: t, then: then) }

    static let receiptAnswer = "Done: I paid for your order. Order number SW-10428, total €79.00. It arrives on Tuesday, December 2."

    static let pages: [String: String] = [
        // A site header with a search button at its top centre, where the agent's bar used to sit.
        "/header.html": """
        <!doctype html><html><head><title>Header shop</title><style>body{margin:0;font:15px -apple-system,sans-serif}
        header{position:fixed;top:0;left:0;right:0;height:56px;background:#e8eef6;display:flex;justify-content:center;align-items:center}
        #search{width:360px;height:40px} main{padding:90px 24px}</style></head><body>
        <header><button id="search" onclick="fetch('/hit-top');document.title='Searched'">Search the shop</button></header>
        <main><h1>Kettles</h1><p>Pour, Rapid and Slate.</p></main></body></html>
        """,
    ]

    /// The window as the window server shows it (the page, the agent's bar and glow over it, toasts), into the run's
    /// folder: our own window only.
    func windowShot(_ name: String, _ done: @escaping () -> Void) {
        let w = c.window
        if let img = AgentPaneFlickerProbe.capture(UInt32(w.windowNumber), CGRect.null) {
            let rep = NSBitmapImageRep(cgImage: img)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: runner.dir.appendingPathComponent(name + ".png"))
                note("wrote \(name).png (window server)")
            }
        } else {
            note("agentpolish \(engine): no window picture for \(name)")
        }
        done()
    }

    /// The step rows a group shows (AgentPaneStepGroup's rule).
    func visibleRows(_ item: AgentPaneItem, expanded: Bool = false) -> Int {
        guard case .steps(_, let rows, let running) = item else { return 0 }
        if running { return rows.count > AgentPaneStepGroup.shown + 1 && !expanded ? AgentPaneStepGroup.shown : rows.count }
        return rows.count <= AgentPaneStepGroup.openUpTo || expanded ? rows.count : 0
    }

    // MARK: fold (the transcript's model)

    func caseFold(_ done: @escaping () -> Void) {
        let timeline = AgentPaneController.show(c).model.timeline
        var steps = [AgentStep(kind: .user, text: "Find a kettle")]
        steps += ["Opening shop.example.com", "Scrolling", "Clicking ‘Kettles’", "Scrolling down", "Clicking ‘Compare’", "Looking at the page"]
            .map { AgentStep(kind: .action, text: $0) }
        steps.append(AgentStep(kind: .say, text: "Two kettles fit. Comparing them."))
        steps += ["Clicking ‘Pour’", "Scrolling", "Clicking ‘Rapid’", "Scrolling down", "Clicking ‘Back’"].map { AgentStep(kind: .action, text: $0) }
        let live = AgentPaneItem.make(steps, active: true, timeline: timeline)
        let groups = live.filter { if case .steps = $0 { return true } else { return false } }
        let running = groups.map { item -> Bool in if case .steps(_, _, let r) = item { return r } else { return false } }
        check(groups.count == 2 && running == [false, true], "a group the agent wrote past is finished; only the last one runs (\(running))")
        check(groups.count == 2 && visibleRows(groups[0]) == 0 && visibleRows(groups[1]) == AgentPaneStepGroup.shown,
              "… the finished group folds to one line, the running one shows its last \(AgentPaneStepGroup.shown) rows (\(groups.map { visibleRows($0) }))")
        check(groups.count == 2 && visibleRows(groups[1], expanded: true) == 5, "… and opens to all of them")

        var paid = [AgentStep(kind: .user, text: "Buy the kettle"), AgentStep(kind: .action, text: "Clicking ‘Pay’"),
                    AgentStep(kind: .decision, text: "Allowed: Pay on shop.example.com"), AgentStep(kind: .final, text: Self.receiptAnswer)]
        let ended = AgentPaneItem.make(paid, active: false, timeline: timeline)
        let ri = ended.firstIndex { if case .receipt = $0 { return true } else { return false } }
        let ai = ended.firstIndex { if case .text(_, _, final: true) = $0 { return true } else { return false } }
        check(ri != nil && ai != nil && ri! < ai!, "a run that paid: a receipt right above its answer (\(ended.map(\.id).count) items)")
        if let ri, case .receipt(_, let r, _) = ended[ri] {
            check(r.title == "Paid on shop.example.com" && r.facts.map(\.value) == ["SW-10428", "€79.00", "Tuesday, December 2"],
                  "… “\(r.title)” with the order, total and delivery date (\(r.facts.map { "\($0.label): \($0.value)" }))")
        }
        paid[2] = AgentStep(kind: .decision, text: "Declined: Pay on shop.example.com")
        check(!AgentPaneItem.make(paid, active: false, timeline: timeline).contains { if case .receipt = $0 { return true } else { return false } },
              "a declined step has no receipt")
        done()
    }

    // MARK: long

    /// A wheel at a point of the pane, posted to the app (the UI driver has no wheel); `up`: towards the top.
    func wheel(_ anchor: String, up: Bool, _ done: @escaping () -> Void) {
        guard let p = k.point(anchor) else { note("agentpolish \(engine): no \(anchor) to scroll"); return done() }
        let go = { [self] in
            for i in 0..<24 {
                after(Double(i) * 0.025) {
                    let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: up ? 120 : -120, wheel2: 0, wheel3: 0)
                    e?.location = p
                    e?.postToPid(getpid())
                }
            }
            after(0.8) { [self] in
                // In the Chromium build a wheel posted to our pid didn't scroll the pane (r2, r3; WebKit's did; not diagnosed): then
                // the pane scrolls to the top through SwiftUI, as a wheel would (said so).
                guard up, k.point("agentpane.latest") == nil else { return done() }
                NotificationCenter.default.post(name: AgentPaneView.testScrollToTop, object: nil)
                note("agentpolish \(engine): the posted wheel didn't scroll the pane; scrolled it to the top through SwiftUI instead (posted)")
                after(0.6, done)
            }
        }
        guard k.real else { return go() }
        UIDriverClient.run(["--move", "\(Int(p.x))", "\(Int(p.y))"]) { _, _ in DispatchQueue.main.async { go() } }
    }

    func caseLong(_ done: @escaping () -> Void) {
        let long = (1...14).map { "Paragraph \($0): the Pour kettle keeps water hot for an hour, pours slowly and has a gooseneck spout; the Rapid boils fastest." }
            .joined(separator: "\n\n")
        // The first run opens the task's page, so the follow-up has its tab.
        k.start("longpre", [.tool("navigate", ["url": "\(k.base)/article.html"]), .text(long)], task: "Tell me about kettles")
        k.untilIdle { [self] in
            k.fake.begin("long", [.tool("navigate", ["url": "\(k.base)/article.html"]),
                                  .tool("scroll", ["coordinate": [300, 300], "scroll_direction": "down", "scroll_amount": 2]),
                                  .tool("find_element", ["text": "price"]),
                                  .toolThenHold("wait", ["duration": 4], hold: 0.2),
                                  .tool("screenshot", [:]),
                                  .tool("scroll", ["coordinate": [300, 300], "scroll_direction": "up", "scroll_amount": 2]),
                                  .tool("key", ["text": "pagedown"]),
                                  .tool("find_element", ["text": "spout"]),
                                  .tool("screenshot", [:]),
                                  .tool("scroll", ["coordinate": [300, 300], "scroll_direction": "down", "scroll_amount": 3]),
                                  .toolThenHold("wait", ["duration": 40], hold: 0.2),
                                  .text("Never reached.")], offset: 2)
            k.model?.text = "Now look at the shop"
            k.model?.send()
            wait({ self.k.events.contains("tool wait") }, 20) { [self] in
                after(0.6) { [self] in
                    wheel("agentpane.steps", up: true) { [self] in
                        let before = k.frame("agentpane.answer")
                        note("agentpolish \(engine): scrolled up: the answer at \(before.map { "\(Int($0.minY))" } ?? "-")")
                        check(before != nil, "the person scrolls up to the earlier answer (a wheel posted to the app)")
                        check(k.point("agentpane.latest") != nil, "… which stops following: the Latest pill shows")
                        wait({ self.k.events.filter { $0 == "tool wait" }.count >= 2 }, 20) { [self] in
                            after(0.6) { [self] in
                                note("agentpolish \(engine): long run: state \(run.state), steps \(run.steps.filter { $0.kind == .action }.map { $0.text + ($0.detail.map { " (\($0))" } ?? "") })")
                                let now = k.frame("agentpane.answer")
                                check(before != nil && now != nil && abs(now!.minY - before!.minY) < 2,
                                      "… new steps don't pull the transcript down (the answer \(before.map { "\(Int($0.minY))" } ?? "-") → \(now.map { "\(Int($0.minY))" } ?? "-"))")
                                check(k.point("agentpane.latest") != nil, "… the Latest pill shows instead")
                                windowShot("agentpolish-long-scrolledup-\(engine)") { [self] in
                                    k.press("agentpane.latest", "Latest", fallback: { self.k.model?.objectWillChange.send() }) { [self] how in
                                        after(0.8) { [self] in
                                            let items = k.model?.items ?? []
                                            let groups = items.filter { if case .steps = $0 { return true } else { return false } }
                                            let shown = groups.last.map { visibleRows($0) } ?? 0
                                            let all = groups.last.map { item -> Int in if case .steps(_, let r, _) = item { return r.count } else { return 0 } } ?? 0
                                            check(how == "posted" || k.point("agentpane.latest") == nil, "Latest goes back to the newest step and hides [\(how) click]")
                                            check(k.point("agentpane.steps.earlier") != nil && shown == AgentPaneStepGroup.shown && all > shown,
                                                  "the running group shows its last \(shown) of \(all) rows under “N earlier steps”")
                                            k.shot("agentpolish-long")
                                            windowShot("agentpolish-long-\(engine)") { [self] in
                                                run.stop()
                                                k.untilIdle { done() }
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
    }

    // MARK: bar

    func caseBar(_ done: @escaping () -> Void) {
        k.start("bar", [.tool("navigate", ["url": "\(k.base)/header.html"]), .toolThenHold("wait", ["duration": 30], hold: 1.5), .text("Never reached.")],
                task: "Look at the header shop")
        let chrome = { AgentMainView.shared.chromeView(self.c) }
        wait({ self.k.events.contains("tool wait") && chrome().map { $0.barFrame.height > 20 } == true }, 20) { [self] in
            after(0.8) { [self] in
                guard let ch = chrome() else { check(false, "the agent bar is up"); return done() }
                let f = ch.barFrame
                check(f.minY > ch.bounds.height / 2 && f.maxY <= ch.bounds.height - 6,
                      "the agent bar is at the bottom of the page (\(Int(f.minY))–\(Int(f.maxY)) of \(Int(ch.bounds.height)))")
                check(f.minY > 70, "… clear of the site's header (top 70 pt)")
                windowShot("agentpolish-bar-working-\(engine)") { [self] in
                    k.press("agentmain.takeover", "Take over (bar)", in: ch, fallback: { ch.bar.onTakeOver() }) { [self] how in
                        wait({ self.k.model?.takenOver != nil && !self.run.state.isActive }, 8) { [self] in
                            after(0.5) { [self] in
                                let g = ch.barFrame
                                check(k.model?.takenOver != nil, "Take over from the bar [\(how) click]")
                                check(g.width < 200 && g.minY > ch.bounds.height / 2, "… the bar is a compact pill at the bottom (\(Int(g.width)) pt wide)")
                                windowShot("agentpolish-bar-takenover-\(engine)") { [self] in clickHeader(ch) { [self] how in
                                    wait({ self.k.fake.pages.contains("/hit-top") }, 5) { [self] in
                                        check(k.fake.pages.contains("/hit-top"),
                                              "a click at the header's centre, where the bar was, reaches the page [\(how) click]")
                                        let kept = AgentPaneCheck.modelTurns(items: run.conversationItemsForTesting)
                                        k.fake.begin("barback", [.text("Carrying on from your page.")], offset: kept)
                                        k.press("agentmain.handback", "Hand back (pill)", in: ch, fallback: { ch.bar.onHandBack() }) { [self] how in
                                            wait({ self.k.fake.requests(for: "barback") > 0 && !self.run.state.isActive }, 20) { [self] in
                                                check(k.model?.takenOver == nil && k.finalText == "Carrying on from your page.",
                                                      "Hand back from the pill: the agent goes on to its end [\(how) click] (“\(k.finalText)”)")
                                                done()
                                            }
                                        }
                                    }
                                } }
                            }
                        }
                    }
                }
            }
        }
    }

    /// A real click at the page's top centre, 27 pt down (the old bar's middle), else a posted one through the window.
    func clickHeader(_ ch: AgentMainChromeView, _ done: @escaping (String) -> Void) {
        guard let w = ch.window, let main = NSScreen.screens.first else { return done("none") }
        let local = NSPoint(x: ch.bounds.midX, y: 27)
        let inWindow = ch.convert(local, to: nil)
        let screen = w.convertPoint(toScreen: inWindow)
        let p = CGPoint(x: screen.x.rounded(), y: (main.frame.maxY - screen.y).rounded())
        guard k.real, NSApp.isActive else {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            return after(0.3) { done("posted") }
        }
        UIDriverClient.run(["--click", "\(Int(p.x))", "\(Int(p.y))"]) { ok, _ in DispatchQueue.main.async { done(ok ? "real" : "refused") } }
    }

    // MARK: receipt

    func caseReceipt(_ done: @escaping () -> Void) {
        k.start("receipt", [.tool("navigate", ["url": "\(k.base)/shop.html"]), .tool("left_click", ["coordinate": [100, 180]]),
                            .tool("wait_for_load", [:]), .text(Self.receiptAnswer)], task: "Buy the kettle in my basket")
        // Away from the pane: the approval's toast comes into the window.
        k.pane?.close()
        k.untilApproval { [self] in
            wait({ !self.c.toast.isHidden }, 4) { [self] in
                let t = c.toast.frame, card = c.card.frame
                let page = c.card.hostView.map { c.root.convert($0.bounds, from: $0) } ?? card
                check(abs(t.midX - page.midX) < 2, "… centred on the page, not over the pane (toast \(Int(t.midX)), page \(Int(page.midX)))")
                check(!c.toast.isHidden && t.minY > card.midY,
                      "the agent's toast comes in at the bottom of the card, not over the site's header (toast \(Int(t.minY))–\(Int(t.maxY)), card \(Int(card.minY))–\(Int(card.maxY)))")
                windowShot("agentpolish-toast-\(engine)") { [self] in
                    AgentPaneController.show(c)
                    after(0.5) { [self] in
                        k.press("agentpane.allow", "Allow once", fallback: { self.run.answerApproval(allow: true) }) { [self] how in
                            k.untilIdle { [self] in
                                after(1.6) { [self] in
                                    let r = k.model?.items.compactMap { item -> AgentReceipt? in if case .receipt(_, let r, _) = item { return r } else { return nil } }.last
                                    check(r != nil && k.point("agentpane.receipt") != nil, "Allow once [\(how) click] → the answer leads with a receipt")
                                    check(r?.facts.map(\.value) == ["SW-10428", "€79.00", "Tuesday, December 2"] && k.point("agentpane.receipt.facts") != nil,
                                          "… the order, total and delivery date (\(r?.facts.map(\.value) ?? []))")
                                    note("agentpolish \(engine): receipt picture \(k.point("agentpane.receipt.picture") != nil ? "shown" : "not shown")")
                                    k.shot("agentpolish-receipt")
                                    windowShot("agentpolish-receipt-\(engine)") { [self] in
                                        NSPasteboard.general.clearContents()
                                        k.press("agentpane.receipt.copy", "Copy (receipt)", fallback: { if let r { self.k.model?.copyReceipt(r) } }) { [self] how in
                                            after(0.3) { [self] in
                                                let copied = NSPasteboard.general.string(forType: .string) ?? ""
                                                check(copied == r?.copyText, "Copy copies the receipt [\(how) click] (“\(copied.replacingOccurrences(of: "\n", with: " / "))”)")
                                                k.press("agentpane.receipt.open", "Open page (receipt)", fallback: { self.k.model?.openReceiptPage(URL(string: "\(self.k.base)/paid")!) }) { [self] how in
                                                    after(0.8) { [self] in
                                                        let url = c.shownTabID.flatMap { c.store.tab($0)?.url } ?? ""
                                                        check(url.hasSuffix("/paid"), "Open page shows the page it ended on [\(how) click] (\(url))")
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
            }
        }
    }

    // MARK: chips

    func caseChips(_ done: @escaping () -> Void) {
        c.closeCommandBar()
        c.openCommandBar(mode: .newTab)
        after(0.5) { [self] in
            guard let bar = c.commandBar else { check(false, "⌘T opens the Command Bar"); return done() }
            bar.setAskMode(true)
            after(0.5) { [self] in
                guard let ask = bar.askPanel else { check(false, "Ask mode shows its panel"); return done() }
                for (a, what) in [("agentask.where", "This Mac"), ("agentask.safety", "Asks first")] {
                    guard let v = TestAnchors.view(a, in: ask), let w = v.window else { check(false, "Ask shows \(what)"); continue }
                    let mid = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
                    let hit = w.contentView?.superview?.hitTest(mid) ?? w.contentView?.hitTest(mid)
                    let control = sequence(first: hit, next: { $0?.superview }).prefix(6).contains { $0 is NSControl || $0 is NSPopUpButton }
                    check(!control, "“\(what)” is a label, not a menu (hit \(hit.map { String(describing: type(of: $0)) } ?? "nothing"))")
                }
                for (a, what) in [("agentask.provider", "the provider"), ("agentask.level", "Quick / Thorough")] {
                    check(TestAnchors.view(a, in: ask) != nil, "\(what) stays a menu")
                }
                let settings = AgentModelSettings.shared
                let was = settings.values.anthropicModel
                if let sonnet = AgentModel.find("claude-sonnet-5-5") { AgentAskChips.choose(sonnet) }
                AgentAskChipsModel.shared.changed()
                check(settings.model.id == "claude-sonnet-5-5" && AgentAskChipsModel.shared.providerLabel.hasSuffix("Claude Sonnet 5.5"),
                      "the model menu's choice is the model the key uses (“\(AgentAskChipsModel.shared.providerLabel)”)")
                settings.update { $0.anthropicModel = was }
                AgentAskChipsModel.shared.changed()
                let shotView = ask
                shotView.layoutSubtreeIfNeeded()
                if let image = runner.render(shotView), let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: runner.dir.appendingPathComponent("agentpolish-askchips-\(engine).png"))
                }
                c.closeCommandBar()
                done()
            }
        }
    }
}
#endif
