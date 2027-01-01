// Copyright 2027 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit
import UserNotifications

/// Both real tool paths, one loopback fixture. Driver clicks have no posted fallback.
extension SnapshotRunner {
    func agentTakeoverScenario() {
        let t = AgentTakeoverCheck(self)
        step { t.k.setUp($0) }
        step { t.pane($0) }
        step { t.parked($0) }
        step { t.watch($0) }
        step { t.needsYou($0) }
        step { t.otherWindow($0) }
        run {
            t.client?.stop()
            AgentCenter.shared.approvals.automatic = nil
            t.k.finish()
        }
    }
}

private final class AgentTakeoverCheck {
    let k: AgentPaneCheck
    var c: WindowController { k.c }
    let center = AgentCenter.shared
    var client: SpikeMCPClient?
    var sibling = 0

    init(_ runner: SnapshotRunner) {
        k = AgentPaneCheck(runner: runner)
        k.label = "agenttakeover"
        for path in ["/pane", "/watch", "/other"] { k.extraPages[path] = Self.shop }
        k.extraPages["/login"] = "<title>Sign in</title><form>Email <input> Password <input type=password></form>"
    }

    static let shop = """
    <!doctype html><meta charset="utf-8"><title>Herb garden · Your basket</title>
    <style>
    body{height:2400px;background:#f6f5ea;color:#214836;font:16px system-ui}
    main{position:fixed;left:36px;top:30px;width:365px}
    small{letter-spacing:3px}h1{font:36px Georgia;margin:14px 0}
    button,input{box-sizing:border-box;font:inherit;border:0;border-radius:10px;padding:12px}
    button{background:#215e46;color:white;cursor:pointer} button:hover{background:#317354}
    input{border:1px solid #aac1ac;width:100%}section{display:flex;gap:12px}
    section button{width:168px;background:white;color:#215e46;border:1px solid #aac1ac}
    section{position:absolute;top:88px} #basket{position:absolute;top:150px;width:337px;margin:0;
        background:#e5efdf;padding:14px;border-radius:12px}
    label{position:absolute;top:213px;left:0} input{position:absolute;top:246px;left:0}
    #review{position:absolute;top:320px;left:0}
    </style>
    <main><small>GREENHOUSE / NURSERY</small><h1>Your basket</h1>
    <section><button onclick="add('Basil')">+ Basil</button><button onclick="add('Mint')">+ Mint</button></section>
    <p id=basket>No plants yet</p><label for=draft>Delivery note</label><input id=draft autocomplete=off>
    <button id=review onclick="reviewOrder()">Review basket</button><output id=phase style="position:absolute;top:386px;left:0"></output></main>
    <script>
    const instance=crypto.randomUUID(), plants=[];
    document.cookie='garden=member; path=/';
    function add(item){plants.push(item);basket.textContent=plants.join('  ·  ')}
    function reviewOrder(){
      history.pushState({step:2},'', '#review');
      scrollTo(0,360);phase.textContent='Step 2 of 2 · Reviewing '+plants.length+' plants';
    }
    let human=false;addEventListener('keydown',e=>{if(e.isTrusted && e.key.toLowerCase()==='z')human=true});
    function proof(){return JSON.stringify([instance,performance.timeOrigin,performance.getEntriesByType('navigation').length,
        plants.join(','),draft.value,history.state?.step,scrollY,document.cookie.includes('garden=member')])}
    </script>
    """

    typealias Tool = (String, [String: Any])
    let actions: [Tool] = [
        ("left_click", ["coordinate": [110, 142]]),
        ("left_click", ["coordinate": [280, 142]]),
        ("left_click", ["coordinate": [115, 302]]),
        ("type", ["text": "front porch"]),
        ("left_click", ["coordinate": [105, 373]])
    ]

    func check(_ ok: Bool, _ what: String) { k.check(ok, what) }

    func shot(_ name: String) {
        // Watch uses a hosted layer. Read only the test app's own window.
        guard AgentMainFrameSampler.available,
              let image = AgentMainFrameSampler.capture(UInt32(c.window.windowNumber)),
              let png = AgentImages.png(image) else { return }
        try? png.write(to: k.runner.dir.appendingPathComponent(name + ".png"))
    }

    func pane(_ done: @escaping () -> Void) {
        check(k.real, "dedicated real input")
        guard k.real else { return done() }
        let calls: [FakeModelServer.Turn] = [.tool("navigate", ["url": "\(k.base)/pane"])]
            + actions.map { .tool($0.0, $0.1) } + [.tool("wait", ["duration": 30]), .text("Finished")]
        k.start("garden", calls, task: "Prepare two plants for review")
        k.runner.waitUntil({ self.k.events.contains("tool wait") }, timeout: 20) { [self] in
            guard let w = k.run.runWindowID.flatMap({ center.windows[$0] }),
                  let session = center.live.values.first(where: { $0.ownerKey == w.ownerKey }) else {
                check(false, "pane session"); return done()
            }
            check(k.run.state.isActive && k.events.contains("tool wait"), "pane agent is working")
            take("pane", w, anchor: "agentpane.takePage") { [self] in
                check(!k.run.state.isActive && k.model?.takenOver != nil, "task paused, Hand back available")
                guard let tool = center.tools.first(where: { $0.name == "type" }) else { return done() }
                tool.run(["window": w.id, "text": "late"], session) { r in
                    self.check(r.isError && AgentBridge.text(r).contains(AgentTabAccess.refusal), "old pane session refused")
                    done()
                }
            }
        }
    }

    func parked(_ done: @escaping () -> Void) {
        guard k.real, let home = c.shownTabID else { return done() }
        k.start("paused", [.tool("navigate", ["url": "\(k.base)/login"]), .text("Please sign in on the page.")],
                task: "Open the nursery account")
        k.runner.waitUntil({ self.k.model?.need?.kind == .page && !self.k.run.state.isActive }, timeout: 12) { [self] in
            guard let w = k.run.runWindowID.flatMap({ center.windows[$0] }), let page = w.activeTab,
                  let id = AgentMainView.shared.entry(page)?.tabID else { check(false, "completed pane session"); return done() }
            c.show(home)
            k.runner.waitUntil({ w.isParked(page) && self.k.point("agentpane.need.takeover") != nil }, timeout: 5) { [self] in
                check(w.isParked(page) && !k.run.state.isActive, "completed task waiting on parked sign-in page")
                k.press("agentpane.need.takeover", "Take over from Needs you", fallback: {}) { [self] how in
                    k.after(0.55) { [self] in
                        check(how == "real" && c.shownTabID == id && c.engineTab(for: id) === page && c.window.isKeyWindow,
                              "Needs you returns the same parked page in one real click")
                        check(!center.isAgentTab(page) && k.run.runWindowID == nil && k.model?.takenOver != nil,
                              "completed bridge retired, Hand back available")
                        done()
                    }
                }
            }
        }
    }

    func watch(_ done: @escaping () -> Void) {
        guard k.real else { return done() }
        AgentUI.close(c)
        center.enableForCheck(grants: [], http: false)
        center.approvals.automatic = true
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/airc-mcp").path
        let cl = SpikeMCPClient(helper: helper, args: ["--data-dir", AppPaths.dataDirectory.path, "--client", "garden-check",
                                                    "--profile", c.store.profile(ofSpace: c.currentSpaceID).id])
        client = cl
        guard cl.start() else { check(false, "MCP helper starts"); return done() }
        cl.request("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:],
                                  "clientInfo": ["name": "garden-check", "version": "1"]]) { [self] r in
            check(r["result"] != nil, "MCP initialized")
            cl.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
            cl.call("open_window", ["url": "\(k.base)/saved.html", "width": 840, "height": 610]) { [self] r, _ in
                guard let id = SpikeMCPClient.json(r)["window"] as? Int, let w = center.windows[id],
                      let first = w.activeTabID else { check(false, "MCP window"); return done() }
                sibling = first
                let calls: [Tool] = [("open_tab", ["url": "\(k.base)/watch"]), ("wait_for_load", [:])] + actions
                sequence(calls, refused: false) { self.openWatch(w, done) }
            }
        }
    }

    func sequence(_ calls: [Tool], refused: Bool, _ done: @escaping () -> Void) {
        guard let (name, args) = calls.first, let client else { return done() }
        client.call(name, args) { [self] r, _ in
            let error = SpikeMCPClient.isError(r)
            let reason = error ? SpikeMCPClient.text(r) : ""
            check(refused ? error && reason.contains(AgentTabAccess.refusal) : !error, "MCP \(name) \(reason)")
            sequence(Array(calls.dropFirst()), refused: refused, done)
        }
    }

    func openWatch(_ w: AgentWindow, _ done: @escaping () -> Void) {
        guard let id = w.activeTabID, let cl = client else { check(false, "MCP active page"); return done() }
        let row = AgentActivityModel.rowID(window: w.id, tab: id)
        check(!w.window.isKeyWindow && !w.window.canBecomeKey && !NSScreen.screens.contains { $0.frame.intersects(w.window.frame) },
              "MCP still off screen and never key")
        c.sidebar.agents.openWatch(row)
        var cancelled = false
        cl.call("wait", ["duration": 20]) { r, _ in
            cancelled = SpikeMCPClient.isError(r) && SpikeMCPClient.text(r).contains(AgentTabAccess.refusal)
        }
        k.runner.waitUntil({ AgentActivity.shared.model.isBusy(row) }, timeout: 3) { [self] in
            take("watch", w, anchor: "agentwatch-takeover") { [self] in
                check(cancelled, "outstanding MCP wait refused immediately")
                let rejected: [Tool] = [("type", ["text": "late"]), ("reload", ["window": w.id]),
                                        ("select_tab", ["tab": id]), ("close_tab", ["tab": id])]
                sequence(rejected, refused: true) { [self] in
                    sequence([("list_tabs", [:]), ("select_tab", ["tab": sibling]), ("read_page", [:])], refused: false) {
                        self.check(w.activeTabID == self.sibling && w.tabs.count == 1, "sibling available after explicit selection")
                        done()
                    }
                }
            }
        }
    }

    func take(_ path: String, _ w: AgentWindow, anchor: String, _ done: @escaping () -> Void) {
        guard let page = w.activeTab, let id = w.activeTabID else { check(false, "live \(path) page"); return done() }
        let hosted = AgentMainView.shared.entry(page)?.tabID
        let space = c.currentSpaceID
        let count = c.store.todayTabs(ofSpace: space).count
        k.after(0.55) { [self] in
            page.evaluate("proof()") { [self] v in
                let before = v as? String ?? ""
                check(before.contains(#",1,"Basil,Mint","front porch",2,360,true]"#), "\(path) prepared \(before)")
                shot("\(path)-before")
                k.press(anchor, "Take over from \(path)", in: path == "watch" ? c.sidebar.agents.watch : nil, fallback: {}) { [self] how in
                    check(how == "real", "\(path) real Take over click")
                    k.after(0.65) { [self] in
                        guard let shown = c.shownTabID, c.engineTab(for: shown) === page else {
                            check(false, "\(path) selected the original EngineTab"); return done()
                        }
                        shot("\(path)-after")
                        let tab = c.store.tab(shown)
                        check(c.currentSpaceID == space && tab?.profileID == w.profileID && page.profile === w.profile &&
                              c.store.todayTabs(ofSpace: space).count == count + (hosted == nil ? 1 : 0) &&
                              (hosted == nil || shown == hosted), "\(path) same profile, one Today row")
                        check(c.sidebar.agents.watch == nil && c.window.isKeyWindow && c.window.isVisible &&
                              c.window.occlusionState.contains(.visible) && page.view.window === c.window &&
                              !page.view.isHiddenOrHasHiddenAncestor && c.visibleTabIDs.contains(shown), "\(path) live page selected in visible key window")
                        check(w.tab(id) == nil && !center.isAgentTab(page) && !AgentMainView.shared.isHosted(shown),
                              "\(path) agent handle revoked")
                        page.evaluate("proof()") { [self] after in
                            check((after as? String) == before && !before.isEmpty && k.fake.pages.filter { $0 == "/\(path)" }.count == 1,
                                  "\(path) same instance, navigation count, cart, draft, history, scroll and cookie \(after ?? "nil")")
                            k.key("z") { [self] ok in
                                k.after(0.15) {
                                    page.evaluate("human") { v in
                                        self.check(ok && v as? Bool == true, "\(path) first real key reaches page without a click")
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

    /// A pane task may be watched from another window. Keep its single Today row
    /// and move the live page to the window where the person actually clicked.
    func otherWindow(_ done: @escaping () -> Void) {
        guard k.real else { return done() }
        client?.stop()
        client = nil
        let original = c
        k.start("other", [.tool("navigate", ["url": "\(k.base)/other"]), .tool("wait", ["duration": 30])],
                task: "Check the nursery hours")
        k.runner.waitUntil({ self.k.events.contains("tool wait") }, timeout: 15) { [self] in
            guard let w = k.run.runWindowID.flatMap({ center.windows[$0] }), let page = w.activeTab,
                  let id = w.activeTabID, let tab = AgentMainView.shared.entry(page)?.tabID,
                  let destination = k.app.openNewWindow(from: original, commandBar: false) else {
                check(false, "second window and live task"); return done()
            }
            destination.window.makeKeyAndOrderFront(nil)
            destination.sidebar.agents.openWatch(AgentActivityModel.rowID(window: w.id, tab: id))
            k.after(0.9) { [self] in
                check(original.engineTab(for: tab) === page && destination.window.isKeyWindow, "watching a task in a second window")
                k.press("agentwatch-takeover", "Take over in another window", in: destination.sidebar.agents.watch, fallback: {}) { [self] how in
                    k.after(0.6) { [self] in
                        check(how == "real" && destination.shownTabID == tab && destination.engineTab(for: tab) === page &&
                              page.view.window === destination.window && destination.window.isKeyWindow,
                              "same live Today tab moves into the window where Take over was clicked")
                        check(original.engineTab(for: tab) == nil && !center.isAgentTab(page) &&
                              k.fake.pages.filter { $0 == "/other" }.count == 1, "original host released without a second load")
                        destination.window.close()
                        original.window.makeKeyAndOrderFront(nil)
                        done()
                    }
                }
            }
        }
    }

    /// The notification action uses its original row only. Never post a system notification in a check.
    func needsYou(_ done: @escaping () -> Void) {
        guard let cl = client else { return done() }
        cl.call("open_window", ["url": "\(k.base)/login"]) { [self] r, _ in
            guard let id = SpikeMCPClient.json(r)["window"] as? Int, let w = center.windows[id],
                  let page = w.activeTab, let tab = w.activeTabID else { check(false, "sign-in page"); return done() }
            let row = AgentActivityModel.rowID(window: id, tab: tab)
            k.runner.waitUntil({ self.c.toast.actionButton?.title == "Take over" }, timeout: 5) { [self] in
                check(!c.toast.isHidden && c.toast.actionButton?.title == "Take over", "Needs you offers Take over")
                let content = UNMutableNotificationContent()
                AgentAttention.Notifications.configure(content, item: AgentAttention.item(row: row))
                var stale = content.userInfo
                stale["agentLaunch"] = "previous"
                AgentAttention.Notifications.takeOverClicked(stale)
                check(w.activeTab === page, "old notification cannot take a recycled handle")
                AgentAttention.Notifications.takeOverClicked(content.userInfo)
                check(c.toast.isHidden || c.toast.actionButton?.title != "Take over", "taking over withdraws the matching banner")
                check(c.shownTabID.flatMap { c.engineTab(for: $0) } === page && center.windows[id] == nil,
                      "notification action takes exact live page and closes empty agent window")
                sequence([("read_page", [:]), ("reload", [:]), ("key", ["window": id, "text": "a"])], refused: true, done)
            }
        }
    }
}
#endif
