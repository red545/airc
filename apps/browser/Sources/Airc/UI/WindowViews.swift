// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import SwiftUI
import AircDesign
import AircKit
import QuartzCore

/// The full-bleed window background (WIN-1): one AircDesign SpaceBackgroundView (Arc's shader + grain).
///
/// Speed (§2.12, a Space switch under 2 ms of main-thread work): every Space's colour layer is rendered ahead, off the
/// main thread, into `AircBackgroundCache` at the window's size (`prewarm`, at idle), so a switch only swaps a cached
/// image. A swipe between two Spaces blends in the same view (`setBlend`), so no second background is stacked. One
/// blur sits under it (`drawsMaterial = false` on the view).
final class ThemeBackgroundView: NSView {
    private let material = AircMaterialView()
    private let base: SpaceBackgroundView

    var translucency: AircTranslucency = .off {
        didSet {
            guard translucency != oldValue else { return }
            material.isHidden = translucency == .off
            base.translucency = translucency
        }
    }

    init(theme: ResolvedTheme) {
        base = SpaceBackgroundView(theme: theme)
        if Self.spaceFrameBaseline { SpaceBackgroundView.remembersUnderlays = false }
        super.init(frame: .zero)
        wantsLayer = true
        material.isHidden = true
        material.autoresizingMask = [.width, .height]
        addSubview(material)
        base.drawsMaterial = false
        base.autoresizingMask = [.width, .height]
        addSubview(base)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView

    var current: ResolvedTheme { base.theme }

    /// Renders every theme the window can switch to, at its current size, off the main thread. Call at idle.
    func prewarm(_ themes: [ResolvedTheme]) {
        // wkframes: each theme's underlay opacity (a 1–3 ms contrast search), so a switch doesn't work it out in its frame.
        if Self.preparesUnderlays { SpaceBackgroundView.prepareUnderlays(themes, translucency: translucency) }
        guard bounds.width > 0, bounds.height > 0 else { return }
        AircBackgroundCache.shared.prerender(themes, size: bounds.size)
    }

    /// Test builds: `AIRC_SPACE_FRAME_BASELINE=1` restores the switch frame before wkframes (one-entry underlay cache,
    /// nothing prepared ahead, the focused page hidden while focused).
    static let spaceFrameBaseline: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_SPACE_FRAME_BASELINE"] == "1"
        #else
        return false
        #endif
    }()
    private static var preparesUnderlays: Bool { !spaceFrameBaseline }

    /// Shows `from` blended toward `to` by `t` (0 = only `from`). Used every frame of a swipe.
    func show(_ from: ResolvedTheme, _ to: ResolvedTheme? = nil, t: Double = 0) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        base.setTheme(from, animated: false)
        if let to, to != from, t > 0.0001 { base.setBlend(to, fraction: t) } else { base.setBlend(nil, fraction: 0) }
        CATransaction.commit()
    }

    /// Clicks and keys to a neighbour run the colour fade from the start of the Space switch.
    /// Reduce Motion keeps the ordinary theme fade without the slide.
    func crossfade(to theme: ResolvedTheme, startingAt start: CFTimeInterval) {
        Perf.time("bg.blend") { base.setBlend(nil, fraction: 0) }
        Perf.time("bg.setTheme") {
            base.setTheme(theme, colorLayer: nil, animated: true, spaceSwitchStart: AircMotion.prefersReducedMotion ? nil : start)
        }
    }

    override func layout() {
        super.layout()
        material.frame = bounds
        base.frame = bounds
    }
}

/// The engine's page container (both engines). The page is never a window-drag area: not for a press on the window
/// background, and not where the card reaches into the titlebar band at the window's top (the card starts 10 pt down;
/// the band is ~28 pt), where the window server drags the window unless a view claims the area. Chromium's page view
/// answers `mouseDownCanMoveWindow` with YES and, drawing out of process, looks transparent to AppKit; Chrome claims
/// its pages the same way, in BridgedContentView.
final class PageHostView: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    /// AppKit's (private) question: which part of this view the window server mustn't drag the window from when it
    /// lies in the titlebar.
    @objc func _opaqueRectForWindowMoveWhenInTitlebar() -> NSRect { bounds }
}

/// A hosting view that, hidden, takes no clicks. NSHostingView's own hitTest answers for its bounds even while it is
/// hidden, so the empty-Space view (built ahead at idle and kept hidden above the page) took every click meant for the
/// page under it, on both engines (owner P0, 2026-11-05).
final class HiddenSafeHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden ? nil : super.hitTest(point) }
}

/// AppKit postpones drawing a hidden SwiftUI host until it is revealed. As with the
/// sidebar's spare, let it draw at its final size and move only the layers out of the clip.
private final class EmptySpaceContainer: NSView {
    var parked = false {
        didSet {
            guard parked != oldValue else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.sublayerTransform = parked ? CATransform3DMakeTranslation(10000, 0, 0) : CATransform3DIdentity
            CATransaction.commit()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, !parked else { return nil }
        return super.hitTest(point)
    }

    override func accessibilityChildren() -> [Any]? {
        isHidden || parked ? [] : super.accessibilityChildren()
    }
}

/// The page sits in a rounded card inset 10 pt (WIN-1). The engine's host view goes inside.
final class PageCardView: NSView {
    /// What an empty Space shows (design.md §7 "Empty Space").
    struct EmptySpace: Equatable {
        var emoji: String?
        var name: String
        /// Set only while several profiles are in use.
        var profile: AircProfileIdentity?
    }

    /// The shadow behind the clipped page and the hairline above it (design.md §7 "Page card edge", visual review #15).
    private let edge = AircPageCardView(theme: DesignTheme.default.resolved(systemIsDark: false))
    private let content = NSView()
    private var emptyView: HiddenSafeHostingView<AnyView>?
    private var emptyContainer: EmptySpaceContainer?
    private(set) var hostView: NSView?
    /// W07: the top of the page drags the window (Browser/PageDrag.swift).
    private(set) var dragStrip: PageTopDragStrip!
    var palette: Palette? { didSet { if palette != oldValue { applyPalette() } } }
    /// The page's corner (Arc's 6 pt in the browser window; Little Arc's is concentric with its window corner).
    var cornerRadius: CGFloat {
        get { edge.cornerRadius }
        set { if newValue != edge.cornerRadius { edge.cornerRadius = newValue } }
    }
    /// The SwiftUI view only re-renders while it shows (a Space switch sets this for every Space; rendering the hidden
    /// view cost ~3 ms of each switch, §2.12); a stale one catches up when it's shown.
    var emptySpace = EmptySpace(emoji: nil, name: "") {
        didSet { if emptySpace != oldValue { emptyViewStale = true; if showsEmptyState { updateEmptyView() } } }
    }
    private var emptyViewStale = true
    /// The ⌘ T hint as a button.
    var onNewTab: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        edge.frame = bounds
        edge.autoresizingMask = [.width, .height]
        addSubview(edge)
        edge.contentView = content
        dragStrip = PageTopDragStrip.install(in: content)
    }

    required init?(coder: NSCoder) { fatalError() }

    func embed(_ host: NSView) {
        hostView = host
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host, positioned: .below, relativeTo: nil)
        dragStrip.page = host
    }

    /// agentmainview: a view over the page, inside the card's rounded clip (the Airc Agent's glow, bar and shield).
    func addPageOverlay(_ v: NSView) {
        v.frame = content.bounds
        v.autoresizingMask = [.width, .height]
        content.addSubview(v, positioned: .above, relativeTo: nil)
        (v as? AgentMainChromeView)?.cornerRadius = cornerRadius
    }

    var showsEmptyState = false {
        didSet {
            guard showsEmptyState != oldValue else { return }
            if showsEmptyState, emptyViewStale || emptyView == nil { updateEmptyView() }
            emptyContainer?.isHidden = !showsEmptyState
            emptyContainer?.parked = false
        }
    }

    /// The New Space card knows the Space it will make: its empty view is rendered now, hidden, so Create only has to
    /// show it (SwiftUI's render was ~4 ms of the New Space frame, §2.12). Not while the card shows the current Space's.
    func prepareEmptySpace(_ e: EmptySpace) {
        guard !showsEmptyState else { return }
        if e != emptySpace || emptyViewStale || emptyView == nil {
            emptySpace = e
            updateEmptyView()
        }
        emptyContainer?.parked = true
        emptyContainer?.isHidden = false
    }

    func cancelEmptySpacePreparation() {
        guard emptyContainer?.parked == true else { return }
        emptyContainer?.isHidden = true
        emptyContainer?.parked = false
    }

    /// Builds the empty-Space view ahead, hidden, so the first empty Space doesn't pay for a SwiftUI host.
    func prewarmEmptyView() {
        guard emptyView == nil else { return }
        updateEmptyView()
    }

    private func updateEmptyView() {
        guard let palette else { return }
        emptyViewStale = false
        let e = emptySpace
        let root = AnyView(AircEmptySpaceView(emoji: e.emoji, name: e.name, profile: e.profile,
                                              onNewTab: { [weak self] in self?.onNewTab?() })
            .aircTheme(palette.resolved))
        if let emptyView {
            emptyView.rootView = root
        } else {
            let container = EmptySpaceContainer(frame: content.bounds)
            container.wantsLayer = true
            container.autoresizingMask = [.width, .height]
            container.isHidden = !showsEmptyState
            content.addSubview(container)
            let v = HiddenSafeHostingView(rootView: root)
            v.frame = container.bounds
            v.autoresizingMask = [.width, .height]
            container.addSubview(v)
            emptyContainer = container
            emptyView = v
        }
    }

    private func applyPalette() {
        guard let p = palette else { return }
        edge.theme = p.resolved
        emptyViewStale = true
        if emptyView != nil, showsEmptyState { updateEmptyView() }
    }
}

/// "Copied Current URL", "Space deleted! Use ⌘Z to undo." (Arc ref §6.1 toast motion).
final class ToastView: NSView {
    private let label = NSTextField(labelWithString: "")
    /// C06: Arc's sublabel after the title ("Copied Link" · "With Quote"), in the secondary text colour.
    private let detailLabel = NSTextField(labelWithString: "")
    /// C06: Arc's glyph before the title (quote.bubble.fill on a quote link).
    private let glyph = NSImageView()
    private var hideWork: DispatchWorkItem?
    /// L04: an action on the toast ("Undo" after the Library moved a file to the Trash).
    private(set) var actionButton: NSButton?
    private var actionRun: (() -> Void)?
    /// What it says while it shows, else nil (the real-event checks read it).
    var shownText: String? { isHidden ? nil : label.stringValue }
    /// Its sublabel while it shows ("" without one), else nil.
    var shownDetail: String? { isHidden ? nil : detailLabel.isHidden ? "" : detailLabel.stringValue }
    /// Its glyph's symbol name while it shows, else nil.
    private(set) var shownSymbol: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = AircRadius.toast
        layer?.cornerCurve = .continuous
        layer?.apply(.toast)
        label.font = AircFont.body.weight(.medium).appFont
        label.alignment = .center
        detailLabel.font = AircFont.body.appFont
        addSubview(label)
        addSubview(detailLabel)
        addSubview(glyph)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks reach only the action button; everything else goes through to what's under the toast.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let b = actionButton, let sv = superview else { return nil }
        return b.frame.contains(convert(point, from: sv)) ? b : nil
    }

    func show(_ text: String, palette: Palette, in container: NSRect, duration: Double = AircMetrics.Toast.defaultDuration,
              action: (title: String, run: () -> Void)? = nil, detail: String? = nil, symbol: String? = nil) {
        // No card laid out yet (a window that just opened): centred on an empty rect it would land on the window's
        // top-left corner, over the traffic lights. Not shown then.
        guard container.width >= 120, container.height >= 60 else {
            if let w = window { NSLog("Airc: toast “%@” not shown: no card in window %d yet", text, w.windowNumber) }
            return
        }
        label.stringValue = text
        label.textColor = palette.panelText
        detailLabel.stringValue = detail ?? ""
        detailLabel.textColor = palette.panelText.withAlphaComponent(0.6)
        detailLabel.isHidden = (detail ?? "").isEmpty
        detailLabel.sizeToFit()
        shownSymbol = symbol
        glyph.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        glyph.contentTintColor = palette.panelText
        glyph.isHidden = glyph.image == nil
        layer?.backgroundColor = palette.panelBackground.cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = palette.panelBorder.cgColor
        label.sizeToFit()
        actionButton?.removeFromSuperview()
        actionButton = nil
        actionRun = action?.run
        var buttonWidth: CGFloat = 0
        if let action {
            // Clickable: on top of everything else in its window's root (the command bar's view included).
            if let sv = superview, sv.subviews.last !== self { sv.addSubview(self, positioned: .above, relativeTo: nil) }
            // agentux3: one click from another app ("Show" on a "needs you" toast in a background window).
            let b = ToastActionButton(title: action.title, target: self, action: #selector(runAction))
            b.isBordered = false
            b.font = AircFont.body.weight(.semibold).appFont
            b.contentTintColor = .controlAccentColor
            b.sizeToFit()
            b.setAccessibilityLabel(action.title)
            addSubview(b)
            actionButton = b
            buttonWidth = b.frame.width + AircSpacing.m
        }
        let h = AircMetrics.Toast.height
        let glyphSide: CGFloat = 16, glyphGap: CGFloat = 6, detailGap: CGFloat = 5
        let glyphWidth = glyph.isHidden ? 0 : glyphSide + glyphGap
        let detailWidth = detailLabel.isHidden ? 0 : detailGap + detailLabel.frame.width
        let w = glyphWidth + label.frame.width + detailWidth + buttonWidth + 2 * AircSpacing.l
        frame = NSRect(x: container.midX - w / 2, y: container.minY + AircMetrics.Toast.topInset, width: w, height: h)
        glyph.frame = NSRect(x: AircSpacing.l, y: (h - glyphSide) / 2, width: glyphSide, height: glyphSide)
        label.frame = NSRect(x: AircSpacing.l + glyphWidth, y: (h - label.frame.height) / 2, width: label.frame.width, height: label.frame.height)
        detailLabel.frame.origin = NSPoint(x: label.frame.maxX + detailGap, y: label.frame.minY)
        if let b = actionButton {
            b.frame.origin = NSPoint(x: label.frame.maxX + detailWidth + AircSpacing.m, y: (h - b.frame.height) / 2)
        }
        setAccessibilityLabel(detailLabel.isHidden ? text : "\(text), \(detailLabel.stringValue)")
        isHidden = false
        guard let layer else { return }
        // In: from 0.7 scale on Arc's pop spring, fading in.
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        layer.add(AircSpring.pop.caAnimation(keyPath: "transform.scale", from: 0.7, to: 1), forKey: "in")
        layer.fade(from: 0, to: 1, duration: AircCurve.previewIn.duration)
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.layer?.fade(from: 1, to: 0, duration: AircCurve.toastOut.duration)
            DispatchQueue.main.asyncAfter(deadline: .now() + AircCurve.toastOut.duration) { self.isHidden = true }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    /// Hides at once (its action ran).
    func dismiss() {
        hideWork?.cancel()
        hideWork = nil
        isHidden = true
    }

    @objc private func runAction() {
        let run = actionRun
        dismiss()
        run?()
    }
}

/// The toast's button acts on the click that activates the window, too.
private final class ToastActionButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// A view whose empty areas drag the window (Arc: empty sidebar space and margins move it).
class PassthroughView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView
}
