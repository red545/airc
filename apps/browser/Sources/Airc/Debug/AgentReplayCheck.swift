// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircKit

/// `--script agentreplay` (agentuxreview delight ideas #2 and #3), against the FakeModelServer on loopback fixture pages
/// (no real model, account or key; both engines):
/// - steps: a task of 7 page-changing steps (+ a wait and a read) on a page whose colour changes with each step; each
///   page-changing step keeps its own picture (the colour after it), reads and waits show the step before's; pictures
///   ≤ the store's caps on disk, the in-memory ones bounded; then the task view's Step through (real click), → through
///   every step (real keys) with the right label and picture, Esc closes.
/// - card: ⌘T Ask's Recent tasks card of the finished task: hover shows Step through, a click opens the task view on
///   the step-through.
/// - secret: typing into a password field: no picture of that page from then on (not the step's, not the card's); the
///   step-through says why.
/// - approval: the card shows a crop of exactly the Pay button (its frame matches the element's, read separately; the
///   outline sits on it; the crop's pixels inside it are the button's colour), in the pane and in the task view; Allow
///   once pays.
/// - idle: CPU over 10 s idle before the tasks and after (no timers of ours), footprint, the pictures' disk bytes.
/// Real driver clicks and keys in a dedicated session; else posted, and said so.
extension SnapshotRunner {
    func agentReplayScenario() {
        let t = AgentReplayCheck(runner: self)
        step { done in t.setUp(done) }
        step { done in t.idle("before", done) }
        step { done in t.caseSteps(done) }
        step { done in t.caseCard(done) }
        step { done in t.caseSecret(done) }
        step { done in t.caseApproval(done) }
        step { done in t.idle("after", done) }
        run { t.finish() }
    }
}

final class AgentReplayCheck {
    let k: AgentPaneCheck
    var runner: SnapshotRunner { k.runner }
    var c: WindowController { k.c }
    var run: AgentRunCenter { .shared }
    var real: Bool { k.real }
    var thumbs: AgentTaskThumbs { .shared }
    var recorder: AgentTaskRecorder { .shared }
    var stepsTask: String?
    var idleCPU: [String: Double] = [:]

    /// The colours each event turns the page (one per page-changing event: Next, the first input, a scroll).
    static let colours = ["#2f6fdf", "#d83b3b", "#2fa84f", "#e0a020", "#8a3bd8", "#20a0b0"]
    static func page(title: String, extra: String) -> String {
        """
        <title>\(title)</title><style>html,body{margin:0;height:4000px;font:16px system-ui}#bg{position:fixed;inset:0;background:\(colours[0]);z-index:-1}
        #next{position:fixed;left:40px;top:40px;width:160px;height:44px}#note{position:fixed;left:240px;top:46px;width:220px;height:32px}
        #pw{position:fixed;left:500px;top:46px;width:220px;height:32px}</style>
        <div id=bg></div><button id=next>Next</button><input id=note aria-label="Note">\(extra)
        <script>var list=[\(colours.map { "'\($0)'" }.joined(separator: ","))],i=0,last='';function adv(k){if(k!=='click'&&last===k)return;last=k;i=Math.min(i+1,list.length-1);
        document.getElementById('bg').style.background=list[i];document.title='\(title) '+i;}
        document.getElementById('next').onclick=function(){adv('click')};document.getElementById('note').oninput=function(){adv('input')};
        window.addEventListener('scroll',function(){adv('scroll')});</script>
        """
    }
    static let checkout = """
        <title>Checkout · Steepwell (fixture)</title><style>body{margin:0;font:16px system-ui;background:#ffffff}.p{position:absolute;left:60px;top:40px;width:400px}
        #pay{position:absolute;left:60px;top:300px;width:220px;height:48px;background:#1f8f5f;color:#fff;border:0;border-radius:8px;font:600 17px system-ui}</style>
        <div class=p><h2>Your order</h2><div><b>Pour gooseneck kettle</b> · Slate</div><div>Total €79.00</div></div>
        <form action="/order" method="post"><button id=pay>Pay €79.00</button></form>
        """

    init(runner: SnapshotRunner) {
        k = AgentPaneCheck(runner: runner)
        k.label = "agentreplay"
        k.extraPages = ["/replay.html": Self.page(title: "Replay", extra: ""),
                        "/replay-secret.html": Self.page(title: "Secret", extra: "<input id=pw type=password aria-label=\"Password\">"),
                        "/replay-checkout.html": Self.checkout]
    }

    func check(_ ok: Bool, _ what: String) { k.check(ok, what) }
    func note(_ s: String) { k.note(s) }
    func after(_ s: Double, _ body: @escaping () -> Void) { k.after(s, body) }
    func wait(_ cond: @escaping () -> Bool, _ timeout: Double, _ then: @escaping () -> Void) { runner.waitUntil(cond, timeout: timeout, then: then) }

    var taskPage: AgentTasksPage? { AgentTasksPage.existing(c.shownTabID) }
    var taskHost: NSView? { taskPage?.host }
    var model: AgentTaskViewModel? { taskPage?.task }

    func setUp(_ done: @escaping () -> Void) {
        k.setUp { [self] in
            k.setKeys(anthropic: true)
            var f = c.window.frame
            if f.width < 1200 { f.size.width = min(1200, (c.window.screen?.visibleFrame.width ?? 1200) - 40); c.window.setFrame(f, display: true) }
            done()
        }
    }

    // MARK: Helpers

    /// The colour at a point of a picture (0…1, top-left origin), 0…255 per channel.
    static func colour(_ image: CGImage, at p: CGPoint) -> (Int, Int, Int) {
        var px = [UInt8](repeating: 0, count: 4)
        let x = min(image.width - 1, max(0, Int(p.x * CGFloat(image.width)))), y = min(image.height - 1, max(0, Int(p.y * CGFloat(image.height))))
        guard let cut = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return (0, 0, 0) }
        px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.draw(cut, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return (Int(px[0]), Int(px[1]), Int(px[2]))
    }

    static func rgb(_ hex: String) -> (Int, Int, Int) {
        let v = Int(hex.dropFirst(), radix: 16) ?? 0
        return ((v >> 16) & 255, (v >> 8) & 255, v & 255)
    }

    /// Within `tol` per channel (pictures are JPEGs, and engines draw colours a little differently).
    static func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), tol: Int = 40) -> Bool {
        abs(a.0 - b.0) <= tol && abs(a.1 - b.1) <= tol && abs(a.2 - b.2) <= tol
    }

    static func hex(_ c: (Int, Int, Int)) -> String { String(format: "#%02x%02x%02x", c.0, c.1, c.2) }

    /// The page colour a picture shows (its middle, below the controls).
    func pageColour(_ key: String?) -> (Int, Int, Int)? {
        guard let key, let shot = thumbs.stepInMemory(key) else { return nil }
        return Self.colour(shot.image, at: CGPoint(x: 0.5, y: 0.6))
    }

    func shot(_ view: NSView?, _ name: String) {
        guard let v = view else { return }
        v.layoutSubtreeIfNeeded()
        if let image = runner.render(v), let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: runner.dir.appendingPathComponent("\(name)-\(k.engine).png"))
        }
    }

    /// A real key, else `fallback` (posted).
    func key(_ combo: String, fallback: @escaping () -> Void, _ done: @escaping (String) -> Void) {
        guard real, NSApp.isActive else { fallback(); return after(0.3) { done("posted") } }
        k.key(combo) { [self] ok in
            if !ok { note("FAIL-ENV agentreplay \(k.engine): the driver refused \(combo); posted"); fallback() }
            after(0.35) { done(ok ? "real" : "posted") }
        }
    }

    // MARK: Idle

    func idle(_ label: String, _ done: @escaping () -> Void) {
        AgentPaneController.pane(of: c)?.close()
        after(2) { [self] in
            let t0 = AgentParallelCheck.cpuTime(), w0 = CACurrentMediaTime()
            after(10) { [self] in
                let pct = (AgentParallelCheck.cpuTime() - t0) / (CACurrentMediaTime() - w0) * 100
                idleCPU[label] = pct
                note("agentreplay \(k.engine): idle CPU \(label) \(String(format: "%.2f", pct)) % over 10 s; footprint \(AgentParallelCheck.footprint() / 1_048_576) MB; step pictures in memory \(thumbs.stepsInMemory) (\(thumbs.stepBytesInMemory / 1024) KB decoded); on disk \(thumbs.store.totalBytes() / 1024) KB")
                if label == "after", let b = idleCPU["before"] {
                    check(pct <= max(b * 1.5, b + 0.5), "idle CPU after the tasks is unchanged (\(String(format: "%.2f", b)) % → \(String(format: "%.2f", pct)) %)")
                }
                done()
            }
        }
    }

    // MARK: Step through a 7-step task

    /// Each step's label start and the page colour after it (nil: a step that changes nothing, no picture of its own).
    static let expected: [(prefix: String, colour: Int?)] = [("Opened", 0), ("Waited", nil), ("Clicked ‘Next’", 1), ("Clicked ‘Note’", 1),
                                                             ("Typed in ‘Note’", 2), ("Clicked ‘Next’", 3), ("Scrolled", 4), ("Clicked ‘Next’", 5),
                                                             ("Read the page", nil)]

    func caseSteps(_ done: @escaping () -> Void) {
        let hold = 0.7
        let t0 = AgentParallelCheck.footprint()
        k.start("steps", [.tool("navigate", ["url": "\(k.base)/replay.html"]), .toolThenHold("wait_for_load", [:], hold: 1.9),
                          .toolThenHold("left_click", ["coordinate": [120, 62]], hold: hold), .toolThenHold("left_click", ["coordinate": [350, 62]], hold: hold),
                          .toolThenHold("type", ["text": "hello"], hold: hold), .toolThenHold("left_click", ["coordinate": [120, 62]], hold: hold),
                          .toolThenHold("scroll", ["coordinate": [600, 300], "scroll_direction": "down", "scroll_amount": 5], hold: hold),
                          .toolThenHold("left_click", ["coordinate": [120, 62]], hold: hold), .toolThenHold("read_page", ["mode": "text"], hold: hold),
                          .text("Stepped through the fixture.")], task: "Step through the colour fixture")
        k.untilIdle(60) { [self] in
            after(1.2) { [self] in
                check(run.state == .done, "the 9-step task runs to the end (state \(run.state))")
                stepsTask = recorder.recordID(run)
                let actions = run.steps.filter { $0.kind == .action }
                note("agentreplay \(k.engine): steps \(actions.map(\.text))")
                note("agentreplay \(k.engine): captures \(thumbs.captureLog.suffix(14))")
                // Each page-changing step: its own picture, the page's colour after it.
                var own = 0
                for (n, s) in actions.enumerated() where n < Self.expected.count {
                    let want = Self.expected[n]
                    let got = pageColour(s.id.uuidString)
                    if let ci = want.colour {
                        own += got == nil ? 0 : 1
                        let ok = got.map { Self.near($0, Self.rgb(Self.colours[ci])) } ?? false
                        check(ok, "step \(n + 1) “\(s.text)” keeps a picture of the page after it (\(got.map(Self.hex) ?? "none") vs \(Self.colours[ci]))")
                    } else {
                        check(got == nil, "step \(n + 1) “\(s.text)” changes nothing and keeps no picture of its own")
                    }
                }
                check(own == 7, "7 page-changing steps, 7 pictures (\(own))")
                let mem = thumbs.stepBytesInMemory
                check(thumbs.stepsInMemory <= AgentTaskThumbs.keepSteps, "step pictures in memory stay ≤ \(AgentTaskThumbs.keepSteps) (\(thumbs.stepsInMemory), \(mem / 1024) KB)")
                note("agentreplay \(k.engine): footprint \(t0 / 1_048_576) → \(AgentParallelCheck.footprint() / 1_048_576) MB over the task")
                thumbs.flushForTesting { [self] in
                    let keys = stepsTask.map { thumbs.store.keys(task: $0) } ?? []
                    let folder = stepsTask.flatMap { id in thumbs.store.file(task: id, key: AgentTaskPictureStore.card)?.deletingLastPathComponent() }
                    let sizes = ((try? FileManager.default.contentsOfDirectory(at: folder ?? URL(fileURLWithPath: "/nonexistent"), includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                        .compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
                    check(keys.count == 8 && sizes.allSatisfy { $0 <= thumbs.store.maxPictureBytes },
                          "on disk: 7 step pictures + the card, each ≤ \(thumbs.store.maxPictureBytes / 1024) KB (\(keys.count) files, \(sizes.reduce(0, +) / 1024) KB)")
                    openTaskView { [self] in stepThrough(done) }
                }
            }
        }
    }

    func openTaskView(_ then: @escaping () -> Void) {
        guard let id = stepsTask else { check(false, "the task has a record"); return then() }
        AgentPaneController.pane(of: c)?.close()
        AgentTasksPage.openTask(id, in: c, view: true)
        wait({ self.taskHost.map { TestAnchors.view("agenttask.replay.open", in: $0) != nil } ?? false }, 5) { then() }
    }

    func stepThrough(_ done: @escaping () -> Void) {
        guard let h = taskHost, let m = model else { check(false, "the task view is shown"); return done() }
        check(TestAnchors.view("agenttask.summary.replay", in: h) != nil, "the run's header has Step through too")
        k.press("agenttask.replay.open", "Step through", in: h, fallback: { m.openReplay() }) { [self] how in
            wait({ m.replay != nil && TestAnchors.view("agenttask.replay.label", in: h) != nil }, 4) { [self] in
                let frames = m.replayFrames
                check(m.replay == 0 && frames.count == Self.expected.count, "Step through opens on step 1 of \(frames.count) [\(how) click]")
                shot(h, "agentreplay-step1")
                var n = 0
                var how2 = how + " click"
                func look() {
                    let i = m.replay ?? -1
                    let f = i >= 0 && i < frames.count ? frames[i] : nil
                    let want = n < Self.expected.count ? Self.expected[n] : (prefix: "?", colour: nil)
                    let colour = f?.picture.flatMap { pageColour($0) }
                    let ci = want.colour ?? Self.expected[..<n].last(where: { $0.colour != nil })?.colour ?? 0
                    let shown = TestAnchors.view("agenttask.replay.picture", in: h) != nil
                    check(i == n && f?.label.hasPrefix(want.prefix) == true && shown && colour.map { Self.near($0, Self.rgb(Self.colours[ci])) } == true,
                          "step \(n + 1): “\(f?.label ?? "-")” with its page (\(colour.map(Self.hex) ?? "none")\(f?.carried == true ? ", unchanged" : "")) [\(how2)]")
                    if n == 4 { shot(h, "agentreplay-step5") }
                    guard n < frames.count - 1 else { return close() }
                    n += 1
                    key("right", fallback: { m.stepReplay(1) }) { h2 in how2 = h2 + " key"; self.after(0.25) { look() } }
                }
                func close() {
                    key("right", fallback: { m.stepReplay(1) }) { [self] _ in
                        check(m.replay == frames.count - 1, "→ on the last step stays there")
                        key("left", fallback: { m.stepReplay(-1) }) { [self] h3 in
                            check(m.replay == frames.count - 2, "← goes back a step [\(h3) key]")
                            key("escape", fallback: { m.closeReplay() }) { [self] h4 in
                                check(m.replay == nil && TestAnchors.view("agenttask.replay", in: h) == nil, "Esc closes the step-through [\(h4) key]")
                                done()
                            }
                        }
                    }
                }
                after(0.4) { look() }
            }
        }
    }

    // MARK: From the card

    func caseCard(_ done: @escaping () -> Void) {
        c.navigate(to: URL(string: "\(k.base)/home.html")!, newTab: true)
        after(0.6) { [self] in
            c.closeCommandBar()
            c.openCommandBar(mode: .newTab)
            after(0.4) { [self] in
                guard let bar = c.commandBar else { check(false, "the bar opens"); return done() }
                bar.setAskMode(true)
                after(0.6) { [self] in
                    guard let ask = bar.askPanel, let id = stepsTask, let record = recorder.tasks.first(where: { $0.id == id }) else {
                        check(false, "Ask's Recent tasks with the task"); return done()
                    }
                    ask.layoutSubtreeIfNeeded()
                    let hover: (@escaping () -> Void) -> Void = { [self] next in
                        guard real, let p = k.point("agentask.card.\(id)", in: ask) else { return next() }
                        UIDriverClient.run(["--move", "\(p.x)", "\(p.y + 20)"]) { _, _ in DispatchQueue.main.async { self.after(0.5, next) } }
                    }
                    hover { [self] in
                        if real { check(k.point("agentask.card.replay", in: ask) != nil, "hovering the finished task's card shows Step through") }
                        shot(ask, "agentreplay-card")
                        k.press("agentask.card.replay", "Step through on the card", in: ask, fallback: { bar.askPanel?.model.stepThrough?(record) }) { [self] how in
                            wait({ self.model?.taskID == id && self.model?.replay != nil }, 5) { [self] in
                                check(model?.taskID == id && model?.replay == 0, "the card's Step through opens the task view on step 1 [\(how) click]")
                                check(c.commandBar?.isParked != false, "… and the bar closes")
                                model?.closeReplay()
                                done()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: A typed secret

    func caseSecret(_ done: @escaping () -> Void) {
        let hold = 0.7
        let skips = thumbs.hiddenSkips
        k.start("secret", [.tool("navigate", ["url": "\(k.base)/replay-secret.html"]), .toolThenHold("wait_for_load", [:], hold: 1.9),
                           .toolThenHold("left_click", ["coordinate": [610, 62]], hold: hold), .toolThenHold("type", ["text": "fixture-secret-7731"], hold: hold),
                           .toolThenHold("left_click", ["coordinate": [120, 62]], hold: hold), .toolThenHold("read_page", ["mode": "text"], hold: hold),
                           .text("Signed in on the fixture.")], task: "Sign in on the secret fixture")
        k.untilIdle(60) { [self] in
            after(1.2) { [self] in
                let actions = run.steps.filter { $0.kind == .action }
                note("agentreplay \(k.engine): secret steps \(actions.map(\.text)); captures \(thumbs.captureLog.suffix(8))")
                guard let typed = actions.firstIndex(where: { AgentReplay.isSensitive($0.text) }), let id = recorder.recordID(run) else {
                    check(false, "the password step says (hidden)"); return done()
                }
                let later = Array(actions[typed...])
                check(later.allSatisfy { thumbs.stepInMemory($0.id.uuidString) == nil }, "no picture of the page from the password step on (\(later.count) steps)")
                check(thumbs.hiddenSkips > skips, "… the copies were refused (\(thumbs.hiddenSkips - skips))")
                let cardHidden = thumbs.captureLog.filter { $0.hasPrefix("task \(id) card") && $0.hasSuffix("hidden (typed secret)") }.count
                check(cardHidden >= 1, "… the card's copies after it too (\(cardHidden) refused; it keeps the page from before the password)")
                check(!run.steps.contains { $0.text.contains("fixture-secret") }, "no step holds the typed value")
                thumbs.flushForTesting { [self] in
                    let keys = Set(thumbs.store.keys(task: id))
                    let cardWrites = thumbs.writes.filter { $0 == "\(id)/\(AgentTaskPictureStore.card)" }.count
                    check(later.allSatisfy { !keys.contains($0.id.uuidString) } && cardWrites <= 1,
                          "nothing from the password step on is on disk (\(keys.count) pictures, all from before it; card written \(cardWrites)×, at Opening)")
                    AgentPaneController.pane(of: c)?.close()
                    AgentTasksPage.openTask(id, in: c, view: true)
                    wait({ self.model?.taskID == id }, 4) { [self] in
                        guard let m = model, let h = taskHost else { check(false, "the task view"); return done() }
                        m.openReplay(at: later.first?.id.uuidString)
                        after(0.6) { [self] in
                            let f = m.replay.flatMap { i in i < m.replayFrames.count ? m.replayFrames[i] : nil }
                            check(f?.hidden == true && TestAnchors.view("agenttask.replay.hidden", in: h) != nil,
                                  "the step-through says no picture was kept there (“\(f?.label ?? "-")”)")
                            shot(h, "agentreplay-secret")
                            m.closeReplay()
                            done()
                        }
                    }
                }
            }
        }
    }

    // MARK: The approval picture

    func caseApproval(_ done: @escaping () -> Void) {
        k.start("pay", [.tool("navigate", ["url": "\(k.base)/replay-checkout.html"]), .toolThenHold("wait_for_load", [:], hold: 1.0),
                        .tool("left_click", ["coordinate": [170, 324]]), .text("Ordered.")], task: "Buy the Pour kettle on the fixture shop")
        k.untilApproval { [self] in
            after(0.6) { [self] in
                let a = run.approval
                note("agentreplay \(k.engine): \(k.events.filter { $0.hasPrefix("approval crop") })")
                check(a?.sentence == "Airc will press “Pay €79.00”." && a?.summary != nil, "agentcopy's words stay (“\(a?.sentence ?? "-")” · \(a?.summary ?? "-"))")
                guard let crop = a?.crop, let w = run.runWindowID.flatMap({ AgentCenter.shared.windows[$0] }), let tab = w.activeTab else {
                    check(false, "the approval card has a picture of the button"); return deny(done)
                }
                w.driver.evaluate(tab, "(function(){var r=document.getElementById('pay').getBoundingClientRect();return JSON.stringify({x:r.left,y:r.top,w:r.width,h:r.height});})()") { [self] v in
                    let el = agentJSON(v).flatMap(AgentBridge.rect)
                    let f = crop.frame
                    let match = el.map { abs($0.minX - f.minX) < 1 && abs($0.minY - f.minY) < 1 && abs($0.width - f.width) < 1 && abs($0.height - f.height) < 1 } ?? false
                    check(match, "the crop is of exactly the Pay button: frame \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)) = the element's \(el.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "-")")
                    // Inside the outline: the button's green (left of its text); a corner: the page's white.
                    let t = crop.target
                    let inside = Self.colour(crop.image, at: CGPoint(x: t.minX + t.width * 0.06, y: t.midY))
                    let corner = Self.colour(crop.image, at: CGPoint(x: 0.02, y: 0.97))
                    check(Self.near(inside, Self.rgb("#1f8f5f")) && Self.near(corner, (255, 255, 255), tol: 20),
                          "… its pixels: the button inside the target (\(Self.hex(inside))), the page around it (\(Self.hex(corner))); crop \(crop.image.width)×\(crop.image.height) px")
                    // On screen: the outline over the button's place in the picture (window points, origin bottom-left).
                    let cf = k.frame("agentpane.approval.crop"), of = k.frame("agentpane.approval.crop.target")
                    if let cf, let of {
                        let want = CGRect(x: cf.minX + t.minX * cf.width - 3, y: cf.minY + (1 - t.maxY) * cf.height - 3, width: t.width * cf.width + 6, height: t.height * cf.height + 6)
                        let off = max(abs(want.minX - of.minX), abs(want.minY - of.minY), abs(want.width - of.width), abs(want.height - of.height))
                        check(off <= 2, "the pane's card shows the picture with the outline on the button (off by \(String(format: "%.1f", off)) pt; picture \(Int(cf.width))×\(Int(cf.height)) pt)")
                    } else {
                        check(false, "the pane's card shows the picture and its outline (\(cf == nil ? "no picture" : "no outline"))")
                    }
                    k.shot("agentreplay-approval")
                    // The task view's card shows it too.
                    guard let id = recorder.recordID(run) else { return deny(done) }
                    AgentTasksPage.openTask(id, in: c, view: true)
                    wait({ self.taskHost.map { TestAnchors.view("agenttask.approval.crop", in: $0) != nil } ?? false }, 4) { [self] in
                        guard let h = taskHost else { check(false, "the task view"); return deny(done) }
                        check(TestAnchors.view("agenttask.approval.crop", in: h) != nil && TestAnchors.view("agenttask.approval.crop.target", in: h) != nil,
                              "the task view's approval card shows the picture too")
                        shot(h, "agentreplay-approval-task")
                        k.press("agenttask.allow", "Allow once", in: h, fallback: { self.run.answerApproval(allow: true) }) { [self] how in
                            k.untilIdle { [self] in
                                check(run.state == .done && k.fake.targets.contains("/order") && run.approval == nil,
                                      "Allow once pays and the picture goes with the card [\(how) click]")
                                done()
                            }
                        }
                    }
                }
            }
        }
    }

    private func deny(_ done: @escaping () -> Void) {
        run.answerApproval(allow: false)
        k.untilIdle { done() }
    }

    func finish() { k.finish() }
}
#endif
