// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit
import Network

/// `--script fixturehosts` (wkfixturehosts), both engines, launched with
/// `--host-resolver-rules=MAP *.airc-fixture.co.uk 127.0.0.1 --disable-features=HttpsUpgrades`:
///   1. a made-up name the rule maps (shop.airc-fixture.co.uk) loads from the loopback server, which sees that name in
///      the request's Host (Chromium: the resolver rule; WebKit: the store's fixture proxy, FixtureHosts.swift); the
///      page's icon comes from the same server;
///   2. a fixture name no rule maps (leak-probe.calprev.co.uk) never reaches the network: the guard refuses it and
///      records it as a leak (expected here, so logged without the FAIL a scenario's leak gets);
///   3. the fixture proxy's CONNECT tunnel, spoken to directly: a mapped name reaches the server, an unmapped one is a 502.
/// No network: both names resolve to loopback or nowhere.
extension SnapshotRunner {
    func fixtureHostsCheck() {
        let engine = app?.engine.name.hasPrefix("Chromium") == true ? "chromium" : "webkit"
        func label(_ s: String) -> String { "fixturehosts \(engine): " + s }
        let mapped = "shop.airc-fixture.co.uk", probe = "leak-probe.calprev.co.uk"
        let hosts = FixtureLocked<[String]>([])
        let paths = FixtureLocked<[String]>([])
        var server: LocalPageServer?
        var port: UInt16 = 0
        var tabs: [String] = []
        let title = "Fixture host reached"
        let html = "<!doctype html><html><head><title>\(title)</title><link rel='icon' href='/fixture-icon.png'></head>"
            + "<body><h1>Served on 127.0.0.1</h1></body></html>"
        // A 1×1 PNG.
        let icon = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!
        step { [self] done in
            check(CommandLine.arguments.contains { $0.hasPrefix("--host-resolver-rules=") && $0.contains("airc-fixture.co.uk") },
                  label("launched with --host-resolver-rules for *.airc-fixture.co.uk"))
            FixtureHosts.expectLeak(probe)
            let s = LocalPageServer(responses: ["/": .init(body: html)])
            s?.requestHandler = { r in
                hosts.mutate { $0.append(r.headers.first { $0.key.lowercased() == "host" }?.value ?? "") }
                paths.mutate { $0.append(r.path) }
                if r.path == "/through-connect" { return .init(body: html) }
                return r.path == "/fixture-icon.png" ? .init(headers: ["Content-Type": "image/png"], body: "", data: icon) : nil
            }
            server = s
            guard let s else { check(false, label("loopback server starts")); return done() }
            s.start { p in
                port = p ?? 0
                self.check(port > 0, label("loopback server starts"))
                done()
            }
        }
        step { [self] done in
            guard port > 0, let t = try? c.store.openTab(url: "http://\(mapped):\(port)/", inSpace: c.currentSpaceID) else { return done() }
            tabs.append(t.id)
            c.reloadAll(animated: false); c.show(t.id, focus: false)
            waitUntil({ self.c.engineTab(for: t.id)?.title == title }, timeout: 15) { [self] in
                check(c.engineTab(for: t.id)?.title == title, label("\(mapped) loads from the loopback server (title \(c.engineTab(for: t.id)?.title ?? "none"))"))
                check(hosts.value.contains("\(mapped):\(port)"), label("the loopback server saw Host \(mapped):\(port) (saw \(Set(hosts.value).sorted()))"))
                done()
            }
        }
        step { [self] done in
            // Chromium fetches the icon itself, through the rule. WebKit's icons come from FaviconCache's URLSession,
            // which ATS keeps off plain-http hosts other than loopback, so a WebKit http fixture page's icon is never
            // asked for (an https one goes through the fixture proxy: FixtureHosts.session).
            guard engine == "chromium" else {
                note(label("the page's icon: WebKit asks no plain-http host for it (ATS); paths \(Set(paths.value).sorted())"))
                return done()
            }
            waitUntil({ paths.value.contains("/fixture-icon.png") }, timeout: 10) { [self] in
                check(paths.value.contains("/fixture-icon.png"), label("the page's icon is fetched from the loopback server (paths \(Set(paths.value).sorted()))"))
                done()
            }
        }
        step { [self] done in
            guard port > 0, let t = try? c.store.openTab(url: "http://\(probe):\(port)/", inSpace: c.currentSpaceID) else { return done() }
            tabs.append(t.id)
            c.reloadAll(animated: false); c.show(t.id, focus: false)
            waitUntil({ FixtureHosts.leaks.contains { $0.contains(probe) } }, timeout: 12) { [self] in
                check(FixtureHosts.leaks.contains { $0.contains(probe) }, label("an unmapped fixture host is caught as a leak (\(FixtureHosts.leaks))"))
                check(!hosts.value.contains { $0.hasPrefix(probe) }, label("the unmapped fixture host never reached the loopback server"))
                check(c.engineTab(for: t.id)?.title != title, label("the unmapped fixture host shows no fixture page"))
                done()
            }
        }
        // The proxy's CONNECT tunnel (an https fixture page on WebKit, the app's https icon fetches), byte for byte: a
        // mapped name reaches the loopback server through it; an unmapped fixture name is refused.
        step { [self] done in
            guard port > 0, let proxy = FixtureProxy.shared else { check(false, label("the fixture proxy runs")); return done() }
            let tunnelled = "CONNECT \(mapped):\(port) HTTP/1.1\r\nHost: \(mapped):\(port)\r\n\r\n"
                + "GET /through-connect HTTP/1.1\r\nHost: \(mapped):\(port)\r\nConnection: close\r\n\r\n"
            Self.fixtureProxyExchange(proxy.port, tunnelled) { [self] reply in
                check(reply.hasPrefix("HTTP/1.1 200 Connection Established") && reply.contains("<title>\(title)</title>")
                      && paths.value.contains("/through-connect"),
                      label("a CONNECT tunnel to \(mapped) reaches the loopback server (\(reply.prefix(60).debugDescription))"))
                FixtureHosts.expectLeak("tunnel-probe.calprev.co.uk")
                Self.fixtureProxyExchange(proxy.port, "CONNECT tunnel-probe.calprev.co.uk:443 HTTP/1.1\r\nHost: tunnel-probe.calprev.co.uk:443\r\n\r\n") { [self] reply in
                    check(reply.hasPrefix("HTTP/1.1 502"), label("a CONNECT to an unmapped fixture name is refused (\(reply.prefix(40).debugDescription))"))
                    check(FixtureHosts.leaks.contains { $0.contains("tunnel-probe.calprev.co.uk:443") }, label("and recorded as a leak"))
                    done()
                }
            }
        }
        run { [self] in
            for id in tabs { _ = try? c.store.closeTab(id) }
            server?.stop()
            FixtureHosts.expectLeak(nil)
            note("fixturehosts \(engine): done")
        }
    }
}

extension SnapshotRunner {
    /// Sends `request` to the fixture proxy and hands back everything it answers until it closes (at most 5 s), on main.
    static func fixtureProxyExchange(_ port: UInt16, _ request: String, _ reply: @escaping (String) -> Void) {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "airc.test.fixture-proxy-client")
        var data = Data(), answered = false
        func finish() {
            guard !answered else { return }
            answered = true
            c.cancel()
            let text = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { reply(text) }
        }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { chunk, _, complete, error in
                if let chunk { data.append(chunk) }
                if complete || error != nil { finish() } else { read() }
            }
        }
        c.stateUpdateHandler = { state in
            switch state {
            case .ready: c.send(content: Data(request.utf8), completion: .contentProcessed { _ in read() })
            case .failed, .waiting: finish()
            default: break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { finish() }
    }
}

/// A value shared with a server queue.
final class FixtureLocked<T> {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.lock(); defer { lock.unlock() }; return v }
    func mutate(_ f: (inout T) -> Void) { lock.lock(); f(&v); lock.unlock() }
}
#endif
