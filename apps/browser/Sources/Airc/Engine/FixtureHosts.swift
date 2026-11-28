// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds have no fixture hosts, no proxy and no guard
import AppKit
import Network
import WebKit

/// Fixture hostnames on both engines (wkfixturehosts).
///
/// Checks and marketing scenarios browse made-up names such as steepwell.aircbrowser.com or peek-a.co.uk, served by a
/// loopback fixture. Chromium reaches the fixture through the launch's `--host-resolver-rules`; WebKit has no such
/// switch, so before this a WebKit run of the same scenario went to the real host (Vercel's 404 for *.aircbrowser.com).
///
/// - **WebKit:** every profile's store sends the rules' domains and the known fixture domains to an in-app loopback
///   proxy (CONNECT and absolute-URI requests). The proxy applies the very same `--host-resolver-rules` as Chromium
///   (first matching MAP wins, EXCLUDE, `~NOTFOUND`, the port kept unless the rule names one) and relays the bytes, so
///   any fixture server works unchanged and the same hostnames reach it on both engines.
/// - **Guard:** a request to a known fixture hostname that no rule maps is a FAIL in the run's log, "fixture host
///   leaked to the network". WebKit's proxy refuses it (502), Chromium's launch gets `MAP <fixture> ~NOTFOUND` rules
///   after the scenario's own (only when the launch has `--host-resolver-rules`: the switch is one that opens the
///   profile gate), and a Chromium navigation to one is reported whatever the flags.
/// - Each fixture host a run reaches is logged once with where it went ("fixture host: … → 127.0.0.1:…").
///
/// Only automated launches (snapshot scripts, AIRC_AUTOMATED) are affected; AIRC_TEST_WEBKIT_PROXY (a check's own
/// CONNECT fixture from the launch on) still wins on WebKit. AIRC_TEST_FIXTURE_HOSTS="a.example.net,b.example.org"
/// adds domains to the guard.
enum FixtureHosts {
    /// Made-up names the checks and scenarios serve from loopback fixtures: the domain itself and every subdomain.
    /// Hosts that must never reach the network from a test. (*.example, *.test and *.localhost can't resolve anyway.)
    static let builtInDomains: [String] = [
        "aircbrowser.com",          // marketing, aidemo, agent checks: steepwell., cornershop., trips., news., …
        "airc-fixture.co.uk",       // profilesignin, profilejourney
        "calprev.co.uk",            // calprev
        "peek-a.co.uk", "peek-b.co.uk", "peek-c.co.uk", "a.co.uk", "b.co.uk",   // peekrules, routing
        "alice-peek.duckdns.org", "bob-peek.duckdns.org", "victim.duckdns.org", "attacker.duckdns.org",   // boosts, peekrules
        "goolge.com",               // pagebubbles' lookalike
    ]
    /// Real hosts inside those domains (the product's own site): not fixtures; a test may reach them.
    static let realHosts: Set<String> = ["aircbrowser.com", "www.aircbrowser.com"]

    static var domains: [String] {
        let extra = (ProcessInfo.processInfo.environment["AIRC_TEST_FIXTURE_HOSTS"] ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        return builtInDomains + extra
    }

    static func isFixture(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if realHosts.contains(h) { return false }
        return domains.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    static var active: Bool { LaunchOptions.current.isAutomated }

    // MARK: Rules (Chromium's HostMappingRules)

    struct Rules {
        struct Map { let pattern: String; let host: String; let port: UInt16?; let text: String }
        var maps: [Map] = []
        var excludes: [String] = []
        var isEmpty: Bool { maps.isEmpty }

        init(_ spec: String) {
            for raw in spec.split(separator: ",") {
                let parts = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map { String($0).lowercased() }
                if parts.count == 3, parts[0] == "map" {
                    let (h, p) = Rules.splitHostPort(parts[2])
                    maps.append(Map(pattern: parts[1], host: h, port: p, text: raw.trimmingCharacters(in: .whitespaces)))
                } else if parts.count == 2, parts[0] == "exclude" {
                    excludes.append(parts[1])
                }
            }
        }

        /// The launch's rules (every `--host-resolver-rules=` argument, in order).
        static let launch: Rules = Rules(launchSpec)
        static var launchSpec: String {
            CommandLine.arguments.filter { $0.hasPrefix("--host-resolver-rules=") }
                .map { String($0.dropFirst("--host-resolver-rules=".count)) }.joined(separator: ",")
        }

        enum Rewrite { case to(host: String, port: UInt16, rule: String), notFound(rule: String) }

        /// HostMappingRules::RewriteHost: the first MAP whose pattern matches the host (or host:port) wins, unless an
        /// EXCLUDE pattern matches the host.
        func rewrite(_ host: String, _ port: UInt16) -> Rewrite? {
            let h = host.lowercased()
            for m in maps where Rules.match(h, m.pattern) || Rules.match("\(h):\(port)", m.pattern) {
                if excludes.contains(where: { Rules.match(h, $0) }) { return nil }
                if m.host == "~notfound" { return .notFound(rule: m.text) }
                return .to(host: m.host, port: m.port ?? port, rule: m.text)
            }
            return nil
        }

        /// Domains (suffixes) a WebKit proxy needs to see for these rules.
        var domains: [String] {
            maps.compactMap { m in
                var p = m.pattern
                if let colon = p.lastIndex(of: ":"), !p.hasPrefix("[") { p = String(p[..<colon]) }
                if let star = p.lastIndex(of: "*") {
                    let after = p[p.index(after: star)...]
                    guard let dot = after.firstIndex(of: ".") else { return nil }
                    p = String(after[after.index(after: dot)...])
                }
                p = p.replacingOccurrences(of: "?", with: "")
                return p.contains(".") ? p : nil
            }
        }

        static func splitHostPort(_ s: String) -> (String, UInt16?) {
            if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
                let host = String(s[s.index(after: s.startIndex)..<close])
                let rest = s[s.index(after: close)...]
                return (host, rest.hasPrefix(":") ? UInt16(rest.dropFirst()) : nil)
            }
            if let colon = s.lastIndex(of: ":"), s.firstIndex(of: ":") == colon, let p = UInt16(s[s.index(after: colon)...]) {
                return (String(s[..<colon]), p)
            }
            return (s, nil)
        }

        /// base::MatchPattern: `*` any run, `?` one character.
        static func match(_ s: String, _ pattern: String) -> Bool {
            let a = Array(s), p = Array(pattern)
            var i = 0, j = 0, star = -1, mark = 0
            while i < a.count {
                if j < p.count, p[j] == "?" || p[j] == a[i] { i += 1; j += 1 }
                else if j < p.count, p[j] == "*" { star = j; mark = i; j += 1 }
                else if star >= 0 { j = star + 1; mark += 1; i = mark }
                else { return false }
            }
            while j < p.count, p[j] == "*" { j += 1 }
            return j == p.count
        }
    }

    // MARK: Routing (both engines)

    enum Route: Equatable { case to(String, UInt16), refuse }

    /// Where a request for host:port goes on the given engine, with the log lines that say so.
    static func route(_ host: String, _ port: UInt16, engine: String) -> Route {
        switch Rules.launch.rewrite(host, port) {
        case .to(let h, let p, let rule)?:
            once("\(engine) \(host):\(port)", "fixture host: \(host):\(port) → \(h):\(p) (\(engine), \(rule))")
            return .to(h, p)
        case .notFound(let rule)?:
            once("\(engine) \(host):\(port)", "fixture host: \(host):\(port) → not found (\(engine), \(rule))")
            return .refuse
        case nil:
            if isFixture(host) {
                leaked(host, port, engine: engine, how: "no --host-resolver-rules rule maps it; refused")
                return .refuse
            }
            once("\(engine) \(host):\(port)", "fixture proxy: \(host):\(port) is no fixture and no rule maps it; direct (\(engine))")
            return .to(host, port)
        }
    }

    /// A Chromium tab's URL changed: a fixture host must be one the launch's rules map.
    static func chromiumNavigated(_ url: URL?) {
        guard active, let url, let host = url.host?.lowercased(), url.scheme == "http" || url.scheme == "https" else { return }
        let port = UInt16(url.port ?? (url.scheme == "https" ? 443 : 80))
        switch Rules.launch.rewrite(host, port) {
        case .to(let h, let p, let rule)?:
            if isFixture(host) { once("Chromium \(host):\(port)", "fixture host: \(host):\(port) → \(h):\(p) (Chromium, \(rule))") }
        case .notFound?: break
        case nil:
            guard isFixture(host) else { return }
            leaked(host, port, engine: "Chromium", how: Rules.launch.isEmpty
                ? "the launch has no --host-resolver-rules, so it went to the real host"
                : "no rule of the launch maps it; the guard's ~NOTFOUND rule stopped it")
        }
    }

    /// Chromium's launch arguments: the scenario's rules, then a `~NOTFOUND` rule for every fixture domain they leave
    /// out (the product's own hosts mapped to themselves first). Unchanged when the launch has no rules.
    static func chromiumArguments(_ arguments: [String]) -> [String] {
        let prefix = "--host-resolver-rules="
        guard active, arguments.contains(where: { $0.hasPrefix(prefix) }) else { return arguments }
        var rules = arguments.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        rules += realHosts.sorted().map { "MAP \($0) \($0)" }
        rules += domains.flatMap { ["MAP \($0) ~NOTFOUND", "MAP *.\($0) ~NOTFOUND"] }
        var result = arguments.filter { !$0.hasPrefix(prefix) }
        result.append(prefix + rules.joined(separator: ","))
        return result
    }

    // MARK: WebKit

    /// Every profile store of an automated launch: the rules' and the fixtures' domains through the loopback proxy.
    static func applyWebKitProxy(_ store: WKWebsiteDataStore) {
        guard active, let proxy = FixtureProxy.shared else { return }
        var config = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: proxy.port)!))
        var seen = Set<String>()
        config.matchDomains = (Rules.launch.domains + domains).filter { seen.insert($0).inserted }
        config.allowFailover = false   // the proxy down: the load fails; it never goes direct
        store.proxyConfigurations = [config]
        once("webkit-proxy", "fixture proxy: WebKit stores send \(config.matchDomains.joined(separator: ", ")) to 127.0.0.1:\(proxy.port)"
            + (Rules.launch.isEmpty ? " (no --host-resolver-rules: fixture hosts are refused)" : ""))
    }

    // MARK: The app's own requests

    /// The app's own fetches (FaviconCache: a fixture page's icon) bypass both engines' rules: a fixture or rule-mapped
    /// host goes through the same loopback proxy, in a copy of `base` that has it as its HTTP and HTTPS proxy.
    static func session(for url: URL, base: URLSession) -> URLSession {
        guard active, let host = url.host, let proxy = FixtureProxy.shared else { return base }
        let port = UInt16(url.port ?? (url.scheme == "https" ? 443 : 80))
        guard isFixture(host) || Rules.launch.rewrite(host, port) != nil else { return base }
        lock.lock(); defer { lock.unlock() }
        if let s = proxied[ObjectIdentifier(base)] { return s }
        let config = base.configuration
        config.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 1, kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPPort as String: Int(proxy.port),
            kCFNetworkProxiesHTTPSEnable as String: 1, kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort as String: Int(proxy.port),
        ]
        let s = URLSession(configuration: config)
        proxied[ObjectIdentifier(base)] = s
        return s
    }
    private static var proxied: [ObjectIdentifier: URLSession] = [:]

    // MARK: Log

    private static let lock = NSLock()
    private static var logged = Set<String>()
    private static var leakLines: [String] = []
    /// Every leak this run (fixturehosts reads it).
    static var leaks: [String] { lock.lock(); defer { lock.unlock() }; return leakLines }

    private static func once(_ key: String, _ line: String) {
        lock.lock(); let fresh = logged.insert(key).inserted; lock.unlock()
        if fresh { report(line) }
    }

    /// fixturehosts' own probe: its leak is the expected outcome, so it's logged without FAIL.
    private static var expected: String?
    static func expectLeak(_ host: String?) { lock.lock(); expected = host; lock.unlock() }

    private static func leaked(_ host: String, _ port: UInt16, engine: String, how: String) {
        lock.lock(); let probe = expected == host.lowercased(); lock.unlock()
        let line = (probe ? "fixture guard (expected): " : "FAIL ")
            + "fixture host leaked to the network: \(host):\(port) (\(engine); \(how))"
        lock.lock(); let fresh = logged.insert("leak \(engine) \(host):\(port)").inserted; if fresh { leakLines.append(line) }; lock.unlock()
        if fresh { report(line) }
    }

    /// Into the run's log (SnapshotRunner) once it exists, and always to stderr.
    private static func report(_ line: String, attempt: Int = 0) {
        if attempt == 0 { FileHandle.standardError.write(Data(("[fixturehosts] " + line + "\n").utf8)) }
        DispatchQueue.main.async {
            if let runner = (NSApp.delegate as? AppDelegate)?.snapshotRunner { return runner.note(line) }
            guard attempt < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { report(line, attempt: attempt + 1) }
        }
    }
}

/// The loopback proxy of WebKit's stores and the app's own fixture requests: CONNECT tunnels and absolute-URI HTTP requests, each routed by
/// FixtureHosts.route and relayed byte for byte (one request per connection for plain HTTP).
final class FixtureProxy {
    static let shared: FixtureProxy? = FixtureProxy()
    let port: UInt16
    private let listener: NWListener
    private let queue = DispatchQueue(label: "airc.fixture-proxy")

    private init?() {
        guard let port = Self.freePort(), let p = NWEndpoint.Port(rawValue: port) else { return nil }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: p)
        params.acceptLocalOnly = true
        guard let l = try? NWListener(using: params) else { return nil }
        self.port = port
        listener = l
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { state in
            switch state { case .ready, .failed, .cancelled: ready.signal() default: break }
        }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        _ = ready.wait(timeout: .now() + 2)   // pages load after the profile; a launch never waits longer than this
    }

    private static func freePort() -> UInt16? {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        defer { close(s) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(s, $0, len) == 0 && getsockname(s, $0, &len) == 0
            }
        }
        return bound ? UInt16(bigEndian: addr.sin_port) : nil
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        readHead(c, Data())
    }

    private func readHead(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return c.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                return complete || error != nil || buffer.count > 65536 ? c.cancel() : self.readHead(c, buffer)
            }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            self.handle(c, head: head, rest: Data(buffer[end.upperBound...]))
        }
    }

    private func handle(_ c: NWConnection, head: String, rest: Data) {
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ").map(String.init) ?? []
        guard first.count == 3 else { return refuse(c, "400 Bad Request", "not a proxy request") }
        let method = first[0], target = first[1], version = first[2]
        let host: String, port: UInt16
        var upstreamHead: Data?
        if method == "CONNECT" {
            let (h, p) = FixtureHosts.Rules.splitHostPort(target)
            host = h; port = p ?? 443
        } else if let url = URL(string: target), url.scheme == "http", let h = url.host {
            host = h; port = UInt16(url.port ?? 80)
            var path = url.path.isEmpty ? "/" : url.path
            if let q = url.query { path += "?" + q }
            lines[0] = "\(method) \(path) \(version)"
            lines.removeAll { l in
                let name = l.split(separator: ":").first?.lowercased() ?? ""
                return name == "proxy-connection" || name == "connection" || name == "keep-alive"
            }
            lines.append("Connection: close")
            upstreamHead = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        } else {
            return refuse(c, "400 Bad Request", "not a proxy request")
        }
        guard case .to(let toHost, let toPort) = FixtureHosts.route(host, port, engine: "loopback proxy"),
              let p = NWEndpoint.Port(rawValue: toPort) else {
            return refuse(c, "502 Bad Gateway", "Airc test build: \(host) is a fixture host and no host rule maps it")
        }
        let out = NWConnection(host: NWEndpoint.Host(toHost), port: p, using: .tcp)
        out.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                out.stateUpdateHandler = nil
                let start = { (first: Data) in
                    if !first.isEmpty { out.send(content: first, completion: .contentProcessed { _ in }) }
                    self.pipe(c, out)
                    self.pipe(out, c)
                }
                if let upstreamHead { start(upstreamHead + rest) }
                else { c.send(content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8), completion: .contentProcessed { _ in start(rest) }) }
            case .failed, .waiting:
                out.stateUpdateHandler = nil
                out.cancel()
                self.refuse(c, "502 Bad Gateway", "Airc test build: \(toHost):\(toPort) refused the connection (\(host))")
            default: break
            }
        }
        out.start(queue: queue)
    }

    /// Bytes from one side to the other until either ends; then both close (after the last bytes went out).
    private func pipe(_ from: NWConnection, _ to: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            let end = complete || error != nil
            if let data, !data.isEmpty {
                to.send(content: data, completion: .contentProcessed { sendError in
                    if end || sendError != nil { from.cancel(); to.cancel() } else { self?.pipe(from, to) }
                })
            } else if end {
                from.cancel(); to.cancel()
            } else {
                self?.pipe(from, to)
            }
        }
    }

    private func refuse(_ c: NWConnection, _ status: String, _ body: String) {
        let text = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n\r\n\(body)"
        c.send(content: Data(text.utf8), completion: .contentProcessed { _ in c.cancel() })
    }
}
#endif
