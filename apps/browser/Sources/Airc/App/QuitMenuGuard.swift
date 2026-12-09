// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import ObjectiveC

/// quitmenu: a quit never waits on the green button's tile menu.
///
/// With the pointer resting on a window's green (zoom) button, AppKit opens its hover menu (Move & Resize, Full Screen):
/// `-[_NSThemeZoomWidgetCell _hoverTriggeredShowMenuForView:]` → `-[NSThemeWidgetZoomMenuRemoteView _showMenu:timestamp:]`,
/// which runs its own loop on the main thread (`nextEventMatchingMask` in NSEventTrackingRunLoopMode) for as long as the
/// view's `_runningMenu` is set: until the menu service reports a close, or this app gets a mouse-up. Leaving the button
/// doesn't end it. A Chromium quit finishes only when the main message loop returns to `-[NSApplication run]`, which is
/// below that loop, so a quit requested while the menu was open (Dock › Quit, logout or restart, a Sparkle relaunch)
/// never finished (release102: "termination did not finish within 15 s", main thread in that loop).
///
/// Once a quit is accepted, the guard cancels a hover menu that is about to open and closes one that is open, the way
/// AppKit closes it on a click: `cancelShowMenuAfterProcessingEventsBeforeTimestamp:` asks the menu service to close
/// it, and the service's `menuDidCancel` ends the loop. If the service hasn't answered in 0.5 s, `_stopMenuTracking`
/// ends the loop itself (tearing the menu down under the service made the window server wait ~3 s in the quit's
/// window teardown, quitmenu c1/c2). It checks again every 0.1 s (a common-modes timer, so it also fires inside that
/// loop) until the quit is cancelled or the process exits. If a later macOS renames these, the guard does nothing (the
/// old behaviour).
/// Main thread only (the quit path, like AppDelegate's).
enum QuitMenuGuard {
    /// Test builds: AIRC_QUITMENU_OFF=1 turns the guard off (red/green proof only).
    static var enabled: Bool {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_QUITMENU_OFF"] != "1"
        #else
        return true
        #endif
    }

    /// Test builds: where the guard writes what it did (the check's folder). Never set in public builds.
    nonisolated(unsafe) static var log: ((String) -> Void)?

    nonisolated(unsafe) private static var timer: Timer?
    nonisolated(unsafe) private static let menuClass: AnyClass? = NSClassFromString("NSThemeWidgetZoomMenuRemoteView")
    private static let runningOffset: Int? = menuClass.flatMap { class_getInstanceVariable($0, "_runningMenu") }
        .map { ivar_getOffset($0) }
    private static let stopSelector = NSSelectorFromString("_stopMenuTracking")
    private static let cancelSelector = NSSelectorFromString("cancelShowMenuAfterProcessingEventsBeforeTimestamp:")

    /// The quit was accepted (applicationShouldTerminate said yes, or the person confirmed it).
    static func quitAccepted() {
        // Off (test builds), the sweep only records an open menu and leaves it, for the red side of the proof.
        guard menuClass != nil, enabled || log != nil else { return }
        sweep("quit accepted")
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { _ in sweep("quitting") }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The quit was cancelled (a download question, or a page's "Leave site?" answered with Stay).
    static func quitCancelled() {
        timer?.invalidate()
        timer = nil
        reported.removeAll()
        closing.removeAll()
    }

    /// Menus asked to close and not closed yet, with when (system uptime).
    nonisolated(unsafe) private static var closing: [(view: NSView, window: Int, asked: TimeInterval)] = []
    private static let forceAfter: TimeInterval = 0.5

    /// Windows whose open menu the off switch already recorded (one line each).
    nonisolated(unsafe) private static var reported: Set<Int> = []

    private static func sweep(_ when: String) {
        guard let menuClass else { return }
        let acting = enabled
        let now = ProcessInfo.processInfo.systemUptime
        closing.removeAll { item in
            guard isRunning(item.view) == true else {
                log?(String(format: "quitmenu: the green-button menu of window %ld closed %.2f s after the ask", item.window, now - item.asked))
                return true
            }
            guard now - item.asked >= forceAfter else { return false }
            forceStop(item.view)
            log?(String(format: "quitmenu: the menu service didn't close window %ld's menu in %.2f s; ended its tracking", item.window, now - item.asked))
            return true
        }
        for window in NSApp.windows {
            guard let zoom = window.standardWindowButton(.zoomButton) else { continue }
            // The hover menu opens from a delayed perform on the cell; take it back before it fires.
            if acting, let cell = zoom.cell { NSObject.cancelPreviousPerformRequests(withTarget: cell) }
            for view in zoom.subviews where view.isKind(of: menuClass) {
                guard let running = isRunning(view) else {
                    // Another macOS without the flag: _stopMenuTracking is a no-op when no menu runs.
                    if acting { forceStop(view) }
                    continue
                }
                guard running, !closing.contains(where: { $0.view === view }) else { continue }
                if !acting {
                    if reported.insert(window.windowNumber).inserted {
                        log?("quitmenu: \(when): the green-button menu of window \(window.windowNumber) is open; guard off, left open")
                    }
                } else if askToClose(view) {
                    closing.append((view, window.windowNumber, now))
                    log?("quitmenu: \(when): asked the green-button menu of window \(window.windowNumber) to close")
                } else {
                    forceStop(view)
                    log?("quitmenu: \(when): ended the green-button menu of window \(window.windowNumber) (no close request)")
                }
            }
        }
    }

    private static func isRunning(_ view: NSView) -> Bool? {
        guard let runningOffset else { return nil }
        return Unmanaged.passUnretained(view).toOpaque().load(fromByteOffset: runningOffset, as: UInt8.self) != 0
    }

    /// AppKit's own close on a click: the service closes the menu and answers with menuDidCancel.
    private static func askToClose(_ view: NSView) -> Bool {
        guard view.responds(to: cancelSelector), let imp = view.method(for: cancelSelector) else { return false }
        typealias Cancel = @convention(c) (AnyObject, Selector, TimeInterval) -> Void
        unsafeBitCast(imp, to: Cancel.self)(view, cancelSelector, ProcessInfo.processInfo.systemUptime)
        return true
    }

    private static func forceStop(_ view: NSView) {
        if view.responds(to: stopSelector) { _ = view.perform(stopSelector) }
    }
}
