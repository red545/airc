// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit

/// Space ownership through the real pane/panel and MCP helper, with a loopback FakeModelServer.
/// Two profiles, two Spaces in each, and a switch while the agent is opening more tabs.
extension SnapshotRunner {
    func agentSpaceScenario() {
        let t = AgentSpaceCheck(self)
        step { t.setUp($0) }
        step { t.modelCase(index: 0, legacy: false, $0) }
        step { t.modelCase(index: 1, legacy: false, $0) }
        step { t.modelCase(index: 0, legacy: true, $0) }
        step { t.mcpCase(index: 0, $0) }
        step { t.mcpCase(index: 1, $0) }
        run { t.finish() }
    }
}

final class AgentSpaceCheck {
    let k: AgentPaneCheck
    var c: WindowController!
    var pairs: [(first: String, target: String)] = []
    var client: SpikeMCPClient?
    var main: AgentMainView { .shared }
    var center: AgentCenter { .shared }
    init(_ runner: SnapshotRunner) { k = AgentPaneCheck(runner: runner); k.label = "agentspace" }
    func check(_ ok: Bool, _ text: String) { k.check(ok, text) }
    func wait(_ condition: @escaping () -> Bool, _ seconds: Double = 10, _ done: @escaping () -> Void) {
        k.runner.waitUntil(condition, timeout: seconds, then: done)
    }

    func setUp(_ done: @escaping () -> Void) {
        k.setUp { [self] in
            c = k.c
            do {
                let a = c.currentSpaceID
                let a2 = try c.store.createSpace(name: "Agent A2", icon: nil, theme: c.store.selectedSpace.theme,
                                                profileID: c.store.profile(ofSpace: a).id, after: a)
                let p = try c.profiles.createProfile(name: "Agent B", emoji: "", color: nil)
                let b = try c.store.createSpace(name: "Agent B1", icon: nil, theme: c.store.selectedSpace.theme, profileID: p.id, after: a2.id)
                let b2 = try c.store.createSpace(name: "Agent B2", icon: nil, theme: c.store.selectedSpace.theme, profileID: p.id, after: b.id)
                pairs = [(a, a2.id), (b.id, b2.id)]
                k.app.profiles.whenLoaded(p.id, { _ in done() }, failed: { self.check(false, "second profile loads"); done() })
            } catch { check(false, "Space fixtures: \(error)"); done() }
        }
    }

    func switchTo(_ id: String, _ done: @escaping () -> Void) {
        // Real shortcuts exercise the same window that hosts the pane. Setup alone uses the model.
        guard k.real, let index = c.store.orderedSpaces.firstIndex(where: { $0.id == id }), index < 9 else {
            c.switchToSpace(id, animated: false); return k.after(0.25, done)
        }
        k.key("ctrl+\(index + 1)") { [self] ok in
            wait({ self.c.currentSpaceID == id }, 3) { [self] in
                check(ok && c.currentSpaceID == id, "real shortcut selects target Space")
                done()
            }
        }
    }

    func modelCase(index: Int, legacy: Bool, _ done: @escaping () -> Void) {
        guard pairs.indices.contains(index) else { return done() }
        let pair = pairs[index]
        let label = "\(legacy ? "panel" : "pane") profile \(index + 1)"
        AgentUI.close(c)
        AgentUI.forcedForTesting = !legacy
        c.switchToSpace(pair.target, animated: false)
        k.setKeys(anthropic: true)
        let name = "space-\(index)-\(legacy)"
        k.fake.begin(name, [.tool("navigate", ["url": "\(k.base)/article.html"]),
                            .tool("wait", ["duration": 3]),
                            .tool("open_tab", ["url": "\(k.base)/saved.html"]),
                            .tool("wait", ["duration": 2]), .text("Space task finished.")])
        let run: AgentRunCenter
        if legacy {
            run = AgentTaskCenter.shared.latest
            run.newConversation()
            AgentPanelController.show(c)
        } else {
            let pane = AgentPaneController.show(c)
            pane.model.newTask()
            run = pane.model.run
        }
        let send = { [self] in
            if legacy { AgentPanelController.panel(of: c)?.ask("Read two fixture articles") }
            else { AgentPaneController.pane(of: c)?.model.ask("Read two fixture articles") }
        }
        let sent = { [self] in
            wait({ self.main.entry(for: run) != nil }) { [self] in
                let first = main.entry(for: run)
                check(first.flatMap { c.store.tab($0.tabID)?.spaceID } == pair.target, "\(label): first page belongs to non-first Space")
                check(run.askedSpaceID == pair.target, "\(label): task records launch Space")
                switchTo(pair.first) { [self] in
                    c.sidebar.agents.refresh()
                    let taskShown = c.sidebar.agents.model.tasks.contains { $0.id == run.taskID }
                    let sessionShown = c.sidebar.agents.model.items.contains { $0.window == run.runWindowID }
                    check(!taskShown && !sessionShown, "\(label): no agent row in first Space while running")
                    wait({ run.runWindowID.flatMap { self.center.windows[$0]?.tabs.count } == 2 }, 15) { [self] in
                        let rows = main.hosted.filter { $0.window?.id == run.runWindowID }
                        check(rows.count == 2 && rows.allSatisfy { c.store.tab($0.tabID)?.spaceID == pair.target },
                              "\(label): open_tab stays in launch Space after switch")
                        check(c.currentSpaceID == pair.first, "\(label): background work does not switch person's Space")
                        switchTo(pair.target) { [self] in
                            c.sidebar.agents.refresh()
                            check(legacy ? c.sidebar.agents.model.items.contains { $0.window == run.runWindowID }
                                  : c.sidebar.agents.model.tasks.contains { $0.id == run.taskID }, "\(label): agent row in launch Space")
                            wait({ !run.isBusy }, 15) { [self] in
                                check(run.state == .done, "\(label): fake model completes")
                                k.runner.captureNow("agentspace-\(name)") {
                                    run.newConversation()
                                    AgentUI.close(self.c)
                                    self.k.after(0.3, done)
                                }
                            }
                        }
                    }
                }
            }
        }
        // One real send covers the interactive path; all other model starts are explicit and deterministic.
        if k.real && !legacy && index == 0 {
            k.type("Read two fixture articles") { [self] _ in
                k.key("return") { ok in self.check(ok, "real Return sends pane task"); sent() }
            }
        } else { send(); sent() }
    }

    func mcpCase(index: Int, _ done: @escaping () -> Void) {
        guard pairs.indices.contains(index) else { return done() }
        let pair = pairs[index]
        let profile = c.store.profile(ofSpace: pair.target).id
        AgentUI.forcedForTesting = true
        c.switchToSpace(pair.target, animated: false)
        center.enableForCheck(grants: [], http: false)
        center.approvals.automatic = true
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/airc-mcp").path
        // One connection first chooses the profile in its hello, then explicitly chooses again after a Space switch.
        // The other chooses a profile that is not currently shown, using its most recently visited Space.
        c.switchToSpace(index == 0 ? pair.first : pairs[0].target, animated: false)
        var args = ["--data-dir", AppPaths.dataDirectory.path, "--client", "agentspace-check"]
        if index == 0 { args += ["--profile", profile] }
        let cl = SpikeMCPClient(helper: helper, args: args)
        client = cl
        check(cl.start(), "MCP \(index): helper starts")
        cl.request("initialize", ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "agentspace-check", "version": "1"]]) { [self] response in
            check(response["result"] != nil, "MCP \(index): initialize")
            cl.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
            if index == 0 { c.switchToSpace(pair.target, animated: false) }
            cl.call("use_profile", ["profile": profile]) { [self] result, _ in
                check(!SpikeMCPClient.isError(result), "MCP \(index): use_profile from non-first Space")
                // The profile is chosen here, before the window opens; later UI switches must not retarget it.
                c.switchToSpace(pair.first, animated: false)
                cl.call("open_window", ["url": "\(k.base)/article.html"]) { [self] result, _ in
                    let id = SpikeMCPClient.json(result)["window"] as? Int ?? 0
                    check(id > 0 && center.windows[id]?.profileID == profile, "MCP \(index): open_window uses chosen profile")
                    cl.call("open_tab", ["window": id, "url": "\(k.base)/saved.html"]) { [self] _, _ in
                        cl.call("open_window", ["url": "\(k.base)/home.html"]) { [self] result, _ in
                            let second = SpikeMCPClient.json(result)["window"] as? Int ?? 0
                            let owner = center.windows[id]?.ownerKey
                            check(center.windows[id]?.tabs.count == 2 && second > 0, "MCP \(index): two tabs and another window")
                            c.sidebar.agents.refresh()
                            check(!c.sidebar.agents.model.items.contains { center.windows[$0.window]?.ownerKey == owner },
                                  "MCP \(index): no session row in first Space after opens")
                            c.switchToSpace(pair.target, animated: false)
                            k.after(0.4) { [self] in
                                c.sidebar.agents.refresh()
                                let rows = c.sidebar.agents.model.items.filter { center.windows[$0.window]?.ownerKey == owner }
                                check(rows.count == 1, "MCP \(index): session row in chosen Space")
                                if let row = rows.first {
                                    c.sidebar.agents.openWatch(row.id)
                                    check(c.sidebar.agents.watch?.rowID == row.id, "MCP \(index): Watch opens chosen Space's page")
                                }
                                k.runner.captureNow("agentspace-mcp-\(index)") { [self] in
                                    c.sidebar.agents.closeWatch()
                                    c.switchToSpace(pair.first, animated: false)
                                    cl.call("open_tab", ["window": second, "url": "\(k.base)/saved.html"]) { [self] _, _ in
                                        c.sidebar.agents.refresh()
                                        check(!c.sidebar.agents.model.items.contains { center.windows[$0.window]?.ownerKey == owner },
                                              "MCP \(index): opening Watch and switching does not retarget later tabs")
                                        c.switchToSpace(pairs[1 - index].target, animated: false)
                                        c.sidebar.agents.refresh()
                                        check(!c.sidebar.agents.model.items.contains { center.windows[$0.window]?.ownerKey == owner },
                                              "MCP \(index): absent from other profile")
                                        cl.stop()
                                        client = nil
                                        k.after(0.5, done)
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
        client?.stop()
        center.approvals.automatic = nil
        k.finish()
    }
}
#endif
