// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// The capture-prompt tripwire's log (infra/micprobe): every Airc process of the run appends what it tried that could
/// make macOS ask for the microphone or the camera, blocked so macOS never does. `MICPROBE_LOG` names the file;
/// `MICPROBE_DYLIB` is loaded into the app's own process too (DYLD_INSERT_LIBRARIES reaches the helpers).
final class MicProbeLog {
    struct Event { let ms: Int64; let pid: Int32; let process: String; let kind: String; let what: String; let stack: String }
    let path: String?

    init() {
        let env = ProcessInfo.processInfo.environment
        path = env["MICPROBE_LOG"].flatMap { $0.isEmpty ? nil : $0 }
        if let lib = env["MICPROBE_DYLIB"], !lib.isEmpty, dlsym(UnsafeMutableRawPointer(bitPattern: -2), "micprobe_loaded") == nil {
            _ = dlopen(lib, RTLD_NOW)
        }
    }

    var active: Bool { path != nil }

    static func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// A line of our own between cases (same format, kind MARK).
    func mark(_ text: String) {
        guard let path, let h = FileHandle(forWritingAtPath: path) else { return }
        h.seekToEndOfFile()
        h.write(Data("\(Self.nowMs()) \(getpid()) Airc MARK \(text)\n".utf8))
        try? h.close()
    }

    func events() -> [Event] {
        guard let path, let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 4, let ms = Int64(parts[0]), let pid = Int32(parts[1]) else { return nil }
            // The process name can hold spaces ("Airc Helper (Renderer)"): the kind is the first known word after the pid.
            let rest = line.split(separator: " ", maxSplits: 2).dropFirst(2).first.map(String.init) ?? ""
            for kind in ["START", "BLOCK", "INPUT", "ONCE", "PASS", "MARK"] {
                guard let r = rest.range(of: " \(kind) ") ?? (rest.hasPrefix("\(kind) ") ? rest.range(of: "\(kind) ") : nil) else { continue }
                let process = String(rest[..<r.lowerBound])
                let body = String(rest[r.upperBound...])
                let split = body.components(separatedBy: " stack:")
                return Event(ms: ms, pid: pid, process: process, kind: kind, what: split[0],
                             stack: split.count > 1 ? split[1] : "")
            }
            return nil
        }
    }

    /// The blocked attempts at or after `since` (ms).
    func blocked(since: Int64) -> [Event] { events().filter { $0.kind == "BLOCK" && $0.ms >= since } }

    static func describe(_ e: [Event]) -> String {
        e.prefix(3).map { "\($0.process): \($0.what) [\($0.stack.prefix(260))]" }.joined(separator: " | ")
    }
}

/// `--script micprompt` (micprompt, both engines): no page makes macOS ask for the microphone or the camera before the
/// person allowed the site in Airc's own prompt. Synthetic loopback pages only (one server per origin, so the frame
/// cases are cross-site); infra/micprobe/run.sh loads the tripwire into every process and watches tccd.
///   - enumerateDevices and permissions.query (top page, and a cross-site ad-like frame, as reCAPTCHA does on load);
///   - getUserMedia on load without a gesture (top page; a cross-site frame with and without allow="microphone");
///   - a background tab and an agent window that call getUserMedia; Web Speech; audio output and an AudioWorklet;
///   - Airc's card for a site that asks; Never allow → the page is refused, nothing reached macOS;
///   - Allow this time → only then may a macOS request happen (the tripwire answers it "no": no real prompt).
extension SnapshotRunner {
    func micPromptScenario() {
        let chromium = app?.engine.name.hasPrefix("Chromium") == true
        let tag = chromium ? "chromium" : "webkit"
        let probe = MicProbeLog()
        var servers: [String: LocalPageServer] = [:]
        var bases: [String: String] = [:]
        var tabID = ""
        let page = { self.c.engineTab(for: tabID) }
        func say(_ ok: Bool, _ what: String) { check(ok, "micprompt (\(tag)): \(what)") }

        guard probe.active else {
            note("FAIL-ENV micprompt (\(tag)): no tripwire (MICPROBE_LOG unset): run it with infra/micprobe/run.sh")
            return
        }

        // A one-off by hand (MICPROMPT_MANUAL_URL, never in a suite): what one real page tries, nothing allowed.
        if let manual = ProcessInfo.processInfo.environment["MICPROMPT_MANUAL_URL"], !manual.isEmpty {
            let start = MicProbeLog.nowMs()
            run { [self] in
                probe.mark("manual \(tag) \(manual)")
                guard let t = try? c.store.openTab(url: manual, inSpace: c.currentSpaceID, title: "manual") else { return }
                tabID = t.id; c.reloadAll(animated: false); c.show(t.id, focus: false)
            }
            wait(20)
            run { [self] in
                let b = probe.blocked(since: start)
                note("micprompt (\(tag)) manual: \(page()?.title ?? "-"): \(b.count) blocked; card: \(c.prompts.shown?.prompt.label ?? "none")")
                for e in b.prefix(12) { note("micprompt (\(tag)) manual: \(e.process) \(e.what) [\(e.stack.prefix(600))]") }
            }
            return
        }

        // MARK: Pages

        let result = """
            <script>
            function show(s) { document.title = s; try { if (parent !== window) parent.postMessage({micprompt: s}, '*'); } catch (e) {} }
            addEventListener('message', function (e) { if (e.source !== window && e.data && e.data.micprompt) document.title = 'frame ' + e.data.micprompt; });
            async function perms() {
              var out = [];
              for (const n of ['microphone', 'camera']) { try { out.push(n + '=' + (await navigator.permissions.query({name: n})).state); } catch (e) { out.push(n + '=' + e.name); } }
              return out.join(',');
            }
            async function enumerate() {
              try { var d = await navigator.mediaDevices.enumerateDevices(); return 'enum ' + d.length + ' ' + d.map(function (x) { return x.kind; }).sort().join('/'); }
              catch (e) { return 'enum ' + e.name; }
            }
            async function gum(c) {
              try { var s = await navigator.mediaDevices.getUserMedia(c); s.getTracks().forEach(function (t) { t.stop(); }); return 'gum ok'; }
              catch (e) { return 'gum ' + e.name; }
            }
            </script>
            """
        /// An article with an ad frame from the ad server (another site), whose base the page gets as ?ad=….
        func frameHost(_ title: String, path: String, allow: String?) -> String {
            "<title>\(title)</title>\(result)<p>An article with an ad</p><iframe id=ad width=300 height=250\(allow.map { " allow=\"\($0)\"" } ?? "")></iframe>"
                + "<script>document.getElementById('ad').src = new URLSearchParams(location.search).get('ad') + '\(path)';</script>"
        }
        let pages: [String: String] = [
            "/enum": "<title>enum page</title>\(result)<script>(async function () { show((await enumerate()) + ' ' + (await perms())); })();</script>",
            "/gum-mic": "<title>gum page</title>\(result)<script>gum({audio: true}).then(show);</script>",
            "/gum-cam": "<title>gum page</title>\(result)<script>gum({video: true, audio: true}).then(show);</script>",
            "/speech": "<title>speech page</title>\(result)<script>try { var R = window.SpeechRecognition || window.webkitSpeechRecognition; if (!R) show('speech none'); else { var r = new R(); r.onerror = function (e) { show('speech ' + e.error); }; r.onstart = function () { show('speech started'); }; r.start(); setTimeout(function () { if (document.title === 'speech page') show('speech quiet'); }, 2500); } } catch (e) { show('speech ' + e.name); }</script>",
            "/audio": "<title>audio page</title>\(result)<script>(async function () { try { var a = new AudioContext(); var o = a.createOscillator(); var g = a.createGain(); g.gain.value = 0; o.connect(g).connect(a.destination); o.start(); await a.audioWorklet.addModule('data:text/javascript,registerProcessor(%22q%22,class extends AudioWorkletProcessor{process(){return true}})'); new AudioWorkletNode(a, 'q').connect(a.destination); show('audio ' + a.state); } catch (e) { show('audio ' + e.name); } })();</script>",
        ]

        step { [self] done in
            let group = DispatchGroup()
            // a: the article; ad: the ad network (localhost, another site); c…i: one site per case, so no answer
            // carries over (a port is part of the origin).
            for name in ["a", "ad", "c", "d", "e", "f", "g", "h", "i"] {
                let host = name == "ad" ? "localhost" : "127.0.0.1"
                var responses = pages.mapValues { LocalPageServer.Page(body: $0) }
                responses["/ad-enum"] = .init(body: frameHost("ad enum host", path: "/enum", allow: nil))
                responses["/ad-gum"] = .init(body: frameHost("ad gum host", path: "/gum-mic", allow: "microphone; camera"))
                responses["/ad-gum-noallow"] = .init(body: frameHost("ad gum host", path: "/gum-mic", allow: nil))
                guard let s = LocalPageServer(responses: responses) else { continue }
                servers[name] = s
                group.enter()
                s.start { port in
                    if let port { bases[name] = "http://\(host):\(port)" }
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                say(bases.count == 9, "the loopback servers start (\(bases.count) of 9)")
                done()
            }
        }
        func url(_ server: String, _ path: String) -> String {
            let base = bases[server] ?? ""
            return base + path
        }
        func open(_ server: String, _ path: String, background: Bool = false) {
            run { [self] in
                var target = url(server, path)
                if target.isEmpty { return }
                if path.hasPrefix("/ad-") { target += "?ad=" + (bases["ad"] ?? "") }
                guard let t = try? c.store.openTab(url: target, inSpace: c.currentSpaceID, activate: !background, title: path) else { return }
                if !background { tabID = t.id; c.reloadAll(animated: false); c.show(t.id, focus: false) }
                else { c.reloadAll(animated: false) }
            }
        }
        func waitTitle(_ what: String, prefix: String, timeout: Double = 8, _ then: @escaping (String) -> Void = { _ in }) {
            step { [self] done in
                waitUntil({ page()?.title.hasPrefix(prefix) == true }, timeout: timeout) {
                    let t = page()?.title ?? "-"
                    say(t.hasPrefix(prefix), "\(what): the page answers (\(t))")
                    then(t)
                    done()
                }
            }
        }
        var since: Int64 = 0
        func begin(_ name: String) {
            run { since = MicProbeLog.nowMs(); probe.mark("case \(tag) \(name)") }
        }
        /// macOS requests Airc let through (and the test build answered "no" itself) since `ms`.
        func gateRequests(since ms: Int64) -> [CaptureConsent.MacOSRequest] {
            CaptureConsent.macOSRequests.filter { Int64($0.at.timeIntervalSince1970 * 1000) >= ms }
        }
        func expectNothingReachedMacOS(_ what: String) {
            run { [self] in
                let b = probe.blocked(since: since)
                let g = gateRequests(since: since)
                say(b.isEmpty && g.isEmpty, "\(what): nothing asked macOS for the microphone or camera (\(b.count) blocked, "
                    + "\(g.count) past Airc\(g.isEmpty ? "" : ": " + g.map(\.kind).joined(separator: ","))\(b.isEmpty ? "" : "; " + MicProbeLog.describe(b)))")
            }
        }
        func shownPermission() -> PagePrompt.Permission? {
            if case .permission(let p)? = c.prompts.shown?.prompt { return p }
            return nil
        }
        func expectCard(_ what: String, kinds: Set<String>, timeout: Double = 6) {
            step { [self] done in
                waitUntil({ shownPermission().map { kinds.isSubset(of: Set($0.kinds)) } == true }, timeout: timeout) {
                    let p = shownPermission()
                    say(p.map { kinds.isSubset(of: Set($0.kinds)) } == true,
                             "\(what): Airc's own card asks first (\(p.map { "\($0.origin) \($0.kinds)" } ?? "no card"))")
                    done()
                }
            }
        }
        func answer(_ anchor: String) {
            run { [self] in c.prompts.bubble?.layoutSubtreeIfNeeded() }
            clickIn({ self.c.prompts.bubble?.hostingView }, anchor)
        }

        // MARK: Cases

        // 0. The tripwire is in this process and in the engine's helpers (Chromium's audio service and renderers).
        run { [self] in
            let starts = probe.events().filter { $0.kind == "START" }
            let mine = starts.contains { $0.pid == getpid() }
            let helpers = Set(starts.filter { $0.pid != getpid() }.map(\.process))
            note("micprompt (\(tag)): tripwire in \(mine ? "the app" : "not the app") and \(helpers.sorted())")
            say(mine, "the tripwire is loaded in the app's process")
        }

        // 1. enumerateDevices and permissions.query on load: never a macOS request.
        begin("enumerate")
        open("a", "/enum")
        waitTitle("enumerateDevices + permissions.query on load", prefix: "enum ")
        wait(1.5)
        expectNothingReachedMacOS("enumerateDevices + permissions.query on load")
        run { [self] in say(shownPermission() == nil, "enumerateDevices: no card (nothing was asked)") }

        // 2. The same from a cross-site ad frame (reCAPTCHA's enumerateDevices on load).
        begin("enumerate-frame")
        open("a", "/ad-enum")
        waitTitle("enumerateDevices in a cross-site frame", prefix: "frame enum ")
        wait(1.5)
        expectNothingReachedMacOS("enumerateDevices in a cross-site frame")

        // 3. getUserMedia on load, no gesture: Airc's card first, nothing reaches macOS; Never allow → refused.
        begin("gum-load")
        open("c", "/gum-mic")
        expectCard("getUserMedia({audio}) on load", kinds: ["microphone"])
        wait(1.0)
        expectNothingReachedMacOS("getUserMedia({audio}) on load, card up")
        answer("prompt.block")
        waitTitle("getUserMedia({audio}) after Never allow", prefix: "gum ") { [self] t in
            say(t == "gum NotAllowedError", "getUserMedia after Never allow is refused (\(t))")
        }
        expectNothingReachedMacOS("getUserMedia({audio}) after Never allow")

        // 4. Camera and microphone from a cross-site frame with allow="microphone; camera": the card, nothing at macOS.
        begin("gum-adframe")
        open("d", "/ad-gum")
        expectCard("getUserMedia in a cross-site ad frame", kinds: ["microphone"])
        wait(1.0)
        expectNothingReachedMacOS("getUserMedia in a cross-site ad frame, card up")
        answer("prompt.block")
        waitTitle("getUserMedia in a cross-site ad frame after Never allow", prefix: "frame gum ")
        expectNothingReachedMacOS("getUserMedia in a cross-site ad frame after Never allow")

        // 5. The same frame without allow=: the policy refuses it, no card, nothing at macOS.
        begin("gum-adframe-noallow")
        open("e", "/ad-gum-noallow")
        waitTitle("getUserMedia in a cross-site frame without allow=", prefix: "frame gum ") { [self] t in
            say(t == "frame gum NotAllowedError", "a frame without allow=\"microphone\" is refused (\(t))")
        }
        wait(1.0)
        expectNothingReachedMacOS("getUserMedia in a cross-site frame without allow=")
        run { [self] in say(shownPermission() == nil, "a frame without allow=: no card") }

        // 6. A background tab that asks on load: nothing at macOS while it isn't shown.
        begin("gum-background")
        open("f", "/gum-cam", background: true)
        wait(3.0)
        expectNothingReachedMacOS("getUserMedia in a background tab")
        run { [self] in say(shownPermission() == nil, "a background tab's request shows no card in the shown tab") }

        // 7. An agent window (off screen, never hosted) whose page asks on load.
        begin("gum-agent")
        step { [self] done in
            let s = AgentSession(id: 990_077, persistent: true)
            s.client = "Fixture MCP app"; s.clientName = "Fixture MCP app"; s.clientKey = "fixture-mcp-app"; s.via = "check"
            s.profileID = c.store.profile(ofSpace: c.currentSpaceID).id
            AgentCenter.shared.ensureDriver()
            AgentCenter.shared.admitPanel(s)
            guard let open = AgentCenter.shared.tools.first(where: { $0.name == "open_window" }) else {
                say(false, "an agent window opens (no open_window)"); return done()
            }
            open.run(["url": url("g", "/gum-cam")], s) { [self] r in
                let wid = (r.structured?["window"] as? Int) ?? s.currentWindow
                let w = wid.flatMap { AgentCenter.shared.windows[$0] }
                say(w?.activeTab != nil, "an agent window opens (\(AgentBridge.text(r).prefix(80)))")
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    let title = w?.activeTab?.title ?? "-"
                    self.note("micprompt (\(tag)): agent page says \(title)")
                    if let w { AgentCenter.shared.closeWindow(w) }
                    done()
                }
            }
        }
        expectNothingReachedMacOS("getUserMedia in an agent window")

        // 8. Web Speech and audio output (an oscillator and an AudioWorklet): output only, nothing at macOS.
        begin("speech")
        open("h", "/speech")
        waitTitle("Web Speech start() on load", prefix: "speech ")
        run { [self] in if shownPermission() != nil { note("micprompt (\(tag)): speech shows Airc's card") } }
        expectNothingReachedMacOS("Web Speech start() on load")
        run { [self] in
            // A card Web Speech raised: dismissed, as the × would.
            guard let shown = c.prompts.shown, let p = page() else { return }
            c.prompts.withdraw { $0 == shown.prompt }
            app?.promptCenter?.resolve(shown.prompt, page: p, answer: .dismiss)
        }
        begin("audio")
        open("a", "/audio")
        waitTitle("AudioContext + AudioWorklet", prefix: "audio ")
        wait(1.0)
        expectNothingReachedMacOS("AudioContext + AudioWorklet")

        // 9. Allow this time: macOS may be asked only after the answer (the tripwire says no: no real prompt). Only with
        // the tripwire in this process, under every hook: otherwise an allowed request could reach macOS for real.
        let probeHere = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "micprobe_loaded") != nil
        if !probeHere { note("FAIL-ENV micprompt (\(tag)): the tripwire isn't in the app's process: Allow case skipped") }
        var allowedAt: Int64 = 0
        if probeHere {
        begin("gum-allow")
        open("i", "/gum-mic")
        expectCard("getUserMedia({audio}) to allow", kinds: ["microphone"])
        wait(1.0)
        expectNothingReachedMacOS("getUserMedia({audio}) before Allow")
        run { allowedAt = MicProbeLog.nowMs(); probe.mark("allowed \(tag)") }
        answer("prompt.allowOnce")
        waitTitle("getUserMedia({audio}) after Allow this time", prefix: "gum ", timeout: 10)
        run { [self] in
            let b = probe.blocked(since: since)
            let early = b.filter { $0.ms < allowedAt }
            let g = gateRequests(since: since)
            let gEarly = g.filter { Int64($0.at.timeIntervalSince1970 * 1000) < allowedAt }
            say(early.isEmpty && gEarly.isEmpty, "after Allow: nothing reached macOS before the answer (\(early.count + gEarly.count) early)")
            note("micprompt (\(tag)): after Allow, \(g.count) request(s) went to macOS's door (\(g.map(\.kind).joined(separator: ","))), "
                 + "\(b.count) reached the tripwire: \(MicProbeLog.describe(b))")
            if !chromium {
                // WebKit asks macOS for the microphone once Airc's card said Allow (and only then).
                say(g.contains { $0.kind == "microphone" }, "after Allow: WebKit's macOS request follows Airc's Allow (\(g.map(\.kind)))")
            }
        }
        }

        run { [self] in
            for s in servers.values { s.stop() }
            let all = probe.events().filter { $0.kind == "BLOCK" }
            note("micprompt (\(tag)): \(all.count) blocked in the whole run")
            for line in CaptureConsent.traced.suffix(60) { note("micprompt (\(tag)) gate: \(line)") }
        }
    }
}
#endif
