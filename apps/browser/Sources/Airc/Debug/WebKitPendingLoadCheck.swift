// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import Darwin

/// `--script wkpendingload` (WebKit): a page whose web content process ends before its navigation commits opens that
/// navigation again, once, instead of reload() (tailreds8: 0.1.71's tail, WebKit's GPU process hung three times, WebKit
/// ended the pages' processes, and two agent task pages stayed about:blank: reload() had nothing to reload).
/// A loopback fixture answers /slow and /b after 3 s; the check SIGKILLs the page's own web content process while that
/// request is in flight (the provisional load), the way WebKit ended it:
///   first     a new tab's first navigation: the page ends on /slow (old code: about:blank, nothing to reload);
///   next      from a loaded /a to /b: the page ends on /b, not /a again (old code: /a reloaded);
///   once      the retry's process is ended too: no third request (no loop), the page doesn't hang;
///   person    the Task Manager's End Process during a load: no new request (a person's end isn't retried).
/// AIRC_WK_PENDING_RELOAD_OFF=1 is the old reload() for an A/B: first and next fail there.
extension SnapshotRunner {
    func webKitPendingLoadScenario() {
        let tag = "wkpendingload"
        guard app?.engine is WebKitEngine else {
            note("SKIP \(tag): WebKit engine only (the fix is WebKitTab's)")
            return
        }
        let lock = NSLock()
        var hits: [String] = []
        var server: LocalPageServer?
        var port: UInt16 = 0
        func count(_ path: String) -> Int { lock.withLock { hits.filter { $0 == path }.count } }
        func page() -> WebKitTab? { c.shownTabID.flatMap { c.engineTab(for: $0) } as? WebKitTab }
        func path() -> String { page()?.url?.path ?? "(blank)" }
        func killProcess() -> String {
            guard let t = page(), case .process(let pid) = t.developerProcess else { return "no process" }
            return kill(pid, SIGKILL) == 0 ? "killed \(pid)" : "kill \(pid) failed"
        }
        func marker(_ done: @escaping (String) -> Void) {
            guard let t = page() else { return done("no page") }
            t.evaluate("document.body ? document.body.dataset.fixture || '' : ''") { v in done(v as? String ?? "nil") }
        }
        let retries = WebKitTab.retriesPendingLoad

        step { [self] done in
            server = LocalPageServer(pages: [:])
            server?.requestHandler = { req in
                lock.withLock { hits.append(req.path) }
                let body: (String) -> String = { "<!doctype html><title>\($0)</title><body data-fixture=\"\($0)\"><p>\($0)</p></body>" }
                switch req.path {
                case "/slow": return .init(body: body("slow"), delay: 3)
                case "/b": return .init(body: body("b"), delay: 3)
                case "/c": return .init(body: body("c"), delay: 3)
                case "/a": return .init(body: body("a"))
                default: return .init(status: "404 Not Found", body: "")
                }
            }
            server?.start { p in port = p ?? 0; done() }
        }
        run { [self] in
            check(port != 0, "\(tag): the fixture server listens")
            note("\(tag): pending load retry \(retries ? "on" : "OFF (AIRC_WK_PENDING_RELOAD_OFF=1)")")
        }
        func url(_ p: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(p)")! }
        /// Kill the page's process once `p`'s request number `n` is in flight.
        func killDuring(_ p: String, _ n: Int, _ what: String) {
            step { [self] done in
                waitUntil({ count(p) >= n }, timeout: 8) { [self] in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                        note("\(tag) \(what): \(p) request \(count(p)) in flight, page process \(killProcess())")
                        done()
                    }
                }
            }
        }

        // first: a new tab's first navigation.
        run { [self] in c.navigate(to: url("/slow"), newTab: true) }
        killDuring("/slow", 1, "first")
        step { [self] done in
            waitUntil({ path() == "/slow" && page()?.isLoading == false }, timeout: 10) {
                marker { m in
                    self.check(path() == "/slow" && m == "slow",
                               "\(tag) first: a new tab's first page whose process ended mid-load ends on it (\(path()), “\(m)”, /slow asked \(count("/slow"))×)")
                    done()
                }
            }
        }

        // next: from /a to /b.
        run { [self] in if let t = page() { c.engineWindow.load(url("/a"), in: t) } }
        step { [self] done in waitUntil({ path() == "/a" && page()?.isLoading == false }, timeout: 8) { done() } }
        run { [self] in check(path() == "/a", "\(tag) next: /a loads first (\(path()))") }
        run { [self] in if let t = page() { c.engineWindow.load(url("/b"), in: t) } }
        killDuring("/b", 1, "next")
        step { [self] done in
            waitUntil({ path() == "/b" && page()?.isLoading == false }, timeout: 10) {
                marker { m in
                    self.check(path() == "/b" && m == "b",
                               "\(tag) next: the page it was opening comes, not the one it left (\(path()), “\(m)”, /a asked \(count("/a"))×, /b \(count("/b"))×)")
                    done()
                }
            }
        }

        // once: the retry's process ends too: no third request, and the page settles.
        run { [self] in if let t = page() { c.engineWindow.load(url("/c"), in: t) } }
        killDuring("/c", 1, "once")
        killDuring("/c", retries ? 2 : 1, "once (the retry)")
        wait(6)
        run { [self] in
            let n = count("/c")
            check(n <= (retries ? 2 : 1), "\(tag) once: a navigation is opened again at most once (/c asked \(n)×)")
            check(page()?.isLoading == false, "\(tag) once: the page isn't left loading (\(path()))")
        }

        // person: Task Manager › End Process during a load.
        run { [self] in if let t = page() { c.engineWindow.load(url("/slow"), in: t) } }
        step { [self] done in
            let before = count("/slow")
            waitUntil({ count("/slow") > before }, timeout: 8) { [self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
                    let asked = count("/slow")
                    let ended = page()?.endDeveloperProcess() ?? false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [self] in
                        check(ended && count("/slow") == asked,
                              "\(tag) person: End Process during a load opens nothing again (ended \(ended), /slow \(asked)→\(count("/slow")))")
                        done()
                    }
                }
            }
        }
        run { server?.stop() }
    }
}
#endif
