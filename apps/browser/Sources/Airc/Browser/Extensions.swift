// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import AircDesign
import AircKit
import SwiftUI

/// One extension of the current Space's profile and its toolbar action on the shown page (engine/PASS7.md).
struct ExtensionAction: Identifiable, Equatable {
    let id: String
    let name: String
    /// The action's title for this page (its tooltip and accessibility label), else the extension's name.
    var title: String
    var icon: NSImage?
    var badge: String
    var badgeColor: NSColor?
    var badgeTextColor: NSColor?
    /// Turned on in chrome://extensions.
    var isEnabled: Bool
    /// The action runs on this page (Chrome greys it out on pages extensions can't touch, like the Web Store).
    var isActive: Bool
    /// Why no extension runs on this page (a WebKit page of the Chromium build), for its tooltip and the list.
    var unavailable: String?
    /// Its options page, when the engine says (`optionsURL`, engine change queued by extaccess); else Settings…
    /// opens its row on chrome://extensions, which links its options.
    var optionsURL: URL? = nil

    static func color(_ hex: Any?) -> NSColor? {
        guard let s = hex as? String, let c = RGBA(hex: s.hasPrefix("#") ? String(s.dropFirst()) : s) else { return nil }
        return c.nsColor
    }
}

/// Extension toolbar actions (engine/PASS7.md "Extension UI request"). Pinned, enabled actions draw in the URL field
/// while the sidebar is hovered, with their badge, or, while the toolbar shows (⇧⌘D, Arc's way to move them to the
/// top right), at the toolbar's trailing end, always visible; the same buttons in the same order either way. A click
/// presents the action's popup under its button (the core performs the action itself, so it is never executed first),
/// lined up as Chrome's: trailing edges together for a button in the window's right half (the toolbar, a sidebar on the
/// right), leading edges otherwise. ⌘E and the puzzle button list every extension of this Space's profile with a pin
/// toggle, then Manage Extensions… and Chrome Web Store…. Pins are per profile, on this Mac. Everything is queried when
/// it's about to show (hover, the list opening, after a click, a moment after the toolbar's page changes); nothing polls.
extension WindowController {
    var currentProfileID: String { store.profile(ofSpace: currentSpaceID).id }

    /// The current profile's extensions with their action state on the shown page (never a page of another window
    /// or profile).
    func extensionActions() -> [ExtensionAction] {
        guard let engine = app?.engine, let profile = profiles.engineProfile(for: currentProfileID) else { return [] }
        var installed = engine.installedExtensions(for: profile)
        #if AIRC_TESTING
        // Marketing shots list only their made-up extensions (a build Mac can have real ones installed system-wide).
        if let only = ExtensionTesting.onlyIDs { installed = installed.filter { only.contains($0["id"] as? String ?? "") } }
        #endif
        guard !installed.isEmpty else { return [] }
        let ids = installed.compactMap { $0["id"] as? String }
        let page = shownTabID.flatMap { id in store.tab(id)?.profileID == currentProfileID ? engineTab(for: id) : nil }
        let unavailable = extensionsUnavailable(on: page)
        let states = unavailable == nil ? page.map { engine.extensionActions(ids, for: $0) } ?? [:] : [:]
        return installed.compactMap { e in
            guard let id = e["id"] as? String else { return nil }
            let s = states[id] ?? [:]
            let name = e["name"] as? String ?? id
            let title = (s["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name
            return ExtensionAction(id: id, name: name, title: title, icon: engine.extensionActionIcon(s),
                                   badge: s["badgeText"] as? String ?? "", badgeColor: ExtensionAction.color(s["badgeColor"]),
                                   badgeTextColor: ExtensionAction.color(s["badgeTextColor"]),
                                   isEnabled: e["enabled"] as? Bool ?? true,
                                   isActive: unavailable == nil && s["enabled"] as? Bool ?? (page != nil), unavailable: unavailable,
                                   optionsURL: (e["optionsURL"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) })
        }
    }

    /// "Extensions don't run on Spotify": a page in Safari's engine (docs/user/protected-media.md) has none of
    /// Chromium's extensions. Nil where they run.
    func extensionsUnavailable(on page: EngineTab?) -> String? {
        guard let page, ProtectedMedia.isWebKitPage(page) else { return nil }
        let name = ProtectedMedia.shared.service(of: page.url) ?? page.url.map { URLRules.displayHost($0.absoluteString) } ?? ""
        return name.isEmpty ? "Extensions don't run on this page" : "Extensions don't run on \(name)"
    }

    var pinnedExtensionIDs: [String] { app?.settings.values.pinnedExtensions[currentProfileID] ?? [] }

    func setExtension(_ id: String, pinned: Bool) {
        guard let settings = app?.settings else { return }
        var ids = settings.values.pinnedExtensions[currentProfileID] ?? []
        ids.removeAll { $0 == id }
        if pinned { ids.append(id) }
        settings.values.pinnedExtensions[currentProfileID] = ids
        refreshExtensionButtons()
    }

    /// The pinned actions, fresh from the engine, in pin order: in the toolbar while it shows (the URL field then has
    /// none), else in the URL field.
    func refreshExtensionButtons() {
        let pinned = pinnedExtensionIDs
        let all = extensionActions()
        let actions = pinned.compactMap { id in all.first { $0.id == id && $0.isEnabled } }
        PasswordManagerOffer.consider(in: self, actions: all)
        let field = pageView(for: currentSpaceID)?.urlField
        // extaccess: the puzzle stays in the URL field once the profile has an extension that's on (the toolbar has its
        // own). Only off ones (e.g. one a Mac app installed for every browser, never turned on): on hover, as with none.
        field?.hasExtensions = all.contains(where: \.isEnabled) && pageToolbar == nil
        ToolbarExtensions.enabledByProfile[currentProfileID] = all.contains(where: \.isEnabled)
        if let toolbar = pageToolbar {
            toolbar.setExtensions(actions)
            field?.setExtensions([])
        } else {
            field?.setExtensions(actions)
        }
    }

    /// The toolbar's actions again a moment after its page or Space changed (badges, greyed out), once for a burst.
    func scheduleToolbarExtensionsRefresh() {
        guard pageToolbar != nil else { return }
        scheduleExtensionsRefresh()
    }

    /// extaccess: the URL field's pins and puzzle show without hover now, so they follow the shown page and Space
    /// like the toolbar's: asked again a moment after the Space, page, address or load state changed, once for a
    /// burst. Loading progress alone doesn't ask (the key below stays the same).
    /// extrefresh (release092): never while the shown page loads, and not at all for a profile whose last answer had
    /// no extension that's on. Asking the engine for every action state and icon 150 ms into each page load put
    /// main-thread work inside link launch -> first paint (signed linkpaint +0.10/+0.15 s warm vs 0.1.79). The answer
    /// comes at load end instead, which also changes the key below. Hover, ⌘E, a pin, an install or Turn On/Off ask
    /// directly (refreshExtensionButtons), so a newly enabled extension still shows. AIRC_EXTREFRESH_OLD=1 restores
    /// 7d8c3eb0's behaviour, for A/B timings only.
    func scheduleExtensionsRefresh() {
        guard app?.engine.supportsExtensions == true else { return }
        let old = ToolbarExtensions.oldRefresh
        let page = shownTabID.flatMap { engineTab(for: $0) }
        if !old {
            if page?.isLoading == true { return }
            if ToolbarExtensions.enabledByProfile[currentProfileID] == false, pageToolbar == nil { return }
        }
        let state = "\(currentSpaceID)|\(shownTabID ?? "")|\(page?.url?.absoluteString ?? "")|\(page?.isLoading ?? false)|\(pageToolbar != nil)"
        let key = ObjectIdentifier(self)
        guard ToolbarExtensions.lastState[key] != state, !ToolbarExtensions.pending.contains(key) else { return }
        ToolbarExtensions.pending.insert(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            ToolbarExtensions.pending.remove(key)
            guard let self else { return }
            let page = self.shownTabID.flatMap { self.engineTab(for: $0) }
            // A load that started in the meantime: its end asks again (the key isn't recorded, so it differs).
            if !old, page?.isLoading == true { return }
            ToolbarExtensions.lastState[key] = "\(self.currentSpaceID)|\(self.shownTabID ?? "")|\(page?.url?.absoluteString ?? "")|\(page?.isLoading ?? false)|\(self.pageToolbar != nil)"
            self.refreshExtensionButtons()
        }
    }

    /// Where ⌘E's list and an unpinned action's popup anchor: the toolbar's puzzle while the toolbar shows.
    var extensionsListAnchor: (view: NSView, rect: NSRect)? {
        if let toolbar = pageToolbar, toolbar.window != nil {
            // Laid out now: right after ⇧⌘D its buttons have no frames until the next pass, and a popover won't
            // show from an empty rect.
            toolbar.layoutSubtreeIfNeeded()
            return (toolbar.puzzle, toolbar.puzzle.bounds)
        }
        guard let field = pageView(for: currentSpaceID)?.urlField, field.window != nil, !sidebarHidden else { return nil }
        // extaccess: under the puzzle when it shows (a popover from the whole field pointed at its middle).
        field.layoutSubtreeIfNeeded()
        if let puzzle = field.visiblePuzzle { return (puzzle, puzzle.bounds) }
        return (field, field.bounds)
    }

    /// An action's anchor: its pinned button (toolbar or URL field), else where the list opens.
    func extensionAnchor(for id: String) -> (view: NSView, rect: NSRect)? {
        if let toolbar = pageToolbar, toolbar.window != nil { return toolbar.extensionAnchor(for: id) }
        guard let field = pageView(for: currentSpaceID)?.urlField, field.window != nil else { return nil }
        return (field, field.extensionAnchor(for: id))
    }

    /// Runs an action: its popup opens anchored on `rect` of `view` (inside this window). False: no popup (an action
    /// without one has run).
    @discardableResult
    func runExtension(_ id: String, anchor view: NSView, rect: NSRect) -> Bool {
        guard let engine = app?.engine, let tabID = shownTabID, store.tab(tabID)?.profileID == currentProfileID,
              let page = engineTab(for: tabID) else {
            showToast("Open a page to use this extension")
            return false
        }
        if let why = extensionsUnavailable(on: page) {
            showToast(why)
            return false
        }
        let before = Set((window.childWindows ?? []).map(ObjectIdentifier.init))
        let anchor = rect.intersection(view.bounds)
        let shown = engine.presentExtensionAction(id, for: page, anchorRect: anchor, in: view)
        if shown, let panel = (window.childWindows ?? []).last(where: { $0 is NSPanel && !before.contains(ObjectIdentifier($0)) }) {
            alignExtensionPopup(panel, under: window.convertToScreen(view.convert(anchor, to: nil)))
        }
        // The action may change its badge.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshExtensionButtons() }
        return shown
    }

    func closeExtensionPopup() { app?.engine.closeExtensionPopup(in: engineWindow) }

    /// The popup under its button as Chrome places it: its content's top at the button's bottom; its trailing edge on
    /// the button's when the button is in the window's right half (the toolbar's top right, a sidebar on the right, full
    /// screen), else its leading edge on the button's; kept on the window's screen. (The engine puts the leading edge
    /// on the button's always, which leaves a toolbar popup hanging past the window.)
    func alignExtensionPopup(_ panel: NSWindow, under anchor: NSRect) {
        #if canImport(AircCore)
        ExtensionPopupPanel.align(panel, under: anchor, in: window)
        #endif
    }

    /// ⌘E, the puzzle and the Command Bar's "Extensions": every extension of this profile, each with its pin and a
    /// menu (on/off, settings, remove), under the toolbar's puzzle while the toolbar shows, else under the URL field's.
    /// With none yet, how to get some (extaccess).
    func showExtensions() {
        guard let anchor = extensionsListAnchor else { return showExtensionsMenu() }
        extensionsPopover?.close()
        let ui = currentPalette.resolved
        let actions = extensionActions()
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        p.appearance = NSAppearance(named: ui.isDark ? .darkAqua : .aqua)
        let list = ExtensionsList(actions: actions, pinned: Set(pinnedExtensionIDs),
                                  profileName: store.profile(ofSpace: currentSpaceID).name,
                                  engineRunsExtensions: app?.engine.supportsExtensions == true,
                                  note: extensionsListNote(),
                                  pinPlace: pageToolbar != nil ? "the toolbar" : "the URL field",
                                  onRun: { [weak self, weak p] id in
                                      p?.close()
                                      self?.openExtension(id)
                                  },
                                  onPin: { [weak self] id, on in self?.setExtension(id, pinned: on) },
                                  onCommand: { [weak self, weak p] id, command in
                                      p?.close()
                                      self?.extensionCommand(command, id: id, name: actions.first { $0.id == id }?.name ?? id)
                                  },
                                  onManage: { [weak self, weak p] in p?.close(); self?.openExtensionsPage() },
                                  onStore: { [weak self, weak p] in p?.close(); self?.openExtensionStore() })
        let host = NSHostingController(rootView: list.aircTheme(DesignTheme.default.resolved(systemIsDark: ui.isDark)))
        p.contentViewController = host
        p.contentSize = host.view.fittingSize
        // The anchors are flipped views: maxY is their bottom edge.
        p.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
        extensionsPopover = p
    }

    /// Runs an extension's action as its button would: the popup under its pinned button, else under the puzzle
    /// (the Command Bar's "Open …", the list's rows).
    func openExtension(_ id: String) {
        refreshExtensionButtons()
        if let a = extensionAnchor(for: id) {
            runExtension(id, anchor: a.view, rect: a.rect)
        } else {
            runExtension(id, anchor: card, rect: NSRect(x: 8, y: card.isFlipped ? 8 : card.bounds.maxY - 8, width: 1, height: 1))
        }
    }

    enum ExtensionCommand { case pin, unpin, turnOn, turnOff, settings, remove, installAll }

    /// The list's, the puzzle menu's and the Command Bar's extension commands.
    func extensionCommand(_ command: ExtensionCommand, id: String, name: String) {
        switch command {
        case .pin: setExtension(id, pinned: true)
        case .unpin: setExtension(id, pinned: false)
        case .turnOff: setExtensionEnabled(id, name: name, enabled: false)
        case .turnOn: setExtensionEnabled(id, name: name, enabled: true)
        case .settings: openExtensionSettings(id)
        case .remove: removeExtension(id, name: name)
        case .installAll: offerExtensionInAllProfiles(id, name: name)
        }
    }

    /// Its options page in a new tab when the engine names it, else its row on chrome://extensions (details, site
    /// access, its options link, the on/off switch and Remove), Chrome's own place for them.
    func openExtensionSettings(_ id: String) {
        if let url = extensionActions().first(where: { $0.id == id })?.optionsURL {
            return navigate(to: url, newTab: true)
        }
        navigate(to: URL(string: "chrome://extensions/?id=\(id)")!, newTab: true)
    }

    /// Off goes through the engine (Chrome's user-action disable). On and Remove use the engine's calls once it has
    /// them (`enableExtension:` / `uninstallExtension:`, queued in infra/chromium/queued-engine-changes.md); until
    /// then they open its row on chrome://extensions, where its switch and Remove are.
    func setExtensionEnabled(_ id: String, name: String, enabled: Bool) {
        guard let engine = app?.engine, let profile = profiles.engineProfile(for: currentProfileID) else { return }
        if let done = engine.setExtensionEnabled(id, enabled: enabled, profile: profile) {
            showToast(done ? "\(name) is \(enabled ? "on" : "off")" : "\(name) can't be turned \(enabled ? "on" : "off") here")
        } else {
            navigate(to: URL(string: "chrome://extensions/?id=\(id)")!, newTab: true)
            showToast("Turn \(name) on with its switch")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refreshExtensionButtons() }
    }

    /// "Remove “X” from Work?" then the engine's uninstall; without that call yet, its row on chrome://extensions.
    func removeExtension(_ id: String, name: String) {
        guard let engine = app?.engine, let profile = profiles.engineProfile(for: currentProfileID) else { return }
        guard engine.canUninstallExtensions else {
            navigate(to: URL(string: "chrome://extensions/?id=\(id)")!, newTab: true)
            return showToast("Remove \(name) at the bottom of its page")
        }
        let alert = NSAlert()
        alert.messageText = "Remove “\(name)” from \(store.profile(ofSpace: currentSpaceID).name)?"
        alert.informativeText = "Its settings and data in this profile are deleted. Other profiles keep their copy."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            var pins = self.pinnedExtensionIDs
            pins.removeAll { $0 == id }
            self.app?.settings.values.pinnedExtensions[self.currentProfileID] = pins
            self.showToast(engine.uninstallExtension(id, profile: profile) ? "\(name) was removed" : "\(name) can't be removed")
            self.refreshExtensionButtons()
        }
    }

    func openExtensionStore() {
        navigate(to: URL(string: "https://chromewebstore.google.com/")!, newTab: true)
    }

    /// The puzzle's right-click: the same commands as a menu, for the pinned ones first.
    func extensionsPuzzleMenu() -> NSMenu {
        let menu = NSMenu()
        menu.add("Extensions…") { [weak self] in self?.showExtensions() }
        menu.addItem(.separator())
        if app?.engine.supportsExtensions == true {
            menu.add("Manage Extensions…") { [weak self] in self?.openExtensionsPage() }
            menu.add("Chrome Web Store…") { [weak self] in self?.openExtensionStore() }
        }
        return menu
    }

    /// The Command Bar's extension rows (extaccess): "Open X" and "X Settings…" for each of this profile's
    /// extensions, pin/unpin and on/off, then the list, Manage Extensions and the Web Store. One engine call per
    /// opening (the Command Bar builds its command list once per opening).
    func extensionCommandActions() -> [CommandAction] {
        guard let engine = app?.engine else { return [] }
        let words = ["extension", "extensions", "add-on", "plugin"]
        // The list itself (⌘E), with its own puzzle rather than the menu bar's generic row.
        var a: [CommandAction] = [.init(title: "Extensions", symbol: "puzzlepiece.extension", hint: ShortcutCenter.hint("view.extensions", "⌘E"),
                                        keywords: words + ["puzzle", "pinned"]) { [weak self] in self?.showExtensions() }]
        if engine.supportsExtensions, let profile = profiles.engineProfile(for: currentProfileID) {
            let pinned = Set(pinnedExtensionIDs)
            for e in engine.installedExtensions(for: profile) {
                guard let id = e["id"] as? String else { continue }
                let name = e["name"] as? String ?? id
                let on = e["enabled"] as? Bool ?? true
                if on {
                    a.append(.init(title: "Open \(name)", symbol: "puzzlepiece.extension", hint: "", keywords: words + [name]) { [weak self] in
                        self?.openExtension(id)
                    })
                }
                a.append(.init(title: "\(name) Settings…", symbol: "gearshape", hint: "", keywords: words + [name, "options", "preferences"]) { [weak self] in
                    self?.openExtensionSettings(id)
                })
                if on {
                    let isPinned = pinned.contains(id)
                    a.append(.init(title: isPinned ? "Unpin \(name)" : "Pin \(name)", symbol: isPinned ? "pin.slash" : "pin", hint: "",
                                   keywords: words + [name, "toolbar", "url field"]) { [weak self] in
                        self?.setExtension(id, pinned: !isPinned)
                    })
                }
                a.append(.init(title: on ? "Turn Off \(name)" : "Turn On \(name)", symbol: on ? "power" : "power.circle", hint: "",
                               keywords: words + [name, on ? "disable" : "enable"]) { [weak self] in
                    self?.setExtensionEnabled(id, name: name, enabled: !on)
                })
            }
            a.append(.init(title: "Manage Extensions…", symbol: "puzzlepiece.extension", hint: "",
                           keywords: words + ["chrome://extensions", "settings", "remove", "uninstall"]) { [weak self] in self?.openExtensionsPage() })
            a.append(.init(title: "Chrome Web Store", symbol: "bag", hint: "", keywords: words + ["install", "add", "store", "web store"]) { [weak self] in
                self?.openExtensionStore()
            })
        }
        // Below the person's own pages unless named (0.1.81): "chrome" must not push a visited page out.
        for i in a.indices { a[i].belowPages = true }
        return a
    }

    /// With the sidebar hidden: the same list as a menu at the window's top left.
    private func showExtensionsMenu() {
        let menu = NSMenu()
        let actions = extensionActions()
        let runs = app?.engine.supportsExtensions == true
        if actions.isEmpty {
            menu.addItem(withTitle: runs ? "No extensions in this profile yet" : "Extensions need the Chromium engine", action: nil, keyEquivalent: "").isEnabled = false
        }
        if let note = extensionsListNote() {
            menu.addItem(withTitle: note, action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(.separator())
        }
        let pinned = Set(pinnedExtensionIDs)
        for a in actions {
            let item = menu.add(a.title + (a.badge.isEmpty ? "" : "  " + a.badge) + (a.isEnabled ? "" : " (off)")) { [weak self] in
                self?.openExtension(a.id)
            }
            item.image = a.icon.map { img in NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in img.draw(in: r); return true } }
            item.isEnabled = a.isEnabled
            let sub = NSMenu()
            if a.isEnabled {
                sub.add(pinned.contains(a.id) ? "Unpin" : "Pin to \(pageToolbar != nil ? "the Toolbar" : "the URL Field")") { [weak self] in
                    self?.setExtension(a.id, pinned: !pinned.contains(a.id))
                }
            }
            sub.add(a.isEnabled ? "Turn Off" : "Turn On") { [weak self] in self?.setExtensionEnabled(a.id, name: a.name, enabled: !a.isEnabled) }
            sub.add("Settings…") { [weak self] in self?.openExtensionSettings(a.id) }
            sub.add("Install in All Profiles…") { [weak self] in self?.offerExtensionInAllProfiles(a.id, name: a.name) }
                .isEnabled = Self.extensionStoreURL(a.id) != nil
            sub.addItem(.separator())
            sub.add("Remove…") { [weak self] in self?.removeExtension(a.id, name: a.name) }
            let more = NSMenuItem(title: a.name, action: nil, keyEquivalent: "")
            more.submenu = sub
            more.isAlternate = true
            more.keyEquivalentModifierMask = .option
            menu.addItem(more)
        }
        if runs {
            menu.addItem(.separator())
            menu.add("Manage Extensions…") { [weak self] in self?.openExtensionsPage() }
            menu.add("Chrome Web Store…") { [weak self] in self?.openExtensionStore() }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 12, y: AircMetrics.Sidebar.urlFieldTop), in: root)
    }

    /// The list's line for a page where extensions don't run, and why.
    func extensionsListNote() -> String? {
        let page = shownTabID.flatMap { id in store.tab(id)?.profileID == currentProfileID ? engineTab(for: id) : nil }
        return extensionsUnavailable(on: page).map { $0 + ": it plays with Safari's engine." }
    }

    func openExtensionsPage() { navigate(to: URL(string: "chrome://extensions")!, newTab: true) }

    /// Web Store installs are reviewed in the key browser window (the engine refuses them without a handler).
    func setUpExtensionInstalls() {
        #if canImport(AircCore)
        guard app?.engine is ChromiumEngine else { return }
        ChromiumRuntime.extensionInstallHandler = { [weak app = self.app, weak self] prompt, resolve in
            guard let c = app?.controller ?? self else { return resolve(false) }
            c.reviewExtensionInstall(prompt, resolve: resolve)
        }
        ChromiumRuntime.extensionInstallFailedHandler = { [weak app = self.app, weak self] message in
            (app?.controller ?? self)?.showToast("The extension couldn't be added: \(message)")
        }
        // Settings › Passwords: a profile whose saving and filling are off gets no list of Airc's saved logins.
        PromptCenter.fillsPasswords = { [weak app = self.app] page in
            guard let app, let id = app.profiles.profileID(for: page.profile) else { return true }
            return app.fillsPasswords(profileID: id)
        }
        // chrome.action.openPopup: the window showing the page presents it (only Chromium's active, key window asks).
        ChromiumRuntime.actionPopupHandler = { [weak app = self.app] page, id in
            guard let app else { return false }
            let controller = app.controllers.first { c in
                (c.shownTabID.flatMap { c.engineTab(for: $0) } as? ChromiumTab) === page
            }
            return controller?.openExtensionPopupForAPI(id, page: page) ?? false
        }
        #endif
    }

    #if canImport(AircCore)
    /// chrome.action.openPopup for the shown page (e.g. 1Password's "Unlock 1Password" on its in-page card): the
    /// extension's popup under its button, as Arc shows it: its pinned button (toolbar or URL field), else the toolbar's
    /// puzzle or the URL field; with the sidebar and toolbar hidden, the window's top left. The action isn't performed
    /// (no activeTab grant), as in Chrome. True: the popup will show, and the engine answers the extension once it has
    /// loaded (or with an error after 10 s).
    func openExtensionPopupForAPI(_ id: String, page: ChromiumTab) -> Bool {
        guard let engine = app?.engine as? ChromiumEngine, extensionsUnavailable(on: page) == nil,
              store.tab(shownTabID ?? "")?.profileID == currentProfileID else { return false }
        // After Chromium's call returns: the popup's page opens like the button's, outside the extension API's call.
        DispatchQueue.main.async { [weak self] in
            guard let self, (self.shownTabID.flatMap({ self.engineTab(for: $0) }) as? ChromiumTab) === page else { return }
            self.extensionsPopover?.close()
            let anchor = self.extensionPopupAnchor(for: id)
            var rect = anchor.rect.intersection(anchor.view.bounds)
            if rect.isEmpty { rect = anchor.view.bounds }
            let screen = self.window.convertToScreen(anchor.view.convert(rect, to: nil))
            engine.presentExtensionPopup(id, for: page, anchorRect: rect, in: anchor.view) { [weak self] panel in
                self?.alignExtensionPopup(panel, under: screen)
            }
        }
        return true
    }

    /// Where an openPopup popup anchors: the action's button or the extensions list's place, else the window's top left.
    func extensionPopupAnchor(for id: String) -> (view: NSView, rect: NSRect) {
        if pageToolbar != nil || !sidebarHidden, let anchor = extensionAnchor(for: id) { return anchor }
        let top = card.isFlipped ? card.bounds.minY + 8 : card.bounds.maxY - 8
        return (card, NSRect(x: 8, y: top, width: 1, height: 1))
    }
    #endif

    /// "Add to Chrome" in the Web Store: the extension, what it can do and the profile it goes to, on Airc's review
    /// card (ExtensionInstallSheet.swift); Add Extension or Cancel. Scripted runs (`--script extension`) accept only
    /// uBlock Origin Lite, the test extension.
    func reviewExtensionInstall(_ prompt: [String: Any], resolve: @escaping (Bool) -> Void) {
        let name = prompt["name"] as? String ?? "this extension"
        let permissions = prompt["permissions"] as? [String] ?? []
        let icon = app?.engine.extensionActionIcon(["icon": prompt["icon"] ?? ""])
        let directory = prompt["profileDirectory"] as? String
        let profileName = store.orderedProfiles.first { $0.engineDirectory == directory }?.name
        presentExtensionReview(name: name, icon: icon, permissions: permissions, profileName: profileName, resolve: resolve)
    }
}

/// The ⌘E list (design: a calm list on `surface`, like the command bar's rows). extaccess: each row runs the action
/// (icon, badge, name), then its pin (filled while it shows in the URL field or toolbar) and a ⋯ menu: pin, on/off,
/// settings, install in all profiles, remove. An extension that's off stays listed, dimmed, with "Off". With none yet,
/// an empty state that says where extensions come from: the Chrome Web Store, or why this engine runs none.
struct ExtensionsList: View {
    let actions: [ExtensionAction]
    @State var pinned: Set<String>
    /// The Space's profile: extensions are per profile.
    let profileName: String
    /// False on the WebKit engine: no extensions at all.
    let engineRunsExtensions: Bool
    /// Why the shown page runs none of them (Safari's engine).
    let note: String?
    /// Where a pinned action shows now ("the URL field", "the toolbar").
    let pinPlace: String
    let onRun: (String) -> Void
    let onPin: (String, Bool) -> Void
    let onCommand: (String, WindowController.ExtensionCommand) -> Void
    let onManage: () -> Void
    let onStore: () -> Void
    @Environment(\.aircTheme) private var ui

    private func footerRow(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(ui.surfaceTextSecondary.color)
                    .frame(width: 20)
                Text(title).aircFont(AircFont.body).foregroundStyle(ui.surfaceText.color)
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(ExtensionRowStyle())
        .accessibilityIdentifier(id).testAnchor(id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text("Extensions").aircFont(AircFont.caption).foregroundStyle(ui.surfaceTextTertiary.color)
                Spacer(minLength: 8)
                if !actions.isEmpty {
                    Text(profileName).aircFont(AircFont.caption).foregroundStyle(ui.surfaceTextTertiary.color).lineLimit(1)
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 4)
            if let note {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "safari").font(.system(size: 11, weight: .medium)).foregroundStyle(ui.surfaceTextSecondary.color)
                        .frame(width: 20)
                    Text(note).aircFont(AircFont.callout).foregroundStyle(ui.surfaceTextSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8).padding(.bottom, 6)
            }
            if actions.isEmpty {
                emptyState
            }
            ForEach(actions) { a in row(a) }
            if engineRunsExtensions {
                Rectangle().fill(ui.surfaceBorder.color).frame(height: 0.5).padding(.vertical, 6)
                footerRow("Manage Extensions…", symbol: "gearshape", id: "extensions.manage", action: onManage)
                if !actions.isEmpty {
                    footerRow("Chrome Web Store…", symbol: "bag", id: "extensions.store", action: onStore)
                }
            }
        }
        .padding(10)
        .frame(width: 300)
        .background(ui.surface.color)
        .testAnchorRoot()
    }

    /// No extensions yet: what they are and where they come from, with one clear way there.
    @ViewBuilder private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(ui.surfaceTextTertiary.color)
                .padding(.top, 6)
            if engineRunsExtensions {
                Text("No extensions in \(profileName) yet").aircFont(AircFont.title3).foregroundStyle(ui.surfaceText.color)
                    .multilineTextAlignment(.center)
                Text("Add Chrome extensions from the Chrome Web Store. They stay in this profile; pin one to keep it in \(pinPlace).")
                    .aircFont(AircFont.callout).foregroundStyle(ui.surfaceTextSecondary.color)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Open Chrome Web Store", action: onStore)
                    .buttonStyle(.airc(.primary, size: .regular, fullWidth: true))
                    .accessibilityIdentifier("extensions.empty.store").testAnchor("extensions.empty.store")
                    .padding(.top, 4)
            } else {
                Text("Extensions need the Chromium engine").aircFont(AircFont.title3).foregroundStyle(ui.surfaceText.color)
                    .multilineTextAlignment(.center)
                Text("This copy of Airc runs pages with Safari's engine (WebKit), which can't load Chrome or Safari extensions. Airc's standard engine, Chromium, runs Chrome Web Store extensions.")
                    .aircFont(AircFont.callout).foregroundStyle(ui.surfaceTextSecondary.color)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12).padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("extensions.empty")
    }

    private func row(_ a: ExtensionAction) -> some View {
        let isPinned = pinned.contains(a.id)
        return HStack(spacing: 4) {
            Button { onRun(a.id) } label: {
                HStack(spacing: 8) {
                    ExtensionIcon(icon: a.icon, badge: a.isEnabled ? a.badge : "", badgeColor: a.badgeColor, badgeTextColor: a.badgeTextColor)
                    Text(a.isEnabled ? a.title : a.name).aircFont(AircFont.body).foregroundStyle(ui.surfaceText.color).lineLimit(1)
                    if !a.isEnabled {
                        Text("Off").aircFont(AircFont.micro).foregroundStyle(ui.surfaceTextSecondary.color)
                            .padding(.horizontal, 5).frame(height: 15)
                            .background(Capsule().fill(ui.surfaceHover.color))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(ExtensionRowStyle())
            .disabled(!a.isEnabled)
            .opacity(a.isEnabled && a.isActive ? 1 : 0.5)
            .help(!a.isEnabled ? "\(a.name) is off" : a.unavailable ?? "Open \(a.title)")
            .accessibilityIdentifier("extensions.run.\(a.id)").testAnchor("extensions.run.\(a.id)")
            if a.isEnabled {
                Button {
                    if isPinned { pinned.remove(a.id) } else { pinned.insert(a.id) }
                    onPin(a.id, !isPinned)
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle((isPinned ? ui.accentText : ui.surfaceTextTertiary).color)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ExtensionRowStyle())
                .help(isPinned ? "Unpin from \(pinPlace)" : "Pin to \(pinPlace)")
                .accessibilityLabel(isPinned ? "Unpin \(a.name)" : "Pin \(a.name)")
                .accessibilityIdentifier("extensions.pin.\(a.id)").testAnchor("extensions.pin.\(a.id)")
            }
            Menu {
                if a.isEnabled {
                    Button(isPinned ? "Unpin" : "Pin to \(pinPlace.capitalizedPlace)") {
                        onCommand(a.id, isPinned ? .unpin : .pin)
                    }
                }
                Button(a.isEnabled ? "Turn Off" : "Turn On") { onCommand(a.id, a.isEnabled ? .turnOff : .turnOn) }
                Button("Settings…") { onCommand(a.id, .settings) }
                Button("Install in All Profiles…") { onCommand(a.id, .installAll) }
                    .disabled(WindowController.extensionStoreURL(a.id) == nil)
                Divider()
                Button("Remove…", role: .destructive) { onCommand(a.id, .remove) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ui.surfaceTextSecondary.color)
                    .frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More for \(a.name)")
            .accessibilityLabel("More for \(a.name)")
            .accessibilityIdentifier("extensions.more.\(a.id)").testAnchor("extensions.more.\(a.id)")
        }
        .padding(.trailing, 2)
    }
}

private extension String {
    /// "the URL field" → "the URL Field" for a menu title.
    var capitalizedPlace: String {
        split(separator: " ").map { w in w == "the" || w == "URL" ? String(w) : w.prefix(1).uppercased() + w.dropFirst() }.joined(separator: " ")
    }
}

/// The list's rows: a hover plate on `surfaceHover`, a little deeper while pressed.
private struct ExtensionRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { ExtensionRowBody(configuration: configuration) }
}

private struct ExtensionRowBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.aircTheme) private var ui
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    var body: some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(enabled && (hovered || configuration.isPressed) ? ui.surfaceHover.color.opacity(configuration.isPressed ? 1 : 0.8) : .clear))
            .onHover { hovered = $0 }
    }
}

/// An action's 16 pt icon with its badge (the extension's colours, Chrome's 8.5 pt pill at the bottom right).
struct ExtensionIcon: View {
    let icon: NSImage?
    let badge: String
    let badgeColor: NSColor?
    let badgeTextColor: NSColor?
    @Environment(\.aircTheme) private var ui

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let icon { Image(nsImage: icon).resizable().interpolation(.high) }
                else { Image(systemName: "puzzlepiece.extension").foregroundStyle(ui.surfaceTextSecondary.color) }
            }
            .frame(width: 16, height: 16)
            if !badge.isEmpty {
                Text(badge).font(.system(size: 8.5, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(Color(nsColor: badgeTextColor ?? .white))
                    .padding(.horizontal, 3).frame(height: 11)
                    .background(Capsule().fill(Color(nsColor: badgeColor ?? NSColor(red: 0.36, green: 0.36, blue: 0.40, alpha: 1))))
                    .offset(x: 6, y: 4)
            }
        }
        .frame(width: 20, height: 20)
    }
}

/// A pinned action in the URL field: the icon on a hover plate, the badge drawn over its corner.
final class ExtensionButton: NSView {
    let id: String
    var action: ((ExtensionButton) -> Void)?
    private let image = NSImageView()
    private let badge = CATextLayer()
    private let badgePlate = CALayer()
    private var hovered = false { didSet { layer?.backgroundColor = hovered ? hoverFill.cgColor : nil } }
    var hoverFill: NSColor = .clear { didSet { if hovered { layer?.backgroundColor = hoverFill.cgColor } } }
    private var hasIcon = false

    /// Colours only (the toolbar's page colour changed).
    func restyle(glyph: NSColor, hover: NSColor) {
        image.contentTintColor = hasIcon ? nil : glyph
        hoverFill = hover
    }

    init(id: String) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        image.imageScaling = .scaleProportionallyUpOrDown
        addSubview(image)
        badgePlate.cornerCurve = .continuous
        layer?.addSublayer(badgePlate)
        badge.alignmentMode = .center
        badge.fontSize = 8.5
        badge.font = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
        badge.contentsScale = 2
        badgePlate.addSublayer(badge)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(_ a: ExtensionAction, palette: Palette) {
        configure(a, glyph: palette.glyph, hover: palette.hover)
    }

    /// The toolbar's: its ink on the page's colour instead of the Space's palette.
    func configure(_ a: ExtensionAction, glyph: NSColor, hover: NSColor) {
        hasIcon = a.icon != nil
        image.image = a.icon ?? Symbols.image("puzzlepiece.extension", size: 13, weight: .medium)
        toolTip = a.unavailable ?? a.title
        setAccessibilityLabel(a.unavailable.map { "\(a.title): \($0)" } ?? a.title)
        restyle(glyph: glyph, hover: hover)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badgePlate.isHidden = a.badge.isEmpty
        badge.string = a.badge
        badge.foregroundColor = (a.badgeTextColor ?? .white).cgColor
        badgePlate.backgroundColor = (a.badgeColor ?? NSColor(red: 0.36, green: 0.36, blue: 0.40, alpha: 1)).cgColor
        CATransaction.commit()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let s: CGFloat = 16
        image.frame = NSRect(x: (bounds.width - s) / 2, y: (bounds.height - s) / 2, width: s, height: s)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let text = (badge.string as? String) ?? ""
        let w = max(11, ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 8.5, weight: .semibold)]).width) + 6)
        let flipped = isFlipped
        badgePlate.frame = NSRect(x: min(bounds.width - w, image.frame.maxX - w + 6), y: flipped ? image.frame.maxY - 7 : image.frame.minY - 4,
                                  width: w, height: 11)
        badgePlate.cornerRadius = 5.5
        badge.frame = badgePlate.bounds.offsetBy(dx: 0, dy: -0.5)
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { action?(self) }
}

#if AIRC_TESTING
/// Scripted runs: only these extensions are listed (nil: all).
enum ExtensionTesting {
    static var onlyIDs: Set<String>?
}
#endif

/// The toolbar's pending refreshes, one per window.
enum ToolbarExtensions {
    static var pending = Set<ObjectIdentifier>()
    /// What each window's pins were last asked for (Space, page, address, load state, toolbar).
    static var lastState: [ObjectIdentifier: String] = [:]
    /// Whether each profile had an extension that's on at its last full answer (nil = not asked yet).
    static var enabledByProfile: [String: Bool] = [:]
    /// AIRC_EXTREFRESH_OLD=1: 7d8c3eb0's page-driven refresh (during loads, profiles without extensions), for A/Bs.
    static let oldRefresh = ProcessInfo.processInfo.environment["AIRC_EXTREFRESH_OLD"] == "1"
}
