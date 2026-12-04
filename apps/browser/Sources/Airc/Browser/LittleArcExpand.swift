// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit

/// littleflow: Little Airc grows into the main window. Besides ⌘O and the Open in button, the gestures that ask a
/// window to be bigger move its page into the main window of its Space's profile, live (no reload), in one step:
///   - the green button (and Window › Zoom),
///   - a double-click on the row, when System Settings › Desktop & Dock says a title-bar double-click zooms,
///   - dragging the window's edge until it's almost as big as the screen (a hint says "Let go to open in <Space>").
/// A ghost of the window then grows over the main window's frame and fades, so the page visibly lands there.
/// Settings › Links › "Make Little Airc a tab when you enlarge it" (on by default) turns the gestures off; the green
/// button then zooms as before.
extension LittleArcController {
    /// The part of the screen's visible frame a live resize has to reach (width and height) to expand.
    static let expandWidthShare: CGFloat = 0.9
    static let expandHeightShare: CGFloat = 0.85
    /// How long the ghost takes to grow into the main window.
    static let expandDuration: TimeInterval = 0.28
    /// Ghosts shown since the launch (the checks see that an expand was animated).
    private(set) static var ghostsShown = 0

    var expandsOnEnlarge: Bool { app?.settings.values.littleArcExpandsOnEnlarge ?? false }

    /// The green button moves the page into the main window (`zoomPressed`); its own action stays for the setting off.
    func installExpandButton() {
        guard let b = window.standardWindowButton(.zoomButton) else { return }
        expandState.zoomTarget = b.target
        expandState.zoomAction = b.action
        b.target = self
        b.action = #selector(zoomPressed(_:))
    }

    @objc func zoomPressed(_ sender: Any?) {
        if expandsOnEnlarge, page != nil, !isMiniPlayer { return expand(via: "the green button") }
        if let action = expandState.zoomAction { NSApp.sendAction(action, to: expandState.zoomTarget, from: sender) } else { window.zoom(sender) }
    }

    /// A double-click on the row: what System Settings says a title-bar double-click does ("Maximize", the default,
    /// zooms, which expands; "Minimize"; or nothing).
    func rowDoubleClicked() {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": window.miniaturize(nil)
        case "None", "Do Nothing": break
        default:
            if expandsOnEnlarge, page != nil, !isMiniPlayer { expand(via: "a double-click on the row") } else { window.zoom(nil) }
        }
    }

    /// One step into the main window, animated: the page moves (no reload) and the ghost grows over the main window.
    func expand(via how: String) {
        guard page != nil, !isMiniPlayer else { return }
        LinkLog.write("little airc: expands into the main window (\(how))")
        expandState.lastExpandVia = how
        openInSpace(animated: true)
    }

    /// Window › Zoom and AppKit's own title-bar double-click.
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        guard expandsOnEnlarge, page != nil, !isMiniPlayer else { return true }
        expand(via: "Window › Zoom")
        return false
    }

    // MARK: Live resize

    private var enlargedPastThreshold: Bool {
        guard let visible = (window.screen ?? NSScreen.main)?.visibleFrame else { return false }
        return window.frame.width >= visible.width * Self.expandWidthShare && window.frame.height >= visible.height * Self.expandHeightShare
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        // Only a window that started small: one already that big (made so with the setting off) isn't moved by a nudge.
        expandState.resizeStartedSmall = !enlargedPastThreshold
        expandState.hinting = false
    }

    func windowDidResize(_ notification: Notification) {
        guard expandState.resizeStartedSmall, expandsOnEnlarge, page != nil, !isMiniPlayer else { return }
        let past = enlargedPastThreshold
        guard past != expandState.hinting else { return }
        expandState.hinting = past
        if past {
            let name = store?.space(spaceID)?.name ?? "the main window"
            toast.show("Let go to open in \(name)", palette: palette, in: card.frame, duration: 30, symbol: "arrow.up.left.and.arrow.down.right")
        } else {
            toast.dismiss()
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        let expand = expandState.resizeStartedSmall && expandState.hinting && enlargedPastThreshold
        expandState.resizeStartedSmall = false
        if expandState.hinting { toast.dismiss() }
        expandState.hinting = false
        if expand, expandsOnEnlarge, page != nil, !isMiniPlayer { self.expand(via: "dragging it as big as the screen") }
    }

    // MARK: The ghost

    /// A picture of this window grows from its frame to `target`'s and fades, over the main window that now shows the
    /// page. Nothing when motion is reduced, the main window isn't on screen here, or a check hides its windows.
    func showExpandGhost(into target: NSWindow) {
        guard !Self.startsHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              window.isVisible, target.isVisible, target.isOnActiveSpace, !target.isMiniaturized else { return }
        let from = window.frame
        let to = target.frame
        let ghost = NSWindow(contentRect: from, styleMask: [.borderless], backing: .buffered, defer: false)
        ghost.isReleasedWhenClosed = false
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hasShadow = true
        ghost.ignoresMouseEvents = true
        ghost.animationBehavior = .none
        ghost.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let view = NSView(frame: NSRect(origin: .zero, size: from.size))
        view.wantsLayer = true
        let layer = view.layer!
        layer.cornerRadius = AircMetrics.LittleArc.cardRadius + AircMetrics.LittleArc.cardInset
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        // The window as it looks (the row and the page's frame; a hosted page draws nothing into a cache), pinned to the
        // top left over the window's own colour, so the row stays in place while the ghost grows.
        var fill = palette.panelBackground
        if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: rep)
            if let c = rep.colorAt(x: 2, y: rep.pixelsHigh - 3) { fill = c }
            let image = NSImage(size: root.bounds.size)
            image.addRepresentation(rep)
            let pic = CALayer()
            pic.contents = image
            pic.contentsGravity = .topLeft
            pic.frame = layer.bounds
            pic.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            pic.contentsScale = window.backingScaleFactor
            layer.addSublayer(pic)
        }
        layer.backgroundColor = fill.cgColor
        ghost.contentView = view
        ghost.order(.above, relativeTo: target.windowNumber)
        Self.ghostsShown += 1
        expandState.lastGhost = (from, to)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Self.expandDuration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            ghost.animator().setFrame(to, display: true)
            ghost.animator().alphaValue = 0
        }, completionHandler: {
            ghost.orderOut(nil)
            ghost.contentView = nil
        })
    }
}

/// littleflow: the expand gestures' state (a class, so the extension can keep it on the controller).
final class LittleArcExpandState {
    weak var zoomTarget: AnyObject?
    var zoomAction: Selector?
    var resizeStartedSmall = false
    var hinting = false
    /// For the checks: how the last expand was asked for, and the ghost's frames.
    var lastExpandVia: String?
    var lastGhost: (from: NSRect, to: NSRect)?
}
