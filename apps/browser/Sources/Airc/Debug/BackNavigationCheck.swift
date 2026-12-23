// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit

/// `--script backnav`, both engines, fresh loopback data only. With AIRC_REAL_KEYS=1,
/// buttons, links and shortcuts use the installed UI driver; otherwise controls use
/// posted clicks, commands use their actions and pages use script/CDP fixture input.
/// No real-input failure falls back.
extension SnapshotRunner {
    func backNavigationScenario() {
        var server: LocalPageServer?
        var base = "", tabID = ""
        let real = UIDriverClient.requested
        let mode = real ? "real input" : "posted controls / scripted page input"
        let page = { self.c.engineTab(for: tabID) }
        let front = { self.c.peek?.page ?? page() }
        func url(_ path: String) -> URL { URL(string: base + path)! }
        func expect(_ label: String, _ condition: @escaping () -> Bool) {
            step { [self] done in
                waitUntil(condition, timeout: 5) {
                    self.check(condition(), "backnav [\(mode)]: \(label)")
                    done()
                }
            }
        }
        func arrived(_ path: String, _ target: @escaping () -> EngineTab? = front) {
            expect("loaded \(path)") { target()?.url?.path == path && target()?.isLoading == false }
        }
        func load(_ path: String, _ target: @escaping () -> EngineTab? = front) {
            run { target()?.load(url(path)) }
            arrived(path, target)
        }
        func clickPoint(_ point: NSPoint, in window: NSWindow, _ done: @escaping () -> Void) {
            if real {
                guard NSApp.isActive, window.isKeyWindow, window.isOnActiveSpace,
                      let primary = NSScreen.screens.first else {
                    self.check(false, "backnav: real click needs the active window"); return done()
                }
                let screen = window.convertPoint(toScreen: point)
                UIDriverClient.run(["--click", String(Double(screen.x)), String(Double(primary.frame.maxY - screen.y))]) { ok, out in
                    self.check(ok, "backnav: driver click delivered (\(out.prefix(120)))")
                    done()
                }
            } else { self.click(at: point, in: window, done) }
        }
        func clickElement(_ id: String) {
            step { [self] done in
                guard let p = front() else { check(false, "backnav: page exists"); return done() }
                c.root.layoutSubtreeIfNeeded()
                if !real, app?.engine is WebKitEngine {
                    // A background WKWebView does not accept a posted page click.
                    return p.evaluate("document.getElementById('\(id)').click()") { _ in done() }
                }
                p.evaluate("var r=document.getElementById('\(id)').getBoundingClientRect();[r.left+r.width/2,r.top+r.height/2]") { value in
                    guard let xy = value as? [Double], xy.count == 2, let window = p.view.window else {
                        self.check(false, "backnav: element \(id) exists"); return done()
                    }
                    #if canImport(AircCore)
                    if !real, let engine = self.app?.engine as? ChromiumEngine {
                        let params: [String: Any] = ["x": xy[0], "y": xy[1], "button": "left", "clickCount": 1]
                        engine.devToolsCall("Input.dispatchMouseEvent", params: params.merging(["type": "mousePressed"]) { _, rhs in rhs }, in: p) { _, _ in
                            engine.devToolsCall("Input.dispatchMouseEvent", params: params.merging(["type": "mouseReleased"]) { _, rhs in rhs }, in: p) { _, _ in done() }
                        }
                        return
                    }
                    #endif
                    let point = NSPoint(x: xy[0], y: p.view.isFlipped ? xy[1] : p.view.bounds.height - xy[1])
                    clickPoint(p.view.convert(point, to: nil), in: window, done)
                }
            }
        }
        func press(_ button: @escaping () -> GlyphButton?) {
            step { [self] done in
                guard let b = button(), let w = b.window else {
                    check(false, "backnav: navigation button exists"); return done()
                }
                let point = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
                clickPoint(point, in: w, done)
            }
        }
        func shortcut(_ combo: String, id: String) {
            step { [self] done in
                if real {
                    var args = ["--key", combo, "--pid", String(getpid())]
                    var name = combo
                    if combo == "cmd+[" || combo == "cmd+]" {
                        // Use the same layout alias as Airc's menus (for example
                        // Command-Ü on Austrian), still through real HID input.
                        let key = Key.cmd(combo, combo == "cmd+[" ? 33 : 30, combo == "cmd+[" ? "[" : "]").onThisLayout(id)
                        guard !key.missingOnLayout else {
                            check(false, "backnav: no layout key for \(id)"); return done()
                        }
                        let modifiers: [(NSEvent.ModifierFlags, String)] = [(.command, "cmd"), (.option, "opt"), (.control, "ctrl"), (.shift, "shift")]
                        let parts = modifiers.filter { key.mods.contains($0.0) }.map { $0.1 } + [String(key.code)]
                        args = ["--keycode", parts.joined(separator: "+"), "--pid", String(getpid())]
                        name = key.name
                    }
                    UIDriverClient.run(args) { ok, out in
                        self.check(ok, "backnav: driver \(name) delivered (\(out.prefix(120)))")
                        done()
                    }
                } else {
                    guard let command = CommandMenus.all.first(where: { $0.id == id }) else {
                        check(false, "backnav: command \(id) exists"); return done()
                    }
                    command.run(c)
                    done()
                }
            }
        }
        step { [self] done in
            server = LocalPageServer(pages: [:])
            server?.handler = { path in
                if path == "/redirect" { return .init(status: "302 Found", headers: ["Location": "/redirect2"], body: "") }
                if path == "/redirect2" { return .init(status: "303 See Other", headers: ["Location": "/final"], body: "") }
                return .init(body: "<!doctype html><title>Navigation \(path)</title><h1>\(path)</h1>"
                    + "<input id=field value='one two'><a id=link href='/b'>Next page</a>"
                    + "<button id=spa onclick=\"history.pushState({},'', '/state');document.title='State'\">Next state</button>")
            }
            server?.start { port in
                base = port.map { "http://127.0.0.1:\($0)" } ?? ""
                self.check(!base.isEmpty, "backnav: loopback fixture started")
                done()
            }
        }
        run { [self] in
            note("backnav: \(app?.engine.name ?? "unknown"), \(mode)")
            c.navigate(to: url("/a"), newTab: true)
            tabID = c.shownTabID ?? ""
            if c.pageToolbar == nil { c.togglePageToolbar() }
        }
        arrived("/a")
        clickElement("link")
        arrived("/b")
        expect("ordinary navigation enables both Back buttons") {
            page()?.canGoBack == true && self.c.sidebar.header.back.isEnabled && self.c.pageToolbar?.back.isEnabled == true
        }
        press { self.c.sidebar.header.back }
        arrived("/a")
        shortcut("cmd+]", id: "tabs.forward")
        arrived("/b")
        run { [self] in c.window.makeFirstResponder(c.window.contentView) }
        shortcut("cmd+[", id: "tabs.back")
        arrived("/a")
        run { front()?.load(url("/redirect")) }
        arrived("/final")
        run { page()?.focus() }
        shortcut("cmd+left", id: "tabs.back.arrow")
        arrived("/a")
        expect("redirect traversal keeps a single final destination") { page()?.history.forward.first?.url == url("/final").absoluteString }

        // Same-document history: no load notification can be needed to enable Back.
        // Trusted input gives Chromium the user activation required to keep this
        // entry in button traversal; a JavaScript click creates a skippable entry.
        clickElement("spa")
        arrived("/state")
        press { self.c.pageToolbar?.back }
        arrived("/a")
        load("/b")
        step { done in
            page()?.focus()
            page()?.evaluate("document.getElementById('field').focus()") { _ in done() }
        }
        shortcut("cmd+[", id: "tabs.back")
        arrived("/a")

        // A hidden WebKit page is recreated from interactionState; Chromium keeps
        // its controller while discarding its renderer. Both must keep history.
        load("/b")
        run { [self] in c.navigate(to: url("/other"), newTab: true) }
        expect("the other tab is visible before unloading its predecessor") {
            self.c.shownTabID != tabID && self.c.shownTabID.flatMap { self.c.engineTab(for: $0) }?.isLoading == false
        }
        run { [self] in
            if app?.engine is WebKitEngine { c.unloadPage(tabID) }
            else { check(page()?.discard() == true, "backnav: hidden Chromium page accepts discard") }
        }
        expect("hidden page finished unloading") { self.c.isPageUnloaded(tabID) }
        run { [self] in c.show(tabID) }
        arrived("/b")
        press { self.c.sidebar.header.back }
        arrived("/a")

        // The opener has no Back entry, but Peek does. The header must follow Peek.
        run { [self] in
            c.navigate(to: url("/opener"), newTab: true)
            tabID = c.shownTabID ?? ""
        }
        arrived("/opener")
        run { [self] in if let p = page() { c.openPeek(url("/peek-a"), from: p) } }
        arrived("/peek-a")
        load("/peek-b")
        expect("Peek history enables sidebar and toolbar Back despite an empty opener history") {
            front()?.canGoBack == true && page()?.canGoBack == false
                && self.c.sidebar.header.back.isEnabled && self.c.pageToolbar?.back.isEnabled == true
        }
        press { self.c.sidebar.header.back }
        arrived("/peek-a")
        expect("Peek Back leaves its opener unchanged and enables Forward") {
            page()?.url?.path == "/opener" && self.c.sidebar.header.forward.isEnabled && self.c.pageToolbar?.forward.isEnabled == true
        }
        shortcut("cmd+]", id: "tabs.forward")
        arrived("/peek-b")
        run { front()?.focus() }
        shortcut("cmd+[", id: "tabs.back")
        arrived("/peek-a")
        if real {
            expect("Peek keeps the keyboard focus used by page-first shortcuts") { self.c.focusedPage === front() }
            step { done in
                front()?.evaluate("var f=document.getElementById('field');f.focus();f.setSelectionRange(7,7)") { _ in done() }
            }
            shortcut("cmd+left", id: "tabs.back.arrow")
            wait(0.3)
            step { [self] done in
                front()?.evaluate("document.getElementById('field').selectionStart") { value in
                    self.check((value as? NSNumber)?.intValue == 0 && front()?.url?.path == "/peek-a" && page()?.url?.path == "/opener",
                               "backnav [real input]: Command-Left edits the Peek field without navigating either page")
                    done()
                }
            }
            step { done in front()?.evaluate("document.activeElement.blur()") { _ in done() } }
            shortcut("cmd+right", id: "tabs.forward.arrow")
            arrived("/peek-b")
            shortcut("cmd+left", id: "tabs.back.arrow")
            arrived("/peek-a")
        }
        run { [self] in
            check(c.historyMenu(forward: true)?.items.first?.toolTip == url("/peek-b").absoluteString,
                  "backnav: Forward history menu belongs to Peek")
        }
        capture("backnav-peek")
        run { [self] in c.closePeek() }
        expect("closing Peek restores the opener's disabled Back and Forward") {
            self.c.peek == nil && !self.c.sidebar.header.back.isEnabled && !self.c.sidebar.header.forward.isEnabled
                && self.c.pageToolbar?.back.isEnabled == false && self.c.pageToolbar?.forward.isEnabled == false
        }
        load("/opener-next")
        run { [self] in if let p = page() { c.openPeek(url("/fresh-peek"), from: p) } }
        arrived("/fresh-peek")
        expect("a fresh Peek disables Back even when its opener has history") {
            page()?.canGoBack == true && front()?.canGoBack == false
                && !self.c.sidebar.header.back.isEnabled && self.c.pageToolbar?.back.isEnabled == false
        }
        shortcut("cmd+[", id: "tabs.back")
        wait(1.2)   // past the page-first shortcut fallback
        expect("Back at the start of Peek never navigates the obscured opener") {
            front()?.url?.path == "/fresh-peek" && page()?.url?.path == "/opener-next"
        }
        run { [self] in c.closePeek() }
        expect("closing a fresh Peek restores its opener's enabled Back") {
            self.c.peek == nil && self.c.sidebar.header.back.isEnabled && self.c.pageToolbar?.back.isEnabled == true
        }
        // Over a split, bracket shortcuts still navigate Peek, without switching
        // the pane underneath it. Promotion keeps the same page and its history.
        var sibling = ""
        run { [self] in
            sibling = (try? c.store.openTab(url: url("/sibling").absoluteString, inSpace: c.currentSpaceID, activate: false))?.id ?? ""
            _ = try? c.store.createSplit([sibling, tabID], inSpace: c.currentSpaceID, focused: tabID)
            c.show(tabID)
            if let p = page() { c.openPeek(url("/split-a"), from: p) }
        }
        arrived("/split-a")
        load("/split-b")
        run { front()?.focus() }
        shortcut("cmd+[", id: "tabs.back")
        arrived("/split-a")
        expect("Peek Back keeps the focused split pane unchanged") { self.c.shownTabID == tabID }
        run { [self] in c.promotePeek(); tabID = c.shownTabID ?? "" }
        expect("promoted Peek retains its Forward history") { self.c.peek == nil && page()?.canGoForward == true }
        shortcut("cmd+]", id: "tabs.forward")
        arrived("/split-b")
        // A selected tab must not be used by a stale history-menu action.
        var staleMenu: NSMenu?
        run { [self] in
            staleMenu = c.historyMenu(forward: false)
            c.navigate(to: url("/unrelated"), newTab: true)
        }
        expect("another tab takes focus") { self.c.shownTabID != tabID }
        run {
            if let item = staleMenu?.items.first as? ClosureMenuItem { item.fire() }
        }
        wait(0.3)
        expect("stale history menu does not navigate its old page") { page()?.url?.path == "/split-b" }
        run { server?.stop() }
    }
}
#endif
