// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import Combine

/// The URL field (SB-2): host only, 36 pt, radius 12. Click opens the Command Bar over it.
final class URLFieldView: NSView {
    weak var controller: WindowController?
    /// The host, or "Search or enter URL…" with no page; fades instead of "…" (visual review #17).
    private(set) var displayedHost = ""
    private let label = AircAddressFieldLabel(theme: DesignTheme.default.resolved(systemIsDark: false))
    private let copyButton = GlyphButton(symbol: "link", size: 12)
    private let siteButton = GlyphButton(symbol: "slider.horizontal.3", size: 12)
    /// ⌘E's list (engine/PASS7.md: the puzzle menu). extaccess: always shown once this Space's profile has an
    /// extension, so they're easy to find; with none, on hover (its list then leads to the Web Store).
    private let puzzleButton = GlyphButton(symbol: "puzzlepiece.extension", size: 12)
    /// Pinned extension actions with their badges: always shown, like the puzzle (pinning one is asking to see it).
    private var extensionButtons: [ExtensionButton] = []
    /// This Space's profile has at least one extension (set by refreshExtensionButtons; nothing polls).
    var hasExtensions = false { didSet { if hasExtensions != oldValue { needsLayout = true } } }
    /// Camera, microphone, screen, location, blocked pop-up and site-settings icons (SiteControls/SiteIndicators.swift).
    let siteIndicators = SiteIndicatorsView()
    private let progress = CALayer()
    private var palette: Palette?
    /// Share Quote's chip (Browser/SelectionShare.swift) while page text is selected, at the pill's right end: the host
    /// fades before it and the hover buttons step aside. Inside the pill, so nothing below it moves.
    weak var quoteChip: QuotePillView?
    var chipShown = false { didSet { if chipShown != oldValue { needsLayout = true } } }
    var sidebarHovered = false {
        didSet {
            guard sidebarHovered != oldValue else { return }
            // Requeried each time the buttons are about to show; nothing polls.
            if sidebarHovered { controller?.refreshExtensionButtons() }
            needsLayout = true
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = AircRadius.row
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        addSubview(label)
        addSubview(copyButton)
        addSubview(siteButton)
        addSubview(puzzleButton)
        addSubview(siteIndicators)
        puzzleButton.toolTip = "Extensions ⌘E"
        puzzleButton.action = { [weak self] in self?.controller?.showExtensions() }
        // Right-click (and ⌃-click) only: a `menuProvider` would take the left click too.
        puzzleButton.contextMenuProvider = { [weak self] in self?.controller?.extensionsPuzzleMenu() }
        layer?.addSublayer(progress)
        copyButton.toolTip = "Copy URL"
        siteButton.toolTip = "Site Controls"
        copyButton.action = { [weak self] in self?.controller?.copyURL() }
        siteButton.action = { [weak self] in self?.controller?.toggleSiteControls() }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(host: String, loading: Double?, palette: Palette) {
        self.palette = palette
        layer?.backgroundColor = palette.urlFieldFill.cgColor
        label.theme = palette.resolved
        displayedHost = host
        toolTip = DeveloperMode.shared.applies(host) ? host : nil
        label.host = host.isEmpty ? nil : host
        copyButton.tint = palette.glyph
        siteButton.tint = palette.glyph
        puzzleButton.tint = palette.glyph
        puzzleButton.hoverFill = palette.hover
        extensionButtons.forEach { $0.hoverFill = palette.hover }
        copyButton.hoverFill = palette.hover
        siteButton.hoverFill = palette.hover
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progress.backgroundColor = palette.textSecondary.withAlphaComponent(0.35).cgColor
        if let loading, loading < 1 {
            progress.isHidden = false
            progress.frame = NSRect(x: 0, y: bounds.height - 2, width: bounds.width * max(0.08, loading), height: 2)
        } else {
            progress.isHidden = true
        }
        CATransaction.commit()
        siteIndicators.refresh(palette: palette)
        // extaccess: the pins show without hover, so their badges follow the page (once per change, not per tick).
        controller?.scheduleExtensionsRefresh()
        // Loading a page can replace the placeholder while hover remains unchanged.
        // Button visibility and label width depend on that placeholder state.
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let b = AircMetrics.Sidebar.urlFieldButton
        let chip = chipShown ? quoteChip : nil
        let showButtons = sidebarHovered && !label.showsPlaceholder && chip == nil
        var end = bounds.width - 3
        if let chip {
            // At least 72 pt of the host stays readable; narrower, the chip is its glyph alone (VoiceOver and the
            // tooltip still say Share Quote).
            let full = chip.preferredWidth
            chip.compact = bounds.width - 2 * QuotePillView.inset - full < 72
            let w = chip.compact ? QuotePillView.height : full
            chip.frame = NSRect(x: bounds.width - QuotePillView.inset - w, y: QuotePillView.inset, width: w, height: QuotePillView.height)
            end = chip.frame.minX - 2
        }
        copyButton.isHidden = !showButtons
        siteButton.isHidden = !showButtons
        let y = (bounds.height - b) / 2
        // extaccess: once the profile has an extension, the puzzle and the pins hold the field's end and never move:
        // the pointer coming to click one hovers the sidebar, so hover's buttons (copy, Site Controls) appear to their
        // left instead of pushing them aside. Pins keep at least 72 pt of the host readable without hover (the rest
        // are in ⌘E's list); while hovered, the host gives way to copy and Site Controls.
        if hasExtensions, chip == nil {
            var minX = end
            puzzleButton.isHidden = false
            puzzleButton.frame = NSRect(x: minX - b, y: y, width: b, height: b)
            minX -= b
            for e in extensionButtons.reversed() {
                e.isHidden = minX - b < 72
                guard !e.isHidden else { continue }
                e.frame = NSRect(x: minX - b, y: y, width: b, height: b)
                minX -= b
            }
            siteButton.frame = NSRect(x: minX - b, y: y, width: b, height: b)
            copyButton.frame = siteButton.frame.offsetBy(dx: -b, dy: 0)
            let indicatorsMinX = siteIndicators.place(endingAt: showButtons ? copyButton.frame.minX : minX, hovered: showButtons)
            label.frame = AircAddressFieldLabel.frame(inField: bounds, trailingControlMinX: indicatorsMinX)
            return
        }
        siteButton.frame = NSRect(x: bounds.width - 3 - b, y: y, width: b, height: b)
        copyButton.frame = siteButton.frame.offsetBy(dx: -b, dy: 0)
        // Site Controls' icons: left of the buttons, or at the field's end while they're hidden.
        let indicatorsMinX = siteIndicators.place(endingAt: showButtons ? copyButton.frame.minX : end, hovered: showButtons)
        // No extensions yet: the puzzle on hover, left of copy (its list is the way to the Web Store). Pins can't
        // exist without an extension, but a stale set (an extension just removed) hides here too.
        var minX = indicatorsMinX
        puzzleButton.isHidden = !showButtons
        if !puzzleButton.isHidden {
            puzzleButton.frame = NSRect(x: minX - b, y: y, width: b, height: b)
            minX = puzzleButton.frame.minX
        }
        extensionButtons.forEach { $0.isHidden = true }
        label.frame = AircAddressFieldLabel.frame(inField: bounds, trailingControlMinX: showButtons ? minX
                                                  : !siteIndicators.isEmpty ? indicatorsMinX : chip != nil ? end : nil)
    }

    override func mouseDown(with event: NSEvent) {
        if openContextMenuForControlClick(event) { return }
        controller?.openCommandBar(mode: .editURL)
    }

    /// The pinned actions to draw (already filtered to enabled ones).
    func setExtensions(_ actions: [ExtensionAction]) {
        if extensionButtons.map(\.id) != actions.map(\.id) {
            extensionButtons.forEach { $0.removeFromSuperview() }
            extensionButtons = actions.map { a in
                let v = ExtensionButton(id: a.id)
                v.action = { [weak self] button in
                    self?.controller?.runExtension(button.id, anchor: button, rect: button.bounds)
                }
                addSubview(v)
                return v
            }
        }
        if let palette { zip(extensionButtons, actions).forEach { $0.configure($1, palette: palette) } }
        // Greyed out where the extension can't run (Chrome does the same), still there to click.
        zip(extensionButtons, actions).forEach { $0.alphaValue = $1.isActive ? 1 : 0.4 }
        needsLayout = true
    }

    /// Where an action's popup anchors: its pinned button, else the puzzle, else the field's trailing end.
    func extensionAnchor(for id: String) -> NSRect {
        if let b = extensionButtons.first(where: { $0.id == id && !$0.isHidden }) { return b.frame }
        if !puzzleButton.isHidden, puzzleButton.frame.width > 0 { return puzzleButton.frame }
        return NSRect(x: bounds.width - 40, y: 0, width: 36, height: bounds.height)
    }

    /// The puzzle while it shows (⌘E's list anchors under it), for the list and the checks.
    var visiblePuzzle: NSView? { puzzleButton.isHidden || puzzleButton.frame.width == 0 ? nil : puzzleButton }
    /// The pinned buttons that show now, left to right (checks).
    var visibleExtensionIDs: [String] {
        extensionButtons.filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }.map(\.id)
    }
}

/// One Favorites tile (SB-11/12/13): 47 pt tall, radius 10, unread dot.
final class FavoriteTileView: SidebarRowView {
    private(set) var item: Item?
    private let favicon = FaviconView()
    private let dot = CALayer()
    private let tile = CALayer()
    /// SV-2: a Favorite split's face (FavoriteSplitTile.swift), over the tile it cuts along its axis.
    private(set) var splitFace: FavoriteSplitFace?
    /// Live Calendar's countdown on a Calendar Favorite (Calendar/CalendarViews.swift).
    private(set) var calendarFace: CalendarTileFace?
    /// The favicon's alpha as drawn (SB-15: half strength while the page is unloaded).
    var iconAlpha: CGFloat { favicon.alphaValue }
    /// DEV-1: the Favorite's page is in Developer Mode (the outline while selected).
    private(set) var developerSite = false
    /// A custom icon (the item's emoji, Change Icon…) drawn instead of the favicon.
    private var emoji: NSTextField?
    /// S03: the sound badge while its page plays (or is muted), made when first needed (AudioBadge.swift).
    private(set) var audioBadge: AudioBadge?
    /// S03: the unread dot is showing (the checks read it).
    var showsUnreadDot: Bool { !dot.isHidden }
    /// S03b: X's count or Slack's mention in the dot's corner, made when first needed (UnreadBadgeFace.swift).
    private(set) var unreadFace: UnreadBadgeFace?
    /// S03b: the unread badge drawn now: the dot, X's count, Slack's mention, or none.
    var shownUnreadBadge: URLRules.FavoriteBadge {
        if !dot.isHidden { return .dot }
        if let f = unreadFace, !f.layer.isHidden { return f.badge }
        return .none
    }
    /// S03b: the live tab this tile shows, so a call starting or a tab share elsewhere redraws its badge.
    private var liveTabID: String?
    private var callObservation: AnyCancellable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        showsPlate = false
        tile.cornerRadius = AircMetrics.Favorites.radius
        tile.cornerCurve = .continuous
        layer?.insertSublayer(tile, at: 0)
        dot.backgroundColor = AircColor.unreadDot.nsColor.cgColor
        dot.cornerRadius = AircMetrics.Favorites.unreadDot / 2
        layer?.addSublayer(dot)
        addSubview(favicon)
        // S03b: calls start, end and share tabs without the tile's page changing: redraw from the settled state.
        callObservation = CallTools.shared.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, let id = self.liveTabID else { return }
                self.page?.refreshTab(id)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ item: Item, tab: LiveTab?, palette: Palette, selected: Bool) {
        self.item = item
        self.palette = palette
        favicon.isHidden = item.kind == .split
        calendarFace = CalendarTileFace.isCalendar(item) ? calendarFace ?? CalendarTileFace(tile: self) : nil
        if item.kind == .split {
            emoji?.isHidden = true
            if splitFace == nil { splitFace = FavoriteSplitFace(tile: tile, in: self) }
            splitFace?.configure(item, controller: controller, palette: palette)
            dot.isHidden = true
            liveTabID = nil
            unreadFace?.set(.none, palette: palette, in: self)
            audioBadge?.set(.none, palette: palette, in: self)
            developerSite = false
            toolTip = splitFace?.title
            isSelected = selected
            updateStyle()
            return
        }
        splitFace?.remove()
        splitFace = nil
        let engineTab = tab.flatMap { controller?.engineTab(for: $0.id) }
        let saved = item.savedURL ?? ""
        var iconURL = tab?.faviconURL ?? item.faviconURL
        if URLRules.isCalendar(saved) {
            iconURL = URLRules.calendarIconURL(day: Calendar.current.component(.day, from: Date()))
        }
        favicon.set(image: URLRules.isCalendar(saved) ? nil : engineTab?.favicon, url: iconURL, fallbackPage: saved,
                    palette: palette)
        // SB-15: a Favorite whose page is freed (or not loaded yet) draws as an unloaded row does (design §Sidebar row).
        favicon.alphaValue = controller?.isPageUnloaded(tab?.id) != false ? 0.5 : 1
        showCustomIcon(item.icon, alpha: favicon.alphaValue)
        let title = engineTab?.title ?? tab?.title ?? item.pageTitle ?? ""
        // The Favorite's own Show Unread Badge switch (its menu, P01a's SidebarItemPreferences) covers every face.
        // S03b: X's count and Slack's mention have their own face in the dot's corner (URLRules.favoriteBadge).
        let unread = controller?.showsUnreadBadge(item) != false ? URLRules.favoriteBadge(title: title, url: saved) : .none
        dot.isHidden = unread != .dot
        if unread != .none && unread != .dot || unreadFace != nil {
            let f = unreadFace ?? {
                let f = UnreadBadgeFace()
                layer?.addSublayer(f.layer)
                unreadFace = f
                return f
            }()
            f.set(unread, palette: palette, in: self)
        }
        liveTabID = tab?.id
        // S03: Arc's sound badge on a Favorite whose page plays; still and crossed out while muted (as its row's speaker).
        // S03b: a call (the page is one, or it's shared into one) takes that corner first.
        let call = CallTools.shared.badge(tabID: tab?.id, page: engineTab)
        let sound: AudioBadge.State = call == .sharedToCall ? .sharedToCall : call == .inCall ? .inCall
            : tab?.isMuted == true ? .muted : engineTab?.isAudible == true ? .playing : .none
        if sound != .none || audioBadge != nil {
            let b = audioBadge ?? {
                let b = AudioBadge()
                layer?.addSublayer(b.layer)
                audioBadge = b
                needsLayout = true
                return b
            }()
            b.set(sound, palette: palette, in: self)
        }
        // DEV-1: Arc gives Favorites in Developer Mode its outline too.
        developerSite = DeveloperMode.shared.applies(engineTab?.url?.absoluteString ?? tab?.url ?? saved)
        toolTip = item.displayTitle
        isSelected = selected
        calendarFace?.configure(palette: palette)
        updateStyle()
    }

    /// The emoji in place of the favicon, or the favicon again.
    private func showCustomIcon(_ icon: String?, alpha: CGFloat) {
        guard let icon, !icon.isEmpty else {
            emoji?.isHidden = true
            favicon.isHidden = false
            return
        }
        let field = emoji ?? {
            let f = NSTextField(labelWithString: "")
            f.font = NSFont.systemFont(ofSize: 18)
            f.alignment = .center
            addSubview(f)
            emoji = f
            return f
        }()
        if field.stringValue != icon { field.stringValue = icon }
        field.isHidden = false
        field.alphaValue = alpha
        favicon.isHidden = true
        needsLayout = true
    }

    override var spokenTitle: String? { splitFace?.title ?? item?.displayTitle }
    override var focusRingRect: NSRect { bounds }
    override var focusRingRadius: CGFloat { AircMetrics.Favorites.radius }

    override func updateStyle() {
        guard let palette else { return }
        let hovered = isHovered || isKeyboardFocused
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isSelected {
            tile.backgroundColor = (hovered ? palette.selectedHover : palette.selected).cgColor
            tile.apply(palette.selectedShadow ?? .none)
        } else {
            tile.backgroundColor = (hovered ? palette.tileHover : palette.tileFill).cgColor
            tile.shadowOpacity = 0
        }
        splitFace?.applyStyle(of: tile)
        DeveloperMode.outline(tile, on: isSelected && developerSite, palette: palette)
        CATransaction.commit()
    }

    override func layout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.frame = bounds
        // Visual review #18: 6 pt, centred 11 pt from the right and 10 pt from the bottom.
        let d = AircMetrics.Favorites.unreadDot, o = AircMetrics.Favorites.unreadDotOffset
        dot.frame = NSRect(x: bounds.width - o.x - d / 2, y: bounds.height - o.y - d / 2, width: d, height: d)
        unreadFace?.layout(in: bounds, flipped: isFlipped, dotCenterFromBottom: o.y)
        audioBadge?.layout(in: bounds, flipped: isFlipped)
        CATransaction.commit()
        let s = AircMetrics.Favorites.favicon
        favicon.frame = NSRect(x: (bounds.width - s) / 2, y: (bounds.height - s) / 2, width: s, height: s)
        emoji?.frame = NSRect(x: (bounds.width - 28) / 2, y: (bounds.height - 22) / 2, width: 28, height: 22)
        calendarFace?.layout(in: bounds, favicon: favicon)
        splitFace?.layout(in: bounds)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        // pageread: a Google or Outlook calendar's card is its page's (TabPreview), not Live Calendar's.
        if !ServicePreviewCenter.shared.showsPageCard(forFavoriteURL: item?.savedURL) { calendarFace?.hover(true) }
        controller?.tabPreview.hoverBegan(self, event: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        calendarFace?.hover(false)
        controller?.tabPreview.hoverEnded(self, event: event)
    }

    override func mouseDown(with event: NSEvent) {
        if openContextMenuForControlClick(event) { return }
        guard let item else { return }
        if calendarFace != nil { CalendarCard.shared.hide() }
        let a = CABasicAnimation(keyPath: "transform.scale")
        a.fromValue = 1
        a.toValue = 0.97
        a.duration = AircCurve.press.duration
        a.autoreverses = true
        tile.add(a, forKey: "press")
        let entry = SidebarEntry.favorite(item, controller?.store.liveTab(forItem: item.id))
        // Arc: ⌥-click opens it in a split with the page on screen (an ⌥-drag still copies it).
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .option, let c = controller, c.optionClickSplits(entry) {
            if page?.beginPossibleDrag(entry: entry, row: self, event: event) == false { c.optionClickSplit(entry) }
            return
        }
        controller?.activate(entry: entry)
        page?.beginPossibleDrag(entry: entry, row: self, event: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item else { return nil }
        return controller?.menu(for: .favorite(item, controller?.store.liveTab(forItem: item.id)))
    }

    override var dragTitle: String { splitFace?.title ?? item?.displayTitle ?? "" }
    override var dragFavicon: CGImage? { splitFace?.firstIcon ?? favicon.cgImage }
}

/// SP-15 (Arc's ProfileIndicatorView; design mockup profiles.html §7): which profile this Space uses, shown while
/// two or more profiles have Spaces. At rest the avatar and name in caption ink; with the pointer on the header a
/// pill of the avatar and a chevron that opens Set Profile ›. A long Space name condenses it to the avatar first.
final class ProfileIndicatorView: NSView {
    private let avatar = CALayer()
    private let name = AircFadingLabel(frame: .zero)
    private let chevron = CALayer()
    private let pill = CALayer()
    private(set) var avatarImage: NSImage?
    var onClick: (() -> Void)?
    /// Avatar (and chevron) only.
    var condensed = false { didSet { if condensed != oldValue { needsLayout = true } } }
    var hovered = false { didSet { if hovered != oldValue { update() } } }
    private var palette: Palette?
    private var profile: Profile?
    private var photoObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // SB-22: the account's picture replaces its initial once it has arrived.
        photoObserver = NotificationCenter.default.addObserver(forName: GoogleAccountPhoto.didLoad, object: nil, queue: .main) { [weak self] n in
            guard let self, let profile = self.profile, let palette = self.palette,
                  profile.googleAccountPhoto == n.object as? String else { return }
            self.configure(profile: profile, palette: palette)
        }
        name.fadeWidth = 12
        wantsLayer = true
        pill.cornerRadius = 11
        pill.actions = LayerImage.noActions
        layer?.addSublayer(pill)
        name.font = AircFont.caption.appFont
        name.lineBreakMode = .byClipping
        for l in [avatar, chevron] {
            l.contentsGravity = .center
            l.actions = LayerImage.noActions
            layer?.addSublayer(l)
        }
        addSubview(name)
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { if let o = photoObserver { NotificationCenter.default.removeObserver(o) } }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(profile: Profile, palette: Palette) {
        self.palette = palette
        self.profile = profile
        let img = GoogleAccountPhoto.avatar(profile, size: 16)
        if img !== avatarImage {
            avatarImage = img
            LayerImage.set(img, on: avatar, in: self)
        }
        if name.stringValue != profile.name { name.stringValue = profile.name }
        let account = profile.googleAccount.map { email in
            profile.googleAccountLabel.map { $0 == email ? email : "\($0), \(email)" } ?? email
        }
        let tip = "This Space uses the “\(profile.name)” Profile" + (account.map { " (\($0))" } ?? "")
        if toolTip != tip { toolTip = tip }
        update()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard LayerImage.scaleChanged(avatar, in: self) || LayerImage.scaleChanged(chevron, in: self) else { return }
        if let avatarImage { LayerImage.set(avatarImage, on: avatar, in: self) }
        update()
    }

    private func update() {
        guard let palette else { return }
        if name.textColor != palette.textMuted { name.textColor = palette.textMuted }
        LayerImage.set(LayerImage.symbol("chevron.down", size: 8, weight: .bold, color: palette.textSecondary), on: chevron, in: self)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pill.backgroundColor = hovered ? palette.tileFill.cgColor : nil
        CATransaction.commit()
        needsLayout = true
    }

    /// The width it wants: avatar + name at rest, avatar + chevron in the hover pill (or when condensed).
    var fullWidth: CGFloat { 16 + 5 + ceil(name.attributedStringValue.size().width) + 2 }
    var compactWidth: CGFloat { hovered ? 16 + 4 + 8 + 12 : 16 }
    var preferredWidth: CGFloat { hovered || condensed ? compactWidth : fullWidth }

    override func layout() {
        super.layout()
        let h = bounds.height
        let showsName = !(hovered || condensed)
        name.isHidden = !showsName
        let x0: CGFloat = hovered ? 4 : 0
        if showsName {
            name.sizeToFit()
            name.frame = NSRect(x: 21, y: (h - name.frame.height) / 2, width: max(0, bounds.width - 21), height: name.frame.height)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chevron.isHidden = !hovered
        avatar.frame = NSRect(x: x0, y: (h - 16) / 2, width: 16, height: 16)
        chevron.frame = NSRect(x: 24, y: (h - 10) / 2, width: 10, height: 10)
        pill.frame = NSRect(x: 0, y: (h - 22) / 2, width: bounds.width, height: 22)
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if openContextMenuForControlClick(event) { return }
        onClick?()
    }
}

/// The Space name row (SB-20, SB-22): icon + name and, with several profiles in use, the profile indicator (SP-15);
/// hover shows •••, a chevron and the indicator's pill.
final class SpaceHeaderView: SidebarRowView {
    var spaceID = ""
    private let icon = NSTextField(labelWithString: "")
    private let chevron = CALayer()
    private let name = AircFadingLabel(frame: .zero)
    /// Made once two or more profiles have Spaces (most people have one).
    private var indicator: ProfileIndicatorView?
    private let more = GlyphButton(symbol: "ellipsis", size: 13)
    private var chevronKey = ""
    private var hasIcon = true
    private var collapsed = false
    /// P02: a named Space (or a folded one) folds from this row; an unnamed one has no chevron (R §2.4).
    private var folds = true
    /// The fold the chevron last turned to (nil: not drawn yet, so the first one doesn't animate).
    private var chevronCollapsed: Bool?
    private var showsProfile = false
    private var profileID = ""
    /// P02: the pinned section is folded and the tab on screen is in it (SpaceHeaderPolicy): the name in full ink, bold.
    var isEmphasized = false { didSet { if isEmphasized != oldValue, let palette { applyNameStyle(palette) } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.font = NSFont.systemFont(ofSize: AircMetrics.Footer.spaceEmoji)
        icon.alignment = .center
        name.font = AircFont.spaceName.appFont
        name.lineBreakMode = .byClipping
        chevron.contentsGravity = .center
        chevron.actions = LayerImage.noActions
        layer?.addSublayer(chevron)
        for v in [icon, name, more] as [NSView] { addSubview(v) }
        more.toolTip = "Space options"
        more.menuProvider = { [weak self] in
            guard let self else { return nil }
            return self.controller?.spaceMenu(spaceID: self.spaceID)
        }
    }

    private func makeIndicator() -> ProfileIndicatorView {
        if let indicator { return indicator }
        let v = ProfileIndicatorView()
        v.onClick = { [weak self] in self?.showSetProfileMenu() }
        addSubview(v)
        indicator = v
        return v
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `showsProfile`: two or more profiles have Spaces (Arc: hasMultipleProfilesInUse).
    func configure(space: Space, profile: Profile, showsProfile: Bool, palette: Palette) {
        spaceID = space.id
        profileID = profile.id
        self.palette = palette
        self.showsProfile = showsProfile
        collapsed = space.pinnedCollapsed
        folds = collapsed || SpaceHeaderPolicy.canFold(name: space.name)
        switch space.icon {
        case .emoji(let e)?:
            if icon.stringValue != e { icon.stringValue = e }
            hasIcon = true
        case .symbol(let s)?:
            icon.stringValue = ""
            hasIcon = true
            let attachment = NSTextAttachment()
            attachment.image = Symbols.image(s, size: 14)
            icon.attributedStringValue = NSAttributedString(attachment: attachment)
        case nil:
            hasIcon = false
        }
        let title = TextLimits.clip(space.name)
        if name.stringValue != title { name.stringValue = title }
        applyNameStyle(palette)
        if showsProfile { makeIndicator() }
        indicator?.configure(profile: profile, palette: palette)
        more.tint = palette.glyph
        more.hoverFill = palette.hover
        updateStyle()
        needsLayout = true
    }

    private func applyNameStyle(_ palette: Palette) {
        let color = isEmphasized ? palette.textPrimary : palette.spaceName
        if name.textColor != color { name.textColor = color }
        let font = isEmphasized ? AircFont.spaceName.weight(.bold).appFont : AircFont.spaceName.appFont
        if name.font != font { name.font = font }
    }

    override var spokenTitle: String? { name.stringValue }

    override func updateStyle() {
        super.updateStyle()
        // The keyboard on the header shows its chevron, as the pointer does: whether the pinned section is open. An
        // unnamed Space doesn't fold, so it keeps its icon (P02).
        let shows = (isHovered || isKeyboardFocused) && folds
        more.isHidden = !isHovered
        indicator?.isHidden = !showsProfile
        indicator?.hovered = isHovered
        icon.isHidden = shows || !hasIcon
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chevron.isHidden = !shows
        CATransaction.commit()
        guard let palette else { return }
        let key = palette.textSecondary.description
        if key != chevronKey {
            chevronKey = key
            LayerImage.set(LayerImage.symbol("chevron.down", size: 11, weight: .semibold, color: palette.textSecondary), on: chevron, in: self)
        }
        turnChevron()
    }

    /// P02 (Arc, R §2.4): one chevron that turns a quarter turn as the section folds and back as it opens, on the row
    /// spring, from wherever it is mid-turn; at once with Reduce Motion or while it isn't showing.
    private func turnChevron() {
        guard chevronCollapsed != collapsed else { return }
        let animate = chevronCollapsed != nil && !chevron.isHidden && window != nil && !AircMotion.prefersReducedMotion
        chevronCollapsed = collapsed
        let angle = SpaceHeaderPolicy.chevronAngle(collapsed: collapsed, flipped: chevron.contentsAreFlipped())
        let from = (chevron.presentation()?.value(forKeyPath: "transform.rotation.z") as? NSNumber)?.doubleValue
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chevron.removeAnimation(forKey: "turn")
        chevron.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        CATransaction.commit()
        guard animate, let from else { return }
        let a = AircSpring.row.caAnimation(keyPath: "transform.rotation.z", from: from, to: angle)
        chevron.add(a, forKey: "turn")
        #if AIRC_TESTING
        p02LastTurn = [from, angle, a.duration, a.stiffness, a.damping]
        #endif
    }

    #if AIRC_TESTING
    /// ParityP02Check, read by key so the same check also builds on a tree without it: the last animated turn (from,
    /// to, seconds, stiffness, damping).
    @objc private(set) var p02LastTurn: [Double] = []
    #endif

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard LayerImage.scaleChanged(chevron, in: self) else { return }
        chevronKey = ""
        updateStyle()
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        icon.frame = NSRect(x: AircMetrics.SpaceHeader.iconCenterX - 13, y: (h - 20) / 2, width: 26, height: 20)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        chevron.frame = NSRect(x: AircMetrics.SpaceHeader.iconCenterX - 10, y: (h - 20) / 2, width: 20, height: 20)
        CATransaction.commit()
        let x = ((hasIcon || isHovered || isKeyboardFocused) ? AircMetrics.SpaceHeader.nameX : AircMetrics.SpaceHeader.nameXWithoutIcon) - DesignGaps.labelInset
        let m = AircMetrics.SpaceHeader.moreButton
        more.frame = NSRect(x: bounds.width - AircMetrics.Sidebar.inset - 6 - m, y: (h - m) / 2, width: m, height: m)
        var right = isHovered ? more.frame.minX - 4 : bounds.width - 17
        if showsProfile, let indicator {
            // The indicator condenses before the name loses room; then the name fades out 20 pt before it.
            name.sizeToFit()
            let nameWidth = ceil(name.frame.width)
            indicator.condensed = x + nameWidth + 24 + indicator.fullWidth > right
            let w = min(indicator.preferredWidth, max(16, (right - x) * 0.5))
            indicator.frame = NSRect(x: right - w, y: (h - 22) / 2, width: w, height: 22)
            right = indicator.frame.minX - 4
        }
        name.frame = NSRect(x: x, y: (h - 18) / 2, width: max(0, right - x), height: 18)
    }

    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); needsLayout = true }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); needsLayout = true }

    override func mouseDown(with event: NSEvent) {
        if openContextMenuForControlClick(event) { return }
        if event.clickCount == 2 {
            controller?.beginRenameSpace(spaceID, in: self, titleFrame: name.frame)
            return
        }
        controller?.togglePinnedCollapsed(spaceID)
    }

    override func menu(for event: NSEvent) -> NSMenu? { controller?.spaceMenu(spaceID: spaceID) }

    /// The indicator opens the Space menu's Set Profile › (never a manager: rename and delete live in Settings).
    private func showSetProfileMenu() {
        guard let indicator, let menu = controller?.setProfileMenu(spaceID: spaceID, current: profileID) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: indicator.frame.minX, y: indicator.frame.maxY + 4), in: self)
    }
}

/// The tab list scrolls vertically; a mostly horizontal gesture belongs to the Space pager.
final class SidebarScrollView: NSScrollView {
    weak var pager: SpacePagerView?
    private var routeToPager = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase == .began || (event.phase == [] && event.momentumPhase == []) {
            routeToPager = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && event.hasPreciseScrollingDeltas
        }
        if routeToPager, let pager {
            pager.scrollWheel(with: event)
        } else if event.momentumPhase != [] && routeToPager {
            return
        } else {
            super.scrollWheel(with: event)
        }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView
}

/// The Favorites grid and the list: as FlippedView, but VoiceOver finds the keyboard rows in the page's outline
/// (SidebarOutlineElement), not here; cards and the Join prompt stay where they are.
final class SidebarAXContainer: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView
    override func accessibilityChildren() -> [Any]? {
        super.accessibilityChildren()?.filter { ($0 as? SidebarRowView)?.navID == nil }
    }
}

/// One Space's sidebar page: URL field, Favorites, Space name, then the scrolling list of pinned
/// rows, the divider, "+ New Tab" and Today. Pages slide horizontally when switching Spaces.
final class SpacePageView: NSView {
    private(set) var spaceID: String
    weak var controller: WindowController?
    /// The tab the last reload drew as this page's shown tab (selection, URL field).
    private(set) var drawnShownTabID: String?
    private(set) var palette: Palette
    let urlField = URLFieldView()
    let developerStrip = DeveloperStrip()
    private var showsDeveloperStrip = false
    let favorites = SidebarAXContainer()
    let header = SpaceHeaderView()
    let scrollView = SidebarScrollView()
    let list = SidebarAXContainer()
    private(set) var rows: [String: SidebarRowView] = [:]
    // Large restores keep model geometry for every row, but only build views near the viewport.
    private var rowFrames: [String: NSRect] = [:]
    private var renderingRows = false
    @objc private func listViewportChanged(_ notification: Notification) {
        if order.count > 500 && !renderingRows,
           let space = controller?.store.space(spaceID) {
            render(space, animated: false, viewportOnly: true)
        }
        syncHoverToPointer()
        // AppKit may still send an enter for a row the list scrolled past: once the scroll is quiet, check once more.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(syncHoverAfterScroll), object: nil)
        perform(#selector(syncHoverAfterScroll), with: nil, afterDelay: 0.12)
    }

    // MARK: Hover (hoverscroll)

    #if AIRC_TESTING
    /// HoverScrollCheck's before arm: the rows' own tracking areas only (the owner's bug: every row the list scrolled
    /// under a resting pointer kept its hover).
    static var hoverSyncOff = ProcessInfo.processInfo.environment["AIRC_HOVERSCROLL_OFF"] == "1"
    #else
    static let hoverSyncOff = false
    #endif

    @objc private func syncHoverAfterScroll() { syncHoverToPointer() }

    /// One hovered row per page: a row that takes the hover takes it from every other row (an exit AppKit never sent).
    func rowDidTakeHover(_ row: SidebarRowView) {
        guard !Self.hoverSyncOff else { return }
        for r in rows.values where r !== row && r.isHovered { r.syncHover(false) }
        for t in tiles.values where t !== row && t.isHovered { t.syncHover(false) }
        if header !== row, header.isHovered { header.syncHover(false) }
    }

    /// The list's rows move under a still pointer when it scrolls, and tracking areas only answer pointer motion: the
    /// hover goes to the row now under the pointer (or none), from the pointer's place. Runs on scroll only.
    func syncHoverToPointer() {
        guard !Self.hoverSyncOff, let window, !rows.isEmpty else { return }
        let p = window.mouseLocationOutsideOfEventStream
        var under: SidebarRowView?
        let clip = scrollView.contentView
        if !isHidden, clip.bounds.contains(clip.convert(p, from: nil)),
           NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber {
            var v = window.contentView?.hitTest(p)
            while let x = v, !(x is SidebarRowView) { v = x.superview }
            if let r = v as? SidebarRowView, r.superview === list { under = r }
        }
        for r in rows.values where r !== under && r.isHovered { r.syncHover(false) }
        under?.syncHover(true)
    }

    /// The rows that show hover now (HoverScrollCheck).
    var hoveredRowIDs: [String] { rows.filter { $0.value.isHovered }.map(\.key).sorted() }
    private var order: [(id: String, entry: RowModel)] = []
    /// SB-36: rows picked with ⌘/⇧-click, in display order (entry IDs), apart from the page being shown.
    private(set) var selection: [String] = []
    private var selectionAnchor: String?
    /// What ⌘-clicks picked: a ⇧-click range goes on top of it (a new ⇧-click replaces the last range).
    private var selectionBase: Set<String> = []
    private var clickMonitor: Any?
    private var tiles: [String: FavoriteTileView] = [:]
    private var favoritesHeight: CGFloat = 0
    private let dropLine = CALayer()
    private let dropRing = CALayer()
    private var highlightedFolder: SidebarRowView?
    // P03, the keyboard in the sidebar (Sidebar/SidebarKeyboard.swift).
    /// The rows the keyboard walks, top to bottom, as the last render drew them.
    private(set) var navItems: [SidebarNavItem] = [] {
        didSet { navIndex = Dictionary(navItems.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    }
    /// Where each keyboard row is in `navItems` (VoiceOver asks for every row's role and value).
    private(set) var navIndex: [String: Int] = [:]
    private(set) var favoriteColumns = 1
    /// The row that has the keyboard, while `keyboardActive`.
    var keyboardFocusID: String?
    var keyboardActive = false
    /// Rows take the keyboard only while the page hands it to one: a click on a row leaves it with the page.
    var isMovingKeyboardFocus = false
    var typeahead: (text: String, at: CFTimeInterval) = ("", 0)
    /// VoiceOver's outline of the keyboard rows.
    private(set) lazy var outline = SidebarOutlineElement(page: self)
    func tileView(_ id: String) -> FavoriteTileView? { tiles[id] }
    func rowFrame(_ id: String) -> NSRect? { rowFrames[id] }
    var isRendering: Bool { renderingRows }
    /// The list's sidebar entries in display order (pinned rows, folders, Today).
    var orderedEntries: [(id: String, entry: SidebarEntry)] {
        order.compactMap { m in if case .entry(let e) = m.entry { return (m.id, e) } else { return nil } }
    }
    var sidebarHovered = false {
        didSet {
            urlField.sidebarHovered = sidebarHovered
            (rows["divider"] as? DividerRowView)?.sidebarHovered = sidebarHovered
            rows["divider"]?.needsLayout = true
        }
    }

    enum RowModel {
        case entry(SidebarEntry), divider, newTab, signIn, defaultBrowser, tidyHint
    }
    /// Whether the list, without the tidy card, is taller than the sidebar (the card's overflow rule, AI/TidyHint.swift).
    /// tidypolish: worked out from the rows' heights before the card is decided, in the same render, so a list that just
    /// started to overflow gets the card at once (it used the previous render's height: the card came a reload later).
    /// The card's own height doesn't count, so showing it can't change the answer (no loop).
    private(set) var todayOverflows = false
    private var tidyHintShown = false
    /// The last render's list height without the tidy card, and its loose Today tab count: a height change of the
    /// sidebar re-renders only when that could flip the card (`sidebarHeightChanged`).
    private var listHeightWithoutCard: CGFloat = 0
    private var looseTodayCount = 0
    private var laidOutListHeight: CGFloat = -1
    /// Clear is under the pointer (DividerRowView): the row IDs it would archive, lit up (tidypolish).
    private(set) var clearPreviewRowIDs: Set<String> = []
    private var clearPreviewOn = false
    var isClearPreviewOn: Bool { clearPreviewOn }
    #if AIRC_TESTING
    /// TidyPolishCheck: full renders so far (the card must come in the render the tab's arrival makes), and the list
    /// height the overflow rule worked out last.
    private(set) var renderCountForTesting = 0
    /// Time spent working out the overflow rule's height (seconds, all renders) and how often.
    private(set) var overflowRuleTimeForTesting: (seconds: Double, calls: Int) = (0, 0)
    var listHeightWithoutCardForTesting: CGFloat { listHeightWithoutCard }
    #endif

    private(set) var isParkedForNewSpace = false
    #if AIRC_TESTING
    private static let parksNewSpaceLayer = ProcessInfo.processInfo.environment["AIRC_SPACE_PARK_BASELINE"] != "1"
    #else
    private static let parksNewSpaceLayer = true
    #endif

    /// AppKit clips off-window views before drawing their backing stores. Park only the layer,
    /// leaving the view at the pager's visible position until the new Space claims it. AppKit
    /// owns the backing layer's transform and resets it when synchronizing geometry; this
    /// container draws through child layers, whose sublayer transform stays under our control.
    func parkNewSpace(in pager: SpacePagerView) {
        isParkedForNewSpace = true
        frame = NSRect(x: pager.pageWidth * CGFloat(Self.parksNewSpaceLayer ? pager.position : Double(pager.pages.count)),
                       y: 0, width: pager.pageWidth, height: pager.bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayerTransform = Self.parksNewSpaceLayer ? CATransform3DMakeTranslation(10000, 0, 0) : CATransform3DIdentity
        CATransaction.commit()
    }

    func unparkNewSpace() {
        guard isParkedForNewSpace else { return }
        isParkedForNewSpace = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayerTransform = CATransform3DIdentity
        CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isParkedForNewSpace ? nil : super.hitTest(point)
    }

    override func accessibilityChildren() -> [Any]? {
        guard !isParkedForNewSpace, controller.map({ $0.currentSpaceID == spaceID }) ?? true else { return [] }
        // P03: the keyboard rows are one outline (SidebarOutlineElement) after the URL field; the rest (the field's
        // buttons, the cards in the list) as they are.
        var out = (super.accessibilityChildren() ?? []).filter { ($0 as? SidebarRowView)?.navID == nil }
        let fieldEnd = out.lastIndex { ($0 as? NSView)?.isDescendant(of: urlField) == true }.map { $0 + 1 } ?? 0
        out.insert(outline, at: min(fieldEnd, out.count))
        return out
    }

    /// A spare page made at idle becomes a new Space's page (§2.12: New Space within one frame).
    func claim(spaceID: String, palette: Palette) {
        self.spaceID = spaceID
        self.palette = palette
    }

    init(spaceID: String, palette: Palette, controller: WindowController) {
        self.spaceID = spaceID
        self.palette = palette
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        urlField.controller = controller
        header.controller = controller
        header.page = self
        addSubview(urlField)
        addSubview(developerStrip)
        addSubview(favorites)
        addSubview(header)
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = list
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(listViewportChanged(_:)),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        addSubview(scrollView)
        for l in [dropLine, dropRing] {
            l.isHidden = true
            l.zPosition = 100
            layer?.addSublayer(l)
        }
        dropLine.cornerRadius = 1
        dropRing.cornerRadius = AircSpacing.s / 2
        dropRing.borderWidth = 2
        dropRing.backgroundColor = NSColor.clear.cgColor
        OptionReveal.shared.install()
        // P04's files, links and text from other apps, with this page's drop line.
        registerForDraggedTypes(SidebarFileImport.draggedTypes)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // W07c: see RootView

    // MARK: Reload

    func reload(animated: Bool) {
        guard let c = controller, let space = c.store.space(spaceID) else { return }
        render(space, animated: animated)
    }

    /// The profile and theme `prerender` drew this (spare) page for.
    private(set) var prerendered: (profileID: String, theme: AircKit.SpaceTheme)?

    /// Speed pass (New Space ≤ 1 frame): the spare page drawn ahead as the Space the New Space card would create, so
    /// Create only has to set the header's name and icon (`refreshHeader`).
    func prerender(_ space: Space) {
        render(space, animated: false)
        prerendered = (space.profileID, space.theme)
        prerenderHeader(space)
    }

    private struct PreparedHeader: Equatable {
        let name: String
        let icon: SpaceIcon?
        let profile: Profile
        let multiple: Bool
        let palette: Palette
    }
    private var preparedHeader: PreparedHeader?

    /// The New Space card's name or icon changed: the prerendered header follows (the rest stays as drawn).
    func prerenderHeader(_ space: Space) {
        guard let c = controller else { return }
        var profilesInUse = Set(c.store.state.spaces.values.map(\.profileID))
        profilesInUse.insert(space.profileID)
        let profile = c.store.profile(space.profileID) ?? c.store.defaultProfile
        preparedHeader = PreparedHeader(name: space.name, icon: space.icon, profile: profile,
                                        multiple: profilesInUse.count > 1, palette: palette)
        header.configure(space: space, profile: profile, showsProfile: profilesInUse.count > 1, palette: palette)
    }

    /// After `claim`: the header is the only part that differs from what `prerender` drew.
    func refreshHeader() {
        guard let c = controller, let space = c.store.space(spaceID) else { return }
        prerendered = nil
        let profile = c.store.profile(ofSpace: spaceID)
        let multiple = Set(c.store.state.spaces.values.map(\.profileID)).count > 1
        defer { preparedHeader = nil }
        // The name can still change after prerender. Reuse its backing store only on an exact match.
        if !space.pinnedCollapsed, preparedHeader == PreparedHeader(name: space.name, icon: space.icon, profile: profile,
                                                                   multiple: multiple, palette: palette) {
            header.spaceID = spaceID
        } else {
            header.configure(space: space, profile: profile, showsProfile: multiple, palette: palette)
        }
    }

    private func render(_ space: Space, animated: Bool, viewportOnly: Bool = false) {
        guard let c = controller else { return }
        guard !renderingRows else { return }
        renderingRows = true
        let phase = RestoreTrace.begin(viewportOnly ? "sidebar.viewport" : "sidebar.render")
        defer { renderingRows = false; RestoreTrace.end(phase) }
        #if AIRC_TESTING
        if !viewportOnly { renderCountForTesting += 1 }
        #endif
        let store = c.store
        let animated = animated && store.state.tabs.count <= 500
        palette = c.palette(for: space)
        let profile = store.profile(space.profileID) ?? store.defaultProfile
        let shownTab = c.displayedTabID(forSpace: spaceID)
        drawnShownTabID = shownTab
        // SV-1: while a split is on screen its row is the selected one (its tabs' own rows, a pinned tab's or a
        // Favorite's, aren't).
        let shownSplit = store.split(containing: shownTab)

        // URL field shows the page this Space shows.
        let shown = store.tab(shownTab)
        let engineTab = shown.flatMap { c.engineTab(for: $0.id) }
        let urlString = engineTab?.url?.absoluteString ?? shown?.url ?? ""
        configureDeveloperMode(url: urlString, tab: engineTab)
        urlField.configure(host: developerAddress(urlString),
                           loading: engineTab.map { $0.isLoading ? $0.progress : 1 } ?? (c.isWaitingForProfile(shownTab) ? 0 : nil),
                           palette: palette)
        header.configure(space: space, profile: profile, showsProfile: Set(store.state.spaces.values.map(\.profileID)).count > 1,
                         palette: palette)
        header.navID = Self.headerNavID
        // P02: bold while the pinned section is folded over the tab on screen.
        header.isEmphasized = store.headerState(ofSpace: spaceID, shownTabID: shownTab).isEmphasized
        // P01c (Arc): the only Space, unnamed and without an icon, has no name row unless Show Space Header is on.
        let showsHeader = store.showsHeader(ofSpace: spaceID, showOnSingleUnnamed: c.app?.settings.values.showsSpaceHeaderOnSingleUnnamed == true)
        if header.isHidden == showsHeader {
            header.isHidden = !showsHeader
            needsLayout = true
        }

        // Favorites grid.
        let favs = store.favorites(ofProfile: profile.id)
        let width = bounds.width - 2 * AircMetrics.Sidebar.inset
        let layout = FavoritesGrid.layout(count: favs.count, width: Double(max(width, 60)))
        favoriteColumns = max(1, layout.columns)
        favoritesHeight = CGFloat(layout.height)
        var seenTiles = Set<String>()
        for (i, f) in favs.enumerated() {
            seenTiles.insert(f.id)
            let tile = tiles[f.id] ?? {
                let t = FavoriteTileView()
                t.controller = c
                t.page = self
                favorites.addSubview(t)
                tiles[f.id] = t
                return t
            }()
            let live = f.kind == .split ? store.liveTab(forSplitItem: f.id) : store.liveTab(forItem: f.id)
            tile.configure(f, tab: live, palette: palette,
                           selected: f.kind == .split ? shownSplit?.id == f.id : live != nil && live?.id == shownTab && shownSplit == nil)
            tile.navID = f.id
            let r = FavoritesGrid.frame(index: i, layout: layout)
            let frame = NSRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.w), height: CGFloat(r.h))
            tile.setFrameAnimated(frame, animated: animated && tile.frame != .zero, spring: Spring(AircSpring.fold))
        }
        for (id, t) in tiles where !seenTiles.contains(id) {
            t.removeFromSuperview()
            tiles[id] = nil
        }
        favoritesHeight += CalendarPromptView.place(in: favorites, below: favoritesHeight, width: width, favorites: favs,
                                                    spaceID: spaceID, palette: palette, controller: c)

        // The list.
        var models: [(String, RowModel)] = []
        var todayRowCount = 0
        if viewportOnly {
            // Scrolling changes the realized views, never the model order or keyboard outline.
            models = order.map { ($0.id, $0.entry) }
        } else {
            if !space.pinnedCollapsed {
                models += store.pinnedRows(ofSpace: spaceID).map { ($0.id, .entry($0)) }
            }
            let today = store.todayRows(ofSpace: spaceID)
            todayRowCount = today.count
            models.append(("divider", .divider))
            models.append(("newtab", .newTab))
            if c.showsSignInCard(space: space) { models.append(("signin", .signIn)) }
            if c.showsDefaultBrowserCard { models.append(("defaultbrowser", .defaultBrowser)) }
            // The card's overflow rule from this render's rows (heights only, no views): only asked for when the tab
            // count alone doesn't decide (TidyHintRules), so most renders never add it up.
            let width = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width
            looseTodayCount = 0
            let hint = TidyHint.shows(c, spaceID: spaceID, today: today, overflows: { [self] in
                #if AIRC_TESTING
                let t0 = CACurrentMediaTime()
                defer { overflowRuleTimeForTesting = (overflowRuleTimeForTesting.seconds + CACurrentMediaTime() - t0, overflowRuleTimeForTesting.calls + 1) }
                #endif
                let h = listHeight(models + today.map { ($0.id, RowModel.entry($0)) }, width: width)
                listHeightWithoutCard = h
                // Not laid out yet (0): unknown, so no card; the first layout asks again (sidebarHeightChanged).
                todayOverflows = scrollView.contentSize.height > 0 && h > scrollView.contentSize.height
                return todayOverflows
            }, looseCount: { [self] n in looseTodayCount = n })
            if hint { models.append(("tidyhint", .tidyHint)) }
            if hint, !tidyHintShown { TidyHint.noteAppeared(spaceID) }
            tidyHintShown = hint
            models += today.map { ($0.id, .entry($0)) }
            order = models.map { (id: $0.0, entry: $0.1) }
            if clearPreviewOn { clearPreviewRowIDs = clearPreviewRows() }
        }
        let tidyHasEnoughPages = viewportOnly ? nil : TidyTabsFeature.hasEnoughTabs(in: models.lazy.compactMap { pair -> SidebarEntry? in
            if case .entry(let entry) = pair.1 { return entry }
            return nil
        })
        // SB-36: rows that went (closed, archived, moved away, folded) leave the selection.
        if !selection.isEmpty {
            let present = Set(order.map(\.id))
            if !selection.allSatisfy(present.contains) {
                selectionBase.formIntersection(present)
                if let a = selectionAnchor, !present.contains(a) { selectionAnchor = nil }
                applySelection(selection.filter(present.contains))
            }
        }

        // SB-33: a folder that opened or closed since the last render moves the rows on Arc's folder curves (open:
        // 200 ms ease-out; close: critically damped, ω ≈ 25, about 240 ms), not the row spring. Its children fade in
        // place, under the rows below as those slide over them. With Reduce Motion nothing slides: the list cross-fades.
        var fold: (id: String, opening: Bool)?
        if animated {
            for (id, model) in models {
                if case .entry(.folder(let item, _)) = model, let was = (rows[id] as? FolderRowView)?.item,
                   was.id == item.id, was.isCollapsed != item.isCollapsed {
                    fold = (id, !item.isCollapsed)
                }
            }
            // P02: the pinned section folding from its header (a press, ←/→, the Tabs menu) moves the same way, its rows
            // fading under the divider as it rises over them.
            if fold == nil, !viewportOnly, let was = drawnPinnedCollapsed, was != space.pinnedCollapsed {
                fold = (Self.headerNavID, !space.pinnedCollapsed)
            }
        }
        if !viewportOnly { drawnPinnedCollapsed = space.pinnedCollapsed }
        #if AIRC_TESTING
        let reduceMotion = fold != nil && (Self.reduceMotionForTesting ?? AircMotion.prefersReducedMotion)
        if let fold { lastFold = (fold.id, fold.opening, reduceMotion) }
        #else
        let reduceMotion = fold != nil && AircMotion.prefersReducedMotion
        #endif

        var y: CGFloat = 0
        var seen = Set<String>()
        let w = scrollView.contentSize.width > 0 ? scrollView.contentSize.width : bounds.width
        rowFrames = [:]
        let viewport = scrollView.contentView.bounds.insetBy(dx: 0, dy: -300)
        for (id, model) in models {
            if models.count > 500, model.isEntry {
                let frame = NSRect(x: 0, y: y, width: w, height: AircMetrics.Row.height)
                rowFrames[id] = frame
                if !frame.intersects(viewport) {
                    y += AircMetrics.Row.pitch
                    continue
                }
            }
            seen.insert(id)
            let isNew = rows[id] == nil
            let view: SidebarRowView
            let height: CGFloat
            switch model {
            case .entry(let e):
                switch e {
                case .folder(let item, let depth):
                    let v = (rows[id] as? FolderRowView) ?? FolderRowView()
                    v.controller = c
                    v.configure(item, depth: depth, palette: palette)
                    view = v
                case .split(let x, _):
                    let v = (rows[id] as? SplitRowView) ?? SplitRowView()
                    v.controller = c
                    v.configure(e, palette: palette, selected: shownSplit?.id == x.id, focusedTabID: shownTab)
                    view = v
                case .pinned(let item, let depth, _) where item.kind == .split:
                    // SV-2: a pinned split is one row, like a Today split's.
                    let v = (rows[id] as? SplitRowView) ?? SplitRowView()
                    v.controller = c
                    v.configure(splitItem: item, depth: depth, palette: palette, selected: shownSplit?.id == item.id, focusedTabID: shownTab)
                    view = v
                default:
                    let v = (rows[id] as? TabRowView) ?? c.tabRowPool.take()
                    v.controller = c
                    v.configure(e, palette: palette, selected: e.liveTab != nil && e.liveTab?.id == shownTab && shownSplit == nil)
                    view = v
                }
                height = AircMetrics.Row.pitch
            case .divider:
                let v = (rows[id] as? DividerRowView) ?? DividerRowView()
                v.controller = c
                if !viewportOnly {
                    // Arc's ↓: Clear would take the tab on screen, this Space's only Today tab. Only a short Today can be
                    // that (one tab, maybe in folders): no scan otherwise.
                    let warns = spaceID == c.currentSpaceID && todayRowCount > 0 && todayRowCount <= 8 && c.clearTakesShownTab
                    v.configure(spaceID: spaceID, palette: palette, tidyHasEnoughPages: tidyHasEnoughPages, clearWarns: warns)
                    v.sidebarHovered = sidebarHovered
                }
                view = v
                height = DesignGaps.dividerBlock
                if y > 0 { y += 6 }
            case .newTab:
                let v = (rows[id] as? NewTabRowView) ?? NewTabRowView()
                v.controller = c
                v.configure(palette: palette, active: c.isCommandBarOpen(mode: .newTab) && spaceID == c.currentSpaceID)
                view = v
                height = AircMetrics.Row.pitch
                y -= (DesignGaps.dividerBlock - 7) - (AircMetrics.Divider.aboveFirstRow - AircMetrics.Row.height / 2)
            case .signIn:
                let v = (rows[id] as? SignInCardView) ?? SignInCardView()
                v.controller = c
                v.configure(spaceID: spaceID, palette: palette)
                view = v
                height = AircMetrics.Profile.signInCardHeight
            case .defaultBrowser:
                let v = (rows[id] as? DefaultBrowserCardView) ?? DefaultBrowserCardView()
                v.controller = c
                v.configure(palette: palette)
                view = v
                height = DefaultBrowserCardView.height(width: w, theme: palette.resolved)
            case .tidyHint:
                let v = (rows[id] as? TidyHintCardView) ?? TidyHintCardView()
                v.controller = c
                if !viewportOnly || v.spaceID.isEmpty { v.configure(spaceID: spaceID, palette: palette) }
                view = v
                height = TidyHintCardView.height(c, spaceID: spaceID)
            }
            view.page = self
            switch model {
            case .entry: view.navID = id
            case .newTab: view.navID = Self.newTabNavID
            default: view.navID = nil
            }
            view.isInSelection = selection.contains(id)
            view.isClearPreview = clearPreviewOn && clearPreviewRowIDs.contains(id)
            if view.superview !== list { list.addSubview(view) }
            rows[id] = view
            let frame = NSRect(x: 0, y: y, width: w, height: model.isEntry ? AircMetrics.Row.height : height)
            rowFrames[id] = frame
            if let fold {
                placeFolding(view, frame: frame, isNew: isNew, opening: fold.opening, reduceMotion: reduceMotion)
            } else if isNew {
                view.layer?.zPosition = 0
                view.frame = frame
                if animated { view.layer?.fade(from: 0, to: 1, duration: 0.12) }
            } else {
                view.layer?.zPosition = 0
                view.setFrameAnimated(frame, animated: animated)
            }
            y += height
        }
        for (id, v) in rows where !seen.contains(id) {
            rows[id] = nil
            if animated, !reduceMotion {
                // A closed folder's children fade under the rows sliding up over them.
                let fade = fold == nil ? 0.1 : Self.foldFade
                if fold != nil { v.layer?.zPosition = -1 }
                v.layer?.fade(from: 1, to: 0, duration: fade)
                DispatchQueue.main.asyncAfter(deadline: .now() + fade) { [weak c] in
                    // Unless a reload took it back meanwhile.
                    guard v.page?.rows[id] !== v else { return }
                    v.removeFromSuperview()
                    if let r = v as? TabRowView { c?.tabRowPool.give(r) }
                }
            } else {
                v.removeFromSuperview()
                if let r = v as? TabRowView { c.tabRowPool.give(r) }
            }
        }
        list.frame = NSRect(x: 0, y: 0, width: w, height: max(y + 12, scrollView.contentSize.height))
        if reduceMotion { list.layer?.add(AircMotion.crossfadeTransition(), forKey: kCATransition) }
        if !viewportOnly {
            let outlinePhase = RestoreTrace.begin("sidebar.outline")
            defer { RestoreTrace.end(outlinePhase) }
            let previousItems = navItems
            navItems = buildNavItems(favorites: favs, columns: favoriteColumns, space: space, entries: orderedEntries, hasNewTab: true)
            keepKeyboardFocusAfterRender(previousItems: previousItems)
        }
        needsLayout = true
    }

    /// How tall the list would be with these rows, by the same rules as `render`'s layout loop (keep them in step), with
    /// no views made: the tidy card's overflow rule. Arithmetic over the rows, plus the Default Browser card's text.
    private func listHeight(_ models: [(String, RowModel)], width w: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for (_, model) in models {
            switch model {
            case .entry: y += AircMetrics.Row.pitch
            case .divider:
                if y > 0 { y += 6 }
                y += DesignGaps.dividerBlock
            case .newTab:
                y -= (DesignGaps.dividerBlock - 7) - (AircMetrics.Divider.aboveFirstRow - AircMetrics.Row.height / 2)
                y += AircMetrics.Row.pitch
            case .signIn: y += AircMetrics.Profile.signInCardHeight
            case .defaultBrowser: y += DefaultBrowserCardView.height(width: w, theme: palette.resolved)
            case .tidyHint: break
            }
        }
        return y
    }

    /// The sidebar got taller or shorter: re-render only if that flips the tidy card's overflow rule (6–11 loose tabs).
    private func sidebarHeightChanged() {
        guard looseTodayCount >= TidyHintRules.overflowThreshold, looseTodayCount < TidyHintRules.tabThreshold,
              scrollView.contentSize.height > 0,
              (listHeightWithoutCard > scrollView.contentSize.height) != todayOverflows else { return }
        reload(animated: false)
    }

    // MARK: Clear's preview (tidypolish)

    /// The pointer went onto Clear (or off it): the rows it would archive light up, exactly `clearTargets()`'s tabs:
    /// a Today tab's row, a split's row with a Today pane going, and a Today folder it would leave empty (Clear removes
    /// those). Returns how many rows light up (none: Clear has nothing to archive, so no ↓ either).
    @discardableResult
    func setClearPreview(_ on: Bool) -> Int {
        #if AIRC_TESTING
        let on = on && DividerRowView.previewsClear
        #endif
        clearPreviewOn = on
        clearPreviewRowIDs = on ? clearPreviewRows() : []
        for (id, v) in rows { v.isClearPreview = on && clearPreviewRowIDs.contains(id) }
        return clearPreviewRowIDs.count
    }

    private func clearPreviewRows() -> Set<String> {
        guard let c = controller, c.currentSpaceID == spaceID else { return [] }
        let targets = Set(c.clearTargets())
        guard !targets.isEmpty else { return [] }
        let s = c.store
        var ids = Set<String>()
        for (id, entry) in orderedEntries {
            switch entry {
            case .today(let t): if targets.contains(t.id) { ids.insert(id) }
            case .split(_, let tabs): if tabs.contains(where: { targets.contains($0.id) }) { ids.insert(id) }
            case .folder(let f, _) where f.isTodayFolder:
                // Clear removes a Today folder it leaves with no tab shown inside (StoreActions.clearToday).
                var inside: Set<String> = [f.id]
                var grew = true
                while grew {
                    grew = false
                    for i in s.state.items.values where i.isTodayFolder && !inside.contains(i.id) && i.parentID.map(inside.contains) == true {
                        inside.insert(i.id)
                        grew = true
                    }
                }
                let stays = s.state.tabs.values.contains { t in
                    t.folderID.map(inside.contains) == true && s.shownTodayFolderID(of: t) != nil && !targets.contains(t.id)
                }
                if !stays { ids.insert(id) }
            default: break
            }
        }
        return ids
    }

    /// How long a closed folder's children take to fade.
    static let foldFade = 0.15
    /// The pinned section's fold as last drawn (P02), so a change slides like a folder's.
    private var drawnPinnedCollapsed: Bool?
    #if AIRC_TESTING
    /// SidebarPolishCheck.swift: the last render that opened or closed a folder (ParityP02Check: `headerNavID` for the
    /// pinned section), and Reduce Motion without the system setting.
    private(set) var lastFold: (folderID: String, opening: Bool, reduceMotion: Bool)?
    static var reduceMotionForTesting: Bool?
    #endif

    /// One row of a render that opened or closed a folder (SB-33).
    private func placeFolding(_ view: SidebarRowView, frame: NSRect, isNew: Bool, opening: Bool, reduceMotion: Bool) {
        guard let layer = view.layer else { view.frame = frame; return }
        if isNew {
            view.frame = frame
            layer.zPosition = 0
            guard !reduceMotion else { return }
            // A child of the folder that opened fades in where it goes, under the rows below as they slide away.
            let curve = AircCurve.folderOpen
            layer.zPosition = -1
            layer.fade(from: 0, to: 1, duration: curve.duration, timing: curve.timingFunction)
            DispatchQueue.main.asyncAfter(deadline: .now() + curve.duration) { [weak view] in view?.layer?.zPosition = 0 }
            return
        }
        layer.zPosition = 0
        // From where it shows now, so a fold reversed mid-motion carries on from there.
        let from = layer.presentation()?.position ?? layer.position
        layer.removeAnimation(forKey: "springPosition")
        view.frame = frame
        guard !reduceMotion else { return }
        if opening {
            layer.curvePosition(from: from, curve: AircCurve.folderOpen)
        } else {
            layer.springPosition(from: from, spring: Spring(AircSpring.fold))
        }
    }

    /// Engine state of one tab changed (title, favicon, loading): refresh just its row or tile.
    /// The "+ New Tab" row lights up while ⌘T's Command Bar is open (no rebuild of the page).
    func refreshNewTabRow() {
        guard let c = controller else { return }
        let active = c.isCommandBarOpen(mode: .newTab) && spaceID == c.currentSpaceID
        for case let v as NewTabRowView in rows.values { v.configure(palette: palette, active: active) }
    }

    func refreshTab(_ tabID: String) {
        guard let c = controller else { return }
        let shown = c.displayedTabID(forSpace: spaceID)
        let shownSplit = c.store.split(containing: shown)
        for (_, v) in rows {
            if let r = v as? TabRowView, r.tabID == tabID, let tab = c.store.tab(tabID) {
                let entry: SidebarEntry
                if let item = c.store.item(tab.itemID) {
                    entry = .pinned(item, depth: r.depth, tab)
                } else {
                    entry = .today(tab)
                }
                r.configure(entry, palette: palette, selected: tabID == shown && shownSplit == nil)
            }
            if let r = v as? SplitRowView, r.splitItem != nil {
                r.refreshPane(tabID, palette: palette, selected: shownSplit.map { $0.id == r.splitItem?.id } ?? false, focusedTabID: shown)
            }
            if let r = v as? SplitRowView, let x = r.split.flatMap({ c.store.split($0.id) }), x.tabIDs.contains(tabID) {
                r.configure(.split(x, c.store.members(of: x)), palette: palette, selected: shownSplit?.id == x.id, focusedTabID: shown)
            }
        }
        for (_, t) in tiles {
            if let item = t.item, item.kind == .split, c.store.tab(tabID).flatMap({ c.store.splitItem(ofPane: $0.itemID) })?.id == item.id {
                t.configure(item, tab: nil, palette: palette, selected: shownSplit?.id == item.id)
            }
            if let item = t.item, let live = c.store.liveTab(forItem: item.id), live.id == tabID {
                t.configure(item, tab: live, palette: palette, selected: tabID == shown && shownSplit == nil)
            }
        }
        if tabID == c.displayedTabID(forSpace: spaceID) {
            let engineTab = c.engineTab(for: tabID)
            let url = engineTab?.url?.absoluteString ?? c.store.tab(tabID)?.url ?? ""
            configureDeveloperMode(url: url, tab: engineTab)
            urlField.configure(host: developerAddress(url),
                               loading: engineTab.map { $0.isLoading ? $0.progress : 1 } ?? (c.isWaitingForProfile(tabID) ? 0 : nil),
                               palette: palette)
        }
    }

    override func layout() {
        let phase = RestoreTrace.begin("sidebar.layout")
        defer { RestoreTrace.end(phase) }
        super.layout()
        let w = bounds.width
        urlField.frame = NSRect(x: AircMetrics.Sidebar.inset, y: 0, width: w - 2 * AircMetrics.Sidebar.inset, height: AircMetrics.Sidebar.urlFieldHeight)
        developerStrip.frame = NSRect(x: AircMetrics.Sidebar.inset, y: AircMetrics.Sidebar.urlFieldHeight + 2, width: w - 2 * AircMetrics.Sidebar.inset, height: 26)
        var y = DesignGaps.favoritesTop + (showsDeveloperStrip ? 30 : 0)
        if favoritesHeight > 0 {
            favorites.frame = NSRect(x: AircMetrics.Sidebar.inset, y: y, width: w - 2 * AircMetrics.Sidebar.inset, height: favoritesHeight)
            y += favoritesHeight + 6
        } else {
            favorites.frame = NSRect(x: AircMetrics.Sidebar.inset, y: y, width: w - 2 * AircMetrics.Sidebar.inset, height: 0)
        }
        header.frame = NSRect(x: 0, y: y, width: w, height: AircMetrics.Row.height)
        if !header.isHidden { y += AircMetrics.Row.height + 1 }
        scrollView.frame = NSRect(x: 0, y: y, width: w, height: max(0, bounds.height - y))
        if scrollView.frame.height != laidOutListHeight {
            laidOutListHeight = scrollView.frame.height
            // Outside this layout pass; most height changes return at the guard (no card in question).
            DispatchQueue.main.async { [weak self] in self?.sidebarHeightChanged() }
        }
        if list.frame.width != scrollView.contentSize.width {
            list.frame.size.width = scrollView.contentSize.width
            for v in list.subviews { v.frame.size.width = scrollView.contentSize.width }
        }
    }

    func developerAddress(_ url: String) -> String {
        DeveloperMode.shared.applies(url) ? DeveloperMode.displayURL(url) : URLRules.displayHost(url)
    }
    private func configureDeveloperMode(url: String, tab: EngineTab?) {
        let show = DeveloperMode.shared.applies(url)
        if showsDeveloperStrip != show { showsDeveloperStrip = show; needsLayout = true }
        let wasShown = !developerStrip.isHidden
        developerStrip.isHidden = !show
        // Hidden, the strip is out of the page and left as it is (configured again when it shows): its SwiftUI buttons
        // were rebuilt and laid out on every render, and followed every move of the pager (P02b: ~0.9 ms of Create Space).
        if show, developerStrip.superview !== self { addSubview(developerStrip) } else if !show { developerStrip.removeFromSuperview() }
        if show || wasShown { developerStrip.configure(tab: show ? tab : nil, palette: palette) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { reload(animated: false) }
    }

    // MARK: Hover over the empty list: double-click opens a new tab; right-click the Space menu.

    override func mouseDown(with event: NSEvent) {
        if openContextMenuForControlClick(event) { return }
        if event.clickCount == 2 { controller?.openCommandBar(mode: .newTab) } else { super.mouseDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? { controller?.spaceMenu(spaceID: spaceID) }

    // MARK: Multi-selection (SB-36)

    private var selectableIDs: [String] {
        order.compactMap { m in if case .entry = m.entry { return m.id } else { return nil } }
    }

    /// The part of the list a ⇧-click range stays in: Today, the pinned section's top level, or one folder's own rows.
    private var sections: [String: String] {
        var out: [String: String] = [:]
        for m in order {
            guard case .entry(let e) = m.entry else { continue }
            switch e {
            case .today, .split: out[m.id] = "today"
            case .pinned(let i, _, _), .folder(let i, _): out[m.id] = "pinned/" + (i.parentID ?? "")
            case .favorite: break
            }
        }
        return out
    }

    /// The row of the page shown here, if this page lists it.
    private var shownRowID: String? {
        guard let shown = controller?.displayedTabID(forSpace: spaceID) else { return nil }
        return order.first { m in if case .entry(let e) = m.entry { return e.shows(shown) } else { return false } }?.id
    }

    /// ⌘-click toggles `id`; ⇧-click (`extending`) selects from the anchor to `id`, within `id`'s section (from the
    /// section's end nearest the anchor when the anchor is in another one), on top of what ⌘-clicks picked. The first
    /// pick also takes the row of the page you're on, as Arc does; that page stays on screen. The sidebar takes the
    /// keyboard: Esc clears, Delete archives, ⌘W closes, ⇧⌘C copies the links (KeyMonitor, WindowController).
    func select(_ id: String, extending: Bool) {
        let ids = selectableIDs
        guard ids.contains(id) else { return }
        var set = Set(selection)
        let first = set.isEmpty
        if first {
            if let shown = shownRowID { set.insert(shown); selectionAnchor = shown } else { selectionAnchor = nil }
            selectionBase = set
        }
        if extending, let anchor = selectionAnchor {
            set = selectionBase.union(range(from: anchor, to: id, in: ids))
        } else {
            // ⌘-click on the shown row with nothing selected yet selects it (it's already in).
            if set.contains(id), !(first && id == shownRowID) { set.remove(id) } else { set.insert(id) }
            selectionAnchor = id
            selectionBase = set
        }
        applySelection(ids.filter(set.contains))
        if !selection.isEmpty, window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    /// `anchor` through `id` in `id`'s section, in display order.
    private func range(from anchor: String, to id: String, in ids: [String]) -> [String] {
        let sec = sections
        guard let home = sec[id] else { return [id] }
        let rows = ids.filter { sec[$0] == home }
        guard let b = rows.firstIndex(of: id) else { return [id] }
        let a = rows.firstIndex(of: anchor)
            ?? ((ids.firstIndex(of: anchor) ?? 0) < (ids.firstIndex(of: id) ?? 0) ? 0 : rows.count - 1)
        return Array(rows[min(a, b)...max(a, b)])
    }

    /// The rows themselves, every one selectable (the check, and the menu's "Select All" in a section, if it comes).
    func setSelection(_ ids: [String]) {
        let set = Set(ids)
        let list = selectableIDs.filter(set.contains)
        selectionBase = Set(list)
        selectionAnchor = list.last
        applySelection(list)
        if !list.isEmpty, window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    func clearSelection() {
        guard !selection.isEmpty else { return }
        selectionAnchor = nil
        selectionBase = []
        applySelection([])
    }

    private func applySelection(_ ids: [String]) {
        selection = ids
        for (id, v) in rows { v.isInSelection = ids.contains(id) }
        if ids.isEmpty { selectionEnded() } else { watchClicksElsewhere() }
    }

    /// Nothing is selected any more: the keyboard goes back to the page if the sidebar had it.
    private func selectionEnded() {
        if let m = clickMonitor { NSEvent.removeMonitor(m) }
        clickMonitor = nil
        guard let window, window.firstResponder === self else { return }
        if let c = controller, let id = c.shownTabID, let view = c.engineTab(for: id)?.view, view.window === window {
            window.makeFirstResponder(view)
        } else {
            window.makeFirstResponder(nil)
        }
    }

    deinit { NotificationCenter.default.removeObserver(self); if let m = clickMonitor { NSEvent.removeMonitor(m) } }

    /// The sidebar has the keyboard while rows are selected, so Delete and Esc reach the selection, not the page.
    override var acceptsFirstResponder: Bool { !selection.isEmpty }

    /// P03: rows picked from the keyboard (⇧↑ ⇧↓ from a focused row): the end that moves.
    private(set) var keyboardSelectionEnd: String?

    /// P03: `anchor` through `id`, as a ⇧-click from `anchor` would select them (within `id`'s section), without the
    /// page on screen that a first ⌘-click adds. The sidebar keeps the keyboard, so Delete, ⌘W, ⌘D and ⇧⌘C act on them.
    func selectRange(from anchor: String, to id: String) {
        let ids = selectableIDs
        guard ids.contains(anchor), ids.contains(id) else { return NSSound.beep() }
        selectionAnchor = anchor
        selectionBase = []
        let picked = Set(range(from: anchor, to: id, in: ids))
        applySelection(ids.filter(picked.contains))
        keyboardSelectionEnd = id
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    /// Whether a keyboard row can be part of a multi-selection (pinned and Today rows, folders: not Favorites, the
    /// header or New Tab).
    func isSelectable(_ id: String) -> Bool { selectableIDs.contains(id) }

    var keyboardSelectionAnchor: String? { selectionAnchor }

    override func keyDown(with event: NSEvent) {
        if !selection.isEmpty, selectionKeyDown(event) { return }
        super.keyDown(with: event)
    }

    /// A plain click anywhere else in the window (the page, a Favorite, the URL field, the header, the empty list) clears
    /// the selection. Rows of this page handle their own presses (a selected one may start dragging all of it).
    private func watchClicksElsewhere() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            self?.pressedSomewhere(e)
            return e
        }
    }

    func pressedSomewhere(_ e: NSEvent) {
        guard let window, e.window === window, !selection.isEmpty else { return }
        if e.type == .leftMouseDown, !e.modifierFlags.intersection([.command, .shift]).isEmpty { return }
        var v = window.contentView?.hitTest(e.locationInWindow)
        while let view = v {
            if let r = view as? SidebarRowView, r.page === self, rows.values.contains(where: { $0 === r }) { return }
            v = view.superview
        }
        clearSelection()
    }

    // MARK: Files, links and text from other apps (P04's SidebarFileImport)

    /// Where the outside drag over this page would land now (nil: the import's default, the Space's Today).
    private var externalDrop: SidebarFileDestination?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { externalDragMoved(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { externalDragMoved(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        externalDrop = nil
        hideDropIndicator()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let c = controller else { return false }
        // A Boost link opens its install sheet (RootView), wherever it's dropped.
        if BoostSharing.droppedURL(sender) != nil { hideDropIndicator(); return c.root.performDragOperation(sender) }
        let destination = externalDrop ?? fileDestination(at: convert(sender.draggingLocation, from: nil))
        externalDrop = nil
        hideDropIndicator()
        return c.importIntoSidebar(sender.draggingPasteboard, destination: destination)
    }

    private func externalDragMoved(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let c = controller else { return [] }
        if BoostSharing.droppedURL(sender) != nil { return c.root.draggingUpdated(sender) }
        guard c.canImportIntoSidebar(sender.draggingPasteboard) else {
            hideDropIndicator()
            return []
        }
        externalDrop = fileDestination(at: convert(sender.draggingLocation, from: nil))
        return .copy
    }

    /// The place under `p` (page coordinates) as a row drag would find it, with its drop line: a slot in Today or in the
    /// pinned tree, or into a folder over its middle. Over the Favorites: the import's default (Today), no line.
    func fileDestination(at p: NSPoint) -> SidebarFileDestination? {
        guard let c = controller else { return nil }
        // A stand-in for the dragged row: a Today tab no row is, so no split or Favorite-only slots come up.
        let standIn = SidebarEntry.today(LiveTab(id: "", profileID: c.store.profile(ofSpace: spaceID).id, spaceID: spaceID, url: ""))
        switch dropDestination(at: p, source: .tab(""), entry: standIn) {
        case .today(_, let index)?: return SidebarFileDestination(spaceID: spaceID, section: .today(index: index))
        case .pinned(_, let parentID, let index)?: return SidebarFileDestination(spaceID: spaceID, section: .pinned(parentID: parentID, index: index))
        default:
            hideDropIndicator()
            return nil
        }
    }

    // MARK: Drag and drop inside the sidebar (SB-35)

    /// Arc (SB-35): holding a drag 0.5 s at the sidebar's left or right edge pages into the neighbouring Space, where
    /// the drop then lands; ⌥ held at the drop puts a copy there instead of moving.
    static let edgeDwell: CFTimeInterval = 0.5

    /// A press whose release never reaches the app (focus moved mid-press, AppKit took the mouse-up for something else)
    /// would hold the drag loop, and every click after it, until some later mouse-up. So the loop also watches the
    /// button: a press that had the left button down ends `releaseGrace` after it is up with no mouse-up seen. A press
    /// that never showed the button down (input posted into the app's queue leaves the HID state alone, and a quick
    /// click is already up when the loop starts) ends after `quietLimit` without any event. Either way it ends like
    /// Esc: nothing is dropped where the pointer only happened to be.
    static let releaseGrace: CFTimeInterval = 0.25
    static let quietLimit: CFTimeInterval = 10
    static var leftButtonDown: Bool {
        #if AIRC_TESTING
        if let f = testLeftButtonDown { return f() }
        #endif
        return NSEvent.pressedMouseButtons & 1 != 0
    }
    #if AIRC_TESTING
    /// Checks stand in for the HID button state (a posted press can't set it).
    static var testLeftButtonDown: (() -> Bool)?
    /// How many presses ended without their mouse-up.
    static var releasesLost = 0
    #endif
    static let edgeWidth: CGFloat = 14

    /// The Space a drag at `x` (root coordinates) pages to after the dwell: -1 the previous, 1 the next, 0 none.
    static func edgeSide(at x: CGFloat, sidebar visible: NSRect, onRight: Bool) -> Int {
        let x = x - visible.minX, width = visible.width, ew = edgeWidth
        if onRight { return x > width - ew ? 1 : (x < ew && x > -2 * ew) ? -1 : 0 }
        return x < ew ? -1 : (x > width - ew && x < width + 2 * ew) ? 1 : 0
    }

    /// `shownBefore`: the tab on screen before the press showed this one; a drag over the page brings it back, and the
    /// drop splits it with the dragged tab (SV-1).
    /// Runs the press until its release; true when it became a drag (or was cancelled with Esc), false for a click.
    @discardableResult
    func beginPossibleDrag(entry: SidebarEntry, row: SidebarRowView, event: NSEvent, shownBefore: String? = nil) -> Bool {
        guard let window, let c = controller else { return false }
        let start = convert(event.locationInWindow, from: nil)
        var dragging = false
        var ghost: CALayer?
        // The ghost floats over the whole window in its own top-most view, so it is above every row on screen and in
        // captures (a sublayer of the paged sidebar was drawn under the rows and offset by `render(in:)`).
        var overlay: NSView?
        var grabOffset = CGPoint.zero
        var destination: DropDestination?
        // Q03: the place the drop would go when the last reorder tap came (the first one is where the drag started).
        var tappedDestination: DropDestination?
        /// SV-1: over the page instead (Arc 101: drag a tab into the middle of the screen for a Split View).
        var pageZone: SplitDropZone?
        var showedUnder = false
        // The page the pointer is over: this one, or a neighbour after edge paging.
        var target: SpacePageView = self
        var edge: (side: Int, since: CFTimeInterval)?
        var copying = NSEvent.modifierFlags.contains(.option)
        let source: DragSource
        switch entry {
        case .today(let t): source = .tab(t.id)
        case .split(let x, _): source = .split(x.id)
        default: source = .item(entry.item!.id)
        }
        // SB-36: a row of a multi-selection carries the whole selection, in display order.
        let group: [String] = selection.count > 1 && selection.contains(entry.id) ? selection : [entry.id]
        let sources: [DragSource] = group.count > 1 ? group.compactMap { id in
            if c.store.item(id) != nil { return .item(id) }
            if c.store.split(id) != nil { return .split(id) }
            return c.store.tab(id) != nil ? .tab(id) : nil
        } : [source]
        let groupHasFolder = sources.contains { s in
            if case .item(let id) = s { return c.store.item(id)?.kind == .folder }
            return false
        }
        let groupRows = group.compactMap { rows[$0] }
        // SB-35: past the window's edge, the drag can leave it (Sidebar/TabDragOut.swift).
        let out = TabDragOut(controller: c, source: source, entry: entry, sources: sources, carriesFolder: groupHasFolder,
                             pressInWindow: event.locationInWindow, shownBefore: shownBefore)
        var lastPoint = event.locationInWindow
        var cancelled = false
        func setCursor() { (copying ? NSCursor.dragCopy : NSCursor.arrow).set() }
        c.dragsInProgress += 1
        defer { c.dragsInProgress -= 1 }
        var buttonSeenDown = Self.leftButtonDown
        var buttonUpSince: CFTimeInterval?
        var lastEvent = CACurrentMediaTime()
        tracking: while true {
            // Polls every 50 ms, so a pointer resting at the edge still pages.
            let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown, .flagsChanged],
                                     until: Date().addingTimeInterval(0.05), inMode: .eventTracking, dequeue: true)
            let now = CACurrentMediaTime()
            if e != nil { lastEvent = now }
            if e?.type != .leftMouseUp {
                // The release that never came (releaseGrace, quietLimit above).
                if Self.leftButtonDown {
                    buttonSeenDown = true
                    buttonUpSince = nil
                } else if buttonSeenDown {
                    if buttonUpSince == nil { buttonUpSince = now }
                }
                let lost = buttonSeenDown ? buttonUpSince.map { now - $0 >= Self.releaseGrace } ?? false
                                          : now - lastEvent >= Self.quietLimit
                if lost {
                    #if AIRC_TESTING
                    Self.releasesLost += 1
                    #endif
                    destination = nil
                    pageZone = nil
                    cancelled = true
                    break tracking
                }
            }
            switch e?.type {
            case .flagsChanged?:
                copying = e!.modifierFlags.contains(.option)
                if dragging { setCursor() }
            case .keyDown? where e!.keyCode == 53:  // Esc cancels
                destination = nil
                pageZone = nil
                cancelled = true
                break tracking
            case .leftMouseUp?:
                copying = e!.modifierFlags.contains(.option)
                lastPoint = e!.locationInWindow
                break tracking
            case .leftMouseDragged?:
                let e = e!
                let p = target.convert(e.locationInWindow, from: nil)
                if !dragging {
                    let q = convert(e.locationInWindow, from: nil)
                    guard hypot(q.x - start.x, q.y - start.y) > AircSpacing.xs else { continue }
                    dragging = true
                    row.isPressed = false
                    if case .folder(let item, _) = entry {
                        // The press already toggled the folder; put it back as it was.
                        c.toggleFolder(item.id)
                    }
                    let g = makeGhost(of: row, count: sources.count)
                    ghost = g
                    let rowOrigin = row.convert(NSPoint.zero, to: self)
                    // The ghost is centred on the row it lifts (its height is the row pitch, the row's may differ).
                    grabOffset = CGPoint(x: start.x - rowOrigin.x,
                                         y: start.y - rowOrigin.y + (g.bounds.height - row.bounds.height) / 2)
                    let o = FlippedView(frame: c.root.bounds)
                    o.wantsLayer = true
                    c.root.addSubview(o)
                    o.layer?.addSublayer(g)
                    overlay = o
                    out?.lift(ghost: g, overlay: o, grab: grabOffset)
                    row.alphaValue = 0.35
                    groupRows.forEach { $0.alphaValue = 0.35 }
                    setCursor()
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if let overlay {
                    let w = overlay.convert(e.locationInWindow, from: nil)
                    ghost?.frame.origin = CGPoint(x: w.x - grabOffset.x, y: w.y - grabOffset.y)
                }
                CATransaction.commit()
                lastPoint = e.locationInWindow
                if out?.update(windowPoint: e.locationInWindow) == true {
                    // Outside the window: nothing in it is a drop target until the pointer comes back.
                    target.hideDropIndicator()
                    c.hideSplitDropPreview()
                    destination = nil
                    pageZone = nil
                    edge = nil
                    continue
                }
                let rootPoint = c.root.convert(e.locationInWindow, from: nil)
                if sources.count == 1, case .tab(let dragged) = source, let under = shownBefore, under != dragged,
                   c.shownTabID == dragged, c.store.tab(under) != nil, c.card.frame.contains(rootPoint), !c.sidebar.frame.contains(rootPoint) {
                    // Over the page: the page that was there comes back under the pointer, ready to split.
                    c.show(under, focus: false)
                    showedUnder = true
                }
                pageZone = sources.count == 1 ? c.splitDropZone(for: source, at: rootPoint) : nil
                if pageZone != nil {
                    target.hideDropIndicator()
                    destination = nil
                } else {
                    destination = target.dropDestination(at: p, source: source, entry: entry, carriesFolder: groupHasFolder)
                    // SB-36: a selection lands in a list, never in a split.
                    if sources.count > 1, case .split? = destination { destination = nil; target.hideDropIndicator() }
                }
                // Arc's "Haptic feedback when reordering tabs": a tap each time the drop moves to another place.
                if let d = destination, d != tappedDestination {
                    if tappedDestination != nil { AppPersonalization.reorderStep() }
                    tappedDestination = d
                }
                // The edge of the sidebar as it shows in the window (not a page's, which may still be sliding in). The
                // left edge pages to the previous Space and the right one to the next on either side (WIN-5); the
                // inner edge's zone reaches a little over the page.
                let visible = c.sidebar.convert(c.sidebar.bounds, to: c.root).intersection(c.root.bounds)
                let side = Self.edgeSide(at: c.root.convert(e.locationInWindow, from: nil).x, sidebar: visible, onRight: c.sidebarOnRight)
                if side == 0 { edge = nil } else if edge?.side != side { edge = (side, CACurrentMediaTime()) }
            default:
                break
            }
            // Edge paging: after the dwell, the neighbouring Space comes in and the drag carries on there.
            if dragging, let ed = edge, CACurrentMediaTime() - ed.since >= Self.edgeDwell {
                let spaces = c.windowSpaces
                if let i = spaces.firstIndex(where: { $0.id == target.spaceID }), spaces.indices.contains(i + ed.side) {
                    let next = spaces[i + ed.side].id
                    target.hideDropIndicator()
                    destination = nil
                    c.switchToSpace(next, animated: true)
                    if let page = c.pageView(for: next) { target = page }
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                // Another dwell pages again.
                edge = (ed.side, CACurrentMediaTime() + Self.edgeDwell)
            }
        }
        NSCursor.arrow.set()
        c.hideSplitDropPreview()
        row.isPressed = false
        row.alphaValue = 1
        groupRows.forEach { $0.alphaValue = 1 }
        ghost?.removeFromSuperlayer()
        overlay?.removeFromSuperview()
        hideDropIndicator()
        if target !== self { target.hideDropIndicator() }
        // Released (or Esc) outside the window: a new window, or another one (TabDragOut).
        if dragging, out?.finish(drop: !cancelled, windowPoint: lastPoint) == true {
            if sources.count > 1 { clearSelection() }
            return true
        }
        // A plain click (no drag) on a row of the multi-selection leaves just that row, as everywhere else.
        if !dragging, sources.count > 1 { clearSelection() }
        // P19a: rows let go over an Easel on screen become link cards on it (Easels/EaselDrops.swift).
        if dragging, !cancelled, pageZone == nil, c.dropRowsOnEasel(sources, windowPoint: lastPoint) { return true }
        if dragging, let pageZone, case .tab(let id) = source {
            c.dropOnPage(id, zone: pageZone)
        } else if showedUnder, case .tab(let id) = source, c.store.tab(id) != nil {
            // Not dropped on the page after all: the dragged tab shows again, as its press showed it.
            c.show(id, focus: false)
        }
        if dragging, pageZone == nil, let destination {
            if sources.count > 1 {
                if copying { c.performCopy(sources, to: destination) } else { c.performDrop(sources, to: destination) }
                clearSelection()
            } else if copying {
                c.performCopy(source, to: destination)
            } else {
                c.performDrop(source, to: destination)
            }
        }
        return dragging || cancelled
    }

    /// The dragged row, lifted (design.md §7 "Drag ghost"): AircDragGhostLayer, built from the row's data on an opaque
    /// plate, so no text shows through and nothing is drawn from a capture.
    /// `count` > 1: a multi-selection; the ghost carries how many rows it holds in a badge at its top right.
    private func makeGhost(of row: SidebarRowView, count: Int = 1) -> CALayer {
        let isTile = row is FavoriteTileView
        let scale = window?.backingScaleFactor ?? 2
        let g = AircDragGhostLayer(kind: isTile ? .tile : .row, width: row.bounds.width, theme: palette.resolved, scale: scale)
        g.configure(title: row.dragTitle, favicon: row.dragFavicon)
        if count > 1 {
            let theme = palette.resolved
            let text = CATextLayer()
            text.string = NSAttributedString(string: "\(count)", attributes: [
                .font: AircFont.caption.weight(.semibold).appFont, .foregroundColor: theme.background.nsColor])
            text.alignmentMode = .center
            text.contentsScale = scale
            let w = max(18, CGFloat("\(count)".count) * 7 + 10)
            let badge = CALayer()
            badge.frame = CGRect(x: g.bounds.width - w + 4, y: -6, width: w, height: 18)
            badge.cornerRadius = 9
            badge.backgroundColor = theme.text.nsColor.cgColor
            text.frame = CGRect(x: 0, y: 2, width: w, height: 15)
            badge.addSublayer(text)
            g.addSublayer(badge)
        }
        return g
    }

    /// SV-1: a split's pane dragged by its handle (WindowController.dragPaneOut), at a window point: where it would land
    /// in this sidebar, with the drop line or column; nil, and nothing shown, when the pointer isn't over the sidebar.
    func paneDropDestination(_ tabID: String, at windowPoint: NSPoint) -> DropDestination? {
        guard let c = controller, let t = c.store.tab(tabID),
              c.sidebar.frame.contains(c.root.convert(windowPoint, from: nil)) else { hideDropIndicator(); return nil }
        return dropDestination(at: convert(windowPoint, from: nil), source: .tab(tabID), entry: .today(t))
    }

    func endPaneDrag() { hideDropIndicator() }

    func hideDropIndicator() {
        dropLine.isHidden = true
        dropRing.isHidden = true
        highlightedFolder?.isHovered = false
        highlightedFolder = nil
    }

    /// Shows the 2 pt drop line (with its 8 pt ring) at `y` in page coordinates.
    private func showDropLine(y: CGFloat, x: CGFloat, width: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropLine.backgroundColor = palette.dropLine.cgColor
        dropRing.borderColor = palette.dropLine.cgColor
        dropLine.frame = NSRect(x: x + AircSpacing.s, y: y - 1, width: max(0, width - AircSpacing.s), height: 2)
        dropRing.frame = NSRect(x: x, y: y - AircSpacing.s / 2, width: AircSpacing.s, height: AircSpacing.s)
        dropLine.isHidden = false
        dropRing.isHidden = false
        CATransaction.commit()
    }

    private func showDropColumn(x: CGFloat, y: CGFloat, height: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropLine.backgroundColor = palette.dropLine.cgColor
        dropLine.frame = NSRect(x: x - 1, y: y, width: 2, height: height)
        dropLine.isHidden = false
        dropRing.isHidden = true
        CATransaction.commit()
    }

    /// The Favorite split whose tile is under `p` (page coordinates), with the tile's frame there.
    private func favoriteSplitTile(at p: NSPoint) -> (item: Item, frame: NSRect)? {
        for t in tiles.values where !t.isHidden {
            guard let i = t.item, i.kind == .split else { continue }
            let f = favorites.convert(t.frame, to: self)
            if f.contains(p) { return (i, f) }
        }
        return nil
    }

    /// Where a drop at `p` (page coordinates) lands, and draws the indicator for it.
    /// `carriesFolder`: a dragged multi-selection holds a folder (it can't go into Favorites or Today either).
    func dropDestination(at p: NSPoint, source: DragSource, entry: SidebarEntry, carriesFolder: Bool = false) -> DropDestination? {
        guard let c = controller else { return nil }
        let store = c.store
        let profileID = store.profile(ofSpace: spaceID).id
        highlightedFolder?.isHovered = false
        highlightedFolder = nil
        let isFolder: Bool = carriesFolder || { if case .folder = entry { return true }; return false }()

        // Above the Space name: Favorites.
        if p.y < header.frame.midY {
            if isFolder { hideDropIndicator(); return nil }
            // SV-2: a tab onto the middle of a Favorite split's tile joins it as one more pane, as on a pinned split's
            // row: the tile's left or right half puts it first or last. The tile's outer quarters still place the tab
            // between Favorites; a full split takes no more.
            if case .tab(let dragged) = source, let hit = favoriteSplitTile(at: p), abs(p.x - hit.frame.midX) < hit.frame.width / 4,
               store.splitItem(ofPane: store.tab(dragged)?.itemID)?.id != hit.item.id,
               store.panes(ofSplitItem: hit.item.id).count < Split.maxPanes,
               store.tab(dragged)?.profileID == profileID {
                let f = hit.frame, leading = p.x < f.midX
                if let tile = tiles[hit.item.id] { tile.isHovered = true; highlightedFolder = tile }
                showDropColumn(x: leading ? f.minX + 6 : f.maxX - 6, y: f.minY + 6, height: f.height - 12)
                return .split(spaceID: spaceID, target: hit.item.id, leading: leading)
            }
            let favs = store.favorites(ofProfile: profileID)
            let alreadyFavorite = entry.item?.isFavorite == true
            if !alreadyFavorite && favs.count >= SpacesStore.maxFavorites { hideDropIndicator(); return nil }
            let gridOrigin = favorites.frame.origin
            if favs.isEmpty {
                showDropLine(y: header.frame.minY - 2, x: AircMetrics.Sidebar.inset, width: bounds.width - 2 * AircMetrics.Sidebar.inset)
                return .favorites(profileID: profileID, index: 0)
            }
            let layout = FavoritesGrid.layout(count: favs.count, width: Double(favorites.frame.width))
            let local = CGPoint(x: p.x - gridOrigin.x, y: p.y - gridOrigin.y)
            let rowIndex = max(0, min(layout.rows - 1, Int(local.y / CGFloat(FavoritesGrid.tileHeight + FavoritesGrid.gap))))
            let colF = local.x / CGFloat(layout.tileWidth + FavoritesGrid.gap)
            let col = max(0, min(layout.columns, Int(colF.rounded())))
            let index = min(favs.count, rowIndex * layout.columns + col)
            let slot = FavoritesGrid.frame(index: min(index, favs.count - 1), layout: layout)
            let x = index >= favs.count && index % layout.columns != 0
                ? gridOrigin.x + CGFloat(slot.x + slot.w) + 4 : gridOrigin.x + CGFloat(FavoritesGrid.frame(index: index, layout: layout).x) - 4
            showDropColumn(x: x, y: gridOrigin.y + CGFloat(slot.y), height: CGFloat(FavoritesGrid.tileHeight))
            return .favorites(profileID: profileID, index: index)
        }

        // In the list.
        let lp = list.convert(p, from: self)
        let listToPage = { (y: CGFloat) -> CGFloat in self.convert(NSPoint(x: 0, y: y), from: self.list).y }
        let pinnedRoots = store.pinnedRoots(ofSpace: spaceID)
        var pinnedEntries: [(SidebarEntry, NSRect)] = []
        let todayIndex = 0
        var todayFrames: [NSRect] = []
        var todayEntries: [(SidebarEntry, NSRect)] = []
        var dividerFrame = NSRect.zero
        for (id, model) in order {
            guard let frame = rowFrames[id] else { continue }
            switch model {
            case .entry(let e):
                switch e {
                case .today, .split: todayFrames.append(frame); todayEntries.append((e, frame))
                case .folder(let f, _) where f.isTodayFolder: todayFrames.append(frame); todayEntries.append((e, frame))
                default: pinnedEntries.append((e, frame))
                }
            case .divider: dividerFrame = frame
            default: break
            }
        }
        _ = todayIndex
        _ = todayFrames

        // Today section: below the divider. Folders go there too, as Today folders (AircKit's TodayFolders.swift).
        if lp.y > dividerFrame.midY {
            let isRow: (SidebarEntry) -> Bool = { if case .folder = $0 { return false }; return true }
            // SV-1: a Today tab onto the middle of a Today row (a tab or a split): a split. The row's left or right half
            // puts the dragged tab first or last (Arc ref §2.11).
            if case .tab(let dragged) = source, !carriesFolder, store.tab(dragged)?.isToday == true,
               let (e, f) = todayEntries.first(where: { lp.y >= $0.1.minY && lp.y < $0.1.maxY }), isRow(e), abs(lp.y - f.midY) < f.height / 4,
               e.id != dragged, e.split?.tabIDs.contains(dragged) != true, (e.split?.tabIDs.count ?? 1) < Split.maxPanes {
                let leading = lp.x < f.midX
                if let row = rows[e.id] { row.isHovered = true; highlightedFolder = row }
                let inset = AircMetrics.Sidebar.inset + 6
                showDropColumn(x: leading ? inset : bounds.width - inset, y: listToPage(f.minY) + 6, height: f.height - 12)
                return .split(spaceID: spaceID, target: e.id, leading: leading)
            }
            return todayDropDestination(at: lp, entries: todayEntries, dragged: entry, isFolder: isFolder, listToPage: listToPage,
                                        below: rows["newtab"]?.frame.maxY ?? dividerFrame.maxY)
        }

        // Pinned section.
        func siblingIndex(_ item: Item) -> Int {
            store.children(of: item.container, parent: item.parentID).firstIndex(where: { $0.id == item.id }) ?? 0
        }
        func depthOf(_ e: SidebarEntry) -> Int {
            switch e {
            case .pinned(_, let d, _), .folder(_, let d): d
            default: 0
            }
        }
        for (e, f) in pinnedEntries where lp.y >= f.minY && lp.y < f.maxY {
            guard let item = e.item else { continue }
            let d = CGFloat(depthOf(e)) * AircMetrics.Row.folderIndent
            // SV-2: a tab onto the middle of a pinned split's row joins it as one more pane, up to the pane limit; the
            // row's left or right half puts it first or last, as on a Today split. (Arc's own behaviour here isn't
            // recorded; a full split takes no more and the drop goes between rows.)
            if item.kind == .split, case .tab(let dragged) = source, !carriesFolder, abs(lp.y - f.midY) < f.height / 4,
               store.splitItem(ofPane: store.tab(dragged)?.itemID)?.id != item.id,
               store.panes(ofSplitItem: item.id).count < Split.maxPanes,
               store.tab(dragged)?.profileID == store.profile(ofSpace: spaceID).id {
                let leading = lp.x < f.midX
                if let row = rows[item.id] { row.isHovered = true; highlightedFolder = row }
                let inset = AircMetrics.Sidebar.inset + 6
                showDropColumn(x: leading ? inset : bounds.width - inset, y: listToPage(f.minY) + 6, height: f.height - 12)
                return .split(spaceID: spaceID, target: item.id, leading: leading)
            }
            // Onto a folder (middle half): into it.
            if case .folder = e, abs(lp.y - f.midY) < f.height / 4, item.id != entry.item?.id {
                if let row = rows[item.id] { row.isHovered = true; highlightedFolder = row }
                hideDropLineOnly()
                let count = store.children(of: item.container, parent: item.id).count
                return .pinned(spaceID: spaceID, parentID: item.id, index: count)
            }
            if lp.y < f.midY {
                showDropLine(y: listToPage(f.minY), x: AircMetrics.Sidebar.inset + d, width: bounds.width - 2 * AircMetrics.Sidebar.inset - d)
                return .pinned(spaceID: spaceID, parentID: item.parentID, index: siblingIndex(item))
            }
            if case .folder = e, !item.isCollapsed {
                showDropLine(y: listToPage(f.maxY), x: AircMetrics.Sidebar.inset + d + AircMetrics.Row.folderIndent,
                             width: bounds.width - 2 * AircMetrics.Sidebar.inset - d - AircMetrics.Row.folderIndent)
                return .pinned(spaceID: spaceID, parentID: item.id, index: 0)
            }
            showDropLine(y: listToPage(f.maxY), x: AircMetrics.Sidebar.inset + d, width: bounds.width - 2 * AircMetrics.Sidebar.inset - d)
            return .pinned(spaceID: spaceID, parentID: item.parentID, index: siblingIndex(item) + 1)
        }
        // Between the last pinned row and the divider (or an empty pinned section).
        let y = pinnedEntries.last?.1.maxY ?? 0
        showDropLine(y: listToPage(max(y, 0)), x: AircMetrics.Sidebar.inset, width: bounds.width - 2 * AircMetrics.Sidebar.inset)
        return .pinned(spaceID: spaceID, parentID: nil, index: pinnedRoots.count)
    }

    private func hideDropLineOnly() {
        dropLine.isHidden = true
        dropRing.isHidden = true
    }

    /// Where a drop at `lp` (list coordinates) lands in Today, with its drop line: before or after the row under it, in
    /// that row's folder (or Today's top level); into a Today folder over the middle of its row, or at the top of an
    /// open one below it. A folder never goes into itself. Below every row: the end of Today.
    private func todayDropDestination(at lp: NSPoint, entries: [(SidebarEntry, NSRect)], dragged: SidebarEntry, isFolder: Bool,
                                      listToPage: (CGFloat) -> CGFloat, below: CGFloat) -> DropDestination? {
        guard let store = controller?.store else { return nil }
        let inset = AircMetrics.Sidebar.inset, indent = AircMetrics.Row.folderIndent
        let draggedFolder = isFolder ? dragged.item?.id : nil
        func parent(_ e: SidebarEntry) -> String? {
            switch e {
            case .folder(let f, _): f.parentID
            case .today(let t): store.shownTodayFolderID(of: t)
            default: nil
            }
        }
        func siblings(_ p: String?) -> [SidebarEntry] { p.map { store.todayFolderContents($0) } ?? store.todayRootRows(ofSpace: spaceID) }
        func index(_ e: SidebarEntry) -> Int { siblings(parent(e)).firstIndex { $0.id == e.id } ?? 0 }
        func depth(_ e: SidebarEntry) -> Int {
            switch e {
            case .folder(_, let d): d
            case .today(let t): store.todayDepth(ofTab: t.id)
            default: 0
            }
        }
        func refused(_ p: String?) -> Bool { draggedFolder.map { d in p.map { store.isFolderAncestorOrSelf(d, of: $0) } ?? false } ?? false }
        func at(_ p: String?, _ i: Int) -> DropDestination { p.map { .todayFolder(folderID: $0, index: i) } ?? .today(spaceID: spaceID, index: i) }
        func line(_ y: CGFloat, depth d: Int) {
            let x = CGFloat(d) * indent
            showDropLine(y: listToPage(y), x: inset + x, width: bounds.width - 2 * inset - x)
        }
        // The row under the pointer, or the first one below it (the pointer is in the gap above it).
        guard let (e, f) = entries.first(where: { lp.y < $0.1.maxY }) else {
            line(entries.last?.1.maxY ?? below, depth: 0)
            return .today(spaceID: spaceID, index: store.todayRootRows(ofSpace: spaceID).count)
        }
        if case .folder(let folder, _) = e, lp.y >= f.minY, abs(lp.y - f.midY) < f.height / 4, folder.id != dragged.item?.id, !refused(folder.id) {
            if let row = rows[folder.id] { row.isHovered = true; highlightedFolder = row }
            hideDropLineOnly()
            return .todayFolder(folderID: folder.id, index: store.todayFolderContents(folder.id).count)
        }
        if lp.y < f.midY {
            guard !refused(parent(e)) else { hideDropIndicator(); return nil }
            line(f.minY, depth: depth(e))
            return at(parent(e), index(e))
        }
        if case .folder(let folder, let d) = e, !folder.isCollapsed, !refused(folder.id) {
            line(f.maxY, depth: d + 1)
            return .todayFolder(folderID: folder.id, index: 0)
        }
        guard !refused(parent(e)) else { hideDropIndicator(); return nil }
        line(f.maxY, depth: depth(e))
        return at(parent(e), index(e) + 1)
    }
}

extension SpacePageView.RowModel {
    var isEntry: Bool { if case .entry = self { return true }; return false }
}
