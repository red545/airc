// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// `--script closeopener` (SB-64), either engine: closing a tab a page opened goes back to the tab that opened it while
/// the person hasn't moved elsewhere (Chrome's rule, AircKit OpenerTrail). Loopback pages; the links are clicked with
/// posted clicks at the link (a click that changes nothing in 3 s is sent again as page input, labelled [fallback]);
/// ⌘W is a posted key. AIRC_CLOSE_OPENER_OFF=1 (the A/B) brings back the neighbour rule alone: the opener cases fail.
///   - a pinned tab, first of three, with Today tabs: its target=_blank link, then ⌘W → the pinned tab;
///   - the same with no Today tabs (the neighbour would be the last pinned tab);
///   - switched to another tab and back first: the neighbour rule (here the last pinned tab), not the opener;
///   - hopped to the opener and back: still the opener;
///   - a Today tab's window.open, with another Today tab next to the new one: → the Today opener;
///   - a chain (a link in the new tab opens a third): ⌘W → the second, ⌘W → the pinned tab;
///   - a Favorite's link → the Favorite.
extension SnapshotRunner {
    func closeOpenerScenario() {
        // Off-main watchdog: a check app never outlives its check (common.md, 06:50).
        let file = dir.appendingPathComponent("log.txt"), name = script
        DispatchQueue.global().asyncAfter(deadline: .now() + 200) {
            let previous = (try? String(contentsOf: file, encoding: .utf8)).map { $0 + "\n" } ?? ""
            try? (previous + "[\(name)]\nFAIL \(name): the main thread was stuck past 200 s (off-main watchdog quit the app)").write(to: file, atomically: true, encoding: .utf8)
            exit(70)
        }
        closeOpenerMain()
    }

    private final class CO {
        var server: LocalPageServer?
        var base = ""
        var mail = "", p2 = "", p3 = "", t1 = "", t2 = ""
        var opened: [String] = []
    }

    private func closeOpenerMain() {
        let s = CO()
        let page = { (body: String, title: String) in "<title>\(title)</title>" + body }
        let links = "<p style='font:40px sans-serif'><a id='link' href='/read' target='_blank'>Read it</a></p>"
            + "<p><button id='pop' style='font:40px sans-serif' onclick=\"window.open('/popped', '_blank')\">Open</button></p>"
        note("closeopener: fix \(WindowController.closeReturnsToOpener ? "on" : "OFF (AIRC_CLOSE_OPENER_OFF=1)"); posted clicks and keys")
        step { done in
            s.server = LocalPageServer(pages: [
                "/mail": page(links, "mail"),
                "/read": page("<p style='font:40px sans-serif'><a id='deeper' href='/deeper' target='_blank'>Deeper</a></p>", "read"),
                "/deeper": page("<p>deeper</p>", "deeper"),
                "/popped": page("<p>popped</p>", "popped"),
                "/p2": page("<p>two</p>", "p2"), "/p3": page("<p>three</p>", "p3"),
                "/t1": page("<p>t1</p>", "t1"), "/t2": page("<p>t2</p>", "t2"),
                "/today": page(links, "today"), "/fav": page(links, "fav"),
            ])
            s.server?.start { port in
                s.base = port.map { "http://localhost:\($0)" } ?? ""
                done()
            }
        }
        // Three pinned tabs (the mail site first), two Today tabs.
        run { [self] in
            guard !s.base.isEmpty else { return check(false, "closeopener: a loopback server") }
            let sp = c.currentSpaceID, st = c.store
            func tab(_ path: String) -> String { (try? st.openTab(url: s.base + path, inSpace: sp, title: path))?.id ?? "" }
            s.p3 = tab("/p3"); s.p2 = tab("/p2"); s.mail = tab("/mail")
            for id in [s.p3, s.p2, s.mail] { _ = try? st.move(.tab(id), to: .pinned(spaceID: sp, parentID: nil, index: 0)) }
            s.t2 = tab("/t2"); s.t1 = tab("/t1")
            c.reloadAll(animated: false)
            let pinned = st.sidebarEntries(ofSpace: sp, skippingCollapsed: false).compactMap(\.liveTab).filter { !$0.isToday }.map(\.id)
            check(pinned == [s.mail, s.p2, s.p3], "closeopener: setup, the mail tab is the first of three pinned tabs (\(pinned.count) pinned)")
        }

        let nameOf = { [self] (id: String?) -> String in
            guard let id, let t = c.store.tab(id) else { return id == nil ? "nothing" : "a closed tab" }
            return URL(string: t.url)?.path ?? t.url
        }
        /// Shows `id` as the person's choice (as a row click does).
        func show(_ id: @escaping () -> String) {
            run { [self] in c.show(id()) }
            step { [self] done in waitUntil({ self.c.engineTab(for: id())?.isLoading == false && self.c.shownTabID == id() }, timeout: 6, then: done) }
            wait(0.3)
        }
        /// Clicks `element` on the shown page and waits for a new tab at `path` to be shown.
        func open(_ element: String, expect path: String, _ what: String) {
            step { [self] done in
                guard let from = c.shownTabID, let p = c.engineTab(for: from), let w = p.view.window else {
                    check(false, "closeopener: \(what): a page is shown"); return done()
                }
                let js = "(function(){var e=document.getElementById('\(element)');if(!e)return null;"
                    + "var r=e.getBoundingClientRect();return [r.left+r.width/2,r.top+r.height/2];})()"
                let arrived = { () -> Bool in
                    guard let id = self.c.shownTabID, id != from, let t = self.c.store.tab(id) else { return false }
                    return URL(string: t.url)?.path == path
                }
                func finish() {
                    let ok = arrived()
                    if ok, let id = c.shownTabID { s.opened.append(id) }
                    check(ok, "closeopener: \(what): the click opens \(path) in a new tab, shown (shown \(nameOf(c.shownTabID)))")
                    done()
                }
                p.evaluate(js) { v in
                    let xy = (v as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
                    guard xy.count == 2 else { self.check(false, "closeopener: \(what): #\(element) is on the page"); return done() }
                    let view = p.view
                    let point = view.convert(NSPoint(x: xy[0], y: view.isFlipped ? xy[1] : view.bounds.height - xy[1]), to: nil)
                    if !w.isKeyWindow { w.makeKeyAndOrderFront(nil) }
                    self.click(at: point, in: w) {
                        self.waitUntil(arrived, timeout: 3) {
                            if arrived() { return finish() }
                            self.note("closeopener: \(what): the posted click changed nothing in 3 s; sent again as page input [fallback]")
                            p.evaluate("document.getElementById('\(element)').click()") { _ in
                                self.waitUntil(arrived, timeout: 4) { finish() }
                            }
                        }
                    }
                }
            }
        }
        /// ⌘W on the shown tab, then the shown tab must be `expected()`.
        func closeExpecting(_ expected: @escaping () -> String, _ what: String) {
            var closing: String?
            run { [self] in closing = c.shownTabID }
            key("w", 13, .command)
            step { [self] done in
                waitUntil({ closing != nil && self.c.store.tab(closing) == nil && self.c.shownTabID != nil }, timeout: 4) {
                    let want = expected()
                    self.check(self.c.store.tab(closing) == nil && self.c.shownTabID == want,
                               "closeopener: \(what): ⌘W shows \(nameOf(want)) (shown \(nameOf(self.c.shownTabID)))")
                    done()
                }
            }
            wait(0.3)
        }

        // 1. The person's case: a pinned tab (first of several) with Today tabs.
        show { s.mail }
        open("link", expect: "/read", "pinned tab, Today tabs")
        capture("closeopener-opened")
        closeExpecting({ s.mail }, "pinned tab, Today tabs")

        // 2. No Today tabs: the neighbour would be the last pinned tab.
        run { [self] in
            for id in [s.t1, s.t2] { _ = try? c.store.closeTab(id) }
            c.reloadAll(animated: false)
        }
        show { s.mail }
        open("link", expect: "/read", "pinned tab, no Today tabs")
        closeExpecting({ s.mail }, "pinned tab, no Today tabs")

        // 3. Switched to another tab and back: the opener is forgotten; the neighbour rule (the last pinned tab).
        show { s.mail }
        open("link", expect: "/read", "switched away first")
        show { s.p2 }
        show { s.opened.last ?? "" }
        closeExpecting({ s.p3 }, "switched away first (the neighbour, not the opener)")

        // 4. Hopped to the opener and back: still the opener.
        show { s.mail }
        open("link", expect: "/read", "hopped to the opener and back")
        show { s.mail }
        show { s.opened.last ?? "" }
        closeExpecting({ s.mail }, "hopped to the opener and back")

        // 5. A Today tab's window.open, with another Today tab right below the new one.
        var today = "", below = ""
        run { [self] in
            today = (try? c.store.openTab(url: s.base + "/today", inSpace: c.currentSpaceID, title: "today"))?.id ?? ""
            below = (try? c.store.openTab(url: s.base + "/t1", inSpace: c.currentSpaceID, title: "t1"))?.id ?? ""
            c.reloadAll(animated: false)
        }
        show { today }
        open("pop", expect: "/popped", "a Today tab's window.open")
        run { [self] in
            let next = c.store.tabToSelect(afterClosing: c.shownTabID ?? "", inSpace: c.currentSpaceID)?.id
            check(next == below, "closeopener: a Today tab's window.open: the neighbour rule would pick another Today tab (\(nameOf(next)))")
        }
        closeExpecting({ today }, "a Today tab's window.open")

        // 6. A chain: mail → read → deeper; ⌘W twice unwinds it.
        show { s.mail }
        open("link", expect: "/read", "chain, first link")
        wait(0.5)
        step { [self] done in waitUntil({ self.c.shownTabID.flatMap { self.c.engineTab(for: $0) }?.isLoading == false }, timeout: 6, then: done) }
        open("deeper", expect: "/deeper", "chain, second link")
        var middle = ""
        run { middle = s.opened.dropLast().last ?? "" }
        closeExpecting({ middle }, "chain, the third tab")
        closeExpecting({ s.mail }, "chain, the second tab")

        // 7. A Favorite's link.
        var fav = ""
        run { [self] in
            let sp = c.currentSpaceID
            fav = (try? c.store.openTab(url: s.base + "/fav", inSpace: sp, title: "fav"))?.id ?? ""
            _ = try? c.store.move(.tab(fav), to: .favorites(profileID: c.store.profile(ofSpace: sp).id, index: 0))
            c.reloadAll(animated: false)
        }
        show { fav }
        open("link", expect: "/read", "a Favorite")
        closeExpecting({ fav }, "a Favorite")
        run { s.server?.stop() }
    }
}
#endif
