// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AircDesign
import AppKit
import ObjectiveC

/// Native full screen (WIN-3; owner P0, 2026-11-05: in full screen there was no visible way out).
///
/// - **Traffic lights.** In full screen AppKit moves the titlebar into a window of its own, which comes down with the
///   menu bar when the pointer reaches the top edge and goes back up with it. The buttons only have to stay unhidden
///   there (WindowController.positionTrafficLights), so they show exactly while the menu bar does. While that titlebar
///   is down, the sidebar's toggle steps right of them, to its windowed place, and back when it goes up. At rest (the
///   pointer away from the top edge) nothing of it shows: above the screen with the menu bar hidden, transparent in the
///   menu bar's band where the person's setting keeps the menu bar shown (Arc; `--script fsrest` asserts both with a
///   real pointer, which brings it down from the screen's top row).
/// - **Notch.** On a display with a camera housing, nothing of Airc sits behind it (`topSafeInset`).
/// - **Esc** (Arc, arc_behavior_spec "Full screen"): a single Esc goes to the page (its dialog, its video); pressing it
///   twice within 0.5 s, or holding it for 0.6 s, leaves full screen. Esc that an Airc overlay or a text field uses
///   (Command Bar, find, cards, renaming) never counts. AppKit's own default, leaving on one Esc that nothing used, is
///   kept from happening: with no page focused here (escapeDown), from a WebKit page in RootView.cancelOperation.
/// - Entering shows "To exit full screen, press ⎋ twice or ⌃⌘F." for 4.8 s; View → Exit Full Screen (⌃⌘F) leaves.
/// - **Mid-transition requests** (wkfsnative): AppKit ignores `toggleFullScreen` while it is still entering or leaving
///   (until didEnter/didExit), and its enter takes over a second on a busy Mac. ⌃⌘F, the View menu, the green button or
///   Esc twice pressed in that time did nothing, and the window stayed in full screen. BrowserHostWindow hands such a
///   request here (`toggleRequested`); it runs once the transition ends (two requests cancel out).
final class FullScreenController {
    private unowned let c: WindowController
    /// The full-screen titlebar (and the traffic lights in it) is down, with the menu bar.
    private(set) var titlebarRevealed = false
    private var reveal: FullScreenRevealAccessory?
    private var exiting = false
    private var lastEscape: TimeInterval?
    /// The newest Esc key-down seen. WebKit hands a key the page didn't cancel back to AppKit, so the monitor sees
    /// the same event (its timestamp) again, sometimes only after the next real press when the Mac is busy.
    private var lastEscapeSeen: TimeInterval?
    private var escapeHold: DispatchWorkItem?
    /// How many times something asked to leave full screen (the real-event checks count them).
    private(set) var exitRequests = 0
    /// AppKit's transition in progress (willEnter…didEnter, willExit…didExit) and when it started.
    private enum Transition { case entering, exiting }
    private var transition: (kind: Transition, since: TimeInterval)?
    /// A toggle asked for during `transition`, to run when it ends.
    private var pendingToggle = false
    /// How many requests waited for a transition to end (the checks note it).
    private(set) var deferredToggles = 0
    /// Past this, a transition that never reported its end no longer holds requests back.
    static let transitionLimit: TimeInterval = 5

    #if AIRC_TESTING
    /// `AIRC_WKFSNATIVE_OFF=1` (test builds): requests during a transition go straight to AppKit (the before arm).
    static let defersMidTransition = ProcessInfo.processInfo.environment["AIRC_WKFSNATIVE_OFF"] != "1"
    #else
    static let defersMidTransition = true
    #endif

    static let doublePress: TimeInterval = 0.5
    static let hold: TimeInterval = 0.6
    static let toastText = "To exit full screen, press ⎋ twice or ⌃⌘F."

    init(controller: WindowController) { c = controller }

    // MARK: Window delegate

    func willEnter() {
        transition = (.entering, ProcessInfo.processInfo.systemUptime)
        exiting = false
        c.isFullscreen = true
        titlebarRevealed = false
        updateHeader(animated: false)
        c.positionTrafficLights()
    }

    func didEnter() {
        transitionEnded(full: true)
        // Only a window that really is in full screen has the titlebar window to watch (the checks simulate entering).
        if c.window.styleMask.contains(.fullScreen), reveal == nil {
            let r = FullScreenRevealAccessory()
            r.onChange = { [weak self] amount in self?.revealChanged(amount) }
            c.window.addTitlebarAccessoryViewController(r)
            reveal = r
        }
        guard NSApp.isActive || c.app?.options.isAutomated == true else { return }
        c.toast.show(Self.toastText, palette: c.currentPalette, in: c.card.frame, duration: AircMetrics.Toast.fullScreenDuration)
    }

    func willExit() {
        // AppKit still owns the fullscreen titlebar until didExit. Removing its accessory here
        // with isFullscreen already false lets frame observers resize that container as AppKit
        // retiles it. _syncToolbarPosition then recursively fights our geometry until the stack
        // overflows (reproduced under LLDB). Keep both the accessory and fullscreen layout until
        // the transition finishes; a positioningTrafficLights reentry guard alone cannot stop it.
        transition = (.exiting, ProcessInfo.processInfo.systemUptime)
        exiting = true
        reveal?.onChange = nil
        cancelEscape()
    }

    func didExit() {
        if let r = reveal, let i = c.window.titlebarAccessoryViewControllers.firstIndex(of: r) {
            c.window.removeTitlebarAccessoryViewController(at: i)
        }
        reveal = nil
        c.isFullscreen = false
        exiting = false
        titlebarRevealed = false
        updateHeader(animated: false)
        c.positionTrafficLights()
        transitionEnded(full: false)
    }

    /// AppKit gave up entering (the window stays windowed): back to the windowed layout.
    func didFailToEnter() {
        transition = nil
        pendingToggle = false
        exiting = false
        c.isFullscreen = false
        titlebarRevealed = false
        updateHeader(animated: false)
        c.positionTrafficLights()
    }

    /// AppKit gave up leaving (the window stays in full screen): Esc and the menu-bar reveal work again.
    func didFailToExit() {
        transition = nil
        pendingToggle = false
        exiting = false
        reveal?.onChange = { [weak self] amount in self?.revealChanged(amount) }
    }

    // MARK: The notch

    /// How far, in points, this full-screen window reaches up into its display's camera-housing band
    /// (`NSScreen.safeAreaInsets.top`), which WindowController.layoutRoot keeps clear: the sidebar (its header row,
    /// address field and ✦), the Library and the page start below it. 0 out of full screen, on displays without a
    /// notch, and where macOS already puts the full-screen window below the notch.
    var topSafeInset: CGFloat {
        guard c.isFullscreen, let screen = c.window.screen ?? NSScreen.main else { return 0 }
        let band = Self.safeAreaTop(of: screen)
        guard band > 0 else { return 0 }
        return max(0, min(band, c.window.frame.maxY - (screen.frame.maxY - band))).rounded(.up)
    }

    static func safeAreaTop(of screen: NSScreen) -> CGFloat {
        #if AIRC_TESTING
        if let simulated = simulatedSafeAreaTop { return simulated }
        #endif
        return screen.safeAreaInsets.top
    }

    #if AIRC_TESTING
    /// A notch for displays without one (`--script fsrest`; `AIRC_SIMULATED_NOTCH=<points>` by hand).
    static var simulatedSafeAreaTop: CGFloat? = ProcessInfo.processInfo.environment["AIRC_SIMULATED_NOTCH"]
        .flatMap(Double.init).map { CGFloat($0) }
    #endif

    // MARK: The titlebar coming down with the menu bar

    /// `amount`: how far the full-screen titlebar is down, 0 (up, out of sight) to 1.
    func revealChanged(_ amount: Double) {
        guard !exiting else { return }
        let revealed = c.isFullscreen && amount > 0.01
        guard revealed != titlebarRevealed else { return }
        titlebarRevealed = revealed
        updateHeader(animated: true)
    }

    /// The toggle sits at the very left in full screen (Arc), or right of the traffic lights while they show.
    private func updateHeader(animated: Bool) {
        let header = c.sidebar.header
        let wanted = c.isFullscreen && !titlebarRevealed
        guard header.fullscreen != wanted else { return }
        guard animated else { header.fullscreen = wanted; return }
        let curve = AircCurve.folderOpen
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = curve.duration
            ctx.timingFunction = curve.timingFunction
            ctx.allowsImplicitAnimation = true
            header.fullscreen = wanted
            header.layoutSubtreeIfNeeded()
        }
    }

    // MARK: Esc

    /// A key-down of Esc with no modifiers in this window. True when it was used here (the page doesn't get it).
    func escapeDown(_ event: NSEvent) -> Bool {
        guard c.isFullscreen, !exiting, escapeIsFree else {
            cancelEscape()
            return false
        }
        if let seen = lastEscapeSeen, event.timestamp <= seen { return false }
        lastEscapeSeen = event.timestamp
        // Held: the key repeats stay here while the hold runs out.
        if event.isARepeat { return escapeHold != nil }
        if let last = lastEscape, event.timestamp - last <= Self.doublePress {
            cancelEscape()
            exit()
            return true
        }
        lastEscape = event.timestamp
        escapeHold?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.cancelEscape()
            self?.exit()
        }
        escapeHold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hold, execute: work)
        // With no page or field focused it would go straight to AppKit, which leaves full screen on it.
        return c.window.firstResponder === c.window
    }

    func escapeUp() {
        escapeHold?.cancel()
        escapeHold = nil
    }

    private func cancelEscape() {
        escapeHold?.cancel()
        escapeHold = nil
        lastEscape = nil
    }

    /// Esc isn't someone else's: no Airc overlay that closes on it is open and no text is being edited.
    private var escapeIsFree: Bool {
        c.commandBar == nil && c.findBar == nil && c.newSpacePanel == nil && c.createProfilePanel == nil
            && c.pendingExtensionReview == nil && !(c.window.firstResponder is NSTextView)
    }

    /// A `toggleFullScreen` for this window. True when it waits for the transition in progress (AppKit would drop it).
    func toggleRequested() -> Bool {
        guard Self.defersMidTransition, let t = transition else { return false }
        guard ProcessInfo.processInfo.systemUptime - t.since < Self.transitionLimit else {
            transition = nil
            pendingToggle = false
            return false
        }
        pendingToggle.toggle()
        deferredToggles += 1
        return true
    }

    /// The transition ended with the window in full screen (`full`) or windowed: run a toggle that waited for it.
    private func transitionEnded(full: Bool) {
        transition = nil
        guard pendingToggle else { return }
        pendingToggle = false
        // After AppKit's notification returns; it only takes a toggle once its transition is over.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.transition == nil, self.c.window.styleMask.contains(.fullScreen) == full else { return }
            self.c.window.toggleFullScreen(nil)
        }
    }

    /// Leaves full screen. Never enters it: a request while the window isn't in full screen only counts.
    func exit() {
        exitRequests += 1
        guard !exiting, c.window.styleMask.contains(.fullScreen) else { return }
        c.window.toggleFullScreen(nil)
    }
}

/// The browser window of both engines. AppKit drops a `toggleFullScreen` (⌃⌘F, View › Enter/Exit Full Screen, the
/// green button, Esc twice) while it is still entering or leaving full screen; `fullScreenToggle` (the window's
/// FullScreenController) takes such a request and runs it when the transition ends.
final class BrowserHostWindow: NSWindow {
    /// Asked first on every toggle: true when it took the request.
    var fullScreenToggle: (() -> Bool)?

    #if AIRC_TESTING
    /// Every toggle this window got (the full-screen checks' timeline).
    static var toggles = 0
    #endif

    override func toggleFullScreen(_ sender: Any?) {
        #if AIRC_TESTING
        Self.toggles += 1
        #endif
        if fullScreenToggle?() == true { return }
        super.toggleFullScreen(sender)
    }
}

/// Learns how far the full-screen titlebar is down. AppKit sets each titlebar accessory's private `revealAmount`
/// (0 up … 1 down) as the titlebar slides with the menu bar; Chromium's immersive full screen relies on the same call
/// (components/remote_cocoa/app_shim/immersive_mode_controller_cocoa.mm). Added only while in full screen.
final class FullScreenRevealAccessory: NSTitlebarAccessoryViewController {
    var onChange: ((Double) -> Void)?

    private typealias Setter = @convention(c) (AnyObject, Selector, Double) -> Void
    private static let setter = NSSelectorFromString("setRevealAmount:")
    /// NSTitlebarAccessoryViewController's own setter, which the titlebar's layout depends on.
    private static let superSetter: Setter? = class_getInstanceMethod(NSTitlebarAccessoryViewController.self, setter)
        .map { unsafeBitCast(method_getImplementation($0), to: Setter.self) }

    override func loadView() {
        // A 1 pt strip under the titlebar: it is only on screen while the titlebar is down (fullScreenMinHeight 0).
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    }

    @objc(setRevealAmount:) func setRevealAmount(_ amount: Double) {
        Self.superSetter?(self, Self.setter, amount)
        onChange?(amount)
    }
}

/// View → Enter Full Screen / Exit Full Screen. The item has no target, like Chrome's: the window toggles itself. On
/// macOS 26 AppKit puts its own copy of it above, with 🌐F, and hides this one, which keeps answering ⌃⌘F. The View
/// menu's delegate titles both for the browser window's state each time the menu opens.
final class FullScreenMenu: NSObject, NSMenuDelegate {
    static let shared = FullScreenMenu()
    static let action = #selector(NSWindow.toggleFullScreen(_:))

    static func item() -> NSMenuItem {
        let item = NSMenuItem(title: "Enter Full Screen", action: action, keyEquivalent: "f")
        item.keyEquivalentModifierMask = [.command, .control]
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let window = (NSApp.delegate as? AppDelegate)?.controller?.window ?? NSApp.mainWindow
        let full = window?.styleMask.contains(.fullScreen) == true
        for item in menu.items where item.action == Self.action {
            item.title = full ? "Exit Full Screen" : "Enter Full Screen"
        }
    }
}

/// New windows from full screen (owner, 2026-11-13: "cmd shift n in fullscreen opens on top of app, should open into new
/// fullscreen"). When the window the person is in is in native full screen, ⌘N, ⌘⇧N, ⌃⌘N, a Space's Open in New Window
/// and a tab's Move to New Window open their window as a full-screen Space of its own, as Safari and Chrome do; otherwise
/// AppKit leaves it floating over the full-screen Space. Out of full screen they open as before. Little Airc isn't a
/// browser window here: from full screen it stays a floating panel (LittleArcFullScreen).
enum NewWindowFullScreen {
    /// Each browser or private window's frame just before it entered full screen: where a new window from it goes, so
    /// leaving full screen there gives a normal window, not a screen-sized one.
    private static let windowedFrames = NSMapTable<NSWindow, NSValue>.weakToStrongObjects()
    private static var observers: [NSObjectProtocol] = []

    /// Once, before the first browser window shows.
    static func startRecordingFrames() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: nil, queue: .main) { n in
            guard let w = n.object as? NSWindow, !w.styleMask.contains(.fullScreen) else { return }
            windowedFrames.setObject(NSValue(rect: w.frame), forKey: w)
        })
    }

    /// `w`'s frame out of full screen (its frame, if it isn't in full screen).
    static func windowedFrame(of w: NSWindow) -> NSRect {
        guard w.styleMask.contains(.fullScreen) else { return w.frame }
        if let r = windowedFrames.object(forKey: w)?.rectValue { return r }
        let s = (w.screen ?? NSScreen.main)?.visibleFrame ?? w.frame
        let size = NSSize(width: min(1440, s.width - 80), height: min(900, s.height - 60))
        return NSRect(x: s.midX - size.width / 2, y: s.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The full-screen window a new window comes from: the key window if it is a browser or private window, else
    /// `fallback` (the window the command names); nil when that one isn't in native full screen.
    static func source(fallback: NSWindow?) -> NSWindow? {
        let app = NSApp.delegate as? AppDelegate
        let key = NSApp.keyWindow.flatMap { w in app?.controller(for: w) != nil || PrivateBrowsing.shared.window(for: w) != nil ? w : nil }
        guard let w = key ?? fallback, w.styleMask.contains(.fullScreen) else { return nil }
        return w
    }

    /// The new window `w`, just put on screen: from a full-screen `source`, into a full-screen Space of its own.
    /// True when it was asked to.
    @discardableResult
    static func follow(_ w: NSWindow, from source: NSWindow?) -> Bool {
        guard let source, source !== w, source.styleMask.contains(.fullScreen) else { return false }
        w.collectionBehavior.remove([.fullScreenAuxiliary, .fullScreenNone, .canJoinAllApplications])
        w.collectionBehavior.insert(.fullScreenPrimary)
        requests += 1
        // Once it is on screen: AppKit makes the new Space from where the window is.
        DispatchQueue.main.async { [weak w] in
            guard let w, w.isVisible, !w.styleMask.contains(.fullScreen) else { return }
            w.toggleFullScreen(nil)
        }
        return true
    }

    /// How many new windows were sent into full screen (the checks read it).
    private(set) static var requests = 0
}
