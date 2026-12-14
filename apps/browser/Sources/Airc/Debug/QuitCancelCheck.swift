// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit
#if canImport(AircCore)
import AircCore
#endif

/// `--script quitcancel` (checkgaps): a quit that a page's "Leave site?" (beforeunload) holds, cancelled, leaves Airc
/// fully usable, and the next quit ends normally. Covers axquit (60352832): the profile keeper (the hidden engine
/// window that keeps every profile loaded, AppDelegate.keepProfilesLoaded) is deferred to the launch's first idle
/// (launchfix2) and could be made after a quit was accepted; its widget then outlived Chromium's CloseAllWidgets and
/// ~AXPlatform's observer CHECK aborted the quit (fatal on the non-official M160 engine). The fix makes no keeper while
/// a quit is in progress, and a cancelled quit makes it again (quitCancelled).
/// Chromium build (with `--airc-test=modalDialogs`, the engine's test gate, for the dialog's state and its Cancel):
///   - two profiles, each with a page shown in the window; a synthetic loopback page that asks "Leave site?";
///   - the launch's keeper is taken out first, as when a quit comes before the deferred keeper (the axquit race);
///   - ⌘Q's quit (NSApp.terminate): the page asks; while it asks, the deferred keeper fires and must make no window;
///   - Cancel: the quit is off, a keeper holds every loaded profile again, the window, its tabs and both profiles'
///     pages work (a page script, a new tab per profile), the exit mark says running;
///   - the second quit (the handler gone, no keeper again, the deferred keeper firing during the accepted quit) ends
///     normally: an exit handler writes the last PASS line, so an abort (the axquit CHECK) or a hang leaves it out.
/// WebKit build: Airc's WebKit build doesn't ask "Leave site?" on quit; the check proves a quit with such a page open
/// ends normally (the same exit line). Synthetic loopback pages only; no accounts, devices or real sites.
extension SnapshotRunner {
    func quitCancelScenario() { QuitCancelCheck(runner: self).start() }
}

/// The last line, written by an exit handler: only a process that ends through exit() writes it (not an abort, a
/// signal or Chromium's teardown watchdog `_exit`).
enum QuitCancelExit {
    nonisolated(unsafe) static var log: String?
    nonisolated(unsafe) static var line = ""
    static func arm(log path: String, line: String) {
        Self.log = path
        Self.line = line
        atexit { QuitCancelExit.write() }
    }
    static func write() {
        guard let log, let h = FileHandle(forWritingAtPath: log) else { return }
        h.seekToEndOfFile()
        h.write(Data(("PASS " + line + "\n").utf8))
        try? h.close()
    }
}

final class QuitCancelCheck {
    let r: SnapshotRunner
    let engine: String
    var server: LocalPageServer?
    var base = ""
    var home = "", second = "", leaveTab = "", plainTab = ""
    var profileCount = 0, windowCount = 0, tabCount = 0

    init(runner: SnapshotRunner) {
        r = runner
        engine = runner.app?.engine is WebKitEngine ? "WebKit" : "Chromium"
    }

    var app: AppDelegate? { r.app }
    var c: WindowController { r.c }
    func check(_ ok: Bool, _ s: String) { r.check(ok, "quitcancel \(engine): " + s) }
    func note(_ s: String) { r.note("quitcancel \(engine): " + s) }
    func page(_ id: String) -> EngineTab? { c.engineTab(for: id) }
    var keeper: EngineWindow? { app?.windowSession.profileKeeper }
    var quitting: Bool { app?.windowSession.quitting == true }

    static let leave = "<!doctype html><title>leave</title><p>Unsaved changes</p>"
        + "<script>onbeforeunload=function(e){e.preventDefault();e.returnValue=''}</script>"
    static let plain = "<!doctype html><title>plain</title><p>A plain page</p>"

    func start() {
        setUp()
        #if canImport(AircCore)
        if let chromium = app?.engine as? ChromiumEngine {
            cancelledQuit(chromium)
            secondQuit(chromium)
            return
        }
        #endif
        webKitQuit()
    }

    // MARK: Pages and profiles

    private func setUp() {
        r.step { [self] done in
            server = LocalPageServer(pages: ["/leave": Self.leave, "/plain": Self.plain])
            server?.start { port in
                self.base = port.map { "http://127.0.0.1:\($0)" } ?? ""
                self.check(!self.base.isEmpty, "the loopback server starts")
                done()
            }
        }
        r.run { [self] in
            guard let app, !base.isEmpty else { return }
            do {
                home = c.currentSpaceID
                let p = try app.profiles.createProfile(name: "Second", emoji: "🧪", color: nil)
                second = try c.store.createSpace(name: "Second profile", profileID: p.id, after: home).id
                plainTab = try c.store.openTab(url: base + "/plain?second", inSpace: second, title: "plain").id
                c.reloadAll(animated: false)
                c.switchToSpace(second, animated: false)
                c.show(plainTab, focus: false)
            } catch { check(false, "setup (\(error))") }
        }
        r.step { [self] done in r.waitUntil({ self.page(self.plainTab)?.title == "plain" }, timeout: 15) { done() } }
        r.run { [self] in
            do {
                c.switchToSpace(home, animated: false)
                leaveTab = try c.store.openTab(url: base + "/leave", inSpace: home, title: "leave").id
                c.reloadAll(animated: false)
                c.show(leaveTab, focus: false)
            } catch { check(false, "setup (\(error))") }
        }
        r.step { [self] done in r.waitUntil({ self.page(self.leaveTab)?.title == "leave" && self.page(self.leaveTab)?.isLoading == false }, timeout: 15) {
            self.check(self.page(self.plainTab)?.title == "plain" && self.page(self.leaveTab)?.title == "leave",
                       "both profiles' pages load in the window (second profile \(self.page(self.plainTab)?.title ?? "-"), "
                       + "first \(self.page(self.leaveTab)?.title ?? "-"))")
            done()
        } }
    }

    #if canImport(AircCore)
    /// Chromium asks "Leave site?" only on a page the person touched: the activation comes from a DevTools user gesture
    /// (scripted runs never activate the app), as the dialogs check does.
    private func activate(_ chromium: ChromiumEngine) {
        r.step { [self] done in
            guard let p = page(leaveTab) else { return done() }
            chromium.devToolsCall("Runtime.evaluate", params: ["expression": "navigator.userActivation.hasBeenActive", "userGesture": true,
                                                                "returnByValue": true], in: p) { _, error in
                if let error { self.note("user activation: \(error)") }
                done()
            }
        }
    }

    /// The launch's keeper goes, as when the quit comes before launchfix2's deferred keeper: the window holds both
    /// profiles meanwhile (it used them).
    private func takeKeeperOut(_ why: String) {
        r.step { [self] done in
            r.waitUntil({ self.keeper != nil }, timeout: 8) {
                guard let app = self.app, let old = self.keeper else {
                    self.note("\(why): no keeper to take out")
                    return done()
                }
                app.windowSession.profileKeeper = nil
                _ = ChromiumRuntime.closeWindow(old)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let loaded = app.profiles.loadedProfiles.count
                    self.note("\(why): the keeper is out (\(loaded) profiles loaded, held by the window; its window visible \(old.window.isVisible))")
                    done()
                }
            }
        }
    }

    private func dialogs(_ chromium: ChromiumEngine) -> [[String: Any]] {
        page(leaveTab).map { chromium.modalDialogState(for: $0)["dialogs"] as? [[String: Any]] ?? [] } ?? []
    }

    private func cancelledQuit(_ chromium: ChromiumEngine) {
        activate(chromium)
        r.step { [self] done in
            r.waitUntil({ self.keeper != nil }, timeout: 8) {
                guard let app = self.app else { return done() }
                self.profileCount = app.profiles.loadedProfiles.count
                self.windowCount = app.controllers.count
                self.tabCount = self.c.store.todayTabs(ofSpace: self.home).count
                self.check(self.keeper != nil && self.profileCount >= 2,
                           "the launch's profile keeper is there (\(self.keeper != nil)), \(self.profileCount) profiles loaded")
                done()
            }
        }
        takeKeeperOut("first quit")
        // ⌘Q's quit (KeyMonitor.quit and the menu call NSApp.terminate).
        r.run { [self] in
            NSApp.terminate(nil)
            check(quitting, "⌘Q: the quit is in progress (quitting \(quitting))")
        }
        r.step { [self] done in
            r.waitUntil({ !self.dialogs(chromium).isEmpty }, timeout: 10) {
                let d = self.dialogs(chromium).first ?? [:]
                self.check(!self.dialogs(chromium).isEmpty, "the page asks \"Leave site?\" during the quit (wants visible \(d["wantsVisible"] ?? "-"))")
                done()
            }
        }
        // launchfix2's deferred keeper firing now (first idle + 0.25 s), as in the axquit crash.
        r.run { [self] in
            app?.keepProfilesLoaded()
            check(keeper == nil, "while the quit asks, the deferred profile keeper makes no window (axquit; keeper \(keeper == nil ? "none" : "made"))")
        }
        r.step { [self] done in
            let ok = page(leaveTab).map { chromium.cancelModalDialog(in: $0) } ?? false
            r.waitUntil({ !self.quitting && self.dialogs(chromium).isEmpty }, timeout: 6) {
                let mark = self.app?.store?.localValue(AppDelegate.exitMarkKey)
                self.check(ok && !self.quitting && mark == PreviousExit.running.rawValue,
                           "Cancel (Stay): the quit is called off (handler \(ok), quitting \(self.quitting), exit mark \(mark ?? "-"))")
                done()
            }
        }
        r.step { [self] done in
            r.waitUntil({ self.keeper != nil }, timeout: 4) {
                guard let app = self.app else { return done() }
                let loaded = app.profiles.loadedProfiles.count
                self.check(self.keeper != nil && loaded == self.profileCount,
                           "after Cancel a profile keeper holds the loaded profiles again (keeper \(self.keeper != nil), profiles \(self.profileCount) → \(loaded))")
                done()
            }
        }
        r.wait(0.8)
        // Airc is fully usable: the window, its tabs, both profiles' pages.
        r.run { [self] in
            guard let app else { return }
            let open = page(leaveTab).map { !$0.isClosed } ?? false
            check(app.controllers.count == windowCount && c.window.isVisible && c.store.todayTabs(ofSpace: home).count == tabCount
                  && open && page(leaveTab)?.url?.path == "/leave" && c.shownTabID == leaveTab,
                  "the window stays as it was (windows \(windowCount) → \(app.controllers.count), visible \(c.window.isVisible), "
                  + "tabs \(tabCount) → \(c.store.todayTabs(ofSpace: home).count), page open \(open), shown \(c.shownTabID == leaveTab))")
        }
        r.step { [self] done in
            guard let p = page(leaveTab) else { check(false, "the asking page runs scripts (no page)"); return done() }
            p.evaluate("6*7") { v in
                self.check((v as? NSNumber)?.intValue == 42, "the page that asked still runs scripts (\(v.map { "\($0)" } ?? "nil"))")
                done()
            }
        }
        var fresh = "", freshSecond = ""
        r.run { [self] in
            do {
                fresh = try c.store.openTab(url: base + "/plain?after", inSpace: home, title: "plain").id
                c.reloadAll(animated: false)
                c.show(fresh, focus: false)
            } catch { check(false, "new tab (\(error))") }
        }
        r.step { [self] done in r.waitUntil({ self.page(fresh)?.title == "plain" }, timeout: 10) {
            self.check(self.page(fresh)?.title == "plain", "a new tab opens and loads (\(self.page(fresh)?.title ?? "no page"))")
            done()
        } }
        r.run { [self] in
            do {
                freshSecond = try c.store.openTab(url: base + "/plain?second-after", inSpace: second, title: "plain").id
                c.switchToSpace(second, animated: false)
                c.show(freshSecond, focus: false)
            } catch { check(false, "second profile tab (\(error))") }
        }
        r.step { [self] done in r.waitUntil({ self.page(freshSecond)?.title == "plain" }, timeout: 10) {
            let old = self.page(self.plainTab).map { !$0.isClosed } ?? false
            self.check(self.page(freshSecond)?.title == "plain" && old,
                       "the second profile still works: a new tab loads (\(self.page(freshSecond)?.title ?? "no page")), its first page open (\(old))")
            done()
        } }
        r.run { [self] in
            c.switchToSpace(home, animated: false)
            c.show(leaveTab, focus: false)
        }
        r.wait(0.8)
    }

    private func secondQuit(_ chromium: ChromiumEngine) {
        // The page lets the quit through now; no keeper again, as in the axquit race.
        r.step { [self] done in
            guard let p = page(leaveTab) else { return done() }
            p.evaluate("onbeforeunload=null;1") { _ in done() }
        }
        takeKeeperOut("second quit")
        r.step { [self] _ in
            QuitCancelExit.arm(log: r.dir.appendingPathComponent("log.txt").path,
                               line: "quitcancel \(engine): the second quit ends normally (exit handlers ran; no abort, no hang)")
            r.beginQuitByHand()
            NSApp.terminate(nil)
            // launchfix2's deferred keeper firing during the accepted quit: no window may be made now.
            app?.keepProfilesLoaded()
            check(quitting && keeper == nil, "the second quit is accepted (\(quitting)) and the deferred keeper firing during it makes no window "
                  + "(keeper \(keeper == nil ? "none" : "made"))")
            r.beginQuitByHand()   // the log on disk before the engine's teardown
            for t in [0.3, 0.8, 1.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { [self] in
                    app?.keepProfilesLoaded()
                    if keeper != nil {
                        check(false, String(format: "the deferred keeper %.2f s into the accepted quit made a window (axquit)", t))
                        r.beginQuitByHand()
                    }
                }
            }
            // No done(): the app is quitting.
        }
    }
    #endif

    // MARK: WebKit

    private func webKitQuit() {
        r.wait(0.5)
        r.step { [self] _ in
            QuitCancelExit.arm(log: r.dir.appendingPathComponent("log.txt").path,
                               line: "quitcancel \(engine): the quit with a \"Leave site?\" page open ends normally (exit handlers ran; no abort, no hang)")
            note("⌘Q with a page that has a beforeunload handler (Airc's WebKit build doesn't ask on quit)")
            r.beginQuitByHand()
            NSApp.terminate(nil)   // AppKit's quit: exits inside this call
        }
    }
}
#endif
