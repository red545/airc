// Copyright 2027 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit

/// One instance per scenario. The window server's mouse hit excludes click-through
/// overlays. Require matching on-screen geometry above our target as well, so a
/// missing target, another Airc window or a stale hit cannot excuse a regression.
final class PressOcclusion {
    private let tag: String
    private(set) var blocked = false
    private var skipped = 0

    init(_ tag: String) { self.tag = tag }

    // NSApp.deactivate() alone can leave our test active. Hand focus only
    // to our own Test executable. The opt-in fixture covers Little Airc with
    // a normal-level window in that process, using only our target's frame.
    private let focusPeer = AgentPaneFocusPeer()
    private var coverPeer: AgentPaneFocusPeer?

    func makeInactive(_ runner: SnapshotRunner, target: NSWindow? = nil, _ done: @escaping (Bool) -> Void) {
        // Only a first click gets a fixture. The independent window-list
        // request always starts with the windowless peer in front.
        coverPeer?.stop()
        coverPeer = nil
        if ProcessInfo.processInfo.environment["AIRC_TEST_OCCLUDE_LITTLE"] == "1",
           target is LittleArcWindow || target is LittleArcPanel {
            coverPeer = AgentPaneFocusPeer()
        }
        let peer = coverPeer ?? focusPeer
        guard UIDriverClient.requested, peer.start(covering: coverPeer == nil ? nil : target?.frame) else {
            runner.note("FAIL-ENV \(tag): test focus peer unavailable")
            return done(false)
        }
        runner.waitUntil({ peer.activate() && !NSApp.isActive }, timeout: 4) {
            let away = peer.isFront && !NSApp.isActive
            if !away { runner.note("FAIL-ENV \(self.tag): test focus peer did not take focus") }
            done(away)
        }
    }

    private func cover(at point: NSPoint, in window: NSWindow?) -> String? {
        let hit = PressGate.onTop(point)
        guard hit > 0, hit != window?.windowNumber,
              let main = NSScreen.screens.first,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]],
              let index = rows.firstIndex(where: { $0[kCGWindowNumber as String] as? Int == hit }) else { return nil }
        let row = rows[index]
        let q = CGPoint(x: point.x, y: main.frame.maxY - point.y)
        guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
              let layer = row[kCGWindowLayer as String] as? Int, layer >= 0,
              let alpha = row[kCGWindowAlpha as String] as? Double, alpha > 0,
              let bounds = row[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(q),
              let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return nil }
        if let window {
            guard window.isVisible, window.frame.contains(point),
                  rows.dropFirst(index + 1).contains(where: {
                      $0[kCGWindowNumber as String] as? Int == window.windowNumber &&
                      $0[kCGWindowOwnerPID as String] as? pid_t == getpid()
                  }) else { return nil }
        }
        // Menu points come from our own AX menu tree, in Quartz coordinates.
        return "bundle=\(bundle) layer=\(layer) bounds=\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"
            + " window=\(hit) point=\(Int(q.x)),\(Int(q.y)) active=\(NSApp.isActive) key=\(window?.isKeyWindow ?? false)"
    }

    /// Check all three lights together, or a single press. A clear point costs
    /// no delay. Never send input to the covering app, even in a no-wait run.
    func settle(_ points: [NSPoint], in window: NSWindow?, _ label: String, _ done: @escaping (Set<Int>) -> Void) {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        func sample() {
            let hits = points.enumerated().compactMap { i, point in
                cover(at: point, in: window).map { (i, $0) }
            }
            if !hits.isEmpty, ProcessInfo.processInfo.systemUptime < deadline {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: sample)
            }
            if let hit = hits.first {
                let prefix = blocked ? "occlusion" : "FAIL-ENV input-occluded"
                PressGate.note("\(prefix) \(tag) \(hit.1) target=\(label)")
                blocked = true
            }
            done(Set(hits.map { $0.0 }))
        }
        sample()
    }

    /// Account for exactly the dependent assertions absent from the PASS floor.
    func skip(_ count: Int = 1) { skipped += count }

    func finish() {
        focusPeer.stop()
        coverPeer?.stop()
        if blocked { PressGate.note("input-occluded end \(tag) skipped=\(skipped)") }
    }
}
#endif
