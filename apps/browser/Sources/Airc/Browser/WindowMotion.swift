// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import QuartzCore

/// motionc: whether a window's own motion runs now (a Space slide or a swipe's settle, a finger on the pager, ⌘S
/// sliding the sidebar, the edge-revealed sidebar sliding). The window's title-bar drag regions wait for it to end
/// (`DragMarginHold`): every frame of those motions moves or resizes views with tracking areas (the page, the sidebar
/// rows), and AppKit then re-sends the window's drag, activation and button shapes in a WindowServer transaction fenced
/// to the frame's Core Animation commit (`CAFenceHandle newFenceFromDefaultServer`, splitframes), a synchronous round
/// trip that took a quarter of the late frames' main-thread time in ⌘S and the reveal (artifacts/motionc).
enum WindowMotion {
    private final class Entry {
        weak var window: NSWindow?
        let moving: () -> Bool
        init(window: NSWindow, moving: @escaping () -> Bool) { self.window = window; self.moving = moving }
    }
    nonisolated(unsafe) private static var entries: [ObjectIdentifier: Entry] = [:]

    /// The longest a reset waits for a motion to end (one that never reports its end can't hold it forever).
    static let maxWait: CFTimeInterval = 1.0
    /// How often a held reset looks again.
    static let poll: CFTimeInterval = 0.04

    /// Holding drag-region resets during motion. Test builds: `AIRC_MOTIONC_MARGINS=0` sends them every frame, as before.
    static let holdsMargins: Bool = {
        #if AIRC_TESTING
        if let v = ProcessInfo.processInfo.environment["AIRC_MOTIONC_MARGINS"] { return v == "1" }
        #endif
        return defaultOn
    }()
    private static let defaultOn = true

    static func register(_ window: NSWindow, moving: @escaping () -> Bool) {
        entries = entries.filter { $0.value.window != nil }
        entries[ObjectIdentifier(window)] = Entry(window: window, moving: moving)
        if holdsMargins { DragMarginHold.install() }
    }

    static func isMoving(_ window: NSWindow?) -> Bool {
        guard let window, let e = entries[ObjectIdentifier(window)], e.window === window else { return false }
        return e.moving()
    }

    /// Runs `body` on the main queue once `window` isn't moving (now if it isn't), or after `maxWait` at the latest.
    static func whenStill(_ window: NSWindow?, since: CFTimeInterval = CACurrentMediaTime(), _ body: @escaping () -> Void) {
        guard isMoving(window), CACurrentMediaTime() - since < maxWait else { return body() }
        DispatchQueue.main.asyncAfter(deadline: .now() + poll) { [weak window] in
            whenStill(window, since: since, body)
        }
    }
}

/// motionc: positions that change every frame of a motion (the Space pages under a swipe, the docked sidebar and the
/// page card under ⌘S, the revealed sidebar), rounded to the screen's pixels. A text label that lands on a new
/// fraction of a pixel is drawn again, and during a swipe each of those redraws waited for the render server to hand
/// back its backing store, the main cost of a swipe's late frames (artifacts/motionc). Snapped, about a quarter fewer
/// labels redraw per frame (the rest redraw for a reason not found yet). At 2 pixels a point the steps don't show.
/// Test builds: `AIRC_MOTIONC_SNAP=0` keeps fractional positions.
enum PixelSnap {
    static let on: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_MOTIONC_SNAP"] != "0"
        #else
        return true
        #endif
    }()

    /// `v` (points) rounded to the pixels of `view`'s screen (2 per point on Retina; 2 if it has no window yet).
    static func round(_ v: CGFloat, in view: NSView?) -> CGFloat {
        guard on else { return v }
        let scale = max(view?.window?.backingScaleFactor ?? 2, 1)
        return (v * scale).rounded() / scale
    }
}
