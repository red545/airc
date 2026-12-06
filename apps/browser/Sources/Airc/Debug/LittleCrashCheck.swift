// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// `--script littlecrash`, both engines (artifacts/littlecrash/REPORT.md): Little Airc windows opened by links from
/// other apps (a real GURL Apple event to the app) and closed again while a background queue holds the last reference
/// to the window's controller. Before the fix, that queue freed the controller, its Chromium window with it, and the
/// engine trapped (bgsuite's fullscreen-exit `little` case, 3 and 4 Dec). Rounds alternate:
///   - page server: as the fullscreen-exit check did, the loopback server's ready callback captures the window; the
///     window is closed, then the server stopped (its listener lets the callback go on the listener's queue);
///   - callback: a block on a utility queue holds the controller and lets it go after the window has closed.
/// Each round asserts the controller is gone afterwards (nothing leaks) and, for callback rounds, that its window
/// objects were handed to the main thread. AIRC_LITTLECRASH_LEGACY=1 is the old behaviour (crashes on Chromium), `guard`
/// and `server` turn off one half of the fix (MainThreadRelease.legacy); AIRC_LITTLECRASH_ROUNDS (default 12) sets the
/// number of rounds, AIRC_LITTLECRASH_KINDS=server or callback runs only that kind.
extension SnapshotRunner {
    func littleCrashScenario() {
        let env = ProcessInfo.processInfo.environment
        let rounds = Int(env["AIRC_LITTLECRASH_ROUNDS"] ?? "") ?? 12
        let kinds = env["AIRC_LITTLECRASH_KINDS"] ?? "both"
        let engineName = app?.engine is WebKitEngine ? "webkit" : "chromium"
        let page = "<title>little crash</title><p>Little Airc round page</p>"
        run { [self] in
            note("littlecrash \(engineName): \(rounds) rounds (\(kinds)), legacy hand-off \(MainThreadRelease.legacy), "
                 + "legacy page server \(MainThreadRelease.legacyServer)")
            app?.settingsWindow?.window.orderOut(nil)
            app?.settings.values.externalLinks = .littleArc
        }
        waitForPage()
        closeLittleArcs()
        var handedBefore = 0
        var callbackRounds = 0
        run { handedBefore = MainThreadRelease.handedOff }
        for round in 0..<rounds {
            if kinds == "server" || (kinds != "callback" && round % 2 == 0) {
                step { [self] done in littleCrashServerRound(round, page: page, engine: engineName, done) }
            } else {
                callbackRounds += 1
                step { [self] done in littleCrashCallbackRound(round, page: page, engine: engineName, done) }
            }
        }
        run { [self] in
            let handed = MainThreadRelease.handedOff - handedBefore
            note("littlecrash \(engineName): window owners released off main and handed to main: \(handed)")
            if !MainThreadRelease.legacy {
                check(handed >= callbackRounds,
                      "littlecrash \(engineName): every background callback that held the last reference handed the window to main "
                      + "(\(handed) hand-offs for \(callbackRounds) callback rounds)")
            }
        }
    }

    /// The fullscreen-exit pattern: the server's ready callback opens the window and keeps it.
    private func littleCrashServerRound(_ round: Int, page: String, engine: String, _ done: @escaping () -> Void) {
        final class Holder { var little: LittleArcController? }
        let holder = Holder()
        weak var watched: LittleArcController?
        var server = LocalPageServer(pages: ["/little": page])
        let name = "littlecrash \(engine) round \(round + 1) (page server)"
        guard server != nil else { check(false, "\(name): the loopback server starts"); return done() }
        // Failures here only report: the wait below ends the round.
        server?.start { port in
            guard let port else { return self.check(false, "\(name): the loopback server starts") }
            let failure = Self.sendGetURLEvent(URL(string: "http://127.0.0.1:\(port)/little?r=\(round)")!)
            if let failure { return self.check(false, "\(name): the GURL Apple event is sent: \(failure)") }
            // The callback captures the window, as the check's did (released on main after this call since the fix).
            self.waitUntil({ self.loadedLittleArc() != nil }, timeout: 8) {
                holder.little = self.loadedLittleArc()
                watched = holder.little
            }
        }
        waitUntil({ watched != nil }, timeout: 9) {
            guard let l = watched else { self.check(false, "\(name): the link opens a Little Airc window with its page"); return done() }
            l.closeWindow()
            self.waitUntil({ self.app?.littleArcs.contains { $0 === watched } != true }, timeout: 4) {
                server?.stop()
                server = nil
                self.littleCrashSettled(name, watched: { watched }, done)
            }
        }
    }

    /// A background callback holds the controller and lets it go after the window has closed.
    private func littleCrashCallbackRound(_ round: Int, page: String, engine: String, _ done: @escaping () -> Void) {
        weak var watched: LittleArcController?
        var server = LocalPageServer(pages: ["/little": page])
        let name = "littlecrash \(engine) round \(round + 1) (background callback)"
        guard server != nil else { check(false, "\(name): the loopback server starts"); return done() }
        server?.start { port in
            guard let port else { self.check(false, "\(name): the loopback server starts"); return done() }
            let failure = Self.sendGetURLEvent(URL(string: "http://127.0.0.1:\(port)/little?r=\(round)")!)
            if let failure { self.check(false, "\(name): the GURL Apple event is sent: \(failure)"); return done() }
            self.waitUntil({ self.loadedLittleArc() != nil }, timeout: 8) {
                guard let l = self.loadedLittleArc() else {
                    self.check(false, "\(name): the link opens a Little Airc window with its page"); return done()
                }
                watched = l
                let closed = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .utility).async { [l] in
                    closed.wait()
                    withExtendedLifetime(l) {}   // the last reference goes here, off main
                }
                l.closeWindow()
                self.waitUntil({ self.app?.littleArcs.contains { $0 === watched } != true }, timeout: 4) {
                    server?.stop()
                    server = nil
                    // Main's own references (the engine's close, AppKit's) settle first.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        closed.signal()
                        self.littleCrashSettled(name, watched: { watched }, done)
                    }
                }
            }
        }
    }

    /// The newest Little Airc window once its page has loaded.
    private func loadedLittleArc() -> LittleArcController? {
        guard let l = app?.littleArcs.last, l.page?.title == "little crash", l.page?.isLoading == false else { return nil }
        return l
    }

    private func littleCrashSettled(_ name: String, watched: @escaping () -> LittleArcController?, _ done: @escaping () -> Void) {
        waitUntil({ watched() == nil }, timeout: 3) {
            self.check(watched() == nil, "\(name): opened by a link, closed, and its controller freed with the app still running")
            done()
        }
    }
}
#endif
