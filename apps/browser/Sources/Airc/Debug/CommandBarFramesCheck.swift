// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import AircDesign
import AircKit
import QuartzCore

/// `--script cbframes` (both engines, fbdec9: "the ⌘T search still flickers"): what the window server shows of the
/// Command Bar's rows while a person types, frame by frame. The window server's pictures of our own window
/// (CGWindowListCreateImage on our window number, as agentpane2's flicker probe: no Screen Recording) at 60 Hz over
/// the rows (below the input, so the caret's blink isn't in them) while words are typed a key at a time (~180 ms
/// apart, real keys from the UI driver with AIRC_REAL_KEYS=1, else the bar's own typing), with a pause after each word
/// (keyblink's idle label redraw comes 100 ms into it). A flicker is a picture that differs from the one before and the
/// one after while those two are the same (A→B→A: something showed for a frame and went back), or a frame where a row
/// that showed text a frame before and after is blank. FAIL on any; each is logged with its time from the last key and
/// written as before/during/after PNGs. Also the rows' own record (CommandBarView.onRowsReloaded) per key.
/// History rows of different lengths (so labels change width and overflow), a few tabs. No network.
extension SnapshotRunner {
    func commandBarFramesCheck() {
        let tag = app?.engine is WebKitEngine ? "cbframes (WebKit)" : "cbframes (Chromium)"
        let real = UIDriverClient.requested
        let words = (ProcessInfo.processInfo.environment["AIRC_CBFRAMES_WORDS"] ?? "weather,history,gap news,the")
            .split(separator: ",").map(String.init)
        // AIRC_CBFRAMES_GAP_MS: the time between keys (fast typists ~80 ms).
        let keyGap = (ProcessInfo.processInfo.environment["AIRC_CBFRAMES_GAP_MS"].flatMap(Double.init) ?? 180) / 1000, pause = 0.7
        var probe: CommandBarFrameProbe?
        var keys: [(t: Double, typed: String)] = []
        _ = CommandBarView.labelFlip   // keyblink sets the idle redraw when the first row is made: read it after that
        let labelFlip = AircFadingLabel.idleRedrawDelay.map { "\(Int($0 * 1000)) ms" } ?? "off"

        var server: LocalPageServer?
        var port: UInt16 = 0
        var selfTest: (from: Double, to: Double)?
        if real { activateForRealInput() }
        // Live suggestions on, as a person has them: a loopback stand-in answering after 30–150 ms (as cbflicker's).
        step { done in
            server = LocalPageServer(responses: [:])
            var n = 0
            server?.requestHandler = { r in
                guard r.target.contains("q="), let raw = URLComponents(string: "http://x" + r.target)?.queryItems?.first(where: { $0.name == "q" })?.value
                else { return nil }
                let q = raw.replacingOccurrences(of: "+", with: " ")
                n += 1
                let list = [q + " forecast", q + " today", q + " near me"].map { "\"\($0)\"" }.joined(separator: ",")
                return LocalPageServer.Page(headers: ["Content-Type": "application/json"], body: "[\"\(q)\",[\(list)]]",
                                            delay: Double(30 + n * 37 % 121) / 1000)
            }
            server?.start { p in port = p ?? 0; done() }
        }
        run { [self] in
            if port != 0 {
                SearchEngineStandIn.origin = "http://127.0.0.1:\(port)"
                app?.settings.values.suggestionsEnabled = true
            }
            note("\(tag): keyblink idle redraw \(labelFlip), \(real ? "real keys" : "the bar's own typing"), words \(words)")
            let profile = c.store.profile(ofSpace: c.currentSpaceID).id
            let titles = ["Weather forecast for the week ahead in the mountains", "Weather radar", "Weatherproof jackets review and long buying guide",
                          "History of the printing press", "History", "Historic places near you with a very long title that overflows the row",
                          "Gap year ideas", "Gap news", "Gap news today: the longest headline the row has to fade out at its edge",
                          "The Verge", "The weather channel live", "The history channel schedule"]
            for (i, t) in titles.enumerated() {
                let slug = t.lowercased().replacingOccurrences(of: " ", with: "-").filter { $0.isLetter || $0 == "-" }
                app?.history.recordVisit(profileID: profile, url: "https://history.example/\(slug)/\(String(repeating: "x", count: i * 3))",
                                         title: t, typed: i % 2 == 0)
            }
            // AIRC_CBFRAMES_HISTORY=<n>: n more visits whose titles match every word typed (a well-used profile).
            let more = Int(ProcessInfo.processInfo.environment["AIRC_CBFRAMES_HISTORY"] ?? "") ?? 0
            for i in 0..<more {
                let w = ["weather", "history", "gap news", "the"][i % 4]
                app?.history.recordVisit(profileID: profile, url: "https://site\(i).example/\(w.replacingOccurrences(of: " ", with: "-"))/\(String(repeating: "p", count: i % 40))",
                                         title: "\(w.capitalized) page \(i) \(String(repeating: "and more ", count: i % 7))", typed: i % 3 == 0)
            }
            // AIRC_CBFRAMES_DARK=1: dark mode (NSApp appearance), as the owner may use it.
            if ProcessInfo.processInfo.environment["AIRC_CBFRAMES_DARK"] == "1" { NSApp.appearance = NSAppearance(named: .darkAqua) }
            note("\(tag): \(titles.count + more) history visits, dark \(NSApp.appearance?.name == .darkAqua)")
            for t in ["Weather notes", "History notes", "Gap planning"] {
                _ = try? c.store.openTab(url: "data:text/html,<title>\(t)</title>", inSpace: c.currentSpaceID, activate: false, title: t)
            }
            c.reloadAll(animated: false)
            c.openCommandBar(mode: .newTab)
        }
        wait(1.2)
        run { [self] in
            guard CommandBarFrameProbe.available else { return note("SKIP \(tag): no window-server pictures (CGWindowListCreateImage)") }
            guard let bar = c.commandBar, let w = bar.window else { return check(false, "\(tag): the Command Bar is open") }
            // The rows: the bar below its input field.
            let input = bar.inputFrame
            let rowsInBar = NSRect(x: bar.bounds.minX, y: bar.isFlipped ? input.maxY + 4 : bar.bounds.minY,
                                   width: bar.bounds.width, height: bar.isFlipped ? bar.bounds.maxY - input.maxY - 4 : input.minY - 4)
            let r = w.convertToScreen(bar.convert(rowsInBar, to: nil))
            guard let main = NSScreen.screens.first, r.height > 40 else { return check(false, "\(tag): the rows' rectangle (\(r))") }
            let quartz = CGRect(x: r.minX, y: main.frame.maxY - r.maxY, width: r.width, height: r.height)
            probe = CommandBarFrameProbe(windowNumber: w.windowNumber, rect: quartz)
            probe?.start()
        }
        for word in words {
            for n in 1...word.count {
                let typed = String(word.prefix(n))
                step { [self] done in
                    guard probe != nil else { return done() }
                    let ch = String(word[word.index(word.startIndex, offsetBy: n - 1)])
                    keys.append((CACurrentMediaTime(), typed))
                    if real {
                        UIDriverClient.press([ch == " " ? "space" : ch], pid: getpid()) { ok, out in
                            if !ok { self.note("FAIL-ENV \(tag) [real keys] \(ch): \(out)") }
                            done()
                        }
                    } else {
                        c.commandBar?.type(typed)
                        done()
                    }
                }
                wait(keyGap)
            }
            wait(pause)
            // The next word from an empty field (⌫ all, as a person selecting the text and typing over it).
            run { [self] in keys.append((CACurrentMediaTime(), "")); c.commandBar?.type("") }
            wait(pause)
        }
        // Self-test: the probe must see a row that blanks for ~2 frames and comes back.
        run { [self] in
            c.commandBar?.type("weather")
        }
        wait(0.8)
        step { [self] done in
            guard let probe, let row = c.commandBar?.rowViewsForTesting.first else { return done() }
            let from = CACurrentMediaTime() - probe.started
            row.isHidden = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) {
                row.isHidden = false
                selfTest = (from, CACurrentMediaTime() - probe.started + 0.05)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: done)
            }
        }
        run { [self] in
            guard let probe else { return }
            probe.stop()
            let result = probe.analyse(keys: keys.map(\.t))
            note("\(tag): \(probe.frames.count) frames in \(String(format: "%.1f", probe.duration)) s "
                 + "(\(String(format: "%.0f", Double(probe.frames.count) / max(probe.duration, 0.1))) Hz, \(probe.failedCaptures) failed captures), "
                 + "\(keys.count) keys; changes \(result.changes)")
            for (i, f) in result.flickers.enumerated() {
                note("\(tag): flicker \(i + 1): \(f.kind) at \(String(format: "%.0f", f.t * 1000)) ms for \(String(format: "%.0f", f.lasted * 1000)) ms, \(String(format: "%.0f", f.sinceKey * 1000)) ms after the key "
                     + "'\(keys.last { $0.t - probe.started <= f.t }?.typed ?? "-")', \(f.pixels) px")
                if i < 6 { probe.write(f, to: dir, name: "cbframes-\(app?.engine is WebKitEngine ? "webkit" : "chromium")-flicker\(i + 1)") }
            }
            // A picture that came back after 150 ms or more is rows changing and changing back (cbflicker's), not a flash.
            let inTest = { (f: CommandBarFrameProbe.Flicker) in selfTest.map { f.t >= $0.from - 0.02 && f.t <= $0.to } ?? false }
            check(result.flickers.contains(where: inTest), "\(tag): self-test: the probe sees a row blank for two frames")
            let flashes = result.flickers.filter { $0.lasted < 0.15 && !inTest($0) }
            let idle = flashes.filter { $0.sinceKey > 0.09 }.count
            check(probe.frames.count > Int(probe.duration * 30), "\(tag): the window server gave pictures at 30 Hz or more (\(probe.frames.count) in \(String(format: "%.1f", probe.duration)) s)")
            check(flashes.isEmpty,
                  "\(tag): the rows never flash a picture that goes back within 150 ms while typing (\(flashes.count) flashes of \(result.flickers.count) A→B→A, \(idle) of them 90 ms or more after a key; idle redraw \(labelFlip))")
            c.closeCommandBar()
            SearchEngineStandIn.origin = nil
            server?.stop()
            NSApp.appearance = nil
        }
    }
}

/// The window server's pictures of a rectangle of one of our windows, on a 60 Hz timer off the main thread, kept as
/// small grey images for comparing.
final class CommandBarFrameProbe {
    struct Frame { let t: Double; let grey: [UInt8]; let w: Int; let h: Int }
    /// `lasted`: how long B stayed on screen (to the next different picture).
    struct Flicker { let kind: String; let t: Double; let sinceKey: Double; let lasted: Double; let pixels: Int; let frames: [Frame] }

    let windowNumber: Int
    let rect: CGRect
    private(set) var frames: [Frame] = []
    private(set) var failedCaptures = 0
    private(set) var started = 0.0
    private(set) var duration = 0.0
    private let queue = DispatchQueue(label: "airc.cbframes", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private let lock = NSLock()

    static var available: Bool { AgentPaneFlickerProbe.available }

    init(windowNumber: Int, rect: CGRect) {
        self.windowNumber = windowNumber
        self.rect = rect
    }

    func start() {
        started = CACurrentMediaTime()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        let wid = UInt32(windowNumber)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let at = CACurrentMediaTime() - self.started
            guard let img = AgentPaneFlickerProbe.capture(wid, self.rect), let f = Self.grey(img, t: at) else {
                self.lock.lock(); self.failedCaptures += 1; self.lock.unlock(); return
            }
            self.lock.lock(); self.frames.append(f); self.lock.unlock()
        }
        timer = t
        t.resume()
    }

    func stop() {
        queue.sync { timer?.cancel() }
        duration = CACurrentMediaTime() - started
    }

    /// A quarter-size grey copy (enough to see a label come and go, cheap to compare and keep).
    private static func grey(_ img: CGImage, t: Double) -> Frame? {
        let w = max(1, img.width / 4), h = max(1, img.height / 4)
        var d = [UInt8](repeating: 0, count: w * h)
        let ok = d.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? Frame(t: t, grey: d, w: w, h: h) : nil
    }

    /// Pixels that differ by more than 40 grey levels.
    private static func diff(_ a: Frame, _ b: Frame) -> Int {
        guard a.w == b.w, a.h == b.h else { return .max }
        var n = 0
        for i in 0..<a.grey.count where abs(Int(a.grey[i]) - Int(b.grey[i])) > 40 { n += 1 }
        return n
    }

    /// A→B→A: B differs from both neighbours (≥ 24 px each) while they're the same (≤ 4 px). Duplicate captures of
    /// one window-server frame are dropped first (the timer can run faster than the screen updates).
    func analyse(keys: [Double]) -> (flickers: [Flicker], changes: Int) {
        lock.lock(); let all = frames; lock.unlock()
        var distinct: [Frame] = []
        for f in all {
            if let last = distinct.last, Self.diff(last, f) == 0 { continue }
            distinct.append(f)
        }
        var out: [Flicker] = []
        let keyTimes = keys.map { $0 - started }
        if distinct.count >= 3 {
            for j in 1..<(distinct.count - 1) {
                let a = distinct[j - 1], b = distinct[j], c = distinct[j + 1]
                let ab = Self.diff(a, b), bc = Self.diff(b, c), ac = Self.diff(a, c)
                guard ab >= 24, bc >= 24, ac <= 4 else { continue }
                let since = b.t - (keyTimes.last { $0 <= b.t } ?? 0)
                out.append(Flicker(kind: "A→B→A", t: b.t, sinceKey: since, lasted: c.t - b.t, pixels: min(ab, bc), frames: [a, b, c]))
            }
        }
        return (out, max(0, distinct.count - 1))
    }

    /// before/during/after PNGs of a flicker (the grey copies).
    func write(_ f: Flicker, to dir: URL, name: String) {
        for (k, fr) in f.frames.enumerated() {
            var d = fr.grey
            let img = d.withUnsafeMutableBytes { p in
                CGContext(data: p.baseAddress, width: fr.w, height: fr.h, bitsPerComponent: 8, bytesPerRow: fr.w,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
            }
            guard let img else { continue }
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)-\(k).png"))
        }
    }
}
#endif
