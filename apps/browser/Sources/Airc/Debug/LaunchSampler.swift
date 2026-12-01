// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import Foundation

/// launchfix: main-thread evidence for launch timings (test builds only; `sample` can't attach to the hardened
/// public app). Both are off unless their environment variable is set.
///
/// - `AIRC_LAUNCH_SAMPLE=<file>`: `/usr/bin/sample` on this process from `main` for `AIRC_LAUNCH_SAMPLE_SECS` (2 s),
///   1 ms interval: the call tree of everything the main thread does up to and after the first window.
/// - `AIRC_LAUNCH_HANG_SAMPLE=<folder>`: a watchdog thread pings the main queue every 50 ms during the first 60 s;
///   when the main thread hasn't answered for `AIRC_LAUNCH_HANG_MS` (300 ms) it samples the process for 4 s
///   (`hang-<pid>-<n>.txt`, at most 3), with the launch steps open at that moment in `hang-<pid>-<n>.json`.
enum LaunchSampler {
    static func start() {
        let env = ProcessInfo.processInfo.environment
        // `AIRC_LAUNCH_TIMELINE_EARLY=<file>`: the LaunchTimeline JSON 4 s after launch (AIRC_LAUNCH_TIMELINE waits 20 s),
        // so a hang hunt's launches can be short.
        if let file = env["AIRC_LAUNCH_TIMELINE_EARLY"], !file.isEmpty {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 4) {
                let data = try? JSONSerialization.data(withJSONObject: LaunchTimeline.json, options: [.prettyPrinted])
                try? data?.write(to: URL(fileURLWithPath: file), options: .atomic)
            }
        }
        // `AIRC_LAUNCH_PROBE=<folder>`: the in-app main-thread sampler (FrameScenario's MainThreadSampler, every
        // AIRC_FRAMES_PROBE_US, default 250 µs) from `main` for AIRC_LAUNCH_PROBE_SECS (3 s): probe-samples.txt and
        // probe-pcs.txt as P02b's, and launch.json with the LaunchTimeline and the offset between the samples' clock and
        // the timeline's, so the samples of one interval (window on screen → interactive) can be cut out.
        if let dir = env["AIRC_LAUNCH_PROBE"], !dir.isEmpty {
            MainThreadSampler.shared.start()   // on the main thread: main.swift
            let secs = env["AIRC_LAUNCH_PROBE_SECS"].flatMap(Double.init) ?? 3
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + secs) {
                let url = URL(fileURLWithPath: dir)
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                var info = mach_timebase_info_data_t()
                mach_timebase_info(&info)
                let offset = Double(mach_absolute_time()) * Double(info.numer) / Double(info.denom) / 1e6 - LaunchTimeline.now()
                MainThreadSampler.shared.write(to: url)
                let doc: [String: Any] = ["sample_ms_minus_timeline_ms": offset, "timeline": LaunchTimeline.json]
                if let d = try? JSONSerialization.data(withJSONObject: doc) { try? d.write(to: url.appendingPathComponent("launch.json")) }
            }
        }
        if let file = env["AIRC_LAUNCH_SAMPLE"], !file.isEmpty {
            let secs = env["AIRC_LAUNCH_SAMPLE_SECS"].flatMap(Double.init) ?? 2
            DispatchQueue.global(qos: .userInteractive).async { sample(seconds: secs, file: file) }
        }
        if let dir = env["AIRC_LAUNCH_HANG_SAMPLE"], !dir.isEmpty {
            let threshold = env["AIRC_LAUNCH_HANG_MS"].flatMap(Double.init) ?? 300
            let t = Thread { watch(folder: dir, threshold: threshold / 1000) }
            t.name = "airc-launch-hang-watchdog"
            t.qualityOfService = .userInteractive
            t.start()
        }
    }

    private static func sample(seconds: Double, file: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = [String(getpid()), String(Int(seconds.rounded(.up))), "1", "-mayDie", "-file", file]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch { NSLog("Airc launch sampler: %@", "\(error)") }
    }

    private static func watch(folder: String, threshold: TimeInterval) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let lock = NSLock()
        var answered = Date()
        var pending = false
        var taken = 0
        let started = Date()
        while Date().timeIntervalSince(started) < 60, taken < 3 {
            Thread.sleep(forTimeInterval: 0.05)
            lock.lock()
            let stalled = pending ? Date().timeIntervalSince(answered) : 0
            let send = !pending
            if send { pending = true; answered = Date() }
            lock.unlock()
            if send {
                DispatchQueue.main.async { lock.lock(); pending = false; answered = Date(); lock.unlock() }
                continue
            }
            guard stalled >= threshold else { continue }
            taken += 1
            let at = LaunchTimeline.now()
            let open = LaunchTimeline.all.filter { $0.main && $0.end == nil }.map(\.name)
            let base = (folder as NSString).appendingPathComponent("hang-\(getpid())-\(taken)")
            let info: [String: Any] = ["at_ms": at.rounded(), "stalled_ms": (stalled * 1000).rounded(), "open_steps": open]
            if let d = try? JSONSerialization.data(withJSONObject: info) { try? d.write(to: URL(fileURLWithPath: base + ".json")) }
            NSLog("Airc launch sampler: main thread stalled %.0f ms at %.0f ms, sampling", stalled * 1000, at)
            sample(seconds: 4, file: base + ".txt")
            // The next stall counts from a fresh ping.
            lock.lock(); answered = Date(); lock.unlock()
        }
    }
}
#endif
