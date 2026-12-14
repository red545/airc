// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit

/// How long the main queue stops answering while a check runs a step (redcleanup). A background queue pings the main
/// queue every 5 ms and keeps each wait over 50 ms; the first wait over `sampleAfter` takes one 1 s `sample` of this
/// process into `samplePath`, so a report can say what the main thread did. Notes only: it checks nothing itself.
///
/// cbfocus's "⌘T left element full screen" time is the first 20 ms poll after the bar opened, and Chromium leaves
/// element full screen inside the ⌘T call: 21-44 ms on every run until 9 Dec, then 0.5-1.2 s with no key held, i.e. a
/// main queue that ran nothing (not even the driver's keys) for that long.
final class MainStallProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var stalls: [(at: Double, ms: Double)] = []
    private var sampleNote = "no sample"
    private let start = CACurrentMediaTime()
    private let samplePath: String?
    private let sampleAfter: Double

    init(samplePath: String?, sampleAfter: Double = 0.15) {
        self.samplePath = samplePath
        self.sampleAfter = sampleAfter
        DispatchQueue.global(qos: .userInteractive).async { [self] in loop() }
    }

    private var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }

    private func loop() {
        var sampled = false
        while isRunning {
            let sent = CACurrentMediaTime()
            let answered = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { answered.signal() }
            if answered.wait(timeout: .now() + sampleAfter) == .timedOut {
                if !sampled, let samplePath {
                    sampled = true
                    takeSample(samplePath, at: sent)
                }
                answered.wait()
            }
            let ms = (CACurrentMediaTime() - sent) * 1000
            if ms > 50 {
                lock.lock(); stalls.append((at: (sent - start) * 1000, ms: ms)); lock.unlock()
            }
            usleep(5000)
        }
    }

    private func takeSample(_ path: String, at sent: Double) {
        let began = (sent - start) * 1000
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = [String(ProcessInfo.processInfo.processIdentifier), "1", "1", "-mayDie", "-file", path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] q in
            guard let self else { return }
            self.lock.lock()
            self.sampleNote = "sample of the stall from +\(Int(began)) ms: exit \(q.terminationStatus), \(path)"
            self.lock.unlock()
        }
        do {
            try p.run()
            lock.lock(); sampleNote = "sample started at +\(Int(began)) ms into \(path)"; lock.unlock()
        } catch {
            lock.lock(); sampleNote = "sample failed to start: \(error.localizedDescription)"; lock.unlock()
        }
    }

    /// Stops pinging; the stalls (start after the probe began, and length) and the sample's result.
    func stop() -> String {
        lock.lock(); defer { lock.unlock() }
        running = false
        let list = stalls.map { String(format: "+%.0f: %.0f ms", $0.at, $0.ms) }
        let worst = stalls.map(\.ms).max().map { String(format: "%.0f", $0) } ?? "-"
        return "main-queue waits over 50 ms: \(list.isEmpty ? "none" : list.joined(separator: ", ")) (worst \(worst) ms); \(sampleNote)"
    }
}
#endif
