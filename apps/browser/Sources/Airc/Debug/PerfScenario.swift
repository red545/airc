// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AircDesign
import AircKit
import AppKit
import Darwin
import QuartzCore
#if canImport(AircCore)
import AircCore
#endif

/// Launch timestamps for `--script perf`: process start (from the kernel), the window, and the first time the main
/// thread was free to take input after it.
/// Launch times from the launch timeline (App/LaunchTimeline.swift): the window on screen, and interactive, the next
/// time the run loop is about to wait after it (Core Animation has committed the frame and no work is queued). A
/// check starts only once every profile is ready, later than both.
enum PerfLaunch {
    static var processStart: Date? { LaunchTimeline.processStart }
    static var windowAt: Date? { at("window on screen") }
    static var interactiveAt: Date? { at("interactive") }
    private static func at(_ name: String) -> Date? {
        LaunchTimeline.first(name).map { LaunchTimeline.processStart.addingTimeInterval($0 / 1000) }
    }
    /// Kept for SnapshotRunner's call; the timeline marks the window itself.
    static func windowOpened() {}
}

/// The display's frames while a measurement runs (CADisplayLink), so an action's time is taken to the frame that
/// presents it, not to the layout pass. Stopped while idle. With the display asleep there are no frames: then the
/// Core Animation commit is reported instead and `source` says so.
final class FrameClock: NSObject {
    private var link: CADisplayLink?
    private(set) var ticks: [CFTimeInterval] = []
    private(set) var interval: CFTimeInterval?

    func start(on view: NSView) {
        guard link == nil else { return }
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ l: CADisplayLink) {
        ticks.append(l.timestamp)
        let d = l.targetTimestamp - l.timestamp
        if d > 0 { interval = d }
        if ticks.count > 4000 { ticks.removeFirst(1000) }
        // Handlers run once per frame until they return false (`--script frames` starts its actions on a frame).
        let handlers = onTick
        onTick = []
        onTick += handlers.filter { $0(l.timestamp) }
    }

    private var onTick: [(CFTimeInterval) -> Bool] = []

    /// Runs `block` in the next frame's callback, right after its vsync (`timestamp`).
    func atNextFrame(_ block: @escaping (CFTimeInterval) -> Void) {
        onTick.append { block($0); return false }
    }

    /// Runs `block` in every frame's callback until it returns false.
    func everyFrame(_ block: @escaping (CFTimeInterval) -> Bool) { onTick.append(block) }

    /// The vsyncs between `a` and `b` as the main thread saw them, and how far apart they were.
    func deltas(from a: CFTimeInterval, to b: CFTimeInterval) -> [Double] {
        let window = ticks.filter { $0 >= a && $0 <= b }
        return zip(window, window.dropFirst()).map { ($0.1 - $0.0) * 1000 }
    }

    var running: Bool { !ticks.isEmpty }
    /// A frame arrived in the last 100 ms (the display is on and the window on it).
    var isTicking: Bool { (ticks.last.map { CACurrentMediaTime() - $0 < 0.1 }) ?? false }
    var refreshHz: Double? { interval.map { 1 / $0 } }

    /// The first frame shown after a commit at `t` (the next vsync).
    func presented(after t: CFTimeInterval) -> CFTimeInterval? { ticks.first { $0 >= t } }

    /// Frames missed between `a` and `b`: gaps longer than 1.5 intervals, counted in whole frames.
    func dropped(from a: CFTimeInterval, to b: CFTimeInterval) -> Int {
        guard let interval else { return 0 }
        let window = ticks.filter { $0 >= a && $0 <= b }
        return zip(window, window.dropFirst()).reduce(0) { n, p in
            let gap = p.1 - p.0
            return n + (gap > interval * 1.5 ? Int((gap / interval).rounded()) - 1 : 0)
        }
    }
}

extension SnapshotRunner {
    /// `--script perf`: the reference workload from `--perf-workload` (3 profiles, 6 Spaces, 30 tabs, the 8 recent
    /// ones loaded), timings to the presented frame, then idle until the harness asks for the 100-tab leak cycle
    /// through `--perf-control`. Events are JSON lines in `--perf-events`. See infra/perf/README.md.
    func perfScenario() {
        let o = LaunchOptions.current
        guard let workloadURL = o.perfWorkload, let data = try? Data(contentsOf: workloadURL),
              let workload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            note("perf: no readable --perf-workload")
            return finish()
        }
        let perf = PerfRun(runner: self, events: o.perfEvents, control: o.perfControl)
        objc_setAssociatedObject(self, &perfRunKey, perf, .OBJC_ASSOCIATION_RETAIN)
        perf.seed(workload, loadAll: o.perfLoadAll)
        waitForWorkload(perf)
        run { perf.emitReady() }
        perf.reportPages()
        run { perf.watchControl() }
        // The all-loaded variant (MEM-4) only needs its pages: no timings, no leak cycle. The reference run's timed
        // actions show every loaded page once; they wait until the harness has sampled memory and idle CPU (its
        // "measure" action), so those are taken from the same untouched state as Chrome's.
        if !o.perfLoadAll {
            step { done in perf.whenMeasureRequested(done) }
            perf.measureTimings()
        }
        // Keep running (no snapshots, no periodic UI work) until the harness ends the run.
        step { _ in }
    }

    private func waitForWorkload(_ perf: PerfRun) {
        step { [self] done in
            let deadline = Date().addingTimeInterval(20)
            func poll() {
                let pages = perf.loaded.compactMap { c.engineTab(for: $0) }
                if pages.allSatisfy({ !$0.isLoading }) || Date() > deadline {
                    // At most 20 s per page, then stop navigation (the harness's rule).
                    pages.filter(\.isLoading).forEach { $0.stop() }
                    perf.stopped = pages.filter(\.isLoading).count
                    return done()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: poll)
            }
            poll()
        }
    }
}

private var perfRunKey = 0

/// One perf run's state.
final class PerfRun {
    unowned let runner: SnapshotRunner
    var c: WindowController { runner.c }
    private let events: FileHandle?
    private let control: URL?
    private var controlSource: DispatchSourceFileSystemObject?
    private var leakStarted = false
    let clock = FrameClock()
    /// The recent tabs whose pages are loaded.
    var loaded: [String] = []
    var stopped = 0
    private var timings: [String: Any] = [:]

    init(runner: SnapshotRunner, events: URL?, control: URL?) {
        self.runner = runner
        self.control = control
        if let events {
            FileManager.default.createFile(atPath: events.path, contents: nil)
            self.events = try? FileHandle(forWritingTo: events)
        } else {
            self.events = nil
        }
    }

    /// One JSON line, flushed to disk at once.
    func emit(_ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return }
        events?.seekToEndOfFile()
        events?.write(data + Data("\n".utf8))
        try? events?.synchronize()
        runner.note("perf event: " + (String(data: data, encoding: .utf8) ?? ""))
    }

    // MARK: Workload

    func seed(_ w: [String: Any], loadAll: Bool = false) {
        runner.run { [self] in
            let store = c.store
            let names = (w["profiles"] as? [String]) ?? []
            do {
                // Profile 0 is the default one; the others take the warm spare, as a person's would.
                var profileIDs: [String] = []
                for (i, n) in names.enumerated() {
                    if i == 0 {
                        try store.updateProfile(store.defaultProfile.id) { $0.name = n }
                        profileIDs.append(store.defaultProfile.id)
                    } else {
                        profileIDs.append(try c.profiles.createProfile(name: n, emoji: "", color: nil).id)
                    }
                }
                var spaceIDs: [Int: String] = [:]
                var after = store.selectedSpace.id
                for s in (w["spaces"] as? [[String: Any]]) ?? [] {
                    guard let id = s["id"] as? Int, let p = s["profile"] as? Int, profileIDs.indices.contains(p) else { continue }
                    if spaceIDs.isEmpty {
                        try store.updateSpace(after) { $0.name = "Space \(id + 1)"; $0.profileID = profileIDs[p] }
                        spaceIDs[id] = after
                    } else {
                        let made = try store.createSpace(name: "Space \(id + 1)", icon: nil, theme: .neutral, profileID: profileIDs[p], after: after)
                        spaceIDs[id] = made.id
                        after = made.id
                    }
                }
                var firstRecent: String?
                for t in (w["tabs"] as? [[String: Any]]) ?? [] {
                    guard let url = t["url"] as? String, let si = t["space"] as? Int, let sid = spaceIDs[si] else { continue }
                    let recent = t["recent"] as? Bool ?? false
                    let tab = try store.openTab(url: url, inSpace: sid, activate: recent, title: url)
                    if recent || loadAll {
                        loaded.append(tab.id)
                        if firstRecent == nil, si == 0, recent { firstRecent = tab.id }
                    }
                }
                c.reloadAll(animated: false)
                if let first = spaceIDs[0] { c.switchToSpace(first, animated: false) }
                self.firstRecent = firstRecent
                runner.note("perf: seeded \(store.orderedProfiles.count) profiles, \(store.orderedSpaces.count) spaces, \(store.state.tabs.count) tabs")
            } catch {
                runner.note("perf: seed failed: \(error)")
            }
        }
        // Chromium loads a new profile asynchronously: every page waits for its profile.
        runner.step { [self] done in
            var remaining = c.store.orderedProfiles.count
            for p in c.store.orderedProfiles {
                c.profiles.whenLoaded(p.id) { _ in
                    remaining -= 1
                    if remaining == 0 { done() }
                }
            }
        }
        runner.run { [self] in
            if let id = firstRecent { c.show(id, focus: false) }
            for id in loaded where id != firstRecent { c.loadPageInBackground(id) }
            runner.note("perf: \(loaded.filter { c.engineTab(for: $0) != nil }.count) of \(loaded.count) recent pages loading")
        }
    }

    private var firstRecent: String?

    func emitReady() {
        let tabs = c.store.state.tabs.keys
        let loadedNow = tabs.filter { c.engineTab(for: $0) != nil }.count
        emit(["event": "workload_ready", "profiles": c.store.orderedProfiles.count, "spaces": c.store.orderedSpaces.count,
              "loaded_tabs": loadedNow, "unloaded_tabs": tabs.count - loadedNow, "stopped_loads": stopped,
              "engine": runner.app?.engine.name ?? "?",
              // webkitmem: the allocator's large-block cache setting of this process (MallocLargeCache, A/B runs).
              "malloc_large_cache": ProcessInfo.processInfo.environment["MallocLargeCache"] ?? "default"])
    }

    // MARK: Timings (input → presented frame)

    func measureTimings() {
        let r = runner
        r.run { [self] in
            clock.start(on: c.root)
            if let start = PerfLaunch.processStart, let ready = PerfLaunch.interactiveAt {
                timings["interactive_ms"] = ms(ready.timeIntervalSince(start))
            }
            if let w = PerfLaunch.windowAt, let ready = PerfLaunch.interactiveAt {
                timings["sidebar_ready_ms"] = ms(ready.timeIntervalSince(w))
            }
            // The launch's critical path (App/LaunchTimeline.swift), its own event so the timings stay flat.
            emit(["event": "launch_timeline", "entries": LaunchTimeline.json])
            runner.note("launch timeline:\n" + LaunchTimeline.text)
        }
        r.wait(0.3)
        // spaceswitch: `AIRC_FRAMES_PROBE=1` samples the main thread through the Space and tab switches below (run.py
        // --probe symbolicates it); diagnostic only, the sampling slows the main thread.
        if FrameProbe.enabled { r.run { MainThreadSampler.shared.start() } }
        // spaceslow: the window-server control thread through the switches (AIRC_PERF_WSPING=1).
        if WindowServerPing.enabled { r.run { [self] in WindowServerPing.shared.start(windowNumber: c.window.windowNumber) }; r.wait(0.3) }
        controlLines.removeAll(); switchCPU.removeAll(); switchStall.removeAll()
        // Space switches between neighbours, as a footer click or ⌃-number does (animated).
        var spaceFrames: [Double] = []
        var spaceIdle: [Double] = []
        var spaceSource = "display"
        var switchStart: CFTimeInterval = 0
        r.run { switchStart = CACurrentMediaTime() }
        for i in 0..<8 {
            r.step { [self] done in
                let spaces = c.store.orderedSpaces
                let target = spaces[(i % 2 == 0) ? 1 : 0].id
                probed("switch \(i)", tag: 600 + i, { self.c.switchToSpace(target, animated: true) }) { v, src in
                    spaceFrames.append(v)
                    spaceIdle.append(self.lastIdle)
                    if src != "display" { spaceSource = src }
                    done()
                }
            }
            r.wait(0.35)
        }
        r.run { [self] in
            timings["space_frame_ms"] = median(spaceFrames)
            timings["space_frame_samples_ms"] = spaceFrames.map(round2)
            timings["space_frame_source"] = spaceSource
            timings["space_frame_idle_ms"] = median(spaceIdle)
            timings["space_frame_sections"] = sectionLines
            // spaceslow: per switch, the main thread's CPU time (work / to the presented frame) and the window-server
            // control (how long an off-main query of ours went unanswered in the same span).
            timings["space_frame_cpu_ms"] = switchCPU
            timings["space_frame_control"] = controlLines
            if WindowServerPing.enabled {
                timings["space_frame_ws_stall_ms"] = switchStall
                timings["space_frame_wsping"] = WindowServerPing.shared.summary()
                WindowServerPing.shared.stop()
            }
            timings["dropped_frames"] = clock.running ? clock.dropped(from: switchStart, to: CACurrentMediaTime()) : NSNull()
        }
        // A loaded tab: switch between two loaded tabs of the first Space.
        var tabFrames: [Double] = []
        var tabIdle: [Double] = []
        var tabWork: [Double] = []
        // loadedtab: AIRC_PERF_TAB_SWITCHES=n takes n samples instead of 6 (same-session A/Bs need more than six).
        let tabSwitches = max(2, Int(ProcessInfo.processInfo.environment["AIRC_PERF_TAB_SWITCHES"] ?? "") ?? 6)
        r.run { TabHideStats.reset() }
        for i in 0..<tabSwitches {
            r.step { [self] done in
                let space = c.store.orderedSpaces[0].id
                let candidates = c.store.todayTabs(ofSpace: space).filter { c.engineTab(for: $0.id) != nil }
                guard candidates.count >= 2 else { return done() }
                let t = candidates[i % 2]
                probed("tab \(i)", tag: 700 + i, { self.c.show(t.id, focus: false) }) { v, _ in
                    tabFrames.append(v); tabIdle.append(self.lastIdle); tabWork.append(self.lastWork); done()
                }
            }
            r.wait(0.25)
        }
        r.run { [self] in
            timings["tab_paint_ms"] = tabFrames.isEmpty ? NSNull() : median(tabFrames)
            timings["tab_paint_samples_ms"] = tabFrames.map(round2)
            timings["tab_paint_work_samples_ms"] = tabWork.map(round2)
            timings["tab_paint_idle_ms"] = tabIdle.isEmpty ? NSNull() : median(tabIdle)
            timings["tab_paint_note"] = "input to the presented frame (hidden windows: the commit) that shows the already-loaded page view; the engine's own paint is not observable. *_idle_ms: the pre-2026-11-25 value, to the run loop's first idle after the action"
            timings["tab_paint_sections"] = Array(sectionLines.dropFirst(spaceFrames.count))
            // hidecommit: the leaving page's deferred engine hide after each switch (main-thread ms).
            timings["tab_hide_settle_samples_ms"] = TabHideStats.settleMs.map(round2)
            timings["tab_hide_commit_samples_ms"] = TabHideStats.commitMs.map(round2)
            timings["tab_hide_now_samples_ms"] = TabHideStats.immediateMs.map(round2)
            #if canImport(AircCore)
            timings["tab_hide_mode"] = ChromiumWindow.hideTransaction
            #endif
        }
        if FrameProbe.enabled {
            r.run { [self] in
                MainThreadSampler.shared.stop()
                runner.note("perf: probe \(MainThreadSampler.shared.count) samples every \(MainThreadSampler.shared.interval) µs")
                FrameProbe.write(to: runner.dir)
            }
            // `atos -p` needs this process alive: run.py --probe writes probe-symbols.done when it's done (≤120 s).
            r.step { [self] done in
                runner.waitUntil({ FileManager.default.fileExists(atPath: self.runner.dir.appendingPathComponent("probe-symbols.done").path) },
                                 timeout: 120) { done() }
            }
        }
        // New Space (and its profile when one is new): Enter → presented frame. The Space is removed again.
        r.run { [self] in
            c.openNewSpacePanel()
            c.newSpacePanel?.model.name = "Perf"
        }
        r.wait(0.4)
        r.step { [self] done in
            frame({ self.c.newSpacePanel?.model.onCreate?() }) { v, _ in
                self.timings["new_space_ms"] = v
                done()
            }
        }
        r.wait(0.5)
        r.run { [self] in
            if let s = c.store.orderedSpaces.first(where: { $0.name == "Perf" }) {
                try? c.store.deleteSpace(s.id)
                c.reloadAll(animated: false)
                c.switchToSpace(c.store.orderedSpaces[0].id, animated: false)
            }
        }
        r.wait(0.4)
        // Command Bar: first frame (five openings: the first, then the reused bar), local results in the frame of each
        // keystroke, suggestions round trip. The main thread's own work and Perf sections say where a frame goes.
        var opens: [Double] = [], openWork: [Double] = [], keys: [Double] = [], keyWork: [Double] = []
        r.run { Perf.enabled = true; Perf.reset() }
        for i in 0..<5 {
            r.step { [self] done in
                frame({ self.c.openCommandBar(mode: .newTab) }) { v, _, w in
                    opens.append(v); openWork.append(w)
                    if i == 0 { self.timings["command_first_open_sections"] = Perf.report(); Perf.reset() }
                    done()
                }
                // The live service below stands in for the bar's own: it is warmed right after the bar's frame, as the
                // bar's is.
                if i == 4 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) {
                        SuggestionService.live.prewarm(engine: .google, profileID: "perf")
                    }
                }
            }
            r.wait(0.3)
            if i < 4 {
                r.run { [self] in c.closeCommandBar() }
                r.wait(0.3)
            }
        }
        r.run { [self] in
            timings["command_frame_ms"] = median(opens)
            timings["command_frame_first_ms"] = opens.first ?? NSNull()
            timings["command_frame_samples_ms"] = opens.map(round2)
            timings["command_open_work_ms"] = median(openWork)
            timings["command_open_work_samples_ms"] = openWork.map(round2)
            timings["command_open_sections"] = Perf.report()
            Perf.reset()
        }
        for text in ["w", "wi", "wik", "wiki"] {
            r.step { [self] done in
                frame({ self.c.commandBar?.type(text) }) { v, _, w in keys.append(v); keyWork.append(w); done() }
            }
            r.wait(0.15)
        }
        r.run { [self] in
            timings["command_local_ms"] = median(keys)
            timings["command_local_samples_ms"] = keys.map(round2)
            timings["command_key_work_ms"] = median(keyWork)
            timings["command_key_sections"] = Perf.report()
            Perf.enabled = false
        }
        r.step { [self] done in
            let t0 = CACurrentMediaTime()
            var finished = false
            SuggestionService.live.fetch("wikipedia", engine: .google, profileID: "perf") { list in
                guard !finished else { return }
                finished = true
                self.timings["command_suggestions_ms"] = list.isEmpty ? NSNull() : self.ms(CACurrentMediaTime() - t0)
                done()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard !finished else { return }
                finished = true
                self.timings["command_suggestions_ms"] = NSNull()
                done()
            }
        }
        r.run { [self] in c.closeCommandBar() }
        r.wait(0.3)
        // ⌘S: hide and show, from the key to the end of the animation.
        sidebarToggle(r, key: "sidebar_hide_ms", to: 0)
        r.wait(0.3)
        sidebarToggle(r, key: "sidebar_show_ms", to: 1)
        r.wait(0.3)
        // MEM-2: an empty loaded profile, three times on its own; the largest main-process growth.
        var deltas: [Double] = []
        for i in 0..<3 {
            r.step { [self] done in
                let before = PerfRun.footprintMB()
                guard let engine = runner.app?.engine else { return done() }
                engine.loadProfile(directory: "Perf-Empty-\(i)") { p in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        deltas.append(PerfRun.footprintMB() - before)
                        if let p { engine.deleteProfile(p) { _ in } }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: done)
                    }
                }
            }
        }
        r.run { [self] in
            clock.stop()
            timings["empty_profile_mb"] = deltas.max().map(round2) ?? NSNull()
            timings["empty_profile_samples_mb"] = deltas.map(round2)
            timings["empty_profile_note"] = "phys_footprint growth of the app process only (WebKit keeps a profile's cost in its shared network process)"
            timings["refresh_hz"] = clock.refreshHz.map(round2) ?? NSNull()
            timings["frame_source"] = clock.running ? "display link (next vsync after the commit)" : "commit (display asleep: no frames)"
            timings["idle_timer_count"] = c.repeatingTimerCount
            timings["next_wakeup_s"] = c.nextArchiveWakeup.map { round2($0.timeIntervalSinceNow) } ?? NSNull()
            timings["engine"] = runner.app?.engine.name ?? "?"
            var line: [String: Any] = ["event": "timings"]
            line.merge(timings) { a, _ in a }
            emit(line)
        }
    }

    /// MEM-6: what each loaded page reports once its loads are done: its visibility, the animation frames it
    /// got in a second and its running animations. A page that isn't on screen must say hidden and get no frames, as
    /// Chrome's background tabs do; one that gets frames keeps the renderer and the GPU busy at idle.
    func reportPages() {
        runner.step { [self] done in
            let script = """
            new Promise(resolve => { let frames = 0, pending;
              const tick = () => { frames++; pending = requestAnimationFrame(tick) };
              pending = requestAnimationFrame(tick);
              setTimeout(() => { cancelAnimationFrame(pending); resolve({visibility: document.visibilityState, frames,
                animations: document.getAnimations().filter(a => a.playState === 'running').length}) }, 1000) })
            """
            var pages: [[String: Any]] = []
            let group = DispatchGroup()
            for id in loaded {
                guard let page = c.engineTab(for: id) else { continue }
                group.enter()
                page.evaluate(script) { value in
                    var row: [String: Any] = ["url": page.url?.absoluteString ?? "", "title": page.title,
                                              "shown": id == self.c.shownTabID]
                    (value as? [String: Any])?.forEach { row[$0.key] = $0.value }
                    if value == nil { row["error"] = "no answer" }
                    pages.append(row)
                    group.leave()
                }
            }
            group.notify(queue: .main) {
                self.emit(["event": "pages", "pages": pages, "window_visible": self.c.window.isVisible,
                           "window_occlusion_visible": self.c.window.occlusionState.contains(.visible),
                           "preview_cache_entries": TabPreviewCache.shared.count,
                           "preview_cache_bytes": TabPreviewCache.shared.storedBytes,
                           "preview_requests": self.c.tabPreview.stats.requests,
                           "preview_successes": self.c.tabPreview.stats.results.filter { $0.ok }.count])
                done()
            }
        }
    }

    private func sidebarToggle(_ r: SnapshotRunner, key: String, to target: CGFloat) {
        r.step { [self] done in
            let t0 = CACurrentMediaTime()
            c.toggleSidebar()
            let deadline = t0 + 1.5
            func poll() {
                if abs(c.sidebarFraction - target) < 0.001 {
                    timings[key] = ms(CACurrentMediaTime() - t0)
                    return done()
                }
                if CACurrentMediaTime() > deadline {
                    timings[key] = NSNull()   // the animation never finished (no display frames)
                    if target == 0, !c.sidebarHidden { c.toggleSidebar() }
                    return done()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.004, execute: poll)
            }
            poll()
        }
    }

    /// Runs `work` and reports the time to the frame that presents it, or to the commit when there are no frames.
    /// Perf sections of each probed switch (`AIRC_PERF_SECTIONS=1` or the probe), one line per sample.
    private var sectionLines: [String] = []
    /// spaceslow: per Space switch, CPU and window-server control lines.
    private var controlLines: [String] = []
    private var switchCPU: [Double] = []
    private var switchStall: [Double] = []
    private static let sections = ProcessInfo.processInfo.environment["AIRC_PERF_SECTIONS"] == "1" || FrameProbe.enabled

    /// `frame`, plus (when asked) the switch's Perf sections and the probe's marks for its run-loop turn.
    private func probed(_ label: String, tag: Int, _ work: @escaping () -> Void, _ done: @escaping (Double, String) -> Void) {
        if Self.sections { Perf.enabled = true; Perf.reset() }
        var marks: [String: Double] = [:]
        let t0 = CACurrentMediaTime()
        let cpu0 = MainThreadCPU.now()
        var cpuWork = 0.0
        if FrameProbe.enabled { FrameProbe.begin(label, tag: tag) }
        frame({ work(); cpuWork = MainThreadCPU.now() - cpu0; if FrameProbe.enabled { FrameProbe.markTurn { marks = $0 } } }) { [self] v, src, w in
            let cpuAll = MainThreadCPU.now() - cpu0
            if label.hasPrefix("switch") {
                switchCPU.append(round2(cpuWork))
                var line = String(format: "%@ %.2f ms (work %.2f): main-thread CPU work %.2f, to frame %.2f", label, v, w, cpuWork, cpuAll)
                if WindowServerPing.enabled {
                    let ws = WindowServerPing.shared.window(from: t0, to: t0 + v / 1000)
                    switchStall.append(round2(ws.stalledMs))
                    line += String(format: "; window-server control: %d queries, max %.1f ms, unanswered %.1f ms", ws.count, ws.maxMs, ws.stalledMs)
                }
                controlLines.append(line)
            }
            lastWork = w
            if Self.sections { sectionLines.append(String(format: "%@ %.2f/%.2f: ", label, v, w) + Perf.report()); Perf.enabled = false }
            if FrameProbe.enabled {
                MainThreadSampler.tag = 0
                FrameProbe.marks.append(["label": label, "t0_ms": t0 * 1000, "presented_ms": v, "work_ms": w, "marks": marks])
            }
            done(v, src)
        }
    }

    private func frame(_ work: () -> Void, _ done: @escaping (Double, String) -> Void) {
        frame(work) { v, source, _ in done(v, source) }
    }

    /// The same, with the main thread's time in `work` itself (ms): the rest is layout, drawing and the commit.
    /// wktabpaint: to the commit of the action's own transaction (FrameTime.committed, or the first idle if that's
    /// earlier), or the frame presented after it. Until 2026-11-25 this ended at the run loop's first before-waiting, which on macOS 26 also counts the turn's
    /// work after that commit (a sidebar reload, IPC) and, in hidden-window runs, time the throttled app isn't
    /// scheduled; that older value is kept in `lastIdle` (`*_idle_ms`).
    private func frame(_ work: () -> Void, _ done: @escaping (Double, String, Double) -> Void) {
        let t0 = CACurrentMediaTime()
        FrameTiming.measure(work) { [self] t in
            let idle = t0 + t.frame / 1000
            // The earlier of the two: a handler added after an action whose changes were already flushed (an animated
            // pager's own transaction) attaches to a later one, and CA has committed everything by the first idle.
            let commit = min(t.committed.map { t0 + $0 / 1000 } ?? idle, idle)
            if clock.running, let shown = clock.presented(after: commit) {
                lastIdle = clock.presented(after: idle).map { ms($0 - t0) } ?? round2(t.frame)
                done(ms(shown - t0), "display", round2(t.work))
            } else {
                lastIdle = round2(t.frame)
                done(round2((commit - t0) * 1000), "commit", round2(t.work))
            }
        }
    }
    /// The last `frame`'s value by the pre-2026-11-25 definition (to the run loop's first before-waiting).
    private var lastIdle: Double = 0
    /// The last probed action's main-thread time in the action itself (ms); the rest is layout, drawing and the commit.
    private var lastWork: Double = 0

    // MARK: Control (the 100-tab leak cycle)

    /// Watches the control file's folder with a file-system event source (no polling timer).
    func watchControl() {
        guard let control else { return }
        let dir = control.deletingLastPathComponent()
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return runner.note("perf: can't watch \(dir.path)") }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in self?.readControl() }
        src.setCancelHandler { close(fd) }
        src.resume()
        controlSource = src
        readControl()
    }

    private var measureRequested = false
    private var onMeasure: (() -> Void)?

    /// Runs `done` once the harness has asked for the timed actions (`{"action":"measure"}`).
    func whenMeasureRequested(_ done: @escaping () -> Void) {
        if measureRequested { return done() }
        onMeasure = done
    }

    private func readControl() {
        guard let control, let data = try? Data(contentsOf: control),
              let cmd = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if cmd["action"] as? String == "census" {
            let runloop = CFCopyDescription(CFRunLoopGetMain()) as String
            emit(["event": "timer_census", "runloop": runloop,
                  "archive_repeating": c.repeatingTimerCount,
                  "owners": Self.timerOwners(runloop), "owners_recorded": TimerOrigins.isEnabled,
                  "scope": "main CFRunLoop, all described modes; excludes dispatch and engine worker timers (the harness counts idle wakeups for those)"])
            return
        }
        if cmd["action"] as? String == "select" {
            // mem6: a selection left in the shown page with the Share Quote chip up (the chip's idle state).
            guard let id = c.shownTabID, let page = c.engineTab(for: id) else {
                emit(["event": "selection", "shown": false, "error": "no shown page"])
                return
            }
            let pick = "(function(){var p=document.querySelector('p');if(!p)return '';var r=document.createRange();"
                + "r.selectNodeContents(p);getSelection().removeAllRanges();getSelection().addRange(r);return String(r)})()"
            page.evaluate(pick) { [self] v in
                c.quotePill?.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                    emit(["event": "selection", "selected": (v as? String) ?? "", "shown": c.quotePill.map { !$0.isHidden } ?? false,
                          "polling": c.quotePill?.pollingForTesting ?? false, "key": c.window.isKeyWindow])
                }
            }
            return
        }
        if cmd["action"] as? String == "measure", !measureRequested {
            measureRequested = true
            onMeasure?()
            onMeasure = nil
        }
        guard !leakStarted, cmd["action"] as? String == "leak" else { return }
        leakStarted = true
        let count = cmd["count"] as? Int ?? 100
        let url = cmd["url"] as? String ?? "about:blank"
        let timeout = cmd["page_timeout_seconds"] as? Double ?? 20
        leakCycle(remaining: count, opened: 0, closed: 0, url: url, timeout: timeout)
    }

    /// MEM-6: each main run-loop timer's maker (TimerOrigins), by the address CF's description gives it. Read on the
    /// main thread in the same turn as the description, so every listed timer is still scheduled.
    static func timerOwners(_ runloop: String) -> [[String: Any]] {
        var addresses: [UInt] = [], intervals: [UInt: TimeInterval] = [:]
        let pattern = try! NSRegularExpression(pattern: #"<CFRunLoopTimer 0x([0-9a-f]+)\s+[^>]*>\{[^}]*?interval = ([\d.e+-]+)"#)
        let ns = runloop as NSString
        for m in pattern.matches(in: runloop, range: NSRange(location: 0, length: ns.length)) {
            guard let a = UInt(ns.substring(with: m.range(at: 1)), radix: 16), intervals[a] == nil else { continue }
            addresses.append(a)
            intervals[a] = Double(ns.substring(with: m.range(at: 2))) ?? 0
        }
        return TimerOrigins.describe(addresses: addresses, intervals: intervals)
    }

    /// Opens a real engine tab, waits for its load (bounded), closes it and drops its page; 100 times, one at a time.
    private func leakCycle(remaining: Int, opened: Int, closed: Int, url: String, timeout: Double) {
        guard remaining > 0 else {
            // Let the engine finish destroying the last pages, then report.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
                try? c.store.flush()
                emit(["event": "leak_closed", "opened": opened, "closed": closed, "tabs_now": c.store.state.tabs.count])
            }
            return
        }
        let space = c.store.orderedSpaces[0].id
        guard let tab = try? c.store.openTab(url: url, inSpace: space, activate: false, title: url),
              let page = c.loadPageInBackground(tab.id) else {
            return leakCycle(remaining: remaining - 1, opened: opened, closed: closed, url: url, timeout: timeout)
        }
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            if page.isLoading, Date() < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll)
                return
            }
            c.discardScratchTab(tab.id)
            DispatchQueue.main.async { [self] in
                leakCycle(remaining: remaining - 1, opened: opened + 1, closed: closed + 1, url: url, timeout: timeout)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: poll)
    }

    // MARK: Helpers

    /// This process's physical footprint (what Activity Monitor calls Memory), decimal MB.
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1e6 : 0
    }

    private func ms(_ s: Double) -> Double { round2(s * 1000) }
    private func round2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
    private func median(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.sorted()[a.count / 2] }
}

/// Redirect only suggestion requests in this test process; normal service debounce,
/// parsing and row application still run. No canned answers and no public network.
final class GapSuggestionProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests = 0
    // Ephemeral URLSession configurations do not consult globally registered
    // protocols on every OS release. Install explicitly, only in this test process.
    nonisolated(unsafe) private static var originalConfiguration: IMP?
    private static let configurationSelector = NSSelectorFromString("ephemeralSessionConfiguration")
    static func install() -> Bool {
        guard let method = class_getClassMethod(URLSessionConfiguration.self, configurationSelector) else { return false }
        let original = method_getImplementation(method)
        originalConfiguration = original
        typealias Getter = @convention(c) (AnyObject, Selector) -> URLSessionConfiguration
        let get = unsafeBitCast(original, to: Getter.self)
        let block: @convention(block) (AnyObject) -> URLSessionConfiguration = { cls in
            let config = get(cls, configurationSelector)
            config.protocolClasses = [GapSuggestionProtocol.self] + (config.protocolClasses ?? [])
            return config
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
        return true
    }
    static func uninstall() {
        if let originalConfiguration, let method = class_getClassMethod(URLSessionConfiguration.self, configurationSelector) {
            let replacement = method_setImplementation(method, originalConfiguration)
            imp_removeBlock(replacement)
        }
        originalConfiguration = nil
    }
    private var forwardingTask: URLSessionDataTask?
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.contains("google") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let endpoint = ProcessInfo.processInfo.environment["AIRC_SUGGESTION_LOOPBACK"],
              var url = URLComponents(string: endpoint) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return
        }
        url.query = request.url?.query
        DispatchQueue.main.async { Self.requests += 1 }
        forwardingTask = URLSession.shared.dataTask(with: url.url!) { [weak self] data, _, error in
            guard let self else { return }
            if let error { self.client?.urlProtocol(self, didFailWithError: error); return }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data ?? Data())
            self.client?.urlProtocolDidFinishLoading(self)
        }
        forwardingTask?.resume()
    }
    override func stopLoading() { forwardingTask?.cancel() }
}

extension SnapshotRunner {
    // A bounded 1 ms probe, only while an action is being measured. Never idle.
    func gapPoll(_ condition: @escaping () -> Bool, timeout: Double, then: @escaping () -> Void) {
        let end = CACurrentMediaTime() + timeout
        func poll() {
            if condition() || CACurrentMediaTime() >= end { then() }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.001, execute: poll) }
        }
        poll()
    }
    /// The keep-loaded fixtures, extended with trusted dirty input, timeout,
    /// engine pressure and scroll-state restoration. One round per fresh process.
    func gapMemoryScenario() {
        var server: LocalPageServer?
        var port: UInt16 = 0
        var ids: [String: String] = [:]
        var result: [String: Any] = [:]
        let kinds = ["plain", "newer", "chat", "mail", "dirty", "audio", "shown"]
        var unloadStart = 0.0
        var iconURL: String?
        func unloaded(_ name: String) -> Bool { ids[name].map { c.isPageUnloaded($0) } ?? false }
        step { done in
            let body = "<!doctype html><title>fixture</title><link rel='icon' href='/favicon.svg'><input id='input'><div style='height:5000px'>fixture</div>"
            var pages = Dictionary(uniqueKeysWithValues: kinds.map { ("/" + $0, LocalPageServer.Page(body: body.replacingOccurrences(of: "<title>fixture", with: "<title>" + $0))) })
            pages["/favicon.svg"] = LocalPageServer.Page(headers: ["Content-Type": "image/svg+xml"], body: "<svg xmlns='http://www.w3.org/2000/svg' width='16' height='16'><rect width='16' height='16' fill='blue'/></svg>")
            server = LocalPageServer(responses: pages)
            server?.start { p in port = p ?? 0; done() }
            if server == nil { done() }
        }
        run { [self] in
            WindowController.unloadOverride = 86400
            WindowController.keepLoadedTestSites = ["localhost"]
            app?.settings.values.keepChatSitesLoaded = true
            app?.settings.values.pipAutomatic = false
            c.applyPictureInPictureSettings()
            for kind in kinds {
                let host = ["chat", "mail"].contains(kind) ? "localhost" : "127.0.0.1"
                if let tab = try? c.store.openTab(url: "http://\(host):\(port)/\(kind)", inSpace: c.currentSpaceID, activate: false, title: kind) {
                    ids[kind] = tab.id
                    if kind == "chat" { try? c.store.togglePin(tab.id, inSpace: c.currentSpaceID) }
                    if kind == "mail" { try? c.store.move(.tab(tab.id), to: .favorites(profileID: c.store.profile(ofSpace: c.currentSpaceID).id, index: 0)) }
                }
            }
            c.reloadAll(animated: false); c.applyUnloadSetting()
        }
        for kind in kinds {
            step { [self] done in
                guard let id = ids[kind] else { return done() }
                c.show(id, focus: false)
                waitUntil({ self.c.engineTab(for: id)?.title == kind && self.c.engineTab(for: id)?.isLoading == false }, timeout: 8) { done() }
            }
            step { [self] done in
                guard let page = ids[kind].flatMap({ c.engineTab(for: $0) }) else { return done() }
                if kind == "plain" {
                    page.evaluate("scrollTo(0,700);scrollY") { value in
                        result["initial_scroll"] = value
                        self.scrollRestoreSample(page) { sample in
                            result["initial_document"] = sample
                            result["window_visible_initial"] = self.c.window.isVisible
                            result["window_occlusion_visible_initial"] = self.c.window.occlusionState.contains(.visible)
                            done()
                        }
                    }; return
                }
                #if canImport(AircCore)
                if let engine = app?.engine as? ChromiumEngine, let page = page as? ChromiumTab {
                    if kind == "dirty" {
                        engine.devToolsCall("Runtime.evaluate", params: ["expression": "document.getElementById('input').focus()", "userGesture": true], in: page) { _, _ in
                            engine.devToolsCall("Input.insertText", params: ["text": "unsaved fixture"], in: page) { _, _ in
                                page.hasUnsavedInput { result["dirty_verified"] = $0; done() }
                            }
                        }; return
                    }
                    if kind == "audio" {
                        engine.devToolsCall("Runtime.evaluate", params: ["expression": "window.ctx=new AudioContext();window.osc=ctx.createOscillator();window.gain=ctx.createGain();gain.gain.value=0.00001;osc.connect(gain).connect(ctx.destination);osc.start();ctx.resume();", "userGesture": true], in: page) { _, _ in done() }; return
                    }
                }
                #endif
                done()
            }
            wait(0.3)
        }
        step { [self] done in
            guard let page = ids["audio"].flatMap({ c.engineTab(for: $0) }) else { return done() }
            page.evaluate("({state:window.ctx?.state,time:window.ctx?.currentTime})") { value in
                let state = value as? [String: Any]
                result["audio_state"] = state ?? [:]
                result["audio_verified"] = state?["state"] as? String == "running" && (state?["time"] as? Double ?? 0) > 0
                done()
            }
        }
        run { [self] in
            iconURL = ids["plain"].flatMap { c.store.tab($0)?.faviconURL }
            result["icon_initial"] = iconURL ?? NSNull()
            result["loaded"] = kinds.filter { ids[$0].flatMap { c.engineTab(for: $0) }?.title == $0 }.count
            WindowController.unloadOverride = 2; unloadStart = CACurrentMediaTime(); c.applyUnloadSetting()
        }
        step { [self] done in
            waitUntil({ unloaded("plain") && unloaded("newer") }, timeout: 10) {
                result["timeout_ms"] = (CACurrentMediaTime() - unloadStart) * 1000
                result["timeout_unloaded"] = unloaded("plain") && unloaded("newer")
                for k in ["shown", "audio", "dirty", "chat", "mail"] { result["timeout_protect_" + k] = !unloaded(k) }
                result["icon_retained"] = iconURL != nil && ids["plain"].flatMap { self.c.store.tab($0)?.faviconURL } == iconURL
                result["title_retained"] = ids["plain"].flatMap { self.c.store.tab($0) }?.title == "plain"
                done()
            }
        }
        run { [self] in WindowController.unloadOverride = 0; c.applyUnloadSetting(); if let id = ids["plain"] { c.show(id, focus: false) } }
        step { [self] done in
            waitUntil({ !unloaded("plain") && ids["plain"].flatMap { self.c.engineTab(for: $0) }?.isLoading == false }, timeout: 8) { done() }
        }
        wait(0.5)
        step { [self] done in
            guard let page = ids["plain"].flatMap({ c.engineTab(for: $0) }) else { return done() }
            scrollRestoreSample(page) { sample in
                result["restored_scroll"] = sample["y"]
                result["restored_document_early"] = sample
                result["restored_title"] = page.title == "plain"
                result["window_visible_restored"] = self.c.window.isVisible
                result["window_occlusion_visible_restored"] = self.c.window.occlusionState.contains(.visible)
                done()
            }
        }
        wait(5.5)
        step { [self] done in
            guard let page = ids["plain"].flatMap({ c.engineTab(for: $0) }) else { return done() }
            scrollRestoreSample(page) { sample in result["restored_document_late"] = sample; done() }
        }
        run { [self] in
            result["icon_restored"] = iconURL != nil && ids["plain"].flatMap { c.store.tab($0)?.faviconURL } == iconURL
            if let id = ids["newer"] { c.show(id, focus: false) }
        }
        step { [self] done in
            waitUntil({ !unloaded("newer") && ids["newer"].flatMap { self.c.engineTab(for: $0) }?.isLoading == false }, timeout: 8) { done() }
        }
        wait(0.5)
        run { [self] in if let id = ids["shown"] { c.show(id, focus: false) } }
        wait(0.5)
        run {
            unloadStart = CACurrentMediaTime()
            #if canImport(AircCore)
            result["pressure_hook"] = AircEngine.simulateMemoryPressure(forTesting: 2)
            #endif
        }
        step { [self] done in
            waitUntil({ unloaded("plain") }, timeout: 5) {
                result["pressure_ms"] = (CACurrentMediaTime() - unloadStart) * 1000
                result["pressure_unloaded"] = unloaded("plain")
                for k in ["shown", "audio", "dirty", "chat", "mail"] { result["pressure_protect_" + k] = !unloaded(k) }
                result["lru_verified"] = unloaded("plain") && !unloaded("newer")
                done()
            }
        }
        run { [self] in
            WindowController.unloadOverride = nil; WindowController.keepLoadedTestSites = []
            server?.stop()
            let report: [String: Any] = ["engine": app?.engine.name ?? "?", "mem3": result]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("frames.json"))
            }
        }
    }
}

/// hidecommit: the main thread's time in each deferred engine hide after a tab switch (`ChromiumEngine.hideAfterFrame`):
/// the settle itself, and for the nested variant the Core Animation commit that carries it (the next turn's).
enum TabHideStats {
    nonisolated(unsafe) static var settleMs: [Double] = []
    nonisolated(unsafe) static var commitMs: [Double] = []
    nonisolated(unsafe) static var count = 0
    /// Shown pages hidden in the switch itself (the leaving page when its view was already hidden).
    nonisolated(unsafe) static var immediateMs: [Double] = []

    static func reset() { settleMs = []; commitMs = []; count = 0; immediateMs = [] }

    static func recordImmediate(start: CFTimeInterval) {
        let end = CACurrentMediaTime()
        immediateMs.append((end - start) * 1000)
        if FrameProbe.enabled {
            FrameProbe.marks.append(["label": "hidenow \(immediateMs.count - 1)", "t0_ms": start * 1000, "work_ms": (end - start) * 1000])
        }
    }

    static func record(start: CFTimeInterval, nested: Bool) {
        let end = CACurrentMediaTime()
        let i = count
        count += 1
        settleMs.append((end - start) * 1000)
        if FrameProbe.enabled {
            FrameProbe.marks.append(["label": "hide \(i)", "t0_ms": start * 1000, "work_ms": (end - start) * 1000, "nested": nested])
        }
        guard nested else { return }
        // The implicit transaction the hide opened commits at the next turn's before-waiting: time that commit.
        var c0: CFTimeInterval?
        FrameProbe.onCommitPhase(0) { if c0 == nil { c0 = CACurrentMediaTime() } }
        FrameProbe.onCommitPhase(2) {
            let c1 = CACurrentMediaTime(), s = c0 ?? c1
            commitMs.append((c1 - s) * 1000)
            if FrameProbe.enabled {
                FrameProbe.marks.append(["label": "hidecommit \(i)", "t0_ms": s * 1000, "work_ms": (c1 - s) * 1000, "after_settle_ms": (s - end) * 1000])
            }
        }
    }
}

#endif
