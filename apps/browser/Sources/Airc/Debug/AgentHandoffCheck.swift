// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit

/// The same live page changes hands several times. Model requests, approval and all page traffic stay on loopback.
extension SnapshotRunner {
    func agentHandoffScenario() {
        let t = AgentHandoffCheck(self)
        step { t.start($0) }
        step { t.releaseAtApproval($0) }
        step { t.command("Give to Agent", $0) }
        step { t.checkReady($0) }
        step { t.send($0) }
        step { t.command("Release to Me", $0) }
        step { t.checkReleased($0) }
        step { t.startAnotherRun($0) }
        step { t.menu("Give to Agent", $0) }
        step { t.checkRunningGift($0) }
        step { t.menu("Release to Me", $0) }
        step { t.checkOtherTab($0) }
        step { t.withdrawFavorite($0) }
        run { t.k.finish() }
    }
}

private final class AgentHandoffCheck {
    let k: AgentPaneCheck
    var c: WindowController { k.c }
    let main = AgentMainView.shared
    var first = "", space = "", id = "", other = ""
    var page: EngineTab?
    var handle = 0
    var profile = ""
    var run: AgentRunCenter { k.run }
    var window: AgentWindow? { run.runWindowID.flatMap { AgentCenter.shared.windows[$0] } }

    init(_ runner: SnapshotRunner) {
        k = AgentPaneCheck(runner: runner)
        k.label = "agenthandoff"
        k.extraPages["/cart"] = AgentPanelCheck.shop.replacingOccurrences(of: "position:absolute", with: "position:fixed") + """
        <style>body{height:3200px;background:#f8f6f1}h1{position:fixed;left:20px;top:10px}</style>
        <h1>Corner Shop</h1><p style="position:fixed;left:20px;top:44px">Order ready for review</p><script>
        document.cookie = 'shop=member; path=/';
        document.querySelector('input').value = 'Keep this draft';
        history.pushState({step:2}, '', '#review');
        window.liveDraft = 17;
        scrollTo(0,480);
        </script>
        """
    }

    func check(_ ok: Bool, _ text: String) { k.check(ok, text) }
    func wait(_ test: @escaping () -> Bool, _ done: @escaping () -> Void) {
        k.runner.waitUntil(test, timeout: 12, then: done)
    }

    func start(_ done: @escaping () -> Void) {
        k.setUp { [self] in
            k.setKeys(anthropic: true)
            first = c.currentSpaceID
            profile = c.store.profile(ofSpace: first).id
            do {
                space = try c.store.createSpace(name: "Errands", icon: nil, theme: c.store.selectedSpace.theme,
                                                 profileID: profile, after: first).id
            } catch { check(false, "make second Space"); return done() }
            c.switchToSpace(space, animated: false)
            k.fake.begin("cart", [.tool("navigate", ["url": "\(k.base)/cart"]),
                                  .tool("left_click", ["coordinate": [100, 180]]),
                                  .tool("list_tabs", [:]), .text("I left your tab alone.")])
            AgentPaneController.show(c).model.ask("Check the shopping cart")
            wait({ self.run.approval != nil }) { [self] in
                guard let e = main.entry(for: run), let p = e.page, let h = window?.hostedID(p) else {
                    check(false, "agent opened a live tab"); return done()
                }
                id = e.tabID
                page = p
                handle = h
                check(run.approval != nil && main.modeShown(c) == .working(waiting: true), "agent waits for approval on its own tab")
                check(c.agentTabAction(id) == .release && c.store.tab(id)?.spaceID == space, "Release to Me is available in the second Space")
                k.after(0.5) { self.k.runner.captureNow("handoff-approval", done) }
            }
        }
    }

    func state(_ label: String, _ done: @escaping () -> Void) {
        guard let page else { check(false, "no page for \(label)"); return done() }
        check(!page.isClosed && page.url?.fragment == "review" && !page.history.back.isEmpty &&
              c.store.tab(id)?.spaceID == space && c.store.tab(id)?.profileID == profile, "\(label) keeps URL, history, Space and profile")
        page.evaluate("JSON.stringify([liveDraft,history.state.step,document.querySelector('input').value,scrollY,document.cookie.includes('shop=member')])") { [self] value in
            check(value as? String == #"[17,2,"Keep this draft",480,true]"#, "\(label) keeps JS, form, scroll and session cookie (\(value ?? "missing"))")
            check(k.fake.pages.filter { $0 == "/cart" }.count == 1 && !k.fake.pages.contains("/paid"), "\(label) never reloads or submits the form")
            let owned = main.isHosted(id)
            page.evaluate("typeof window.__aircAgentPage === 'function'") { v in
                self.check(v as? Bool == owned, "\(label) page protections follow control")
                done()
            }
        }
    }

    func releaseAtApproval(_ done: @escaping () -> Void) {
        guard let chrome = main.chromeView(c), let target = TestAnchors.view("agentmain.release", in: chrome) else {
            check(false, "visible Release to me"); return done()
        }
        let row = AgentAttention.paneRowID(for: run)
        let click = { [self] in
            wait({ !self.run.isBusy }) { [self] in
                check(run.state == .done && run.approval == nil && AgentTaskCenter.shared.waiting.isEmpty, "release cancels approval and lets the model finish")
                check(!AgentAttention.items().contains { $0.taskID == run.taskID || (row != nil && $0.rowID == row) }, "no stale attention badge")
                check(k.fake.bodies("cart").last?.contains("took back tab \(handle)") == true, "model receives the revoked handle")
                check(window?.tab(handle) == nil && !main.isHosted(id) && main.modeShown(c) == .off, "old handle and page shield are gone")
                check(c.engineTab(for: id) === page && main.taskTab(run, in: c) == nil, "normal tab has the same page and cannot be auto-resumed")
                // The recorder publishes after the run. Wait for the visible row as well as the approval model.
                let folder = c.sidebar.agents.model
                let cleared = {
                    !folder.needsYou && folder.tasks.contains {
                        $0.id == self.run.taskID && $0.status != .needsYou && $0.liveRowID == nil
                    }
                }
                wait(cleared) { [self] in
                    check(cleared(), "sidebar clears the waiting badge and the released page's Watch action")
                    k.after(0.35) { self.k.runner.captureNow("handoff-released") { self.state("bar release", done) } }
                }
            }
        }
        if k.real {
            k.press("agentmain.release", "Release to me", in: chrome, fallback: {}) { [self] how in
                check(how == "real", "real Release click")
                click()
            }
        } else {
            let pt = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: c.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            click()
        }
    }

    func command(_ title: String, _ done: @escaping () -> Void) {
        let enter = { [self] in
            guard let bar = c.commandBar else { check(false, "open Command Bar"); return done() }
            let pick = { [self] in
                wait({ bar.results.contains { $0.title == title } }) { [self] in
                    guard let i = bar.results.firstIndex(where: { $0.title == title }) else {
                        check(false, "missing \(title) in \(bar.results.map(\.title))")
                        c.closeCommandBar()
                        return done()
                    }
                    check(true, "Command Bar offers \(title)")
                    func advance(_ n: Int) {
                        if n == 0 { return k.barKey("return", done) }
                        k.barKey("down") { advance(n - 1) }
                    }
                    advance(i)
                }
            }
            let query = title.lowercased()
            if k.real, let keys = UIDriverClient.keys(typing: query) {
                UIDriverClient.press(keys, pid: getpid()) { ok, _ in
                    DispatchQueue.main.async { self.check(ok, "real query for \(title)"); pick() }
                }
            } else { bar.type(query); pick() }
        }
        if k.real {
            k.key("cmd+t") { [self] ok in check(ok, "real ⌘T"); k.after(0.3, enter) }
        } else { c.openCommandBar(mode: .newTab); k.after(0.3, enter) }
    }

    func switchTo(_ target: String, _ done: @escaping () -> Void) {
        let finish = { [self] in
            wait({ self.c.currentSpaceID == target }) { [self] in
                check(c.currentSpaceID == target, "Space switched")
                k.after(0.3, done)
            }
        }
        if k.real, let index = c.store.orderedSpaces.firstIndex(where: { $0.id == target }) {
            k.key("ctrl+\(index + 1)") { [self] ok in check(ok, "real Space shortcut"); finish() }
        } else { c.switchToSpace(target, animated: false); finish() }
    }

    func checkReady(_ done: @escaping () -> Void) {
        check(main.modeShown(c) == .ready && k.pane?.isShown == true && !run.isBusy, "given tab is ready before the next request")
        switchTo(first) { [self] in
            check(main.modeShown(c) == .off && c.agentTabAction(id) != .give, "different Space does not receive this page")
            switchTo(space) { [self] in
                check(main.modeShown(c) == .ready && c.engineTab(for: id) === page, "the live gift follows its own Space")
                check(main.chromeView(c)?.shields == false, "ready tab allows ordinary input")
                k.runner.captureNow("handoff-ready", done)
            }
        }
    }

    func send(_ done: @escaping () -> Void) {
        k.fake.begin("read", [.tool("read_page", ["mode": "text"]), .tool("wait", ["duration": 30]), .text("Tab returned.")])
        let sent = { [self] in
            wait({ self.k.fake.requests(for: "read") == 2 }) { [self] in
                check(window?.activeTab === page && main.entry(for: run)?.tabID == id, "next run uses the given page without a new row")
                let number = window?.activeTabID ?? -1
                check(k.fake.bodies("read").first?.contains("gave you tab \(number)") == true, "model knows its new tab number")
                check(k.fake.bodies("read").last?.contains("Order ready for review") == true && number != handle, "model reads the given page with a fresh handle")
                state("give to next run", done)
            }
        }
        k.type("Review my order") { [self] how in
            if k.real { check(how == "real", "real prompt"); k.key("return") { ok in self.check(ok, "real send"); sent() } }
            else { k.model?.send(); sent() }
        }
    }

    func checkReleased(_ done: @escaping () -> Void) {
        wait({ !self.run.isBusy }) { [self] in
            check(run.state == .done && k.fake.bodies("read").last?.contains("person took back") == true, "release interrupts a running wait and informs the model")
            check(c.engineTab(for: id) === page && c.agentTabAction(id) == .give, "Command Bar returns the live tab")
            state("command release", done)
        }
    }

    func startAnotherRun(_ done: @escaping () -> Void) {
        k.fake.begin("other", [.tool("navigate", ["url": "\(k.base)/shop.html"]), .tool("left_click", ["coordinate": [100, 180]]),
                               .tool("list_tabs", [:]), .text("Finished.")])
        AgentPaneController.show(c).model.ask("Check another order", newTask: true)
        wait({ self.run.approval != nil }) { [self] in
            other = main.entry(for: run)?.tabID ?? ""
            check(!other.isEmpty && other != id && run.approval != nil, "separate task has a separate page and approval")
            k.after(0.5, done)
        }
    }

    func menu(_ title: String, _ done: @escaping () -> Void) {
        guard let tab = c.store.tab(id), let row = c.pageView(for: space)?.rows[id] else { check(false, "Today row for \(title)"); return done() }
        if k.real {
            let pt = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            k.runner.ownerMenuPick(at: pt, in: c.window, matching: { $0 == title }) { [self] item, _, trace in
                check(item == title, "real row menu \(title) (\(trace))")
                done()
            }
        } else {
            let menu = c.menu(for: .today(tab))
            guard let item = menu.item(withTitle: title) else { check(false, "missing \(title)"); return done() }
            menu.performActionForItem(at: menu.index(of: item))
            check(true, "row menu action \(title)")
            k.after(0.3, done)
        }
    }

    func checkRunningGift(_ done: @escaping () -> Void) {
        handle = page.flatMap { window?.hostedID($0) } ?? -1
        check(handle > 0 && main.isHosted(id) && main.entry(for: run)?.tabID == other, "current task gets the additional tab without redirecting the pending click")
        check(run.approval != nil && window?.tabs.count == 2, "both tabs belong to the same run")
        switchTo(first) { [self] in
            check(main.entry(tabID: id, in: c)?.window?.spaceID == space, "parked gift stays in its launch Space")
            switchTo(space) { [self] in
                check(run.approval != nil && c.shownTabID == other, "Space switch preserves the other approval")
                done()
            }
        }
    }

    func withdrawFavorite(_ done: @escaping () -> Void) {
        c.performDrop(.tab(id), to: .favorites(profileID: profile, index: 0))
        guard let tab = c.store.tab(id), let item = c.store.item(tab.itemID), item.isFavorite else {
            check(false, "make a Favorite"); return done()
        }
        let menu = c.menu(for: .favorite(item, tab))
        guard let give = menu.item(withTitle: "Give to Agent") else { check(false, "give a Favorite"); return done() }
        menu.performActionForItem(at: menu.index(of: give))
        k.after(0.3) { [self] in
            check(main.modeShown(c) == .ready && c.engineTab(for: id) === page && k.model?.page?.tabID == id, "Favorite is ready in the same profile")
            k.model?.removeChip()
            check(!main.isHosted(id) && c.agentTabAction(id) == .give && k.model?.page == nil && !run.isBusy, "removing the chip revokes the grant before any request")
            check(c.store.tab(id)?.spaceID == nil && c.store.tab(id)?.profileID == profile && c.currentSpaceID == space, "withdrawn Favorite retains its profile and selection")
            done()
        }
    }

    func checkOtherTab(_ done: @escaping () -> Void) {
        check(window?.tab(handle) == nil && window?.tabs.count == 1 && run.approval != nil, "row release affects only the parked tab")
        check(c.engineTab(for: id) === page && c.shownTabID == other, "parked page comes back in place without stealing focus")
        run.answerApproval(allow: true)
        wait({ !self.run.isBusy }) { [self] in
            let body = k.fake.bodies("other").last ?? ""
            check(body.contains("gave you tab \(handle)") && body.contains("took back tab \(handle)"), "running model receives both changes")
            check(run.state == .done && k.fake.pages.filter { $0 == "/paid" }.count == 1, "only the other tab's approved click ran")
            check(c.agentTabAction(other) == .release && main.modeShown(c) == .ready, "completed task still offers Release without shielding the page")
            c.show(id)
            k.after(0.4) { [self] in
                page?.evaluate("liveDraft === 17 && scrollY === 480 && document.querySelector('input').value === 'Keep this draft'") { v in
                    self.check(v as? Bool == true, "parked form and scroll survived")
                    done()
                } ?? done()
            }
        }
    }
}
#endif
