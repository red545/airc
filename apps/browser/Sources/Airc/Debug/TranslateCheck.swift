// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
#if canImport(AircCore)
import AircCore
#endif

/// translate: "Translate to English" / "Show Original" in the page's context menu (PageTranslation.swift), on a German
/// and an English page served from 127.0.0.1. A local fake translator stands in for Apple's (no download prompt, no
/// network, the same on every Mac); language detection is the real one (NaturalLanguage, on the Mac).
/// Chromium: right-clicks through DevTools Input.dispatchMouseEvent with `--airc-test=contextMenu` (the engine hands the
/// menu to the app, like paritycontextmenu). WebKit: a posted right mouse-down, WebKit's own menu, then the item's action.
/// With AIRC_REAL_KEYS=1 (a dedicated session; Chromium without the contextMenu flag): real driver ⌃-clicks and keys
/// through each engine's native menu instead (translateRealPick).
/// Run: `--script translate`, both engines.
extension SnapshotRunner {
    final class FakePageTranslator: PageTextTranslating {
        static let words = [
            "Willkommen in unserem kleinen Laden": "Welcome to our little shop",
            "Wir verkaufen frisches Brot, Kuchen und Kaffee. Unsere Bäckerei ist jeden Tag ab sieben Uhr geöffnet.":
                "We sell fresh bread, cake and coffee. Our bakery is open every day from seven o'clock.",
            "Bitte bestellen Sie Ihre Torte mindestens zwei Tage vorher, damit wir genug Zeit haben.":
                "Please order your cake at least two days ahead, so that we have enough time.",
            "Zu unseren Öffnungszeiten": "Our opening hours",
            "Neue Angebote gibt es jeden Freitag.": "New offers every Friday.",
        ]
        private(set) var seen: [String] = []
        func translate(_ texts: [String]) async throws -> [String?] {
            seen += texts
            return texts.map { Self.words[$0] ?? "[en] " + $0 }
        }
    }

    static let translateGerman = """
        <!doctype html><html lang="de"><head><meta charset="utf-8"><title>Seite auf Deutsch</title>
        <style>html,body{margin:0;min-height:100vh;font:17px -apple-system,sans-serif}main{padding:24px 32px;max-width:640px}
        #link{position:absolute;left:32px;top:420px;width:320px;height:40px;display:block}</style></head><body><main id="m">
        <h1 id="h">Willkommen in unserem kleinen Laden</h1>
        <p id="p1">Wir verkaufen frisches Brot, Kuchen und Kaffee. Unsere Bäckerei ist jeden Tag ab sieben Uhr geöffnet.</p>
        <p id="p2">Bitte bestellen Sie Ihre Torte mindestens zwei Tage vorher, damit wir genug Zeit haben.</p>
        <p id="keep" translate="no">Bäckerei Sonnenschein</p>
        <pre id="code">var brot = 1;</pre>
        </main><a id="link" href="/dest">Zu unseren Öffnungszeiten</a></body></html>
        """
    static let translateEnglish = """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>English page</title>
        <style>html,body{margin:0;min-height:100vh;font:17px -apple-system,sans-serif}main{padding:24px 32px}</style></head>
        <body><main><h1>Welcome to our small shop</h1><p>We sell fresh bread, cakes and coffee every single day of the week,
        and our bakery opens at seven in the morning.</p></main></body></html>
        """

    /// The fixture's texts, in page order: h1, two paragraphs, translate="no", <pre>, the link, the late paragraph.
    static let translateReadScript = """
        (function(){function t(id){var e=document.getElementById(id);return e?e.textContent:null}
        return {h:t('h'),p1:t('p1'),p2:t('p2'),keep:t('keep'),code:t('code'),link:t('link'),late:t('late'),
        lang:document.documentElement.getAttribute('lang'),state:!!globalThis[Symbol.for('airc.translate')]}})()
        """

    func translateScenario() {
        let engineName = (app?.engine.name ?? "?").hasPrefix("Chromium") ? "Chromium" : "WebKit"
        let label = "translate \(engineName)"
        let fake = FakePageTranslator()
        var server: LocalPageServer?, port: UInt16 = 0
        var tabID = ""
        let page = { self.c.engineTab(for: tabID) }
        var read: [String: Any] = [:]
        var labels: [String]?
        let item = "Translate to English"

        func open(_ path: String, _ done: @escaping () -> Void) {
            guard let tab = try? c.store.openTab(url: "http://127.0.0.1:\(port)\(path)", inSpace: c.currentSpaceID) else {
                check(false, "\(label): open \(path)"); return done()
            }
            tabID = tab.id; c.reloadAll(animated: false); c.show(tab.id, focus: false)
            // The language is learned when the shown page finishes loading: reload once it shows, so that happens.
            waitUntil({ page()?.isLoading == false && page()?.url?.path == path }, timeout: 15) {
                page()?.reload()
                self.waitUntil({ page().map { p in PageTranslation.shared.testDetected(p) != nil } ?? false },
                               timeout: 15) { done() }
            }
        }
        func readPage(_ done: @escaping () -> Void) {
            guard let tab = page() else { read = [:]; return done() }
            tab.evaluate(Self.translateReadScript) { value in read = value as? [String: Any] ?? [:]; done() }
        }
        func menu(link: Bool, pick: String?, _ done: @escaping () -> Void) {
            labels = nil
            guard let tab = page() else { check(false, "\(label): no tab"); return done() }
            tab.evaluate("[innerWidth, innerHeight]") { value in
                let size = (value as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
                let x = link ? 60.0 : max(40, (size.first ?? 800) - 60), y = link ? 440.0 : max(40, (size.last ?? 600) - 60)
                // Let the menu close (and WebKit's tracking end) before anything else, as paritycontextmenu waits.
                func attempt(_ left: Int) {
                    self.translateMenu(tab, x: x, y: y, pick: pick) { titles in
                        // No menu at all (the first DevTools right-click after a load can be lost): try once more.
                        if titles == nil, left > 0 {
                            self.note("\(label): no menu, retrying the right-click once")
                            return DispatchQueue.main.asyncAfter(deadline: .now() + 1) { attempt(left - 1) }
                        }
                        labels = titles
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { done() }
                    }
                }
                attempt(1)
            }
        }
        func translatedJob() -> PageTranslation.Job? {
            PageTranslation.shared.testJobs.first
        }

        run {
            PageTranslation.testTranslator = fake
            PageTranslation.testTarget = "en"
        }
        step { [self] done in
            server = LocalPageServer(pages: ["/de": Self.translateGerman, "/en": Self.translateEnglish,
                                             "/dest": "<title>dest</title><p>dest</p>"])
            server?.start { p in
                guard let p else { self.check(false, "\(label): loopback server"); return done() }
                port = p; done()
            }
        }

        if UIDriverClient.requested {
            // Real input (AIRC_REAL_KEYS=1, a dedicated session; Chromium without --airc-test=contextMenu, so its menu
            // is the native one): ⌃-click, then ↓ to the item and Return, for Translate and for Show Original.
            step { done in open("/de", done) }
            translateRealPick(item, label: label, tab: page)
            step { [self] done in waitUntil({ translatedJob()?.translated == true }, timeout: 10) { done() } }
            step { done in readPage(done) }
            run { [self] in
                check(read["h"] as? String == "Welcome to our little shop" && read["link"] as? String == "Our opening hours",
                      "\(label) real: the page is translated (\(read["h"] ?? "nil"))")
            }
            capture("translate-real-\(engineName.lowercased())")
            translateRealPick(PageTranslation.showOriginalTitle, label: label, tab: page)
            wait(0.4)
            step { done in readPage(done) }
            run { [self] in
                check(read["h"] as? String == "Willkommen in unserem kleinen Laden" && translatedJob() == nil,
                      "\(label) real: Show Original restores the page")
                PageTranslation.testTranslator = nil
                PageTranslation.testTarget = nil
                server?.stop(); finish()
            }
            return
        }

        // An English page: its language is found, and the menu has no translate item.
        step { done in open("/en", done) }
        step { [self] done in
            let found = page().flatMap { p in PageTranslation.shared.testDetected(p) } ?? nil
            check(found.map { PageTranslation.sameLanguage($0, "en") } == true, "\(label): English page detected as en (\(found ?? "nil"))")
            menu(link: false, pick: nil, done)
        }
        run { [self] in
            check(labels != nil, "\(label): English page menu opened")
            check(labels?.contains("Capture") == true && labels?.contains(item) == false, "\(label): no “\(item)” on an English page (\(labels ?? []))")
        }

        // A German page: found as German, the item on the page's menu, not on a link's.
        step { done in open("/de", done) }
        step { [self] done in
            let found = page().flatMap { p in PageTranslation.shared.testDetected(p) } ?? nil
            check(found.map { PageTranslation.sameLanguage($0, "de") } == true, "\(label): German page detected as de (\(found ?? "nil"))")
            menu(link: true, pick: nil, done)
        }
        run { [self] in check(labels != nil && labels?.contains(item) == false, "\(label): no “\(item)” on a link's menu (\(labels ?? []))") }
        step { done in menu(link: false, pick: item, done) }
        run { [self] in check(labels?.contains(item) == true, "\(label): “\(item)” on the German page's menu (\(labels ?? []))") }
        step { [self] done in waitUntil({ translatedJob()?.translated == true }, timeout: 10) { done() } }
        step { done in readPage(done) }
        run { [self] in
            let words = FakePageTranslator.words
            check(translatedJob()?.translated == true, "\(label): translation finished")
            check(read["h"] as? String == words["Willkommen in unserem kleinen Laden"], "\(label): heading translated (\(read["h"] ?? "nil"))")
            check((read["p1"] as? String)?.hasPrefix("We sell fresh bread") == true && (read["p2"] as? String)?.hasPrefix("Please order") == true,
                  "\(label): paragraphs translated")
            check(read["link"] as? String == "Our opening hours", "\(label): link text translated")
            check(read["keep"] as? String == "Bäckerei Sonnenschein" && read["code"] as? String == "var brot = 1;",
                  "\(label): translate=\"no\" and <pre> left alone")
            check(!fake.seen.contains("Bäckerei Sonnenschein") && !fake.seen.contains("var brot = 1;") && !fake.seen.contains("Seite auf Deutsch"),
                  "\(label): skipped text never reaches the translator")
            check(read["lang"] as? String == "en", "\(label): <html lang> is the target while translated")
            check(c.toast.shownText == "Translated from German" && c.toast.actionButton?.title == PageTranslation.showOriginalTitle,
                  "\(label): toast “Translated from German” with Show Original (\(c.toast.shownText ?? "hidden"))")
        }
        capture("translate-translated-\(engineName.lowercased())")

        // Text the page adds later is translated too.
        step { [self] done in
            page()?.evaluate("var p=document.createElement('p');p.id='late';p.textContent='Neue Angebote gibt es jeden Freitag.';document.getElementById('m').appendChild(p);true") { _ in
                func translated() -> Bool { read["late"] as? String == "New offers every Friday." }
                func poll(_ left: Int) {
                    readPage {
                        if translated() || left == 0 { return done() }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { poll(left - 1) }
                    }
                }
                poll(32)
            }
        }
        run { [self] in check(read["late"] as? String == "New offers every Friday.", "\(label): text added later is translated (\(read["late"] ?? "nil"))") }

        // The menu now says Show Original, which puts the page's own text back without a reload.
        step { done in menu(link: false, pick: PageTranslation.showOriginalTitle, done) }
        run { [self] in
            check(labels?.contains(PageTranslation.showOriginalTitle) == true && labels?.contains(item) == false,
                  "\(label): translated page's menu has Show Original only (\(labels ?? []))")
        }
        wait(0.4)
        step { done in readPage(done) }
        run { [self] in
            check(read["h"] as? String == "Willkommen in unserem kleinen Laden" && read["late"] as? String == "Neue Angebote gibt es jeden Freitag."
                  && read["link"] as? String == "Zu unseren Öffnungszeiten", "\(label): Show Original restores the text (\(read["h"] ?? "nil"))")
            check(read["lang"] as? String == "de" && read["state"] as? Bool == false, "\(label): Show Original restores lang and removes the page state")
            check(translatedJob() == nil, "\(label): no translation job after Show Original")
        }
        capture("translate-original-\(engineName.lowercased())")
        step { done in menu(link: false, pick: item, done) }
        run { [self] in check(labels?.contains(item) == true, "\(label): “\(item)” is back after Show Original") }

        // The toast's Show Original does the same.
        step { [self] done in waitUntil({ translatedJob()?.translated == true && c.toast.actionButton != nil }, timeout: 10) { done() } }
        run { [self] in
            check(translatedJob()?.translated == true && c.toast.actionButton != nil, "\(label): translated again, toast has Show Original")
            c.toast.actionButton?.performClick(nil)
        }
        wait(0.4)
        step { done in readPage(done) }
        run { [self] in
            check(read["h"] as? String == "Willkommen in unserem kleinen Laden" && translatedJob() == nil,
                  "\(label): the toast's Show Original restores the page")
        }

        // A reload shows the original page and ends the translation (as in Chrome).
        step { done in menu(link: false, pick: item, done) }
        step { [self] done in waitUntil({ translatedJob()?.translated == true }, timeout: 10) { done() } }
        run { [self] in check(translatedJob()?.translated == true, "\(label): translated before the reload") }
        step { [self] done in
            page()?.reload()
            waitUntil({ page()?.isLoading == false }, timeout: 10) {
                self.waitUntil({ translatedJob() == nil }, timeout: 5) { done() }
            }
        }
        step { done in readPage(done) }
        run { [self] in
            check(translatedJob() == nil && read["h"] as? String == "Willkommen in unserem kleinen Laden",
                  "\(label): a reload ends the translation")
        }

        run { [self] in
            PageTranslation.testTranslator = nil
            PageTranslation.testTarget = nil
            server?.stop(); finish()
        }
    }

    /// Real input: a driver ⌃-click on an empty part of the page opens the engine's native menu; real ↓ keys move to
    /// `title` and Return picks it. The menu's tracking loop holds the main queue, so the keys go from a background queue
    /// and the menu is read on the main run loop (as paritylinkspaces does).
    func translateRealPick(_ title: String, label: String, tab: @escaping () -> EngineTab?) {
        var point: NSPoint?
        step { [self] done in
            point = nil
            c.root.layoutSubtreeIfNeeded()
            guard let view = tab()?.view else { return done() }
            tab()?.evaluate("[innerWidth - 60, innerHeight - 60]") { v in
                if let xy = (v as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), xy.count == 2 {
                    point = view.convert(NSPoint(x: xy[0], y: view.isFlipped ? xy[1] : Double(view.bounds.height) - xy[1]), to: nil)
                }
                done()
            }
        }
        wait(0.6)
        uiCase(window: { self.c.window }) {
            step { [self] done in
                guard let p = point else { check(false, "\(label) real: the page is on screen"); return done() }
                uiAttempt?.point = p
                var trace: [String] = [], opened: NSMenu?, token: NSObjectProtocol?, finished = false
                func onMain<T>(_ body: @escaping () -> T) -> T? {
                    var value: T?
                    let sem = DispatchSemaphore(value: 0)
                    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { value = body(); sem.signal() }
                    CFRunLoopWakeUp(CFRunLoopGetMain())
                    return sem.wait(timeout: .now() + 2) == .success ? value : nil
                }
                func key(_ combo: String) -> Bool {
                    let pr = Process()
                    pr.executableURL = URL(fileURLWithPath: UIDriverClient.path)
                    pr.arguments = ["--json", "--key", combo]
                    var env = ProcessInfo.processInfo.environment
                    env.removeValue(forKey: "CFFIXED_USER_HOME")
                    pr.environment = env
                    let pipe = Pipe()
                    pr.standardOutput = pipe; pr.standardError = pipe
                    guard (try? pr.run()) != nil else { return false }
                    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    pr.waitUntilExit()
                    Thread.sleep(forTimeInterval: 0.15)
                    return pr.terminationStatus == 0 && out.replacingOccurrences(of: " ", with: "").contains("\"ok\":true")
                }
                func finish(_ picked: Bool) {
                    DispatchQueue.main.async {
                        guard !finished else { return }
                        finished = true
                        if let token { NotificationCenter.default.removeObserver(token) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            self.note("\(label) real: keys \(trace.joined(separator: " "))")
                            self.check(picked, "\(label) real: ⌃-click opens the page menu with “\(title)”, and real ↓ Return pick it")
                            done()
                        }
                    }
                }
                token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                    guard opened == nil, let m = n.object as? NSMenu, m.supermenu == nil else { return }
                    opened = m
                    DispatchQueue.global(qos: .userInitiated).async {
                        var picked = false
                        Thread.sleep(forTimeInterval: 0.4)   // WebKit adds Airc's items as tracking begins
                        let titles: String?? = onMain { m.items.filter { !$0.isSeparatorItem }.map(\.title).joined(separator: "|") }
                        trace.append("[" + ((titles ?? nil) ?? "?") + "]")
                        defer { if !picked { _ = key("esc") }; finish(picked) }
                        guard (onMain { m.items.contains { $0.title == title } } ?? false) else { return }
                        for _ in 0..<40 {
                            guard key("down") else { trace.append("down failed"); return }
                            let h: String?? = onMain { m.highlightedItem?.title }
                            trace.append("↓" + ((h ?? nil) ?? "-"))
                            if (h ?? nil) == title { picked = key("return"); trace.append("⏎"); return }
                        }
                    }
                }
                UIDriverClient.click(p, in: c.window, mods: "ctrl") { ok, output in
                    if !ok { self.check(false, "\(label) real: driver ⌃-click (\(output))") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        guard opened == nil else { return }
                        trace.append("no menu opened")
                        DispatchQueue.global().async { _ = key("esc"); finish(false) }
                    }
                }
            }
        }
    }

    /// Opens the page's context menu at (x, y) in page points; hands back its enabled titles (nil when none showed)
    /// and runs `pick` from it when present.
    func translateMenu(_ tab: EngineTab, x: Double, y: Double, pick: String?, _ result: @escaping ([String]?) -> Void) {
        var observed: [String]?
        #if canImport(AircCore)
        if let cr = tab as? ChromiumTab, let engine = app?.engine as? ChromiumEngine {
            cr.testPageMenu = { menu in
                let items = menu["items"] as? [[String: Any]] ?? []
                observed = items.filter { $0["enabled"] as? Bool == true }.compactMap { $0["label"] as? String }
                guard let pick, let item = items.first(where: { $0["label"] as? String == pick }), let command = item["id"] else { return nil }
                return ["command": command]
            }
            let press: [String: Any] = ["type": "mousePressed", "x": x, "y": y, "button": "right", "clickCount": 1]
            var release = press
            release["type"] = "mouseReleased"
            engine.devToolsCall("Input.dispatchMouseEvent", params: press, in: tab) { _, _ in
                engine.devToolsCall("Input.dispatchMouseEvent", params: release, in: tab) { _, _ in
                    self.waitUntil({ observed != nil }, timeout: 5) { cr.testPageMenu = nil; result(observed) }
                }
            }
            return
        }
        #endif
        guard let wk = tab as? WebKitTab, let view = wk.webView as? PageMenuWebView else { return result(nil) }
        view.testMenuOpened = { menu in
            observed = menu.items.filter { $0.isEnabled && !$0.isSeparatorItem }.map(\.title)
            DispatchQueue.main.async {
                menu.cancelTracking()
                if let pick, let item = menu.items.first(where: { $0.title == pick }), let selector = item.action {
                    NSApp.sendAction(selector, to: item.target, from: item)
                }
            }
        }
        let point = view.convert(NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y), to: nil)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: c.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let cancellation = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { menu.cancelTracking() }
        }
        DispatchQueue.main.async { self.c.window.sendEvent(event) }
        waitUntil({ observed != nil }, timeout: 5) {
            NotificationCenter.default.removeObserver(cancellation)
            view.testMenuOpened = nil
            result(observed)
        }
    }
}
#endif
