// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit

/// SB-55: an automatic picture in picture closes once its page is on screen again, as in Arc and Chrome. Chromium's own
/// helper closes only the entries it made itself while the tab strip says the tab came back. Airc opens some itself
/// (the call window's Media Session `enterpictureinpicture` request when native entry is gated, which is how Meet's
/// Document PiP opens after a macOS Space switch or a hidden window; a WebKit page's system player when its tab is
/// left), and some returns never reach the helper (a split pane, a window back on screen, Little Airc). So the app
/// keeps its own list: a picture in picture is automatic when Airc asked for it on the person's leaving, or when it
/// opened while its page was off screen and nobody asked for it explicitly (a host entry, a tray or menu action).
/// Whenever what's on screen may have changed (a window's chrome refresh, a window becoming key, coming back from
/// minimized, hidden or covered), each automatic one whose page is on screen closes. A picture in picture the person
/// opened from the page itself stays, as Chrome's manual one.
/// AIRC_PIP_RETURN_CLOSE=0 (test builds) turns this off.
enum AutoPiPReturn {
    private final class Entry {
        weak var page: EngineTab?
        let since = Date()
        init(_ page: EngineTab) { self.page = page }
    }

    static var enabled: Bool {
        #if AIRC_TESTING
        if ProcessInfo.processInfo.environment["AIRC_PIP_RETURN_CLOSE"] == "0" { return false }
        #endif
        return true
    }

    /// Open now and automatic.
    private static var automatic: [ObjectIdentifier: Entry] = [:]
    /// Airc dispatched a Chromium Media Session action (the open follows within `window`).
    /// WebKit instead carries the reason on its serialized entry until the native callback.
    private static var requested: [ObjectIdentifier: Entry] = [:]
    /// Airc asked for one explicitly (it stays when the page comes back).
    private static var explicit: [ObjectIdentifier: Entry] = [:]
    private static let window: TimeInterval = 8
    private static var observers: [NSObjectProtocol] = []
    private static var scheduled = false

    #if AIRC_TESTING
    /// What happened, for `--script pipautoclose`.
    static var events: [String] = []
    #endif
    private static func log(_ s: String) {
        #if AIRC_TESTING
        events.append(s)
        #endif
    }

    static func automaticRequest(_ page: EngineTab) {
        requested[ObjectIdentifier(page)] = Entry(page)
        explicit[ObjectIdentifier(page)] = nil
        watch()
    }

    static func explicitRequest(_ page: EngineTab) {
        explicit[ObjectIdentifier(page)] = Entry(page)
        requested[ObjectIdentifier(page)] = nil
    }

    static func isAutomatic(_ page: EngineTab) -> Bool { automatic[ObjectIdentifier(page)]?.page === page }

    /// The engine's picture in picture for `page` opened (`open`) or closed.
    static func changed(_ page: EngineTab, open: Bool) {
        let key = ObjectIdentifier(page)
        guard open else {
            if automatic.removeValue(forKey: key) != nil { log("closed \(key.hashValue)") }
            return
        }
        guard !isAutomatic(page) else { return }
        let fresh: (Entry?) -> Bool = { e in e.map { $0.page === page && Date().timeIntervalSince($0.since) < window } ?? false }
        let asked: Bool
        if let webKit = page as? WebKitTab {
            asked = webKit.systemPictureInPictureEntry?.automatic == true
        } else {
            asked = fresh(requested.removeValue(forKey: key))
        }
        let byHand = fresh(explicit.removeValue(forKey: key))
        // A site's handler can open PiP before Airc's delayed Media Session request. The page can still be
        // attached to the selected tab while its window is fully covered or on a different macOS Space.
        let away = !onScreen(page)
        guard asked || (away && !byHand && !(page is WebKitTab)) else {
            log("opened, not automatic (asked \(asked), explicit \(byHand), off screen \(away))")
            return
        }
        automatic[key] = Entry(page)
        log("\(page is WebKitTab ? "WebKit" : "Chromium") opened automatic (asked \(asked), off screen \(away))")
        watch()
        // Its page may be back already (a quick return before the window opened).
        schedule()
    }

    /// What's on screen may have changed: close the automatic ones whose page is visible again (on the next turn, when
    /// the engine has placed the page, and once more after the window settles).
    static func schedule() {
        guard enabled, !automatic.isEmpty, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            scheduled = false
            reevaluate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { reevaluate() }
        }
    }

    static func reevaluate() {
        guard enabled else { return }
        for (key, e) in automatic {
            guard let page = e.page, !page.isClosed else { automatic[key] = nil; continue }
            guard onScreen(page) else {
                #if AIRC_TESTING
                let v = page.view
                log("\(page is WebKitTab ? "WebKit" : "Chromium") still away: window \(v.window != nil), visible \(v.window?.isVisible == true), hidden \(v.isHiddenOrHasHiddenAncestor), size \(Int(v.bounds.width))x\(Int(v.bounds.height))")
                #endif
                continue
            }
            // Chromium can announce entry before it has placed the window. Keep this entry for the
            // scheduled recheck if we can't yet confirm that the player belongs to this page.
            if close(page), automatic[key] === e {
                automatic[key] = nil
                log("\(page is WebKitTab ? "WebKit" : "Chromium") page on screen again: closing")
            }
        }
    }

    /// Use the same visibility test for automatic entry and return. Chromium can keep a departing tab's
    /// view attached until the frame commits, so check the owning window's selected tab or split as well.
    static func onScreen(_ page: EngineTab, uncovered: Bool = true) -> Bool {
        let v = page.view
        guard !NSApp.isHidden, let w = v.window, w.isVisible, !w.isMiniaturized, !(w is CallPanel),
              !v.isHiddenOrHasHiddenAncestor, v.bounds.width > 1, v.bounds.height > 1 else { return false }
        if let owner = (NSApp.delegate as? AppDelegate)?.controller(owning: page), let id = owner.tabID(for: page),
           owner.window !== w || !owner.visibleTabIDs.contains(id) { return false }
        guard uncovered else { return true }
        #if AIRC_TESTING
        // Scripted runs: the owner's own windows cover the test window at random; the check says what counts.
        if let assumed = assumeUncovered { return assumed }
        #endif
        return w.isOnActiveSpace && w.occlusionState.contains(.visible)
    }
    #if AIRC_TESTING
    static var assumeUncovered: Bool?
    #endif

    private static func close(_ page: EngineTab) -> Bool {
        if let webKit = page as? WebKitTab {
            guard SystemPictureInPicture.isOpen(webKit) else { return false }
            webKit.closeSystemPictureInPicture(pause: false)
            return true
        }
        #if canImport(AircCore)
        if let chromium = (NSApp.delegate as? AppDelegate)?.engine as? ChromiumEngine {
            // Only this page's: the engine's exit closes whichever picture in picture is open.
            // The engine's state is nil while this page has none open.
            guard PiPEngineOverlay.state(page, in: chromium) != nil else { return false }
            chromium.closePictureInPicture(page)
            return true
        }
        #endif
        return false
    }

    private static func watch() {
        guard observers.isEmpty else { return }
        let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didDeminiaturizeNotification,
                                          NSWindow.didChangeOcclusionStateNotification, NSWindow.didExposeNotification]
        observers = names.map { NotificationCenter.default.addObserver(forName: $0, object: nil, queue: .main) { _ in schedule() } }
            + [NSApplication.didUnhideNotification, NSApplication.didBecomeActiveNotification].map {
                NotificationCenter.default.addObserver(forName: $0, object: NSApp, queue: .main) { _ in schedule() }
            }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                                                          object: nil, queue: .main) { _ in schedule() })
    }
}
