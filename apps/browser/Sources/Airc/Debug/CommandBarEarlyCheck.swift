// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import QuartzCore

extension SnapshotRunner {
    /// `--script cbearly` (launchfix2): ⌘T and its first key moments after the launch's first idle ("interactive" +
    /// AIRC_CBEARLY_MS, default 200), before the Command Bar's menu index has run: the key takes the synchronous path.
    /// Reports the opening's and the first key's main-thread time, and whether AppKit's spelling panel was made (with
    /// launchfix2's `spell` on it must not be: Show Spelling and Grammar validates without it). Then the menu item
    /// still validates with AppKit's title, and showing the panel through it works.
    func commandBarEarlyCheck() {
        let delay = (ProcessInfo.processInfo.environment["AIRC_CBEARLY_MS"].flatMap(Double.init) ?? 200) / 1000
        step { [self] done in waitUntil({ PerfLaunch.interactiveAt != nil }, timeout: 10) { done() } }
        step { done in
            let at = PerfLaunch.interactiveAt ?? Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at.addingTimeInterval(delay).timeIntervalSinceNow)) { done() }
        }
        var open = 0.0, key = 0.0, keyFrame = 0.0
        step { [self] done in
            let after = PerfLaunch.interactiveAt.map { -$0.timeIntervalSinceNow * 1000 } ?? -1
            note(String(format: "cbearly: ⌘T %.0f ms after interactive; the index had a list: %@; spelling panel made: %@", after,
                        c.commandIndex.preparedActions() != nil ? "yes" : "no", SpellingPanelItemTarget.panelExists ? "yes" : "no"))
            FrameTiming.measure({ c.openCommandBar(mode: .newTab) }) { t in open = t.work; done() }
        }
        step { [self] done in
            guard let bar = c.commandBar else { check(false, "cbearly: the Command Bar opened"); return done() }
            FrameTiming.measure({ bar.type("a") }) { t in key = t.work; keyFrame = t.frame; done() }
        }
        run { [self] in
            let made = SpellingPanelItemTarget.panelExists
            note(String(format: "cbearly: open main %.2f ms; first key main %.2f ms, frame %.2f ms; spelling panel made: %@ (launchfix2 spell %@)",
                        open, key, keyFrame, made ? "yes" : "no", LaunchFix2.spellingPanelOnDemand ? "on" : "off"))
            check(c.commandBar?.results.isEmpty == false, "cbearly: the first key shows results")
            if LaunchFix2.spellingPanelOnDemand { check(!made, "cbearly: the first key made no spelling panel") }
        }
        // The index rebuilds while the bar's field (a text view) has the keyboard: its menu updates validate Show
        // Substitutions and Show Spelling and Grammar through the text view, which made AppKit's spell checker UI.
        run { [self] in c.commandIndex.invalidate() }
        wait(1.5)
        run { [self] in
            note("cbearly: after the index rebuilt with the bar open: spell checker UI made: \(SpellingPanelItemTarget.panelExists ? "yes" : "no"), longest slice \(String(format: "%.1f", c.commandIndex.stats.maxSliceMs)) ms")
            if LaunchFix2.spellingPanelOnDemand {
                check(!SpellingPanelItemTarget.panelExists, "cbearly: the index's menu updates with a text view first responder made no spell checker UI")
                let sub = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu?.items
                    .first { $0.title == "Substitutions" }?.submenu?.items.first { $0.action == SpellingPanelItemTarget.substitutions }
                sub?.menu?.update()
                check(sub?.title == "Show Substitutions" && sub?.isEnabled == true, "cbearly: Show Substitutions validates with its title (\(sub?.title ?? "none"), enabled \(sub?.isEnabled ?? false))")
            }
        }
        // Edit › Spelling and Grammar › Show Spelling and Grammar, with the bar's field (a text view) answering it: still
        // validates (AppKit's title), and shows the panel.
        step { [self] done in
            let item = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu?.items
                .first { $0.title == "Spelling and Grammar" }?.submenu?.items.first { $0.action == SpellingPanelItemTarget.selector }
            guard let item, let menu = item.menu else { check(false, "cbearly: Show Spelling and Grammar is in Edit › Spelling and Grammar"); return done() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [self] in
                menu.update()
                note("cbearly: Show Spelling and Grammar: “\(item.title)”, enabled \(item.isEnabled), target \(item.target.map { String(describing: type(of: $0)) } ?? "none")")
                check(item.title == "Show Spelling and Grammar", "cbearly: the item says Show Spelling and Grammar before the panel exists (\(item.title))")
                guard item.isEnabled, let i = menu.items.firstIndex(of: item) else { check(false, "cbearly: the item is enabled with the bar's field (first responder \(String(describing: c.window.firstResponder)))"); return done() }
                menu.performActionForItem(at: i)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                    let panel = NSApp.windows.first { NSStringFromClass(type(of: $0)) == "NSSpellingPanel" }
                    check(panel?.isVisible == true, "cbearly: choosing it shows the spelling panel")
                    menu.update()
                    check(item.title == "Hide Spelling and Grammar", "cbearly: with the panel on screen the item says Hide Spelling and Grammar (\(item.title))")
                    panel?.orderOut(nil)
                    c.closeCommandBar()
                    done()
                }
            }
        }
    }
}
#endif
