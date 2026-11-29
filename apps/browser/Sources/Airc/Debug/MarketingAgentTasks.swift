// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AircKit
import AppKit
import SwiftUI

/// agent-tasks-ask, agent-task-view, agent-task-approval (part "agents", each also "-dark"; asidepass): the Command
/// Bar's Ask mode with Recent tasks, a task working in its task view with the floating live page, and an approval in the
/// task view. Synthetic sites; the scripted fake model from AgentPanelCheck.swift on loopback with a made-up key.
extension SnapshotRunner {
    static let parksPage = """
    <title>Brightport Parks</title><body style="margin:0;font:15px -apple-system,sans-serif;color:#1d3b2a;background:#eef6ee">
    <div style="height:210px;background:linear-gradient(160deg,#3f8f5a,#9ccf7a 60%,#d9efb8);display:flex;align-items:flex-end;padding:22px">
    <h1 style="color:#fff;margin:0;font-size:34px;text-shadow:0 1px 8px #0004">Brightport Parks</h1></div>
    <div style="padding:22px 26px"><h2 style="margin:0 0 8px">Brightport Commons</h2><p>412 hectares of meadow, a lake and two playgrounds.</p>
    <h2 style="margin:18px 0 8px">Harbour Green</h2><p>Gardens on the old quay.</p></div></body>
    """
    static let audioPage = """
    <title>Sound Lab · Headphones</title><body style="margin:0;font:15px -apple-system,sans-serif;background:#f4f1ec;color:#222">
    <div style="padding:18px 26px;background:#1f1f24;color:#fff;font-weight:600">Sound Lab</div>
    <div style="display:flex;gap:16px;padding:22px 26px">
    <div style="flex:1;background:#fff;border-radius:14px;padding:16px"><div style="height:110px;border-radius:10px;background:linear-gradient(135deg,#c9b8a6,#7d6a58)"></div><b>Quiet One</b><p>€279 · 30 h</p></div>
    <div style="flex:1;background:#fff;border-radius:14px;padding:16px"><div style="height:110px;border-radius:10px;background:linear-gradient(135deg,#9fb3c8,#43566b)"></div><b>Hush Pro</b><p>€249 · 24 h</p></div>
    <div style="flex:1;background:#fff;border-radius:14px;padding:16px"><div style="height:110px;border-radius:10px;background:linear-gradient(135deg,#e5c7c7,#a05b5b)"></div><b>Calm 2</b><p>€199 · 40 h</p></div>
    </div></body>
    """

    /// shotfixes: a checkout with a made-up basket and total, so the approval card shows what Airc will press and the
    /// page's total. The Pay button sits at a fixed place: `payPoint` is where the scripted model clicks.
    static let checkoutPage = """
    <title>Checkout · Corner Shop</title><body style="font:16px -apple-system,sans-serif;margin:0;background:#fffaf2">
    <div style="padding:18px 26px;background:#f2994a;color:#fff;font-weight:700;font-size:20px">Corner Shop</div>
    <div style="position:absolute;left:26px;top:84px;width:380px"><h2 style="margin:0 0 12px">Your basket</h2>
    <div><b>Weekly groceries</b><div style="color:#6b6257">Sourdough loaf, oat milk × 2, apples × 6</div></div>
    <div style="display:flex;justify-content:space-between;margin-top:14px"><span>Delivery</span><span>Free</span></div>
    <div style="display:flex;justify-content:space-between;font-weight:700"><span>Total</span><span>€14.60</span></div></div>
    <button style="position:absolute;left:26px;top:300px;width:380px;height:48px;font-size:17px;border:0;border-radius:10px;background:#2f855a;color:#fff">Pay €14.60</button></body>
    """
    static let payPoint = [216, 324]

    func mkAgentTasksShots(_ d: MarketingDemo) {
        let fake = FakeModelServer()
        var server: LocalPageServer?
        var site = ""
        var model = ""
        var appearanceBefore: Appearance?
        var shopLoaded = false
        let orders = "<title>Corner Shop · Orders</title><body style=\"font:16px -apple-system,sans-serif;margin:0;background:#fffaf2\"><div style=\"padding:18px 26px;background:#f2994a;color:#fff;font-weight:700;font-size:20px\">Corner Shop</div><div style=\"padding:22px 26px\"><h2>Your orders</h2><p>Sourdough loaf × 1 · Oat milk × 2 · Apples × 6</p><button style=\"font-size:16px;padding:8px 16px;border-radius:8px;border:0;background:#2f855a;color:#fff\">Reorder</button></div></body>"
        step { [self] done in
            let s = LocalPageServer(responses: [:])
            s?.requestHandler = { r in
                if r.method == "POST", r.path == "/v1/messages" { return fake.answer(r) }
                switch r.path {
                case "/parks.html": return LocalPageServer.Page(body: Self.parksPage)
                case "/audio.html": return LocalPageServer.Page(body: Self.audioPage)
                case "/orders.html": return LocalPageServer.Page(body: orders)
                case "/checkout.html": return LocalPageServer.Page(body: Self.checkoutPage)
                default: return nil
                }
            }
            server = s
            s?.start { [self] port in
                guard let port else { note("marketing: MISSING agent-tasks: no fixture server"); return done() }
                let loop = "http://127.0.0.1:\(port)"
                site = loop
                model = loop
                if d.serverUp {
                    MarketingServer.extraPages["/agents/parks.html"] = Self.parksPage
                    MarketingServer.extraPages["/agents/audio.html"] = Self.audioPage
                    MarketingServer.extraPages["/agents/orders.html"] = orders
                    MarketingServer.extraPages["/agents/checkout.html"] = Self.checkoutPage
                    site = "http://cornershop.aircbrowser.com/agents"
                }
                AgentCenter.shared.app = app
                AgentUI.forcedForTesting = true
                let none = FileManager.default.temporaryDirectory.appendingPathComponent("airc-shotcli2-\(getpid())", isDirectory: true)
                try? FileManager.default.createDirectory(at: none, withIntermediateDirectories: true)
                AgentCLIDetector.shared.setDirForTesting(none.path)
                AgentModelSettings.shared.update { $0.backend = .apiKey; $0.provider = .anthropic; $0.anthropicModel = "claude-opus-5-5" }
                AgentWatchView.ignoresOcclusion = true
                AgentModelSettings.shared.setTestKey("airc-marketing-made-up-key", provider: .anthropic, base: loop)
                UserDefaults.standard.set(true, forKey: SidebarAgentsView.expandedKey)
                c.sidebar.agents.model.expanded = true
                // agentrecall: made-up history for the task view's "Searched your history" step.
                let profile = c.store.profile(ofSpace: c.currentSpaceID).id
                app?.history?.recordVisit(profileID: profile, url: "\(site)/orders.html", title: "Corner Shop · Orders")
                app?.history?.recordVisit(profileID: profile, url: "\(site)/weekly.html", title: "Corner Shop · Weekly groceries")
                // aidemo4: a made-up sidebar (no real brands) when the shop's icons are there (AIRC_AIDEMO_SHOP).
                if d.serverUp, SteepwellShop.load(only: "/assets/fav/") { stageMadeUpSidebar(space: c.currentSpaceID, todayTabs: false); shopLoaded = true }
                done()
            }
        }
        // Two finished tasks first (one seen, one not), so the cards and the sidebar have a history.
        // agentmainfix: the turns are made when the task runs (`site` is set by the first step; made earlier, the
        // navigate went to "/parks.html", was refused, and the tasks left blank pages and no pictures).
        func task(_ name: String, _ prompt: String, _ turns: @escaping () -> [FakeModelServer.Turn], seen: Bool) {
            step { [self] done in
                AgentRunCenter.shared.newConversation()
                fake.begin(name, turns())
                CommandBarView.startAgentTask(prompt, attached: [], in: c)
                waitUntil({ !AgentRunCenter.shared.state.isActive && AgentRunCenter.shared.steps.contains { $0.kind == .final } }, timeout: 30) {
                    if !seen, let id = AgentTaskRecorder.shared.currentID { AgentTaskRecorder.shared.markUnreadForTesting(id) }
                    done()
                }
            }
            wait(0.6)
        }
        task("t1", "Find the largest park in Brightport", { [.tool("navigate", ["url": "\(site)/parks.html"]), .tool("read_page", ["mode": "text"]),
            .toolThenHold("wait", ["duration": 1], hold: 0.2),
            .text("The largest park in Brightport is **Brightport Commons**: 412 hectares of meadow, with a lake and two playgrounds.")] }, seen: true)
        task("t2", "Compare noise-cancelling headphones under €300", { [.tool("navigate", ["url": "\(site)/audio.html"]), .tool("read_page", ["mode": "text"]),
            .tool("find_element", ["text": "battery"]),
            // aidemo4: the page paints before the run ends, so its card keeps a picture of it (not its bare background).
            .toolThenHold("wait", ["duration": 1], hold: 0.2),
            .text("**Calm 2** (€199) lasts longest at 40 hours; **Quiet One** (€279) has the best noise cancelling; Hush Pro sits between them.")] }, seen: false)
        // This pass's own tasks (the working one, the approval), deleted at the end, so the dark pass's Recent tasks show
        // the two finished answers again rather than the light pass's stopped tasks.
        var passTasks: [String] = []
        // shotask2: the Today tabs this pass's tasks open (orders, checkout) are closed at its end too, so the dark
        // shot's Today lists the same rows as the light one (no second "Corner Shop · Orders", no "Checkout").
        var tabsBefore: Set<String> = []
        for dark in [false, true] {
            let sfx = dark ? "-dark" : ""
            run { [self] in
                tabsBefore = Set(c.store.todayTabs(ofSpace: c.currentSpaceID).map(\.id))
                if dark { appearanceBefore = c.store.space(c.currentSpaceID)?.theme.appearance }
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                if dark { try? c.store.updateSpace(c.currentSpaceID) { $0.theme.appearance = .dark } }
                c.reloadAll(animated: false)
            }
            wait(0.8)
            // A task working now, in its task view: steps, the live page beside them, the composer.
            step { [self] done in
                AgentRunCenter.shared.stop()
                AgentRunCenter.shared.newConversation()
                fake.begin("t3\(sfx)", [.tool("search_history", ["query": "Corner Shop orders", "days": 14]),
                                         .tool("navigate", ["url": "\(site)/orders.html"]), .tool("read_page", ["mode": "text"]),
                                         .tool("find_element", ["text": "Reorder"]), .toolThenHold("wait", ["duration": 25], hold: 0)])
                CommandBarView.startAgentTask("Reorder last week's groceries from Corner Shop", attached: [], in: c)
                waitUntil({ AgentRunCenter.shared.steps.filter { $0.kind == .action }.count >= 5 }, timeout: 25) {
                    if let id = AgentTaskRecorder.shared.currentID { passTasks.append(id) }
                    done()
                }
            }
            // agentflow: a task whose page is a tab opens in that tab with the pane; these shots are of the task view.
            run { [self] in
                if let id = passTasks.last { _ = AgentTasksPage.openTask(id, in: c, view: true) }
                AgentPaneController.pane(of: c)?.close()
                c.toast.isHidden = true
            }
            wait(2.2)
            mkWindowShot("agent-task-view" + sfx, dark: dark)
            // Ask mode over it: the chips and Recent tasks (the working one live).
            step { [self] done in
                c.openCommandBar(mode: .newTab)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                    c.commandBar?.type("Book a quiet table for two near the park")
                    c.commandBar?.setAskMode(true)
                    done()
                }
            }
            wait(1.2)
            mkWindowShot("agent-tasks-ask" + sfx, dark: dark)
            run { [self] in c.closeCommandBar() }
            // An approval in the task view.
            step { [self] done in
                AgentRunCenter.shared.stop()
                AgentRunCenter.shared.newConversation()
                fake.begin("t4\(sfx)", [.tool("navigate", ["url": "\(site)/checkout.html"]), .tool("find_element", ["text": "Pay"]),
                                         .tool("left_click", ["coordinate": Self.payPoint]), .text("Ordered.")])
                CommandBarView.startAgentTask("Check out my Corner Shop cart", attached: [], in: c)
                waitUntil({ AgentRunCenter.shared.approval != nil }, timeout: 25) {
                    if let id = AgentTaskRecorder.shared.currentID { passTasks.append(id) }
                    done()
                }
            }
            run { [self] in
                if let id = passTasks.last { _ = AgentTasksPage.openTask(id, in: c, view: true) }
                AgentPaneController.pane(of: c)?.close()
                c.toast.isHidden = true
            }
            wait(1.2)
            mkWindowShot("agent-task-approval" + sfx, dark: dark)
            run { [self] in
                AgentRunCenter.shared.answerApproval(allow: false)
                AgentRunCenter.shared.newConversation()
            }
            wait(0.4)
            // agentreplay: a finished task's Step through, on the step that opened the headphones page (light pass only:
            // the dark pass's run of it found no finished task within 30 s in three takes, not diagnosed).
            if !dark {
            step { [self] done in
                AgentRunCenter.shared.newConversation()
                fake.begin("t5\(sfx)", [.tool("navigate", ["url": "\(site)/parks.html"]), .toolThenHold("read_page", ["mode": "text"], hold: 0.6),
                                         .toolThenHold("navigate", ["url": "\(site)/audio.html"], hold: 0.2), .toolThenHold("wait", ["duration": 1], hold: 0.6),
                                         .toolThenHold("scroll", ["coordinate": [400, 300], "scroll_direction": "down", "scroll_amount": 2], hold: 0.2),
                                         .toolThenHold("read_page", ["mode": "text"], hold: 0.8),
                                         .text("**Calm 2** (€199) lasts longest at 40 hours.")])
                CommandBarView.startAgentTask("Which headphones last longest?", attached: [], in: c)
                // Its own record, finished (AgentRunCenter.shared can still be the pass's earlier task right after the start).
                let mine = { AgentTaskRecorder.shared.tasks.first { $0.title.hasPrefix("Which headphones") && $0.status == .done } }
                waitUntil({ mine() != nil }, timeout: 30) { [self] in
                    guard let id = mine()?.id else { note("marketing: MISSING agent-task-replay: no task"); return done() }
                    passTasks.append(id)
                    AgentTasksPage.openTask(id, in: c, view: true)
                    AgentPaneController.pane(of: c)?.close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                        guard let m = AgentTasksPage.existing(c.shownTabID)?.task else { note("marketing: MISSING agent-task-replay: no task view"); return done() }
                        let frames = m.replayFrames
                        m.openReplay(at: frames.indices.contains(2) ? frames[2].key : nil)
                        done()
                    }
                }
            }
            wait(1.6)
            mkWindowShot("agent-task-replay", dark: false)
            run { AgentTasksPage.existing(self.c.shownTabID)?.task.closeReplay() }
            wait(0.4)
            }
            run { for id in passTasks { AgentTaskRecorder.shared.delete(id) }; passTasks = [] }
            wait(0.4)
            run { [self] in
                for t in c.store.todayTabs(ofSpace: c.currentSpaceID) where !tabsBefore.contains(t.id) { c.closeTab(t.id) }
            }
            wait(0.4)
        }
        run { [self] in
            NSApp.appearance = nil
            if let a = appearanceBefore { try? c.store.updateSpace(c.currentSpaceID) { $0.theme.appearance = a } }
            c.reloadAll(animated: false)
            AgentUI.forcedForTesting = nil
            AgentCLIDetector.shared.setDirForTesting(nil)
            AgentWatchView.ignoresOcclusion = false
            AgentModelSettings.shared.setTestKey(nil, provider: .anthropic, base: nil)
            for p in ["parks", "audio", "orders", "checkout"] { MarketingServer.extraPages["/agents/\(p).html"] = nil }
            if shopLoaded { SteepwellShop.unload() }
            server?.stop()
        }
        wait(0.4)
    }
}
#endif
