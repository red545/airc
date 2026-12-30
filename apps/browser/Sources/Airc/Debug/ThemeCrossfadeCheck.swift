// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircDesign

extension SnapshotRunner {
    /// SP-22. Same flat colour, opacity and grain on both Spaces, no material. Only the opaque
    /// underlay changes (black → white), so its presented red channel is the window's blend.
    /// This reads our own layer, without screen access or evaluating the curve under test.
    func themeCrossfadeScenario() {
        let clock = FrameClock()
        let home = c.currentSpaceID
        var next = ""
        let targets = [30.0, 60.0, 90.0]
        var trials: [[Double]] = []
        func advance() {
            // Next Space is ⌥⌘→ (Arc §3.3). macOS reserves ⌃→ for Mission Control.
            postKey(BrowserCommand.right, keyCode: 124, modifiers: [.option, .command, .numericPad, .function])
        }
        run { [self] in
            let colors = [AircColor(0x808080)]
            let dark = DesignTheme(colors: colors, intensity: 0, appearance: .dark)
            let light = DesignTheme(colors: colors, intensity: 0, appearance: .light)
            c.applyTranslucency(.off)
            do {
                try c.store.updateSpace(home) { $0.theme = dark.model }
                next = try c.store.createSpace(name: "Porcelain", theme: light.model,
                                               profileID: c.store.profile(ofSpace: home).id, after: home).id
                c.reloadAll(animated: false)
                c.switchToSpace(next, animated: false)
                c.switchToSpace(home, animated: false)
                clock.start(on: c.root)
            } catch { check(false, "themecrossfade: make neighbouring Spaces (\(error))") }
        }
        wait(0.5)
        // Exercise the shortcut and AppKit's menu setup once before timing a steady-state switch.
        run { advance() }
        wait(0.9)
        for _ in 0..<3 {
            run { [self] in c.switchToSpace(home, animated: false) }
            wait(0.8)
            step { [self] done in
                guard let root = c.background.layer, !next.isEmpty, clock.isTicking, framesEnvironmentProblem() == nil else {
                    note("FAIL-ENV themecrossfade: no visible display ticks \(framesEnvironment())")
                    return done()
                }
                func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
                let candidates = layers(root)
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                note("themecrossfade: Low Power Mode \(lowPower), display link \(clock.refreshHz ?? 0) Hz")
                var underlay: CALayer?
                var samples: [(ms: Double, read: Double, blend: Double)] = []
                // Start at keyDown, before the shortcut is handled. Posting from a display
                // link can itself sit in the queue for a frame. Keep that delay in the log.
                var posted: CFTimeInterval?
                var received: CFTimeInterval?
                var committed: CFTimeInterval?
                KeyMonitor.testKeyDown = { event in
                    guard posted != nil, event.keyCode == 124, received == nil else { return }
                    received = CACurrentMediaTime()
                    FrameProbe.onCommitPhase(2) { committed = CACurrentMediaTime() }
                }
                var finished = false
                clock.everyFrame { timestamp in
                    guard !finished else { return false }
                    if posted == nil {
                        posted = CACurrentMediaTime()
                        advance()
                        return true
                    }
                    guard let start = received else { return true }
                    if underlay == nil {
                        underlay = candidates.first { ($0.animation(forKey: "themeCrossfade") as? CABasicAnimation)?.keyPath == "backgroundColor" }
                    }
                    // The display link timestamps the presented frame. Its callback may run later.
                    let ms = (timestamp - start) * 1000
                    let read = (CACurrentMediaTime() - start) * 1000
                    if let red = underlay?.presentation()?.backgroundColor?.components?.first {
                        samples.append((ms, read, Double(red)))
                    }
                    return ms < 140
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                    finished = true
                    KeyMonitor.testKeyDown = nil
                    if let posted, let received, let committed {
                        note(String(format: "themecrossfade: post to keyDown %.2f ms, keyDown to commit %.2f ms",
                                    (received - posted) * 1000, (committed - received) * 1000))
                    }
                    note("themecrossfade: frame/read:blend " + samples.map { String(format: "%.2f/%.2f:%.3f", $0.ms, $0.read, $0.blend) }.joined(separator: " "))
                    check(received != nil && c.currentSpaceID == next, "themecrossfade: posted ⌥⌘→ switched to the neighbouring Space")
                    check(underlay != nil, "themecrossfade: the background animated")
                    let values = targets.compactMap { target -> Double? in
                        guard let s = samples.min(by: { abs($0.ms - target) < abs($1.ms - target) }), abs(s.ms - target) <= 5 else {
                            note("FAIL-ENV themecrossfade: no frame near \(target) ms, Low Power Mode \(lowPower)")
                            return nil
                        }
                        return s.blend
                    }
                    if values.count == targets.count { trials.append(values) }
                    done()
                }
            }
        }
        run { [self] in
            clock.stop()
            guard trials.count == 3 else { return }
            // Allow ten percentage points for the cubic approximation and display quantisation.
            for (i, target) in targets.enumerated() {
                let median = trials.map { $0[i] }.sorted()[1]
                let expected = 1 - exp(-target / 30)
                check(abs(median - expected) < 0.10,
                      String(format: "themecrossfade: %.0f ms median %.1f%% (Arc ≈%.1f%%)", target, median * 100, expected * 100))
            }
        }
    }
}
#endif
