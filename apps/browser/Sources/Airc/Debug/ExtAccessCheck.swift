// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AircDesign
import AircKit
import AppKit
#if canImport(AircCore)
import AircCore
#endif

/// `--script extaccess` (extaccess, docs/user/extensions.md): extensions are easy to see and reach.
///
/// Chromium with the engine's test gate (`nf-check.sh chromium extaccess gate`): three made-up unpacked extensions
/// (Margin Notes, Tab Timer with a badge, Quiet Reader; written into the run's folder, never the owner's).
/// - The URL field shows the puzzle and the pins without hover; hover doesn't move them (copy and Site Controls appear
///   to their left); a pin's badge shows.
/// - ⌘E's list opens under the puzzle; its pin button pins; a pinned button's popup opens under it; an unpinned
///   one's (the Command Bar's "Open …") under the puzzle.
/// - The Command Bar lists "Extensions", "Open X", "X Settings…", "Pin X", "Turn Off X", Manage Extensions and the
///   Web Store; "Open Margin Notes" opens its popup under its button.
/// - Turn Off in place (the extension stays listed as Off, its pin hides); Turn On and Remove in place where the engine
///   has the calls (else their chrome://extensions row opens; SKIP until the queued engine change lands); Settings….
/// - Another profile's Space: no puzzle until hover, and ⌘E's empty state leads to the Chrome Web Store.
/// With AIRC_REAL_CLICKS=1 and the UI driver (NF_ENV), the same through real input: a click on the puzzle, on the
/// list's pin, on a pinned button; ⌘E and ⌘T "open margin" Return as real keys.
/// WebKit (`nf-check.sh webkit extaccess bg`): no extensions; the puzzle on hover only, the "needs the Chromium
/// engine" empty state with no Web Store link, and the Command Bar's "Extensions" row without the Chromium ones.
extension SnapshotRunner {
    func extAccessScenario() {
        let tag = "extaccess"
        var server: LocalPageServer?
        var url = ""
        var ids: [String] = []   // Margin Notes, Tab Timer, Quiet Reader
        let names = ["Margin Notes", "Tab Timer", "Quiet Reader"]
        let chromium = app?.engine.supportsExtensions == true
        let realInput = UIDriverClient.available && ProcessInfo.processInfo.environment["AIRC_REAL_CLICKS"] == "1"
        func field() -> URLFieldView? { c.pageView(for: c.currentSpaceID)?.urlField }
        func screen(_ v: NSView, _ r: NSRect? = nil) -> NSRect { c.window.convertToScreen(v.convert(r ?? v.bounds, to: nil)) }
        func popupPanel(after before: Set<ObjectIdentifier>) -> NSWindow? {
            (c.window.childWindows ?? []).last { $0 is NSPanel && !before.contains(ObjectIdentifier($0)) }
        }
        func childSet() -> Set<ObjectIdentifier> { Set((c.window.childWindows ?? []).map(ObjectIdentifier.init)) }
        func listHost() -> NSView? { c.extensionsPopover?.contentViewController?.view }
        /// The popup's content right under the anchor, leading edges together (sidebar on the left), kept on screen.
        func under(_ panel: NSWindow, _ anchor: NSRect) -> (Bool, String) {
            let content = panel.contentRect(forFrameRect: panel.frame)
            let ok = abs(content.maxY - anchor.minY) <= 2 && (abs(content.minX - anchor.minX) <= 2 || content.minX >= (c.window.screen?.visibleFrame.minX ?? 0))
                && content.minX <= anchor.maxX && content.maxX >= anchor.minX
            return (ok, "anchor \(Self.p09(anchor)), popup content \(Self.p09(content))")
        }
        func realClick(_ what: String, settle: Double = 0.6, _ point: @escaping () -> NSPoint?) {
            step { [self] done in
                guard let p = point(), let primary = NSScreen.screens.first else {
                    check(false, "\(tag) [real] \(what): target on screen")
                    return done()
                }
                // What the point hits, and who's in front, for a red's message.
                let wp = c.window.convertPoint(fromScreen: p)
                let frameView = c.window.contentView?.superview
                let hit = frameView.flatMap { $0.hitTest($0.convert(wp, from: nil)) }
                note("\(tag) [real] \(what): at \(Int(p.x)),\(Int(p.y)) hits \(hit.map { String(describing: type(of: $0)) } ?? "nothing"); active \(NSApp.isActive), key \(c.window.isKeyWindow), front \(NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid())")
                let kids = (c.window.childWindows ?? []).map { w in
                    "\(type(of: w)) \(Self.p09(w.frame)) visible \(w.isVisible) alpha \(w.alphaValue) ignoresMouse \(w.ignoresMouseEvents)"
                }
                note("\(tag) [real] \(what): window \(Self.p09(c.window.frame)), screen \(Self.p09(primary.frame)), children: \(kids)")
                // Which window the real press reaches, if any of ours.
                var seen: [String] = []
                let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { e in
                    seen.append("\(e.type == .leftMouseDown ? "down" : "up") in \(e.window.map { String(describing: type(of: $0)) } ?? "none") at \(Int(e.locationInWindow.x)),\(Int(e.locationInWindow.y))")
                    return e
                }
                // The pointer goes there first (as a person's would), then the click.
                UIDriverClient.move(wp, in: c.window, steps: 12, duration: 150) { okMove, outMove in
                    UIDriverClient.run(["--click", String(Double(p.x.rounded())), String(Double((primary.frame.maxY - p.y).rounded()))]) { ok, out in
                        if !ok || !okMove { self.note("FAIL-ENV \(tag) [real] \(what): driver move \(okMove) \(outMove.prefix(80)), click: \(out)") }
                        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
                            monitor.map(NSEvent.removeMonitor)
                            self.note("\(tag) [real] \(what): after: list \(self.c.extensionsPopover?.isShown ?? false), child windows \((self.c.window.childWindows ?? []).count), events \(seen), driver \(ok) \(out.prefix(120))")
                            done()
                        }
                    }
                }
            }
        }
        func realKeys(_ combos: [String], _ what: String, settle: Double = 0.6) {
            step { [self] done in
                UIDriverClient.press(combos, pid: getpid()) { ok, out in
                    if !ok { self.note("FAIL-ENV \(tag) [real] \(what): driver keys: \(out)") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + settle, execute: done)
                }
            }
        }
        func centre(_ v: NSView?) -> NSPoint? {
            guard let v, v.window != nil, !v.isHidden else { return nil }
            let r = screen(v)
            return NSPoint(x: r.midX, y: r.midY)
        }

        step { done in
            server = LocalPageServer(pages: ["/ext": "<title>Extaccess page</title><body style=\"background:#f3ece0;font:15px -apple-system\"><h1>A page</h1></body>"])
            server?.start { port in url = "http://127.0.0.1:\(port ?? 0)/ext"; done() }
        }
        step { [self] done in
            if c.pageToolbar != nil { c.togglePageToolbar() }
            c.sidebarOnRight = false; c.isFullscreen = false
            guard let t = try? c.store.openTab(url: url, inSpace: c.currentSpaceID) else { check(false, "\(tag): test page"); return done() }
            c.reloadAll(animated: false)
            c.show(t.id, focus: false)
            waitUntil({ self.c.engineTab(for: t.id)?.title == "Extaccess page" }, timeout: 10) {
                self.note("\(tag): engine \(self.app?.engine.name ?? "?"), test gate \(Self.engineTestGateOpens), real input \(realInput), on active Space \(self.c.window.isOnActiveSpace)")
                done()
            }
        }

        // WebKit: no extensions at all.
        if !chromium {
            run { [self] in
                c.refreshExtensionButtons()
                field()?.sidebarHovered = false
                field()?.layoutSubtreeIfNeeded()
                check(field()?.visiblePuzzle == nil, "\(tag) webkit: no puzzle without hover (no extensions)")
                field()?.sidebarHovered = true
                field()?.layoutSubtreeIfNeeded()
                check(field()?.visiblePuzzle != nil, "\(tag) webkit: the puzzle shows on hover")
                let rows = c.commandResults(for: "extensions", mode: .newTab).map(\.title)
                check(rows.contains("Extensions") && !rows.contains("Chrome Web Store"),
                      "\(tag) webkit: the Command Bar has Extensions, no Web Store (\(rows.prefix(5)))")
                Self.emulateKeyWindow(c) { [weak self] in self?.note($0) }
                c.showExtensions()
            }
            wait(0.6)
            run { [self] in
                let host = listHost()
                check(host.flatMap { TestAnchors.view("extensions.empty.store", in: $0) } == nil && host != nil,
                      "\(tag) webkit: ⌘E's list shows the Chromium-engine empty state, no Web Store button")
            }
            step { [self] done in
                guard let w = listHost()?.window else { return done() }
                captureWindow(w, name: "extaccess-webkit-empty", rounded: 0) { self.c.extensionsPopover?.close(); done() }
            }
            run { [self] in field()?.sidebarHovered = false; server?.stop() }
            return
        }

        #if canImport(AircCore)
        for (n, title) in names.enumerated() {
            step { [self] done in
                guard Self.engineTestGateOpens, let profile = c.engineTab(for: c.shownTabID ?? "")?.profile as? ChromiumProfile else { return done() }
                let folder = dir.appendingPathComponent("extaccess-extension-\(n)", isDirectory: true)
                Self.writeExtAccessExtension(folder, title: title, symbol: ["note.text", "timer", "book"][n], badge: n == 1 ? "3" : nil)
                profile.core.loadUnpackedExtension(forTesting: folder.path) { id, error in
                    DispatchQueue.main.async {
                        if let error { self.note("\(tag): \(title): \(error)") }
                        if let id { ids.append(id) }
                        done()
                    }
                }
            }
        }
        #endif
        step { [self] done in
            guard ids.count == 3 else {
                check(false, "\(tag): three synthetic extensions (needs the engine's test gate: nf-check.sh chromium extaccess gate)")
                return done()
            }
            // Only these three: a build Mac can have real extensions installed for every profile (Web eID, off).
            ExtensionTesting.onlyIDs = Set(ids)
            waitUntil({ Set(self.c.extensionActions().map(\.id)).isSuperset(of: ids) }, timeout: 8) { done() }
        }

        // 1. Visible without hover: the puzzle, then pins with their badge.
        run { [self] in
            guard ids.count == 3, let f = field() else { return }
            f.sidebarHovered = false
            c.refreshExtensionButtons()
            f.layoutSubtreeIfNeeded()
            check(f.visiblePuzzle != nil && f.visibleExtensionIDs.isEmpty,
                  "\(tag): with extensions installed the puzzle shows without hover (pins \(f.visibleExtensionIDs.count))")
            c.setExtension(ids[0], pinned: true)
            c.setExtension(ids[1], pinned: true)
            f.layoutSubtreeIfNeeded()
            check(f.visibleExtensionIDs == [ids[0], ids[1]], "\(tag): two pins show without hover, in pin order")
        }
        step { [self] done in
            guard ids.count == 3 else { return done() }
            waitUntil({ self.c.extensionActions().first { $0.id == ids[1] }?.badge == "3" }, timeout: 8) {
                self.c.refreshExtensionButtons()
                self.check(self.c.extensionActions().first { $0.id == ids[1] }?.badge == "3", "\(tag): Tab Timer's badge \"3\" reaches its pinned button")
                done()
            }
        }
        // Hover doesn't move them (the pointer on its way to a pin hovers the sidebar): copy and Site Controls appear
        // to their left.
        run { [self] in
            guard ids.count == 3, let f = field(), let puzzle = f.visiblePuzzle else { return }
            let rest = puzzle.frame, pins = f.visibleExtensionIDs
            let restPins = f.subviews.compactMap { $0 as? ExtensionButton }.filter { !$0.isHidden }.map(\.frame)
            f.sidebarHovered = true
            f.layoutSubtreeIfNeeded()
            let hoverPins = f.subviews.compactMap { $0 as? ExtensionButton }.filter { !$0.isHidden }.map(\.frame)
            check(f.visiblePuzzle?.frame == rest && f.visibleExtensionIDs == pins && hoverPins == restPins,
                  "\(tag): hover leaves the puzzle and pins where they are (puzzle \(Self.p09(rest)) → \(Self.p09(f.visiblePuzzle?.frame ?? .zero)))")
            f.sidebarHovered = false
            f.layoutSubtreeIfNeeded()
        }
        var before = Set<ObjectIdentifier>()
        var anchor = NSRect.zero
        // Real input first, before any posted step installs the key-window stand-in (it swizzles NSApp.keyWindow for the
        // rest of the run, and the window then never becomes key for real clicks and keys): the puzzle, the list's pin, a pinned button, ⌘E, ⌘T "open margin" Return.
        if realInput {
            step { [self] done in
                NSApp.activate(ignoringOtherApps: true)
                c.window.makeKeyAndOrderFront(nil)
                c.setExtension(ids[safe: 2] ?? "", pinned: false)
                c.extensionsPopover?.close()
                waitUntil({ NSApp.isActive && self.c.window.isKeyWindow }, timeout: 4) {
                    self.note("\(tag) [real]: active \(NSApp.isActive), key \(self.c.window.isKeyWindow), \(self.inputBlocked ?? "input ok")")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: done)
                }
            }
            realClick("click on the puzzle") { centre(field()?.visiblePuzzle) }
            run { [self] in
                check(c.extensionsPopover?.isShown == true, "\(tag) [real]: a click on the puzzle opens the list (\(inputBlocked ?? "input ok"))")
            }
            realClick("click on Margin Notes' pin in the list") { [self] in
                guard let host = listHost(), let id = ids.first, let p = anchorPoint("extensions.pin.\(id)", in: host), let w = host.window else { return nil }
                return w.convertPoint(toScreen: p)
            }
            run { [self] in
                check(!(c.pinnedExtensionIDs.contains(ids.first ?? "")), "\(tag) [real]: a click on a pinned row's pin unpins it")
                c.extensionsPopover?.close()
                c.setExtension(ids.first ?? "", pinned: true)
                field()?.layoutSubtreeIfNeeded()
                before = childSet()
                if let b = field()?.subviews.compactMap({ $0 as? ExtensionButton }).first(where: { $0.id == ids[safe: 1] && !$0.isHidden }) {
                    anchor = screen(b)
                }
            }
            wait(0.4)
            realClick("click on Tab Timer's pinned button", settle: 0.9) { [self] in
                guard let b = field()?.subviews.compactMap({ $0 as? ExtensionButton }).first(where: { $0.id == ids[safe: 1] && !$0.isHidden }) else { return nil }
                return centre(b)
            }
            run { [self] in
                guard let panel = popupPanel(after: before) else { return check(false, "\(tag) [real]: a click on a pinned button opens its popup") }
                let (ok, how) = under(panel, anchor)
                check(ok, "\(tag) [real]: a click on Tab Timer's pinned button opens its popup under it (\(how))")
                c.closeExtensionPopup()
            }
            wait(0.4)
            realKeys(["cmd+e"], "⌘E")
            run { [self] in
                let pz = field()?.visiblePuzzle.map { screen($0) }
                let w = listHost()?.window
                check(c.extensionsPopover?.isShown == true && pz.map { w?.frame.maxY ?? .infinity <= $0.minY + 6 } == true,
                      "\(tag) [real]: ⌘E opens the list under the puzzle")
                c.extensionsPopover?.close()
                before = childSet()
                if let b = field()?.subviews.compactMap({ $0 as? ExtensionButton }).first(where: { $0.id == ids.first && !$0.isHidden }) {
                    anchor = screen(b)
                }
            }
            wait(0.3)
            realKeys(["cmd+t"], "⌘T")
            realKeys(UIDriverClient.keys(typing: "open margin") ?? [], "typing open margin", settle: 0.8)
            realKeys(["return"], "Return", settle: 1.0)
            run { [self] in
                guard let panel = popupPanel(after: before) else {
                    return check(false, "\(tag) [real]: ⌘T open margin ⏎ opens Margin Notes' popup (bar \(c.commandBar != nil), shown \(c.currentTab?.url ?? "-"))")
                }
                let (ok, how) = under(panel, anchor)
                check(ok, "\(tag) [real]: ⌘T \"open margin\" ⏎ opens Margin Notes' popup under its button (\(how))")
                c.closeExtensionPopup()
            }
            // Park the real pointer over the page, off the sidebar (it would keep the sidebar hovered).
            step { [self] done in
                let r = c.card.convert(c.card.bounds, to: nil)
                UIDriverClient.move(NSPoint(x: r.midX, y: r.midY), in: c.window) { _, _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: done)
                }
            }
            run { [self] in
                if c.commandBar != nil { c.closeCommandBar() }
                c.extensionsPopover?.close()
                c.closeExtensionPopup()
            }
            wait(0.4)
        } else {
            run { [self] in note("\(tag): real input not used (AIRC_REAL_CLICKS=1 and the UI driver, nf-check NF_ENV)") }
        }

        wait(0.4)
        capture("extaccess-01-url-field")

        // 2. ⌘E (posted): the list, anchored on the puzzle.
        run { [self] in
            guard ids.count == 3 else { return }
            Self.emulateKeyWindow(c) { [weak self] in self?.note($0) }
        }
        key("e", 14, .command)
        wait(0.6)
        step { [self] done in
            guard ids.count == 3 else { return done() }
            guard let p = c.extensionsPopover, p.isShown, let w = listHost()?.window, let puzzle = field()?.visiblePuzzle else {
                check(false, "\(tag): ⌘E opens the list (\(inputBlocked ?? "no popover"))")
                return done()
            }
            let pz = screen(puzzle)
            check(c.extensionsListAnchor?.view === puzzle && w.frame.maxY <= pz.minY + 6 && w.frame.minX <= pz.maxX && w.frame.maxX >= pz.minX,
                  "\(tag): ⌘E's list opens under the URL field's puzzle (puzzle \(Self.p09(pz)), list \(Self.p09(w.frame)))")
            captureWindow(w, name: "extaccess-02-list", rounded: 0) { done() }
        }
        // 3. Its pin button pins Quiet Reader.
        step { [self] done in
            guard ids.count == 3, let host = listHost() else { return done() }
            clickAnchor("extensions.pin.\(ids[2])", in: host) {
                self.check(self.c.pinnedExtensionIDs.contains(ids[2]), "\(tag): the list's pin button pins Quiet Reader (pins \(self.c.pinnedExtensionIDs.count))")
                self.c.extensionsPopover?.close()
                done()
            }
        }
        wait(0.3)
        // 3b. A click on the puzzle (posted through the window's event queue, so through its mouseDown): the list, not
        // the right-click menu.
        step { [self] done in
            guard ids.count == 3, let puzzle = field()?.visiblePuzzle else { return done() }
            click(at: puzzle.convert(NSPoint(x: puzzle.bounds.midX, y: puzzle.bounds.midY), to: nil), in: c.window) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.check(self.c.extensionsPopover?.isShown == true, "\(tag): a (posted) click on the puzzle opens the list")
                    self.c.extensionsPopover?.close()
                    done()
                }
            }
        }
        wait(0.3)
        // 4. A pinned button's popup under it.
        run { [self] in
            guard ids.count == 3, let f = field() else { return }
            c.closeExtensionPopup()
            c.refreshExtensionButtons()
            f.layoutSubtreeIfNeeded()
            guard let b = f.subviews.compactMap({ $0 as? ExtensionButton }).first(where: { $0.id == ids[1] && !$0.isHidden }) else {
                return check(false, "\(tag): Tab Timer's pinned button shows")
            }
            before = childSet()
            anchor = screen(b)
            b.action?(b)
        }
        wait(0.6)
        run { [self] in
            guard ids.count == 3 else { return }
            guard let panel = popupPanel(after: before) else { return check(false, "\(tag): a pinned button's popup opens") }
            let (ok, how) = under(panel, anchor)
            check(ok, "\(tag): Tab Timer's popup opens under its pinned button (\(how))")
            c.closeExtensionPopup()
        }
        wait(0.3)

        // 5. The Command Bar.
        run { [self] in
            guard ids.count == 3 else { return }
            let all = c.commandResults(for: "margin", mode: .newTab).map(\.title)
            check(all.contains("Open Margin Notes") && all.contains("Margin Notes Settings…"),
                  "\(tag): the Command Bar finds Open Margin Notes and Margin Notes Settings… (\(all.prefix(6)))")
            let list = c.commandResults(for: "extensions", mode: .newTab).map(\.title)
            check(list.first == "Extensions", "\(tag): \"extensions\" puts the Extensions list first (\(list.prefix(5)))")
            let store = c.commandResults(for: "web store", mode: .newTab).map(\.title)
            check(store.contains("Chrome Web Store"), "\(tag): \"web store\" finds Chrome Web Store (\(store.prefix(5)))")
            let turn = c.commandResults(for: "turn off quiet", mode: .newTab).map(\.title)
            check(turn.contains("Turn Off Quiet Reader"), "\(tag): \"turn off quiet\" finds Turn Off Quiet Reader (\(turn.prefix(4)))")
            guard let open = c.commandResults(for: "open margin", mode: .newTab).first(where: { $0.title == "Open Margin Notes" }) else {
                return check(false, "\(tag): Open Margin Notes ranks for \"open margin\"")
            }
            before = childSet()
            if let f = field(), let b = f.subviews.compactMap({ $0 as? ExtensionButton }).first(where: { $0.id == ids[0] && !$0.isHidden }) {
                anchor = screen(b)
            } else if let p = field()?.visiblePuzzle { anchor = screen(p) }
            c.performCommand(open.action, newTab: false)
        }
        wait(0.6)
        run { [self] in
            guard ids.count == 3 else { return }
            guard let panel = popupPanel(after: before) else { return check(false, "\(tag): Open Margin Notes opens its popup") }
            let (ok, how) = under(panel, anchor)
            check(ok, "\(tag): the Command Bar's Open Margin Notes opens its popup under its button (\(how))")
            c.closeExtensionPopup()
        }
        // An unpinned one's popup: under the puzzle.
        run { [self] in
            guard ids.count == 3 else { return }
            c.setExtension(ids[2], pinned: false)
            field()?.layoutSubtreeIfNeeded()
            guard let p = field()?.visiblePuzzle else { return check(false, "\(tag): the puzzle shows") }
            before = childSet()
            anchor = screen(p)
            c.openExtension(ids[2])
        }
        wait(0.6)
        run { [self] in
            guard ids.count == 3 else { return }
            guard let panel = popupPanel(after: before) else { return check(false, "\(tag): an unpinned extension's popup opens") }
            let (ok, how) = under(panel, anchor)
            check(ok, "\(tag): an unpinned extension's popup opens under the puzzle (\(how))")
            c.closeExtensionPopup()
        }
        wait(0.3)

        // 6. Off, on, settings, remove.
        var tabsBefore = 0
        run { [self] in
            guard ids.count == 3 else { return }
            c.setExtension(ids[2], pinned: true)
            c.extensionCommand(.turnOff, id: ids[2], name: names[2])
        }
        wait(0.6)
        run { [self] in
            guard ids.count == 3 else { return }
            let a = c.extensionActions().first { $0.id == ids[2] }
            field()?.layoutSubtreeIfNeeded()
            check(a != nil && a?.isEnabled == false && !(field()?.visibleExtensionIDs.contains(ids[2]) ?? true),
                  "\(tag): Turn Off turns Quiet Reader off in place; it stays listed, its pin hides (enabled \(a.map { "\($0.isEnabled)" } ?? "gone"))")
            let rows = c.commandResults(for: "quiet", mode: .newTab).map(\.title)
            check(rows.contains("Turn On Quiet Reader") && !rows.contains("Open Quiet Reader"),
                  "\(tag): the Command Bar then offers Turn On Quiet Reader and no Open (\(rows.prefix(4)))")
            Self.emulateKeyWindow(c) { [weak self] in self?.note($0) }
            c.showExtensions()
        }
        wait(0.6)
        step { [self] done in
            guard ids.count == 3, let w = listHost()?.window else { return done() }
            captureWindow(w, name: "extaccess-03-list-off", rounded: 0) { self.c.extensionsPopover?.close(); done() }
        }
        run { [self] in
            guard ids.count == 3 else { return }
            tabsBefore = c.store.state.tabs.count
            c.extensionCommand(.turnOn, id: ids[2], name: names[2])
        }
        wait(1)
        run { [self] in
            guard ids.count == 3 else { return }
            let on = c.extensionActions().first { $0.id == ids[2] }?.isEnabled == true
            let shownURL = c.shownTabID.flatMap { c.engineTab(for: $0)?.url?.absoluteString } ?? c.currentTab?.url ?? ""
            if on {
                check(true, "\(tag): Turn On turns Quiet Reader on in place")
            } else {
                check(shownURL.hasPrefix("chrome://extensions") && shownURL.contains(ids[2]) && c.store.state.tabs.count == tabsBefore + 1,
                      "\(tag): Turn On (no engine call yet) opens Quiet Reader's row on chrome://extensions (\(shownURL))")
                skip("\(tag): Turn On in place (the engine's enableExtension: is queued in infra/chromium/queued-engine-changes.md)")
            }
            tabsBefore = c.store.state.tabs.count
            c.extensionCommand(.settings, id: ids[0], name: names[0])
        }
        wait(1)
        run { [self] in
            guard ids.count == 3 else { return }
            let shownURL = c.shownTabID.flatMap { c.engineTab(for: $0)?.url?.absoluteString } ?? c.currentTab?.url ?? ""
            check(c.store.state.tabs.count == tabsBefore + 1 && (shownURL.contains(ids[0])),
                  "\(tag): Margin Notes Settings… opens its options or its chrome://extensions row in a new tab (\(shownURL))")
            tabsBefore = c.store.state.tabs.count
            c.extensionCommand(.remove, id: ids[2], name: names[2])
        }
        wait(0.8)
        step { [self] done in
            guard ids.count == 3 else { return done() }
            if app?.engine.canUninstallExtensions == true {
                guard let sheet = c.window.attachedSheet else { check(false, "\(tag): Remove… asks first"); return done() }
                check(true, "\(tag): Remove… asks first")
                c.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
                waitUntil({ !self.c.extensionActions().contains { $0.id == ids[2] } }, timeout: 5) {
                    self.check(!self.c.extensionActions().contains { $0.id == ids[2] } && !self.c.pinnedExtensionIDs.contains(ids[2]),
                               "\(tag): Remove removes Quiet Reader in place and drops its pin")
                    done()
                }
            } else {
                let shownURL = c.shownTabID.flatMap { c.engineTab(for: $0)?.url?.absoluteString } ?? c.currentTab?.url ?? ""
                check(c.window.attachedSheet == nil && shownURL.contains(ids[2]) && c.store.state.tabs.count == tabsBefore + 1,
                      "\(tag): Remove (no engine call yet) opens Quiet Reader's row on chrome://extensions, no sheet (\(shownURL))")
                skip("\(tag): Remove in place (the engine's uninstallExtension: is queued in infra/chromium/queued-engine-changes.md)")
                done()
            }
        }
        // Back to the test page for the rest.
        run { [self] in
            guard ids.count == 3, let t = c.store.state.tabs.values.first(where: { $0.url == url }) else { return }
            c.show(t.id, focus: false)
            c.refreshExtensionButtons()
        }
        wait(0.6)

        // 8. Another profile's Space: hover-only puzzle, the empty state.
        var home = ""
        step { [self] done in
            guard ids.count == 3, let p = try? c.profiles.createProfile(name: "Studio", emoji: "🎨", color: RGBA(hex: "7EB6D5")),
                  let s = try? c.store.createSpace(name: "Studio", icon: .emoji("🎨"), profileID: p.id, after: c.currentSpaceID) else { return done() }
            home = c.currentSpaceID
            c.switchToSpace(s.id, animated: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard let t = try? self.c.store.openTab(url: url, inSpace: s.id) else { return done() }
                self.c.reloadAll(animated: false)
                self.c.show(t.id, focus: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: done)
            }
        }
        run { [self] in
            guard ids.count == 3, let f = field() else { return }
            c.refreshExtensionButtons()
            f.sidebarHovered = false
            f.layoutSubtreeIfNeeded()
            let hidden = f.visiblePuzzle == nil && f.visibleExtensionIDs.isEmpty
            f.sidebarHovered = true
            f.layoutSubtreeIfNeeded()
            check(hidden && f.visiblePuzzle != nil, "\(tag): a profile with no extensions has the puzzle on hover only (without hover: puzzle \(!hidden ? "shown" : "hidden"), pins \(f.visibleExtensionIDs.count); space \(c.store.space(c.currentSpaceID)?.name ?? "?"), bar \(c.commandBar != nil))")
            Self.emulateKeyWindow(c) { [weak self] in self?.note($0) }
            c.showExtensions()
        }
        wait(0.6)
        step { [self] done in
            guard ids.count == 3 else { return done() }
            guard let host = listHost(), let w = host.window else { check(false, "\(tag): the empty list opens"); return done() }
            check(TestAnchors.view("extensions.empty.store", in: host) != nil, "\(tag): the empty list leads to the Chrome Web Store")
            captureWindow(w, name: "extaccess-04-empty", rounded: 0) {
                let tabs = self.c.store.state.tabs.count
                self.clickAnchor("extensions.empty.store", in: host) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        let shown = self.c.currentTab?.url ?? ""
                        self.check(self.c.store.state.tabs.count == tabs + 1 && shown.contains("chromewebstore.google.com"),
                                   "\(tag): Open Chrome Web Store opens the store in a new tab (\(shown))")
                        done()
                    }
                }
            }
        }
        run { [self] in
            field()?.sidebarHovered = false
            ExtensionTesting.onlyIDs = nil
            if !home.isEmpty { c.switchToSpace(home, animated: false) }
            server?.stop()
        }
    }

    /// A synthetic MV3 extension (ParityP09Check's popup and icon) with an options page and, for `badge`, a service
    /// worker that sets the action's badge.
    static func writeExtAccessExtension(_ folder: URL, title: String, symbol: String, badge: String?) {
        writeP09Extension(folder, title: title, symbol: symbol)
        var manifest = """
        {"manifest_version": 3, "name": "\(title)", "version": "1",
         "action": {"default_title": "\(title)", "default_popup": "popup.html", "default_icon": {"32": "icon.png"}},
         "options_page": "options.html", "icons": {"32": "icon.png"}
        """
        if let badge {
            manifest += #", "background": {"service_worker": "bg.js"}"#
            let js = "chrome.action.setBadgeText({text: \"\(badge)\"}); chrome.action.setBadgeBackgroundColor({color: \"#C2410C\"});"
            try? js.write(to: folder.appendingPathComponent("bg.js"), atomically: true, encoding: .utf8)
        }
        manifest += "}"
        try? manifest.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? "<!doctype html><meta charset=utf-8><title>\(title) options</title><body>\(title) options</body>"
            .write(to: folder.appendingPathComponent("options.html"), atomically: true, encoding: .utf8)
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
#endif
