// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import QuartzCore

/// agentblankframes (aidemo6: three ~37 ms frames of the card's empty fill in the Airc Agent's main view, at Return
/// before "Starting…" and while the agent's page navigates): the main view at frame rate, off the main thread.
///
/// The window server's pictures of our own window (CGWindowListCreateImage on our window number: no Screen Recording;
/// AIRC_DISABLE_LEGACY_WINDOW_CAPTURE honoured), up to 120 a second at nominal resolution, each one checked below the
/// bar's strip and 40 pt in from the glow at the sides: a frame is an **empty card** when that region is one flat colour
/// (≥ 99 % of a grid within ±10 of its mean), with no "Starting…" text in its middle, and that colour is the card's own
/// fill (the theme's `surface`, ±8: what shows with no page; a white page is a page, the blank checks judge white), or
/// flat in any colour while `flatFails` says so (a page with content reduced to its bare background for a frame).
/// Consecutive identical pictures are one window-server frame (`distinct`).
final class AgentMainFrameSampler {
    struct Bad { var t: Double; var label: String; var mean: (Int, Int, Int) }
    struct Result {
        var pictures = 0
        var distinct = 0
        /// Pictures taken, and those never checked (a newer one came while the check was busy).
        var captured = 0
        var skipped = 0
        var bad: [Bad] = []
        var badImages: [(String, CGImage)] = []
        var labels: [String: Int] = [:]
        var summary: String {
            "\(pictures) pictures checked of \(captured) (\(skipped) skipped; \(distinct) distinct frames), \(bad.count) empty" +
                (bad.isEmpty ? "" : ": " + bad.prefix(6).map { String(format: "%.3f s [%@] rgb %d,%d,%d", $0.t, $0.label, $0.mean.0, $0.mean.1, $0.mean.2) }.joined(separator: "; "))
        }
    }

    private let wid: UInt32
    private var rect: CGRect
    /// The window's own rectangle (Quartz global points): the picture is the whole window, the page is cut from it.
    private var windowRect: CGRect
    /// Points from the top of the page left out (the bar, its hint).
    private let top: CGFloat
    private let queue = DispatchQueue(label: "airc.agentmain-frames", qos: .userInteractive)
    /// Pictures are checked here, one at a time, in order; up to 8 wait (the capture never waits for the check; past 8
    /// the oldest waiting one is skipped, and counted).
    private let checks = DispatchQueue(label: "airc.agentmain-frames.check", qos: .userInitiated)
    private var waiting: [(CGImage, Double, CGRect, CGRect, String)] = []
    private var checking = false
    private let lock = NSLock()
    private var running = false
    private var currentLabel = ""
    /// The card's fill (sRGB 0–255).
    private let fill: (Int, Int, Int)
    /// Labels whose flat frames fail whatever their colour (set before `start`).
    var flatFails: (String) -> Bool = { _ in false }
    private var result = Result()
    private var lastHash: UInt64?
    let started = CACurrentMediaTime()

    static var available: Bool { AgentPaneFlickerProbe.available }

    /// `view`: the card's page view (what the main view shows).
    init?(window: NSWindow, view: NSView, fill: NSColor, top: CGFloat = 80) {
        self.fill = Self.rgb(fill)
        guard Self.available, let r = AgentPaneFlickerProbe.rect(of: view, margin: -4), r.width > 200, r.height > 200 + top else { return nil }
        wid = UInt32(window.windowNumber)
        rect = r
        windowRect = Self.globalRect(window)
        self.top = top
    }

    static func globalRect(_ w: NSWindow) -> CGRect {
        let f = w.frame, top = NSScreen.screens.first?.frame.maxY ?? f.maxY
        return CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height)
    }

    static func rgb(_ c: NSColor) -> (Int, Int, Int) {
        let s = c.usingColorSpace(.sRGB) ?? c
        return (Int((s.redComponent * 255).rounded()), Int((s.greenComponent * 255).rounded()), Int((s.blueComponent * 255).rounded()))
    }

    /// What the check is doing now (the report's label of each bad frame), and where the page is now (the card
    /// narrows when the pane opens); from the main thread.
    func update(_ label: String, view: NSView? = nil) {
        let r = view.flatMap { AgentPaneFlickerProbe.rect(of: $0, margin: -4) }
        lock.lock()
        currentLabel = label
        if let r, r.width > 200, r.height > 200 + top { rect = r }
        lock.unlock()
    }

    /// Where the page is follows `view` every main-thread turn, before Core Animation commits it (the card narrows in
    /// the same turn the pane opens: a frame right then is checked where the page is).
    private var observer: CFRunLoopObserver?

    func start(following view: NSView) {
        lock.lock(); running = true; lock.unlock()
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self, weak view] _, _ in
            guard let self, let view, let w = view.window, let r = AgentPaneFlickerProbe.rect(of: view, margin: -4), r.width > 200, r.height > 200 + self.top else { return }
            let wr = Self.globalRect(w)
            self.lock.lock(); self.rect = r; self.windowRect = wr; self.lock.unlock()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
        observer = o
        queue.async { [self] in loop() }
    }

    /// Stops and hands over what it saw (main thread).
    func stop(_ done: @escaping (Result) -> Void) {
        if let o = observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
        observer = nil
        lock.lock(); running = false; lock.unlock()
        queue.async { [self] in
            // After the last picture's check.
            func finish(_ tries: Int) {
                lock.lock(); let busy = checking || !waiting.isEmpty; let r = result; lock.unlock()
                if busy, tries < 200 { return checks.asyncAfter(deadline: .now() + 0.01) { finish(tries + 1) } }
                DispatchQueue.main.async { done(r) }
            }
            finish(0)
        }
    }

    private func loop() {
        var next = CACurrentMediaTime()
        while true {
            lock.lock(); let go = running; let label = currentLabel; let r = rect; let wr = windowRect; lock.unlock()
            guard go else { return }
            let t = CACurrentMediaTime() - started
            if let img = Self.capture(wid) { hand(img, t, r, wr, label) }
            next += 1.0 / 120
            let d = next - CACurrentMediaTime()
            if d > 0 { usleep(UInt32(d * 1_000_000)) } else { next = CACurrentMediaTime() }
        }
    }

    /// The whole window, as WindowRecorder takes it for the demo (its ~30 a second came from this call; a sub-rectangle
    /// at nominal resolution managed ~12 a second in batch 1).
    static func capture(_ wid: UInt32) -> CGImage? {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        // CGRectNull, kCGWindowListOptionIncludingWindow, kCGWindowImageBestResolution | kCGWindowImageBoundsIgnoreFraming.
        return unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, wid, (1 << 3) | (1 << 0))?.takeRetainedValue()
    }

    private func hand(_ img: CGImage, _ t: Double, _ r: CGRect, _ wr: CGRect, _ label: String) {
        lock.lock()
        result.captured += 1
        if checking {
            if waiting.count >= 8 { waiting.removeFirst(); result.skipped += 1 }
            waiting.append((img, t, r, wr, label))
            lock.unlock()
            return
        }
        checking = true
        lock.unlock()
        checks.async { [self] in
            var next: (CGImage, Double, CGRect, CGRect, String)? = (img, t, r, wr, label)
            while let n = next {
                if let page = Self.crop(n.0, n.2, n.3) { analyse(page, t: n.1, rect: n.2, label: n.4) }
                lock.lock()
                next = waiting.isEmpty ? nil : waiting.removeFirst()
                if next == nil { checking = false }
                lock.unlock()
            }
        }
    }

    /// The page's part of the window's picture.
    static func crop(_ img: CGImage, _ r: CGRect, _ wr: CGRect) -> CGImage? {
        guard wr.width > 0 else { return nil }
        let s = CGFloat(img.width) / wr.width
        return img.cropping(to: CGRect(x: ((r.minX - wr.minX) * s).rounded(), y: ((r.minY - wr.minY) * s).rounded(),
                                       width: (r.width * s).rounded(), height: (r.height * s).rounded()))
    }

    private func analyse(_ img: CGImage, t: Double, rect: CGRect, label: String) {
        // A quarter of the 2× picture (half the nominal size) is plenty for flat colour and 13 pt text.
        let w = max(64, img.width / 4), h = max(64, img.height / 4)
        var d = [UInt8](repeating: 0, count: w * h * 4)
        let ok = d.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return }
        func at(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * w + x) * 4
            return (Int(d[i]), Int(d[i + 1]), Int(d[i + 2]))
        }
        // One window-server frame shows up in several pictures: a cheap hash tells them apart.
        var hash: UInt64 = 1469598103934665603
        for y in Swift.stride(from: 0, to: h, by: 5) { for x in Swift.stride(from: 0, to: w, by: 7) {
            let p = at(x, y)
            hash = (hash ^ UInt64(p.0 << 16 | p.1 << 8 | p.2)) &* 1099511628211
        } }
        let fresh = hash != lastHash
        lastHash = hash
        let scale = CGFloat(h) / rect.height
        // 40 pt in from the sides and the bottom: the glow's inner shadow tints the edges of the agent's page.
        let y0 = Int(top * scale), edge = Int(40 * scale), step = max(3, min(w, h) / 60)
        var sum = (0, 0, 0), n = 0
        var grid: [(Int, Int, Int)] = []
        for y in Swift.stride(from: y0, to: h - edge, by: step) { for x in Swift.stride(from: edge, to: w - edge, by: step) {
            let p = at(x, y)
            grid.append(p)
            sum.0 += p.0; sum.1 += p.1; sum.2 += p.2; n += 1
        } }
        guard n > 0 else { return }
        let mean = (sum.0 / n, sum.1 / n, sum.2 / n)
        let near = grid.filter { abs($0.0 - mean.0) <= 10 && abs($0.1 - mean.1) <= 10 && abs($0.2 - mean.2) <= 10 }.count
        var empty = Double(near) >= 0.99 * Double(n)
        if empty {
            // "Starting…" (the cover) in its row: its text differs from the fill. agentcheckfix: also while it fades in
            // and moves as the card narrows (agentpolish r7 and the 0.1.68 baseline, Chromium blankask 0.12–0.14 s: the
            // text faint in the middle, at most 15–55 from the wash, or drawn whole off-centre): text is any pixel over
            // 24 across the row, 40 pt in from the sides. Every frame flagged so far that isn't the cover (empty cards,
            // white frames, bare pages, agentblankframes' A/B) has 0 there; the cover's 61–112 (measured on the saved frames).
            let cy = h / 2, dy = Int(12 * scale)
            var text = 0
            for y in max(0, cy - dy)..<min(h, cy + dy) { for x in edge..<max(edge, w - edge) {
                let p = at(x, y)
                if abs(p.0 - mean.0) + abs(p.1 - mean.1) + abs(p.2 - mean.2) > 24 { text += 1 }
            } }
            if text >= 4 { empty = false }
        }
        // Flat in the card's own fill: an empty card, at any time. Flat in any other colour: only while `flatFails`
        // says so for the label (from Return to the first page, where every frame is the person's page with content,
        // the bar, or "Starting…": a flat one is a page reduced to its bare background, aidemo6's frame at Return).
        if empty, abs(fill.0 - mean.0) > 8 || abs(fill.1 - mean.1) > 8 || abs(fill.2 - mean.2) > 8, !flatFails(label) { empty = false }
        lock.lock()
        result.pictures += 1
        if fresh { result.distinct += 1 }
        result.labels[label, default: 0] += 1
        if empty, fresh {
            result.bad.append(Bad(t: t, label: label, mean: mean))
            if result.badImages.count < 10 { result.badImages.append((String(format: "%07.3f", t), img)) }
        }
        lock.unlock()
    }
}

extension AgentMainCheck {
    /// agentblankframes: 12 link clicks between two pages, the main view sampled at frame rate throughout.
    func caseLinks(_ done: @escaping () -> Void) {
        let clicks = 12
        var turns: [FakeModelServer.Turn] = [.tool("navigate", ["url": "\(base)/am-la.html"])]
        for _ in 0..<clicks { turns += [.tool("left_click", ["coordinate": [240, 260]]), .tool("wait", ["duration": 0.5])] }
        turns.append(.text("Clicked through."))
        let frames = startFrames("links")
        var paths: [String] = []
        var sampling = true
        func tick() {
            guard sampling else { return }
            let p = entry?.page?.url?.path ?? "-"
            if paths.last != p { paths.append(p) }
            frames?.update("\(p) #\(paths.count)", view: c.card.hostView)
            after(0.016, tick)
        }
        tick()
        k.start("links", turns, task: "Click through the two pages")
        wait({ self.k.events.contains("state done") || self.k.events.contains { $0.hasPrefix("state failed") || $0.hasPrefix("state stopped") } }, 60) { [self] in
            sampling = false
            let pages = paths.filter { $0.hasPrefix("/am-l") }
            note("agentmain \(engine): links: pages \(pages.joined(separator: " → "))")
            check(run.state == .done && pages.count >= clicks + 1, "links: \(clicks) link clicks, each a new page in the main view (\(pages.count) pages, \(run.state))")
            finishFrames(frames, "links", "through \(clicks) link clicks", minimum: 150) { [self] in
                if let id = entry?.tabID { c.closeTab(id) }
                done()
            }
        }
    }

    /// agentcheckfix: a case sampled at frame rate starts from the person's own page in the main view. After another
    /// case in the same launch the window can show no tab at all (two closes its tabs: the Space's empty card, the
    /// outside app's pill fading; agentpolish r7/r8 and the 0.1.68 baseline "long: empty card at 0.000–0.1 s" in every
    /// full launch) or the last task's finished page: frames of that case's teardown, not of this one. So: the person's
    /// tab (the home tab, else their shown tab, else a new one) on a page with content in a colour no check looks for
    /// (`person`: a white page there read as a white frame of the next task's tab while it was held at the switch), loaded
    /// and drawn, and only then the sampler; from there every frame counts, the task's start included. The same in a
    /// launch of the case alone (the release catalog's form).
    func onPersonPage(_ then: @escaping () -> Void) {
        // An A/B of this step (agentcheckfix): AIRC_AGENTMAIN_PERSONPAGE_OFF=1 starts the case where the last one left off.
        if ProcessInfo.processInfo.environment["AIRC_AGENTMAIN_PERSONPAGE_OFF"] == "1" { return then() }
        let person: (String) -> Bool = { [self] id in
            c.store.tab(id)?.spaceID == c.currentSpaceID && c.engineTab(for: id).map { !$0.isClosed } == true && main.entry(tabID: id, in: c) == nil
        }
        let before = c.shownTabID ?? "none"
        if let id = homeTabID, person(id) {
            if c.shownTabID != id { c.show(id) }
        } else if c.shownTabID.map(person) != true {
            c.navigate(to: URL(string: "\(base)/am-person.html")!, newTab: true)
        }
        let shownPage = { self.c.shownTabID.flatMap { self.c.engineTab(for: $0) } }
        wait({ self.c.shownTabID.map(person) == true && shownPage() != nil }, 10) { [self] in
            if shownPage()?.url?.path != "/am-person.html" { c.navigate(to: URL(string: "\(base)/am-person.html")!, newTab: false) }
            wait({ shownPage().map { $0.url?.path == "/am-person.html" && !$0.isLoading } == true }, 15) { [self] in
                note("agentmain \(engine): the person's page in the main view before sampling (was \(before), now \(c.shownTabID ?? "none") \(shownPage()?.url?.path ?? "-"))")
                // Its first frames drawn, the previous case's fades over.
                after(0.8, then)
            }
        }
    }

    /// A sampler over the main view's page, started now (nil, with a FAIL-ENV note, when the window server gives no
    /// pictures).
    func startFrames(_ name: String) -> AgentMainFrameSampler? {
        guard let v = c.card.hostView, let s = AgentMainFrameSampler(window: c.window, view: v, fill: c.currentPalette.resolved.surface.nsColor) else {
            note("FAIL-ENV agentmain \(engine): \(name): no window-server pictures for the frame sampler")
            return nil
        }
        s.start(following: v)
        return s
    }

    /// Stops `s`, checks it saw frames and no empty card, writes the empty frames (if any) for the report.
    func finishFrames(_ s: AgentMainFrameSampler?, _ name: String, _ what: String, minimum: Int = 60, _ done: @escaping () -> Void) {
        guard let s else { return done() }
        s.stop { [self] r in
            note("agentmain \(engine): \(name) frames: card fill \(AgentMainFrameSampler.rgb(c.currentPalette.resolved.surface.nsColor)); \(r.summary); labels \(r.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))\(AgentMainView.blankFramesFix ? "" : " [AIRC_BLANKFRAMES_OFF]")")
            if !r.badImages.isEmpty {
                let dir = runner.dir.appendingPathComponent("agentmain-emptyframes-\(name)-\(engine)", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for (t, img) in r.badImages {
                    if let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                        try? png.write(to: dir.appendingPathComponent("t\(t).png"))
                    }
                }
            }
            check(r.distinct >= minimum, "\(name): the main view sampled at frame rate \(what) (\(r.distinct) distinct frames of \(r.pictures) pictures)")
            check(r.bad.isEmpty, "\(name): … never an empty card in the main view, at any frame (\(r.summary))")
            done()
        }
    }
}
#endif
