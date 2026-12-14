// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import Darwin
import QuartzCore

/// spaceslow: the main thread's own CPU time (user + system, ms), to tell work from waiting in a slow frame.
enum MainThreadCPU {
    static func now() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let u = Double(info.user_time.seconds) * 1000 + Double(info.user_time.microseconds) / 1000
        let s = Double(info.system_time.seconds) * 1000 + Double(info.system_time.microseconds) / 1000
        return u + s
    }
}

/// spaceslow control: a thread of ours that is not the main thread asks the window server about our window every
/// few ms (`CGWindowListCopyWindowInfo`, a synchronous query) and keeps how long each answer took. When a slow Space
/// switch's main thread waits on the window server and this thread's queries stall at the same time, the window
/// server was not answering anyone; when they stay fast, the wait was ours. `AIRC_PERF_WSPING=1`.
final class WindowServerPing: @unchecked Sendable {
    static let enabled = ProcessInfo.processInfo.environment["AIRC_PERF_WSPING"] == "1"
    static let shared = WindowServerPing()

    private let lock = NSLock()
    /// (start, latency) in CACurrentMediaTime seconds / ms.
    private var samples: [(t: Double, ms: Double)] = []
    private var running = false
    private var thread: Thread?

    func start(windowNumber: Int, interval: TimeInterval = 0.004) {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        running = true
        samples.removeAll()
        let id = CGWindowID(windowNumber)
        let t = Thread { [self] in
            while true {
                lock.lock(); let go = running; lock.unlock()
                if !go { break }
                let a = CACurrentMediaTime()
                _ = CGWindowListCopyWindowInfo([.optionIncludingWindow], id)
                let b = CACurrentMediaTime()
                lock.lock(); samples.append((a, (b - a) * 1000)); lock.unlock()
                Thread.sleep(forTimeInterval: interval)
            }
        }
        t.qualityOfService = .userInteractive
        t.name = "airc.wsping"
        thread = t
        t.start()
    }

    func stop() { lock.lock(); running = false; lock.unlock() }

    /// Queries that started in [from, to] (or were still waiting at `from`): count, largest latency, and how long
    /// of the window the window server left a query of ours unanswered (union of the slow ones' spans over 8 ms).
    func window(from: Double, to: Double) -> (count: Int, maxMs: Double, stalledMs: Double) {
        lock.lock(); let s = samples.filter { $0.t + $0.ms / 1000 >= from && $0.t <= to }; lock.unlock()
        var stalled = 0.0
        var end = from
        for x in s where x.ms > 8 {
            let a = max(x.t, end), b = min(x.t + x.ms / 1000, to)
            if b > a { stalled += b - a; end = b }
        }
        return (s.count, s.map(\.ms).max() ?? 0, stalled * 1000)
    }

    /// The whole run's latencies (ms): p50, p95, max, count over 30 ms.
    func summary() -> [String: Any] {
        lock.lock(); let ms = samples.map(\.ms).sorted(); lock.unlock()
        guard !ms.isEmpty else { return ["count": 0] }
        func q(_ p: Double) -> Double { ms[min(ms.count - 1, Int(p * Double(ms.count)))] }
        return ["count": ms.count, "p50_ms": q(0.5), "p95_ms": q(0.95), "max_ms": ms.last ?? 0, "over30": ms.filter { $0 > 30 }.count]
    }
}
#endif
