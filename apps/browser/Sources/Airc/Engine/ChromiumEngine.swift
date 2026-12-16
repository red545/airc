// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit

#if canImport(AircCore)
import AircCore

// Construct only from engineDidStart. AircEngine.run owns the process message loop.
final class ChromiumEngine: BrowserEngine {
    var linkRouter: ((EngineLinkRequest) -> Bool)? {
        get { ChromiumRuntime.linkRouter }
        set { ChromiumRuntime.linkRouter = newValue }
    }
    func routeExternalURL(_ url: URL) -> Bool { core.routeExternalURL(url.absoluteString) }
    let core: AircEngine
    private(set) var profiles: [ObjectIdentifier: ChromiumProfile] = [:]
    /// The WebKit pages of DRM services (HybridEngine.swift, docs/user/protected-media.md): one persistent store per
    /// profile, named from the data folder plus the profile.
    lazy var webKit = WebKitEngine(ephemeral: CommandLine.arguments.contains("--ephemeral"),
                                   storeScope: AppPaths.dataDirectory.standardizedFileURL.path)
    init() {
        precondition(Thread.isMainThread)
        guard let core = AircEngine.shared else {
            preconditionFailure("ChromiumEngine requires engineDidStart")
        }
        self.core = core
        // review2 P3: WebKit stores of deleted profiles that an earlier deletion couldn't remove (HybridEngine.swift).
        DispatchQueue.main.async { [weak self] in self?.retryPendingWebKitDeletions() }
    }
    // SB-55: subscribe from the app's tab/Space model, never from Chromium UI.
    var pictureInPictureDidChange: ((EngineTab, [String: Any]) -> Void)?
    var pictureInPictureRequestsTab: ((EngineTab) -> Void)?
    func setAutoPictureInPictureEnabled(_ profile: EngineProfile, enabled: Bool) {
        (profile as? ChromiumProfile)?.core.autoPictureInPictureEnabled = enabled
    }
    func autoPictureInPictureEnabled(_ profile: EngineProfile) -> Bool {
        (profile as? ChromiumProfile)?.core.autoPictureInPictureEnabled ?? false
    }
    @discardableResult
    func setAutoPictureInPictureException(_ profile: EngineProfile, origin: String, enabled: Bool?) -> Bool {
        (profile as? ChromiumProfile)?.core.setAutoPictureInPictureException(
            origin, enabled: enabled.map { NSNumber(value: $0) }) ?? false
    }
    func setPictureInPictureFrame(_ profile: EngineProfile, frame: NSRect) {
        (profile as? ChromiumProfile)?.core.pictureInPictureFrame = frame
    }
    func pictureInPictureFrame(_ profile: EngineProfile) -> NSRect {
        (profile as? ChromiumProfile)?.core.pictureInPictureFrame ?? .zero
    }
    func setPictureInPictureWindowActive(_ tab: EngineTab, active: Bool) {
        (tab as? ChromiumTab)?.core.setPictureInPictureWindowActive(active)
    }
    func closePictureInPicture(_ tab: EngineTab) {
        (tab as? ChromiumTab)?.core.exitPictureInPicture()
    }
    // Concrete adapter hooks; the app owns BrowserEngine protocol/UI adoption.
    func queryHistory(_ query: String, for profile: EngineProfile, limit: Int = 50,
                      completion: @escaping ([[String: Any]]) -> Void) {
        guard let profile = profile as? ChromiumProfile else { completion([]); return }
        profile.core.queryHistory(query, limit: limit) { completion($0.map { $0 as? [String: Any] ?? [:] }) }
    }
    func observeHistory(for profile: EngineProfile, handler: (([String: Any]) -> Void)?) {
        (profile as? ChromiumProfile)?.core.observeHistoryVisits(handler.map { callback in
            { row in callback(row as? [String: Any] ?? [:]) }
        })
    }
    func observeDownloads(for profile: EngineProfile, handler: (([String: Any]) -> Void)?) {
        (profile as? ChromiumProfile)?.core.observeDownloads(handler.map { callback in
            { row in callback(row as? [String: Any] ?? [:]) }
        })
    }
    func googleAccounts(for profile: EngineProfile) -> [String: Any] {
        (profile as? ChromiumProfile)?.core.googleAccounts as? [String: Any] ?? ["fresh": false, "accounts": []]
    }
    func importCredentials(logins: [[String: Any]], cookies: [[String: Any]], into profile: EngineProfile,
                           completion: @escaping ([String: Any], [String: Any]) -> Void) {
        guard let profile = profile as? ChromiumProfile else {
            completion(["error": "invalid profile"], ["error": "invalid profile"]); return
        }
        profile.core.importLogins(logins) { loginResult in
            profile.core.importCookies(cookies) { cookieResult in
                completion(loginResult as? [String: Any] ?? [:], cookieResult as? [String: Any] ?? [:])
            }
        }
    }
    func setUIAnchor(window: EngineWindow, view: NSView, rect: NSRect) {
        guard let window = window as? ChromiumWindow, view.window === window.window else { return }
        window.core.uiAnchorView = view
        window.core.uiAnchorRect = rect
    }
    var contextMenuSpaces: ((EngineTab, String) -> [[String: String]])?
    var openLinkInSpace: ((EngineTab, String, String) -> Void)?
    func showDevTools(for tab: EngineTab) { _ = (tab as? ChromiumTab)?.showDevTools(console: false) }
    func closeDevTools(for tab: EngineTab) { (tab as? ChromiumTab)?.dismissDevTools() }
    /// Whether `tab` has its DevTools open (SV-1: each pane its own).
    func devToolsOpen(for tab: EngineTab) -> Bool { (tab as? ChromiumTab)?.isDevToolsOpen == true }
    func snapshotDevTools(for tab: EngineTab, completion: @escaping (NSImage?) -> Void) {
        guard let tab = tab as? ChromiumTab else { completion(nil); return }
        tab.core.copyDevToolsPicture(5) { image in
            completion(image.map { NSImage(cgImage: $0, size: .zero) })
        }
    }
    var findStateDidChange: ((EngineTab, [String: Any]) -> Void)?
    func find(_ text: String, in tab: EngineTab, forward: Bool = true) {
        (tab as? ChromiumTab)?.core.find(text, forward: forward)
    }
    func stopFinding(in tab: EngineTab) { (tab as? ChromiumTab)?.core.stopFinding() }
    func findState(for tab: EngineTab) -> [String: Any] { (tab as? ChromiumTab)?.core.findState ?? [:] }
    // Prompt dictionaries contain display state; passwords stay in Chromium unless
    // the user explicitly supplies an edited value to resolvePasswordPrompt.
    var passwordPromptDidChange: ((EngineTab, [String: Any]) -> Void)?
    var autofillPromptDidChange: ((EngineTab, [String: Any]) -> Void)?
    // Opt-in only after installing a picker. Rows contain an opaque "index" string;
    // empty rows dismiss it. Call accept after a deliberate user selection.
    var usesHostPasswordSuggestions = false
    @discardableResult func acceptAutofillSuggestion(in tab: EngineTab, index: Int) -> Bool {
        (tab as? ChromiumTab)?.core.acceptAutofillSuggestion(index) ?? false
    }
    func hideAutofillSuggestions(in tab: EngineTab) {
        (tab as? ChromiumTab)?.core.hideAutofillSuggestions()
    }
    func enterPictureInPictureForHost(_ tab: EngineTab, completion: @escaping (String, Bool) -> Void) {
        guard let tab = tab as? ChromiumTab else { completion("none", false); return }
        AutoPiPReturn.explicitRequest(tab)   // a host entry stays when its page comes back (fbdec9)
        tab.core.enterPictureInPicture(forHost: completion)
    }
    var autofillSuggestionsDidChange: ((EngineTab, [[String: String]]) -> Void)?
    func passwordPrompt(for tab: EngineTab) -> [String: Any]? {
        (tab as? ChromiumTab)?.core.passwordPrompt
    }
    func autofillPrompt(for tab: EngineTab) -> [String: Any]? {
        (tab as? ChromiumTab)?.core.autofillPrompt
    }
    func resolvePasswordPrompt(in tab: EngineTab, action: String,
                               username: String? = nil, password: String? = nil) {
        (tab as? ChromiumTab)?.core.resolvePasswordPrompt(action, username: username, password: password)
    }
    func resolveAutofillPrompt(in tab: EngineTab, id: Int, action: String) {
        (tab as? ChromiumTab)?.core.resolveAutofillPrompt(id, action: action)
    }
    @discardableResult func showAutofillSuggestions(in tab: EngineTab, passwords: Bool) -> Bool {
        (tab as? ChromiumTab)?.core.showAutofillSuggestions(passwords) ?? false
    }
    // SB-3: a page's permission request ({id, origin, permissions}), with the page that asked. Without a subscriber
    // the runtime dismisses it (never a silent grant). `permissionRequestDismissed` is the engine withdrawing one (the
    // page navigated or closed). Resolve each id once: accept (remember false = this time only, where Chromium has
    // temporary grants), deny with remember (a persisted block), or dismiss.
    var permissionRequested: ((EngineTab, [String: Any]) -> Void)? {
        get { ChromiumRuntime.permissionHandler }
        set { ChromiumRuntime.permissionHandler = newValue }
    }
    var permissionRequestDismissed: ((String) -> Void)? {
        get { ChromiumRuntime.permissionDismissedHandler }
        set { ChromiumRuntime.permissionDismissedHandler = newValue }
    }
    func resolvePermission(_ id: String, result: String, remember: Bool) {
        AircEngine.resolvePermission(id, result: result, remember: remember)
    }
    /// Another app's link: {id, url, scheme, origin, app, remember…} (engine/core/airc_external_apps.mm). Resolve each
    /// id once; `remember` keeps "always allow" for the asking site (Chromium allows it only for a secure one).
    var externalAppRequested: ((EngineTab, [String: Any]) -> Void)? {
        get { ChromiumRuntime.externalAppHandler }
        set { ChromiumRuntime.externalAppHandler = newValue }
    }
    func resolveExternalApp(_ id: String, open: Bool, remember: Bool) {
        AircEngine.resolveExternalApp(id, open: open, remember: remember)
    }
    /// The URL field's rectangle for the engine's own bubbles (PROFILE-SERVICES.md "Page/window UI"), and its screen
    /// rectangle as the engine converts it (zero for a view in another window).
    func uiAnchorRectInScreen(window: EngineWindow) -> NSRect {
        (window as? ChromiumWindow)?.core.uiAnchorRectInScreen ?? .zero
    }
    // IDC_BASIC_PRINT bypasses Chrome's Views print-preview window and invokes
    // the system print path. True means dispatched, not that printing completed.
    @discardableResult func printPage(_ tab: EngineTab) -> Bool {
        (tab as? ChromiumTab)?.core.executeChromeCommand(35007) ?? false
    }
    var discardedStateDidChange: ((EngineTab) -> Void)?
    func installExtension(_ id: String, profile: EngineProfile, parent: NSWindow,
                          completion: @escaping (ExtensionInstallOutcome) -> Void) {
        guard let profile = profile as? ChromiumProfile else {
            completion(.init(status: "failed", reason: "Unsupported profile.")); return
        }
        let done: ([String: String]) -> Void = {
            completion(.init(status: $0["status"] ?? "failed", reason: $0["reason"] ?? ""))
        }
        #if AIRC_TESTING
        if LaunchOptions.current.isAutomated, let fixture = Self.installFixture {
            profile.core.installExtensionFixture(fixture, extensionID: id, parentWindow: parent, completion: done)
            return
        }
        if LaunchOptions.current.isAutomated {
            completion(.init(status: "failed", reason: "Automated installs require a local fixture.")); return
        }
        #endif
        profile.core.installWebStoreExtension(id, parentWindow: parent, completion: done)
    }
    #if AIRC_TESTING
    static var installFixture: String?
    #endif
    func installedExtensions(for profile: EngineProfile) -> [[String: Any]] {
        (profile as? ChromiumProfile)?.core.extensions ?? []
    }
    var supportsExtensions: Bool { true }
    /// Off: Chrome's user-action disable (the engine's, as the blocker conflict uses). On and uninstall: the engine's
    /// `enableExtension:` / `uninstallExtension:` once the engine has them (queued in
    /// infra/chromium/queued-engine-changes.md); looked up at run time so this app builds on either engine.
    func setExtensionEnabled(_ id: String, enabled: Bool, profile: EngineProfile) -> Bool? {
        guard let p = (profile as? ChromiumProfile)?.core else { return false }
        if !enabled { return core.disableBlockingExtension(id, profile: p) }
        return Self.callProfile(p, "enableExtension:", id)
    }
    var canUninstallExtensions: Bool {
        AircProfile.instancesRespond(to: NSSelectorFromString("uninstallExtension:"))
    }
    func uninstallExtension(_ id: String, profile: EngineProfile) -> Bool {
        guard let p = (profile as? ChromiumProfile)?.core else { return false }
        return Self.callProfile(p, "uninstallExtension:", id) ?? false
    }
    /// `- (NSNumber*)<selector>(NSString*)` on the profile, nil where this engine doesn't have it.
    private static func callProfile(_ p: AircProfile, _ name: String, _ id: String) -> Bool? {
        let sel = NSSelectorFromString(name)
        guard p.responds(to: sel) else { return nil }
        return (p.perform(sel, with: id)?.takeUnretainedValue() as? NSNumber)?.boolValue ?? false
    }
    func passwordsOffered(for profile: EngineProfile) -> Bool? { (profile as? ChromiumProfile)?.core.passwordsOffered }
    func setPasswordsOffered(_ offered: Bool, for profile: EngineProfile) { (profile as? ChromiumProfile)?.core.passwordsOffered = offered }
    func extensionActions(_ ids: [String], for tab: EngineTab) -> [String: [String: Any]] {
        let states = (tab as? ChromiumTab)?.core.actionStates(forExtensions: ids) ?? [:]
        return states.mapValues { $0 as? [String: Any] ?? [:] }
    }
    // Action state includes icon (PNG data URL), title, enabled, badgeText,
    // badgeColor and badgeTextColor. Decode locally; never fetch the icon URL.
    func extensionActionIcon(_ state: [String: Any]) -> NSImage? {
        guard let url = state["icon"] as? String,
              url.hasPrefix("data:image/png;base64,"),
              let data = Data(base64Encoded: String(url.dropFirst(22))) else { return nil }
        return NSImage(data: data)
    }
    @discardableResult func executeExtensionAction(_ id: String, for tab: EngineTab) -> String {
        (tab as? ChromiumTab)?.core.executeExtensionAction(id) ?? "none"
    }
    // This performs the action itself (including activeTab); do not call execute first.
    // False also covers a non-popup action that successfully dispatched onClicked.
    @discardableResult func presentExtensionAction(_ id: String, for tab: EngineTab,
                                                   anchorRect: NSRect, in view: NSView) -> Bool {
        guard let tab = tab as? ChromiumTab, let owner = tab.owner,
              view.window === owner.window else { return false }
        // The app's panel, which follows the popup's size (ChromiumEngine+ActionPopup.swift); placed as Chrome places it.
        let anchor = view.window.map { $0.convertToScreen(view.convert(anchorRect, to: nil)) } ?? .zero
        let window = owner.window
        return presentExtensionPopup(id, for: tab, anchorRect: anchorRect, in: view, performAction: true) { panel in
            ExtensionPopupPanel.align(panel, under: anchor, in: window)
        }
    }
    func closeExtensionPopup(in window: EngineWindow) {
        guard let window = window as? ChromiumWindow else { return }
        window.core.closeActionPopup()
        ExtensionPopupPanel.close(ObjectIdentifier(window.core)) // chrome.action.openPopup's (ChromiumEngine+ActionPopup.swift)
    }
    #if AIRC_TESTING
    // Test hooks for the app's scripted extension run (--script extension): the same presentation with the popup's
    // rendered picture, and a DevTools protocol call into a page (real input for the Web Store's button).
    func presentExtensionActionPicture(_ id: String, for tab: EngineTab, anchorRect: NSRect, in view: NSView,
                                       completion: @escaping (NSImage?) -> Void) {
        guard let tab = tab as? ChromiumTab, let owner = tab.owner, view.window === owner.window,
              let popup = owner.core.presentActionPopup(forExtension: id, tab: tab.core, anchorRect: anchorRect, in: view)
        else { completion(nil); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            popup.copyPicture(5) { completion($0.map { NSImage(cgImage: $0, size: .zero) }) }
        }
    }
    func devToolsCall(_ method: String, params: [String: Any]?, in tab: EngineTab,
                      completion: @escaping ([String: Any]?, String?) -> Void) {
        guard let tab = tab as? ChromiumTab else { completion(nil, "not a Chromium tab"); return }
        tab.core.devToolsCall(method, params: params, timeout: 10) { completion($0 as? [String: Any], $1) }
    }
    // Test hooks for --script dialogs: the engine's native modal state and its dialog's Cancel handler. Empty / false
    // unless the app runs with --airc-test=modalDialogs under the engine's scratch, mock-keychain test gate.
    func modalDialogState(for tab: EngineTab) -> [String: Any] {
        (tab as? ChromiumTab)?.core.modalDialogStateForTesting() as? [String: Any] ?? [:]
    }
    @discardableResult func cancelModalDialog(in tab: EngineTab) -> Bool {
        (tab as? ChromiumTab)?.core.cancelModalDialogForTesting() ?? false
    }
    #endif
    func setUnloadTimeout(_ seconds: TimeInterval, for profile: EngineProfile) {
        (profile as? ChromiumProfile)?.core.unloadTimeout = seconds
    }
    func isDiscarded(_ tab: EngineTab) -> Bool { (tab as? ChromiumTab)?.core.discarded ?? false }
    @discardableResult func discard(_ tab: EngineTab) -> Bool { (tab as? ChromiumTab)?.core.discard() ?? false }
    var reportsPageShortcuts: Bool { true }
    /// Engine pass 12: tabDidCloseForHost / tabDidCancelClose.
    var reportsCloseOutcome: Bool { true }
    var name: String { "Chromium \(core.chromiumVersion)" }
    fileprivate func wrap(_ profile: AircProfile) -> ChromiumProfile {
        let key = ObjectIdentifier(profile)
        if let existing = profiles[key] { return existing }
        let result = ChromiumProfile(profile)
        profiles[key] = result
        return result
    }
    func loadProfile(directory: String, completion: @escaping (EngineProfile?) -> Void) {
        core.loadProfile(directory: directory) { [self] profile in
            completion(profile.map(wrap))
        }
    }
    /// Cleanup only: rejects default and any profile loaded during this engine session.
    func deleteUnloadedProfile(directory: String, completion: @escaping ([String: Any]) -> Void) {
        core.deleteUnloadedProfile(directory: directory) { [self] result in
            let result = result as? [String: Any] ?? ["deleted": false, "reason": "invalid engine response"]
            if result["deleted"] as? Bool == true { deleteWebKitData(directory: directory) { _ in } }
            completion(result)
        }
    }
    func deleteProfile(_ profile: EngineProfile, completion: @escaping (Bool) -> Void) {
        guard let profile = profile as? ChromiumProfile else { completion(false); return }
        let directory = profile.directory
        core.delete(profile.core) { [self] accepted in
            if accepted {
                // Its WebKit pages' cookies and storage go with it.
                deleteWebKitData(directory: directory) { _ in }
                profiles.removeValue(forKey: ObjectIdentifier(profile.core))
            }
            completion(accepted)
        }
    }
    func makeWindow(contentRect: NSRect) -> EngineWindow {
        let window = BrowserHostWindow(contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let page = PageHostView(frame: .zero)
        return ChromiumWindow(engine: self, core: AircWindow(window: window, hostView: page))
    }
}

final class ChromiumProfile: EngineProfile {
    let core: AircProfile
    /// Its WebKit pages' profile and observers (HybridEngine.swift).
    let hybrid = HybridProfileState()
    init(_ core: AircProfile) { self.core = core }
    var directory: String { URL(fileURLWithPath: core.path).lastPathComponent }
    func warmSpareRenderer() { core.warmSpareRenderer() }
    func clearBrowsingData(completion: @escaping () -> Void) {
        core.clearBrowsingData(["history", "siteData", "cache", "downloads"], since: nil,
                               completion: completion)
    }
}

final class ChromiumWindow: NSObject, EngineWindow, AircWindowDelegate {
    let engine: ChromiumEngine
    let core: AircWindow
    /// Its WebKit pages (HybridEngine.swift): the EngineWindow calls below choose an engine per page and go to the
    /// Chromium-only ones (`openChromiumTab`…) or to this.
    var webKit: HybridWebKitSide {
        if let madeWebKit { return madeWebKit }
        let side = HybridWebKitSide(window: self)
        madeWebKit = side
        return side
    }
    private var madeWebKit: HybridWebKitSide?
    // Identity must survive callbacks; UI owns tab models independently of the active page.
    private var wrappedTabs: [ObjectIdentifier: ChromiumTab] = [:]
    /// Its pages' docked DevTools (ChromiumDevToolsDock.swift).
    var devToolsDock: ChromiumDevToolsDock {
        if let madeDock { return madeDock }
        let dock = ChromiumDevToolsDock(window: self)
        madeDock = dock
        return dock
    }
    private var madeDock: ChromiumDevToolsDock?
    var dockTabs: [ChromiumTab] { Array(wrappedTabs.values) }
    private var selected: ChromiumTab?
    weak var delegate: EngineWindowDelegate?
    /// The engine's close was asked for (`ChromiumRuntime.closeWindow`) and not cancelled since: when the NSWindow then
    /// closes, it is the engine closing it.
    fileprivate var closeRequested = false
    private var willCloseObserver: NSObjectProtocol?
    init(engine: ChromiumEngine, core: AircWindow) {
        self.engine = engine
        self.core = core
        super.init()
        MainThreadRelease.track(self)
        core.delegate = self
        willCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: core.window,
                                                                   queue: .main) { [weak self] _ in self?.windowClosing() }
    }
    deinit {
        willCloseObserver.map(NotificationCenter.default.removeObserver)
        // littlecrash: the engine's window and the pages' objects are freed on main, wherever this was released.
        var objects: [AnyObject?] = [core, madeWebKit, madeDock, selected]
        objects += wrappedTabs.values.map { $0 as AnyObject? }
        MainThreadRelease.keep(objects, of: self, "a Chromium window")
    }

    /// windowleak: the NSWindow closed without the engine's close (`NSWindow.close()` straight away, which skips
    /// windowShouldClose). The engine's window host keeps its AircWindow, and with it this NSWindow, its whole view
    /// tree and its pages, until its own close runs: about 7 MB per window, for ever (artifacts/windowleak/REPORT.md).
    /// So run that close now. The window is already gone, so no page can ask "Leave site?" any more: its pages close
    /// without their unload prompts, as when the person had answered Leave. Nobody hears of those closes (no delegate):
    /// the window's tabs stay in the sidebar, as after any window close. Not while Airc quits (the engine closes
    /// everything itself then).
    private func windowClosing() {
        guard !closeRequested else { return }
        #if AIRC_TESTING
        // A/B (--script windowleak): AIRC_WINDOWLEAK_BASELINE=1 is the previous behaviour.
        if ProcessInfo.processInfo.environment["AIRC_WINDOWLEAK_BASELINE"] == "1" { return }
        #endif
        delegate = nil
        DispatchQueue.main.async { [self] in
            guard !ChromiumRuntime.shuttingDown, (NSApp.delegate as? AppDelegate)?.windowSession.quitting != true else { return }
            for tab in wrappedTabs.values where !tab.isClosed { tab.dismissDevTools(); tab.core.closeNow() }
            closeRequested = true
            core.close()
        }
    }
    /// The page asked "Leave site?" and the person stayed: the window stays open.
    @objc func windowDidCancelClose(_ window: AircWindow) { closeRequested = false }
    var window: NSWindow { core.window }
    // Dedicated page container: never detach the app's sidebar/root view.
    var hostView: NSView { core.hostView }
    var activeProfile: EngineProfile? {
        get { core.activeProfile.map(engine.wrap) }
        set { core.activeProfile = (newValue as? ChromiumProfile)?.core }
    }
    func prepareProfile(_ profile: EngineProfile) {
        guard let profile = profile as? ChromiumProfile else { return }
        core.prepareProfile(profile.core)
    }
    fileprivate func wrap(_ tab: AircTab) -> ChromiumTab? {
        let key = ObjectIdentifier(tab)
        if let existing = wrappedTabs[key] { return existing }
        guard let profile = tab.profile else {
            NSLog("Airc: ignoring tab callback after its profile was destroyed")
            return nil
        }
        let result = ChromiumTab(core: tab, profile: engine.wrap(profile), owner: self)
        wrappedTabs[key] = result
        return result
    }
    func openChromiumTab(url: URL?, profile: EngineProfile, foreground: Bool) -> EngineTab {
        guard let chromiumProfile = profile as? ChromiumProfile else {
            return FailedChromiumTab(profile: profile, url: url)
        }
        var tab = core.openTab(url: url?.absoluteString ?? "about:blank",
                               profile: chromiumProfile.core, foreground: foreground)
        if tab == nil {
            NSLog("Airc: tab open failed; preparing profile Browser and retrying once")
            core.prepareProfile(chromiumProfile.core)
            tab = core.openTab(url: url?.absoluteString ?? "about:blank",
                               profile: chromiumProfile.core, foreground: foreground)
        }
        guard let tab, let result = wrap(tab) else {
            return FailedChromiumTab(profile: profile, url: url)
        }
        if foreground { activateTab(result) }
        return result
    }
    /// The Chromium panes of a split (HybridEngine.swift checks the whole split first); `focused` may be another
    /// engine's page.
    func presentChromiumPanes(_ panes: [(tab: EngineTab, host: NSView)], focused: EngineTab) throws {
        let tabs = panes.compactMap { $0.tab as? ChromiumTab }
        guard panes.count <= 4, tabs.count == panes.count,
              Set(tabs.map { ObjectIdentifier($0) }).count == panes.count,
              Set(panes.map { ObjectIdentifier($0.host) }).count == panes.count,
              tabs.allSatisfy({ $0.owner === self && !$0.isClosed }),
              panes.allSatisfy({ $0.host.window === window }) else {
            throw EngineHostingError.rejected("invalidPanes")
        }
        settlePendingHides()
        for tab in wrappedTabs.values where !tabs.contains(where: { $0 === tab }) {
            tab.core.setPageVisible(false)
        }
        for (index, pane) in panes.enumerated() {
            tabs[index].core.independentZoom = true
            tabs[index].core.attach(to: pane.host)
        }
        if tabs.contains(where: { $0 === focused }) { focusChromiumPane(focused) } else { selected = nil }
        devToolsDock.watch()
    }
    func focusChromiumPane(_ tab: EngineTab) {
        guard let tab = tab as? ChromiumTab, tab.owner === self, tab.core.pageVisible else { return }
        selected = tab
        core.activate(tab.core)
        tab.core.focus()
    }
    func moveChromiumTab(_ tab: EngineTab, profile: EngineProfile, to host: NSView) throws {
        guard let tab = tab as? ChromiumTab, let profile = profile as? ChromiumProfile else {
            throw EngineHostingError.rejected("wrongEngine")
        }
        settlePendingHides()
        // redfix: a page leaving another window with its hide still waiting there (a tab switch, then a park in the same
        // turn) settles that hide now. Otherwise its layer stayed hidden in this window (its view was never hidden, so
        // showing it here didn't bring the layer back) and the old window's late hide hid it here: the Agent card had
        // no host to show and fell back to copies (0.1.77's agentpane posted).
        if Self.settlesLeavingHide, let old = tab.owner, old !== self { old.settlePendingHide(tab) }
        if let error = core.moveTab(tab.core, profile: profile.core, to: host) {
            throw EngineHostingError.rejected(error)
        }
        let key = ObjectIdentifier(tab.core)
        if let old = tab.owner, old !== self {
            old.wrappedTabs.removeValue(forKey: key)
            if old.selected === tab { old.selected = nil }
        }
        tab.owner = self
        wrappedTabs[key] = tab
        devToolsDock.watch()
    }
    func openChromiumPeek(url: URL, opener: EngineTab, in host: NSView) throws -> EngineTab {
        guard let opener = opener as? ChromiumTab,
              let tab = core.openPeek(url: url.absoluteString, opener: opener.core, in: host) else {
            throw EngineHostingError.rejected("invalidPeek")
        }
        guard let result = wrap(tab) else { throw EngineHostingError.rejected("closedTab") }
        return result
    }
    func activateChromiumTab(_ tab: EngineTab) {
        if let failed = tab as? FailedChromiumTab {
            deactivateChromium()
            failed.view.frame = hostView.bounds
            failed.view.autoresizingMask = [.width, .height]
            hostView.addSubview(failed.view)
            return
        }
        hostView.subviews.filter { $0.identifier?.rawValue == "failedChromiumPage" }.forEach { $0.removeFromSuperview() }
        guard let tab = tab as? ChromiumTab, tab.owner === self, !tab.isClosed else { return }
        // hidecommit: the pages hidden right here (a page whose view is already hidden, e.g. by an ordered-out
        // window, or every page in the baseline arm) run Chromium's own begin/commit around the hide
        // (RenderWidgetHostViewMac::Hide); opened first, the turn's implicit transaction nests that too, as it does
        // the swap below (loadedtab probe: 271 of 4490 main-thread samples were that hide's synchronous commit).
        let nestsHide = Self.hideTransaction == "nested"
        if nestsHide { CATransaction.setDisableActions(CATransaction.disableActions()) }
        // Returning to normal presentation hides every other pane/overlay.
        if Self.defersPageHide {
            // spaceframes: the page leaving is hidden by its layer in this frame; its engine hide (NSView hidden →
            // WebContents WasHidden, 1.5–4 ms with the compositor's round trip) runs once this frame is committed.
            cancelPendingHide(tab)
            for other in wrappedTabs.values where other !== tab {
                if other.core.pageVisible, !other.core.view.isHidden, let layer = other.core.view.layer {
                    layer.isHidden = true
                    pendingHides[ObjectIdentifier(other)] = other
                } else if pendingHides[ObjectIdentifier(other)] == nil {
                    hideNow(other)
                }
            }
            if !pendingHides.isEmpty { hideAfterFrame() }
        } else {
            wrappedTabs.values.filter { $0 !== tab }.forEach { hideNow($0) }
        }
        selected = tab
        // loadedtab: Chromium shows and hides a page's view inside its own CATransaction begin/commit
        // (RenderWidgetHostNSViewBridge::SetVisible, ScopedCAActionDisabler; the same in M156 and M160). With no
        // transaction open yet in this turn, each of those is a top-level commit, sent to the window server
        // synchronously (on macOS 26 with the window's fence) in the middle of the switch: 4121 of 4490 main-thread
        // samples of loaded-tab switches on a busy window server. Opening the turn's implicit transaction first nests
        // them, so the swap reaches the screen in this turn's one commit, as every other change does. Paired A/B
        // (NIOOINNIO, 87 switches each): engine call 154 -> 2.8 ms median, switch to its commit 271 -> 150 ms.
        let swap = Self.tabSwapTransaction
        if swap == "outer" { CATransaction.begin() }
        if swap == "implicit" { CATransaction.setDisableActions(CATransaction.disableActions()) }
        Perf.time("tab.activate") { core.activate(tab.core) }
        Perf.time("tab.attach") { tab.core.attach(to: hostView) }
        if swap == "outer" { CATransaction.commit() }
        devToolsDock.watch()
        // Do not steal first responder from the command bar. UI calls focus() explicitly.
    }
    /// A page hidden in the switch itself (`activateChromiumTab`). Test builds time the ones that were shown.
    private func hideNow(_ t: ChromiumTab) {
        #if AIRC_TESTING
        let shown = t.core.pageVisible, t0 = CACurrentMediaTime()
        t.core.setPageVisible(false)
        if shown { TabHideStats.recordImmediate(start: t0) }
        #else
        t.core.setPageVisible(false)
        #endif
    }
    /// Pages whose layer is hidden in this frame and whose engine hide waits for the commit (`activateChromiumTab`).
    private var pendingHides: [ObjectIdentifier: ChromiumTab] = [:]
    private var hideObserver: CFRunLoopObserver?

    /// How the page swap sits in Core Animation transactions: "implicit" (the default). Test builds can compare in
    /// one binary with `AIRC_TAB_SWAP_CA=none` (before loadedtab) or `outer` (one explicit transaction around it).
    static let tabSwapTransaction: String = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_TAB_SWAP_CA"] ?? "implicit"
        #else
        return "implicit"
        #endif
    }()

    /// Test builds can hide the page leaving before the commit, as before spaceframes
    /// (`AIRC_SPACEFRAMES_HIDE_BASELINE=1`), to compare in one binary.
    static let defersPageHide: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_SPACEFRAMES_HIDE_BASELINE"] != "1"
        #else
        return true
        #endif
    }()

    /// redfix: a page moved to another window settles its waiting hide first, and a late hide never touches a page
    /// another window owns. `AIRC_REDFIX_MOVEHIDE_OFF=1` (test builds) is the before arm.
    static let settlesLeavingHide: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_REDFIX_MOVEHIDE_OFF"] != "1"
        #else
        return true
        #endif
    }()

    /// After Core Animation's before-waiting commit (order 2000000) in this turn, before any further event.
    private func hideAfterFrame() {
        guard hideObserver == nil else { return }
        #if AIRC_TESTING
        // redfix stress: on a busy main thread the run loop services the main queue before its before-waiting observers
        // (a pass that handled a source skips them), so a block queued by the switch (the Agent page's park) can run
        // before this hide. `AIRC_REDFIX_LATEHIDE=1` makes that order certain: the hide comes after the next main-queue turn.
        if ProcessInfo.processInfo.environment["AIRC_REDFIX_LATEHIDE"] == "1" {
            DispatchQueue.main.async { DispatchQueue.main.async { [weak self] in self?.settlePendingHides(afterCommit: true) } }
            return
        }
        #endif
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max) { [weak self] _, _ in
            self?.hideObserver = nil
            self?.settlePendingHides(afterCommit: true)
        }
        hideObserver = o
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }

    /// hidecommit: how the deferred hide (`hideAfterFrame`) sits in Core Animation transactions. "nested" (the
    /// default) opens an implicit transaction first, as the switch itself does (loadedtab): Chromium's own
    /// begin/commit around `setHidden:` (RenderWidgetHostNSViewBridge::SetVisible) then nests, and the change goes out
    /// with the next turn's commit instead of a synchronous top-level one (with the window's fence on macOS 26) here.
    /// Test builds can compare in one binary with `AIRC_TAB_HIDE_CA=sync` (before hidecommit).
    static let hideTransaction: String = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_TAB_HIDE_CA"] ?? "nested"
        #else
        return "nested"
        #endif
    }()

    /// Runs the waiting engine hides now. Every other visibility path calls this first, so a page is never left
    /// with only its layer hidden.
    func settlePendingHides() { settlePendingHides(afterCommit: false) }

    /// `afterCommit`: called once this turn's Core Animation commit is done (`hideAfterFrame`).
    private func settlePendingHides(afterCommit: Bool) {
        guard !pendingHides.isEmpty else { return }
        let tabs = pendingHides.values
        pendingHides = [:]
        #if AIRC_TESTING
        let t0 = CACurrentMediaTime()
        #endif
        // hidecommit: CA's before-waiting commit for this turn (order 2000000) has already run, so this implicit
        // transaction would wait for the next turn's; the wake-up makes that turn come now (it commits at its own
        // before-waiting, after any event that arrived meanwhile, which then shares the commit). The layer has been
        // hidden since the switch frame, so nothing on screen waits for it.
        let nests = afterCommit && Self.hideTransaction == "nested"
        if nests { CATransaction.setDisableActions(CATransaction.disableActions()) }
        defer {
            if nests { CFRunLoopWakeUp(CFRunLoopGetMain()) }
            #if AIRC_TESTING
            if afterCommit { TabHideStats.record(start: t0, nested: nests) }
            #endif
        }
        for t in tabs {
            // AppKit keeps a hidden view's layer hidden and shows it again with the view. A page shown again
            // meanwhile left this list then (`cancelPendingHide`); the selected page is never hidden here.
            guard !t.isClosed, t !== selected else { t.core.view.layer?.isHidden = false; continue }
            // A page another window owns now is that window's: only its layer comes back (with its view shown).
            if Self.settlesLeavingHide, t.owner !== self {
                if !t.core.view.isHidden { t.core.view.layer?.isHidden = false }
                continue
            }
            t.core.setPageVisible(false)
        }
    }

    /// One page's waiting hide, now (the page is leaving this window): its engine hide runs, so the view is hidden
    /// with its layer and comes back with the view wherever it is shown next.
    fileprivate func settlePendingHide(_ tab: ChromiumTab) {
        guard pendingHides.removeValue(forKey: ObjectIdentifier(tab)) != nil else { return }
        guard !tab.isClosed, tab !== selected else { tab.core.view.layer?.isHidden = false; return }
        tab.core.setPageVisible(false)
    }

    /// `tab` is shown again before its hide ran: it keeps its engine visibility and gets its layer back.
    private func cancelPendingHide(_ tab: ChromiumTab) {
        guard pendingHides.removeValue(forKey: ObjectIdentifier(tab)) != nil else { return }
        tab.core.view.layer?.isHidden = false
    }

    func deactivateChromium() {
        settlePendingHides()
        core.closeActionPopup()
        wrappedTabs.values.forEach { $0.core.setPageVisible(false) }
        core.activeProfile = nil
        selected = nil
        devToolsDock.sync()
    }
    /// Hides every Chromium page but keeps the active profile (a WebKit page is shown).
    func hideChromiumPages() {
        settlePendingHides()
        core.closeActionPopup()
        wrappedTabs.values.forEach { $0.core.setPageVisible(false) }
        selected = nil
        devToolsDock.sync()
    }
    func chromiumTabs(for profile: EngineProfile) -> [EngineTab] {
        guard let profile = profile as? ChromiumProfile else { return [] }
        return core.tabs(for: profile.core).compactMap(wrap)
    }
    func window(_ window: AircWindow, passwordPrompt prompt: [String: Any], for tab: AircTab) {
        guard let tab = wrap(tab) else { return }
        engine.passwordPromptDidChange?(tab, prompt)
    }
    func window(_ window: AircWindow, autofillPrompt prompt: [String: Any], for tab: AircTab) {
        guard let tab = wrap(tab) else { return }
        engine.autofillPromptDidChange?(tab, prompt)
    }
    func window(_ window: AircWindow, didInsert tab: AircTab, opener: AircTab?, disposition: String) {
        guard let result = wrap(tab) else { return }
        result.isPopup = disposition == "popup"
        if disposition == "foreground_tab" || disposition == "background_tab" { result.getNavigationStarted = Date() }
        let source = opener.flatMap(wrap)
        // TabStripModel observers cannot synchronously mutate the tab strip.
        DispatchQueue.main.async { [weak self] in
            guard let self, !result.isClosed else { return }
            self.delegate?.engineWindow(self, didInsertTab: result, opener: source,
                disposition: disposition == "popup" ? .popup : disposition == "background_tab" ? .background : .foreground)
        }
    }
    func window(_ window: AircWindow, didRemove tab: AircTab) {
        let key = ObjectIdentifier(tab)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // Moved out and straight back (moveTab): still ours.
            if let profile = tab.profile, self.core.tabs(for: profile).contains(where: { $0 === tab }) { return }
            if self.selected?.core === tab { self.selected = nil }
            self.wrappedTabs.removeValue(forKey: key)
        }
    }
    fileprivate func pageClosed(_ tab: ChromiumTab) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !tab.retired else { return }
            self.delegate?.engineWindow(self, tabRequestedClose: tab)
        }
    }
    func window(_ window: AircWindow, tab: AircTab, didChangeFullscreen fullscreen: Bool) {
        guard let tab = wrap(tab) else { return }
        tab.isElementFullscreen = fullscreen
        delegate?.engineWindow(self, tab: tab, didChangeFullscreen: fullscreen)
    }
    /// A key the page didn't use, before the engine tries the main menu (Chrome's delayed ⌘← ⌘→, Commands.swift).
    func window(_ window: AircWindow, handleKeyEvent event: NSEvent) -> Bool { KeyMonitor.pageDidNotUse(event) }
}

// Preserve the nonoptional EngineWindow contract without creating a page in the
// wrong profile. Keep the metadata; the page can be recreated after recovery.
private final class FailedChromiumTab: EngineTab {
    let profile: EngineProfile
    let url: URL?
    let view = NSView()
    weak var delegate: EngineTabDelegate?
    init(profile: EngineProfile, url: URL?) {
        self.profile = profile
        self.url = url
        view.identifier = NSUserInterfaceItemIdentifier("failedChromiumPage")
        let message = NSTextField(labelWithString: "Unable to open page. Close this tab and try again.")
        message.frame = NSRect(x: 24, y: 24, width: 500, height: 24)
        view.addSubview(message)
        NSLog("Airc: unable to open Chromium tab after recovery; keeping tab metadata for retry")
    }
    let tabID = -1
    let title = "Unable to open page"
    let isClosed = true
    let isLoading = false
    let progress = 0.0
    var favicon: NSImage? { nil }
    var faviconURL: URL? { nil }
    var themeColor: NSColor? { nil }
    let canGoBack = false
    let canGoForward = false
    let isAudible = false
    var isMuted = false
    func load(_ url: URL) {}
    func goBack() {}
    func goForward() {}
    func reload() {}
    func stop() {}
    func focus() {}
    func evaluate(_ script: String, completion: ((Any?) -> Void)?) { completion?(nil) }
    func snapshot(completion: @escaping (NSImage?) -> Void) { completion(nil) }
    func discard() -> Bool { false }
    func close() {}
}

final class ChromiumTab: NSObject, EngineTab, AircTabDelegate {
    let core: AircTab
    let profile: EngineProfile
    weak var owner: ChromiumWindow?
    /// Replaced by a WebKit page (HybridEngine.swift): its close isn't reported.
    var retired = false
    /// Opened by a page as a popup: it keeps Chromium (its opener talks to it).
    var isPopup = false
    /// When this page last started a navigation known to be a GET (a link, the URL bar, a new tab's address): a
    /// redirect from it to a DRM service moves the page to WebKit (HybridEngine.swift); a form's POST result never does.
    var getNavigationStarted: Date?
    weak var delegate: EngineTabDelegate?
    /// The page is in HTML5 (element) full screen, inside the browser window (the engine's FullscreenChanged).
    fileprivate(set) var isElementFullscreen = false
    /// Leaves element full screen now, as the page's own exit (fskeys: ⌘T over a full-screen video).
    func leaveElementFullscreen() { core.exitFullscreen() }
    init(core: AircTab, profile: EngineProfile, owner: ChromiumWindow) {
        self.core = core
        self.profile = profile
        self.owner = owner
        super.init()
        core.delegate = self
    }
    var tabID: Int { Int(core.tabId) }
    var view: NSView { core.view }
    var url: URL? { URL(string: core.url) }
    var title: String { core.title }
    var isLoading: Bool { core.loading }
    var progress: Double { core.progress }
    var favicon: NSImage? { core.favicon }
    var faviconURL: URL? { core.faviconURL.flatMap(URL.init(string:)) }
    var canGoBack: Bool { core.canGoBack }
    var canGoForward: Bool { core.canGoForward }
    var isAudible: Bool { core.audible }
    var isMuted: Bool { get { core.muted } set { core.muted = newValue } }
    var isClosed: Bool { core.closed }
    var themeColor: NSColor? {
        guard let hex = core.themeColor, hex.hasPrefix("#"), hex.count == 7,
              let rgb = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    func load(_ url: URL) { core.loadURL(url.absoluteString, userInitiated: true) }
    func goBack() { core.goBack() }
    func goForward() { core.goForward() }
    func reload() { core.reload() }
    func reloadIgnoringCache() { core.reloadIgnoringCache() }
    var history: (back: [EngineHistoryEntry], forward: [EngineHistoryEntry]) {
        let all = core.navigationEntries
        guard let current = all.firstIndex(where: { ($0["current"] as? Bool) == true }) else { return ([], []) }
        let entry = { (i: Int) in
            EngineHistoryEntry(offset: i - current, url: all[i]["url"] as? String ?? "", title: all[i]["title"] as? String ?? "")
        }
        return (stride(from: current - 1, through: 0, by: -1).map(entry), (current + 1 ..< all.count).map(entry))
    }
    func go(offset: Int) { core.go(toOffset: Int32(offset)) }
    func zoom(step: Int) { core.zoomStep(Int32(step.signum())) }
    var zoomFactor: Double { core.zoomFactor }
    /// Docked in its window (ChromiumDevToolsDock.swift), or undocked in Chrome's DevTools window.
    var isDevToolsOpen: Bool { !isClosed && (core.devToolsView != nil || isDevToolsUndocked) }
    /// The frontend's view while docked here (ChromiumDevToolsDock); after it leaves, `undockedTools` while it lives in
    /// another window (Chrome's DevTools window).
    weak var dockedTools: NSView?
    weak var undockedTools: NSView?
    var isDevToolsUndocked: Bool {
        guard let w = undockedTools?.window else { return false }
        return w !== owner?.window
    }
    /// A command opened DevTools with the window key: the frontend gets the keyboard once it's docked (as Chrome's).
    var focusToolsWhenDocked = false
    var toolsGeneration = 0
    func printPage(from window: NSWindow) -> Bool {
        guard owner?.window === window else { return false }
        return core.executeChromeCommand(35007) // IDC_BASIC_PRINT
    }
    private var findCompletion: ((Bool, Int?) -> Void)?
    func find(_ text: String, forward: Bool, completion: @escaping (Bool, Int?) -> Void) {
        guard !isClosed, !text.isEmpty else { stopFinding(); completion(false, 0); return }
        findCompletion = completion
        core.find(text, forward: forward)
    }
    func stopFinding() {
        findCompletion = nil
        core.stopFinding()
    }
    func stop() { core.stop() }
    func focus() { core.focus() }
    private static let evalBlocked = "__aircEvalBlocked"
    func evaluate(_ script: String, completion: ((Any?) -> Void)?) {
        // The core accepts a function body with post(kind, json), not an expression.
        // Quote the source as JSON so arbitrary quotes/newlines cannot break the wrapper.
        let data = try! JSONSerialization.data(withJSONObject: [script])
        let source = String(data: data, encoding: .utf8)!
        // A page whose CSP or Trusted Types refuse eval (Google's sign-in pages) says so instead of null.
        let body = "Promise.resolve().then(() => (0, eval)(\(source)[0])).then(value => post('result', JSON.stringify(value) ?? 'null'))"
            + ".catch(e => post('result', JSON.stringify({\(Self.evalBlocked): e instanceof EvalError || /unsafe-eval|TrustedScript|Content Security Policy/.test(String(e))})));"
        var answered = false
        func finish(_ value: Any?) {
            guard !answered else { return }
            answered = true
            completion?(value)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { finish(nil) }
        core.evaluate(body) { [core] json in
            let value = json.flatMap { $0.data(using: .utf8) }.flatMap {
                try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed])
            }
            guard let blocked = (value as? [String: Any])?[Self.evalBlocked] as? Bool else { return finish(value) }
            guard blocked else { return finish(nil) }   // the script itself threw
            // DevTools evaluates outside the page's CSP (onboarding reads Google's ListAccounts page this way).
            core.devToolsCall("Runtime.evaluate", params: ["expression": script, "returnByValue": true, "awaitPromise": true],
                              timeout: 8) { reply, _ in
                finish(((reply as? [String: Any])?["result"] as? [String: Any])?["value"])
            }
        }
    }
    func snapshot(completion: @escaping (NSImage?) -> Void) {
        core.copyPicture(5) { picture in
            completion(picture.map { NSImage(cgImage: $0, size: .zero) })
        }
    }
    @discardableResult func discard() -> Bool { core.discard() }
    func close() { dismissDevTools(); findCompletion = nil; core.close() }
    #if AIRC_TESTING
    var testPageMenu: (([String: Any]) -> [String: Any]?)?
    var testPageContext: [String: Any] = [:]
    func tab(_ tab: AircTab, runContextMenu menu: [String: Any]) -> [String: Any]? {
        testPageMenu?(menu)
    }
    #endif
    func tab(_ tab: AircTab, contextMenuItemsForPage context: [String: Any]) -> [[String: String]] {
        #if AIRC_TESTING
        testPageContext = context
        #endif
        return delegate?.tab(self, pageMenu: context) ?? []
    }
    func tab(_ tab: AircTab, contextMenuCommand id: String, text: String, modifiers: [String: NSNumber]) {
        delegate?.tab(self, pageMenuCommand: id)
    }
    func tab(_ tab: AircTab, spacesForContextMenuLink url: String) -> [[AnyHashable: Any]] {
        (owner?.engine.contextMenuSpaces?(self, url) ?? []).map { Dictionary<AnyHashable, Any>(uniqueKeysWithValues: $0.map { (AnyHashable($0.key), $0.value as Any) }) }
    }
    func tab(_ tab: AircTab, openContextMenuLink url: String, inSpace spaceID: String) {
        owner?.engine.openLinkInSpace?(self, url, spaceID)
    }
    func tab(_ tab: AircTab, didFindMatches count: Int32, active: Int32, final: Bool) {
        if final {
            let completion = findCompletion
            findCompletion = nil
            completion?(count > 0, max(0, Int(count)))
        }
        owner?.engine.findStateDidChange?(self, tab.findState)
    }
    func tab(_ tab: AircTab, didReceiveShortcut combo: String, pageUsedIt: Bool) {
        // Unconsumed keys may synchronously return through AppKit's menu. Let
        // menuFired cancel its pending command before reporting the ACK.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isClosed else { return }
            self.delegate?.tab(self, didReceiveShortcut: combo, pageUsedIt: pageUsedIt)
        }
    }
    func tabDidChangeDiscarded(_ tab: AircTab) { owner?.engine.discardedStateDidChange?(self) }
    func tabWillClose(_ tab: AircTab) { dismissDevTools(); owner?.pageClosed(self) }
    func tabDidClose(forHost tab: AircTab) { dismissDevTools(); owner?.pageClosed(self) }
    func tabDidCancelClose(_ tab: AircTab) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let owner = self.owner else { return }
            owner.delegate?.engineWindow(owner, tabCancelledClose: self)
        }
    }
    func tabWantsPasswordSuggestions(_ tab: AircTab) -> Bool {
        owner?.engine.usesHostPasswordSuggestions == true
    }
    func tabDidChangeTitle(_ tab: AircTab) { delegate?.tabDidChangeTitle(self) }
    func tabDidChangeURL(_ tab: AircTab) {
        #if AIRC_TESTING
        FixtureHosts.chromiumNavigated(url)   // wkfixturehosts: a fixture host the launch's rules don't map fails the run
        #endif
        delegate?.tabDidChangeURL(self)
        owner?.chromiumPageCommitted(self)
    }
    func tabDidChangeLoading(_ tab: AircTab) {
        if !tab.loading { getNavigationStarted = nil }   // that navigation is over; a later POST's result stays
        delegate?.tabDidChangeLoading(self)
    }
    func tabDidChangeProgress(_ tab: AircTab) { delegate?.tabDidChangeLoading(self) }
    func tab(_ tab: AircTab, didShowAutofillSuggestions items: [[String: String]]) {
        owner?.engine.autofillSuggestionsDidChange?(self, items)
    }
    func tab(_ tab: AircTab, didChangePictureInPicture state: [String: Any]) {
        AutoPiPReturn.changed(self, open: (state["active"] as? Bool) ?? false)
        owner?.engine.pictureInPictureDidChange?(self, state)
    }
    func tab(_ tab: AircTab, requestsActivation reason: String) {
        if reason == "page", core.pageVisible { owner?.focusPane(self) }
        else { owner?.engine.pictureInPictureRequestsTab?(self) }
    }
    func tabDidChangeFavicon(_ tab: AircTab) { delegate?.tabDidChangeFavicon(self) }
    func tabDidChangeNavigationState(_ tab: AircTab) { delegate?.tabDidChangeNavigationState(self) }
    func tab(_ tab: AircTab, didChangeMediaAccess access: [String: NSNumber]) {
        ChromiumSiteActivity.mediaChanged(self, core: tab, access: access)
    }
    func tab(_ tab: AircTab, didBlockPopup popup: [String: String]) {
        ChromiumSiteActivity.popupBlocked(self, core: tab, popup: popup)
    }
    /// Another app's link ("Open “App”?", PagePrompts.swift): the app's prompt card asks; without one, nothing opens.
    func tab(_ tab: AircTab, externalAppRequest request: [String: Any]) {
        #if AIRC_TESTING
        if ChromiumRuntime.externalAppsBefore { return }
        #endif
        guard !isClosed, let handler = ChromiumRuntime.externalAppHandler else {
            if let id = request["id"] as? String { AircEngine.resolveExternalApp(id, open: false, remember: false) }
            return
        }
        handler(self, request)
    }
    #if AIRC_TESTING
    /// oauthapps' before arm (AIRC_EXTERNAL_APPS_BEFORE=1): the tab doesn't answer the engine's question, as before
    /// the prompt existed, so the engine falls back to Chrome's own dialog.
    override func responds(to selector: Selector!) -> Bool {
        if ChromiumRuntime.externalAppsBefore, selector == NSSelectorFromString("tab:externalAppRequest:") { return false }
        return super.responds(to: selector)
    }
    #endif
    func tabDidChangeZoom(_ tab: AircTab) { ChromiumSiteActivity.changed(self) }
    func tabDidChangeSecurity(_ tab: AircTab) { ChromiumSiteActivity.changed(self) }
    func tabDidChangeAudio(_ tab: AircTab) { delegate?.tabDidChangeAudio(self) }
    func tabDidChangeThemeColor(_ tab: AircTab) { delegate?.tabDidChangeThemeColor(self) }
}
// Minimal startup bridge. Product permission/chooser UI must replace the default
// dismissals below before daily use. Never silently grant a page permission.
final class ChromiumRuntime: NSObject, AircEngineDelegate {
    static var linkRouter: ((EngineLinkRequest) -> Bool)?
    func engine(_ engine: AircEngine, routeLink request: [String: Any], opener: AircTab?) -> Bool {
        guard let raw = request["url"] as? String, let url = URL(string: raw) else { return false }
        let link = EngineLinkRequest(url: url,
            source: request["source"] as? String ?? "page",
            disposition: request["disposition"] as? String ?? "foreground_tab",
            sourceBundleID: request["sourceBundleID"] as? String,
            userGesture: request["userGesture"] as? Bool ?? false,
            opener: opener?.delegate as? ChromiumTab)
        if Self.linkRouter?(link) == true { return true }
        // A page's link to a DRM service plays in WebKit (HybridEngine.swift).
        guard link.source == "page", let page = link.opener as? ChromiumTab, let window = page.owner else { return false }
        return window.routeToWebKit(link, from: page)
    }
    private let started: () -> Void
    init(started: @escaping () -> Void) { self.started = started }
    static func closeWindow(_ window: EngineWindow) -> Bool {
        guard let window = window as? ChromiumWindow else { return true }
        window.closeRequested = true
        window.core.close()
        return false // The engine closes the NSWindow after cancellable beforeunload.
    }
    static var requested: Bool {
        let args = CommandLine.arguments
        return args.contains("--engine=chromium") || args.indices.contains {
            args[$0] == "--engine" && $0 + 1 < args.count && args[$0 + 1] == "chromium"
        }
    }
    static func run(arguments: [String] = CommandLine.arguments, started: @escaping () -> Void) -> Int32 {
        precondition(!arguments.isEmpty && arguments.allSatisfy { !$0.contains("\0") })
        let delegate = ChromiumRuntime(started: started)
        let strings = launchArguments(arguments).map { strdup($0)! }
        defer { strings.forEach { free($0) } }
        var arguments: [UnsafePointer<CChar>?] = strings.map { UnsafePointer<CChar>($0) } + [nil]
        return arguments.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: UnsafePointer<CChar>.self, capacity: buffer.count) {
                AircEngine.run(argc: Int32(strings.count), argv: $0, delegate: delegate)
            }
        }
    }
    /// Keep browser services without an Airc UI from fetching at startup. Coalesce repeated switches: Chromium
    /// otherwise keeps only the last value, silently dropping either the caller's features or our media-key owner.
    static func launchArguments(_ arguments: [String]) -> [String] {
        var result = arguments
        func merge(_ name: String, defaults: [String], defaultKey: String? = nil) {
            let prefix = "--" + name + "="
            var values = result.filter { $0.hasPrefix(prefix) }.flatMap {
                $0.dropFirst(prefix.count).split(separator: ",").map(String.init)
            }
            result.removeAll { $0.hasPrefix(prefix) }
            let overridden = defaultKey.map { key in values.contains { $0.hasPrefix(key + "=") } } ?? false
            if !overridden { values += defaults }
            var seen = Set<String>()
            result.append(prefix + values.filter { seen.insert($0).inserted }.joined(separator: ","))
        }
        // Airc owns Now Playing. It has no Google AI-mode omnibox or automatic translation-prompt ranking;
        // disabling the ranker leaves user-requested translation available.
        // FedCM stays on: its dialogs parent on the window's modal-dialog parent (engine 036-fedcm-dialogs.patch).
        // No code-sign clone (prelaunch): Chromium hard-links the app's main executable into a temporary bundle clone
        // at startup and unlinks it after quitting, for Chrome's in-place staged updates. Each link or unlink changes
        // the executable's ctime, and macOS then re-checks it at the next exec (AppleSystemPolicy "changetime": a
        // syspolicyd ticket check, network lookup included), so about every other launch spent 0.4–1.3 s before `main`.
        // Sparkle installs only after Airc quits, and BundleReplacementMonitor offers a restart if the bundle is
        // replaced while it runs, so the clone protects nothing here. (It also kept every replaced build's
        // 540 MB framework alive on disk until the clone was deleted.)
        merge("disable-features", defaults: ["HardwareMediaKeyHandling", "AimEnabled",
                                             "TranslateRankerQuery", "TranslateRankerEnforcement",
                                             "MacAppCodeSignClone"])
        // Avoid bulk component downloads competing with startup and session restoration. Defer the first routine
        // check to five minutes, keeping Chromium's normal five-hour schedule and on-demand requests, including CRLSet
        // and Widevine. An explicit interval still works for diagnostics. Never disable the component updater.
        merge("component-updater", defaults: ["initial-delay=300"], defaultKey: "initial-delay")
        #if AIRC_TESTING
        result = FixtureHosts.chromiumArguments(result)   // wkfixturehosts: fixture hosts no rule maps never resolve
        #endif
        return result
    }
    func engineDidStart() { started() }
    static var memoryPressureHandler: ((Int) -> Void)?
    func engine(_ engine: AircEngine, memoryPressure level: Int) {
        Self.memoryPressureHandler?(level)
    }
    /// The engine is tearing down (the quit): nothing may start an engine close any more.
    private(set) static var shuttingDown = false
    func engineWillShutDown() {
        Self.memoryPressureHandler = nil
        Self.shuttingDown = true
        // quithang: the teardown's shutdown-blocking work never waits on a starved background-QoS thread.
        QuitPriority.begin()
        #if AIRC_TESTING
        QuitDiagnostics.mark("engine shutting down; quit priority \(QuitPriority.enabled ? "on" : "off (legacy)")")
        #endif
    }
    /// A page asked "Leave site?" during the quit and the person stayed: the windows stay, and so does their session (WIN-7).
    func engineQuitCancelled() { (NSApp.delegate as? AppDelegate)?.quitCancelled() }
    func engineWindowForNewBrowser(of profile: AircProfile, type: String) -> AircWindow? { nil }
    /// SB-3: the app's prompt presenter (PagePrompts.swift). Without one every request is dismissed.
    static var permissionHandler: ((EngineTab, [String: Any]) -> Void)?
    static var permissionDismissedHandler: ((String) -> Void)?
    /// "Open “App”?" (WebKitEngine+ExternalApps.swift): the app's prompt center.
    static var externalAppHandler: ((EngineTab, [String: Any]) -> Void)?
    #if AIRC_TESTING
    static let externalAppsBefore = ProcessInfo.processInfo.environment["AIRC_EXTERNAL_APPS_BEFORE"] == "1"
    #endif
    func engine(_ engine: AircEngine, permissionRequest request: [String: Any], tab: AircTab) {
        guard let id = request["id"] as? String else { return }
        // The tab's delegate is its Swift wrapper (ChromiumTab sets itself), the page the app knows.
        guard let handler = Self.permissionHandler, let page = tab.delegate as? ChromiumTab, !page.isClosed else {
            AircEngine.resolvePermission(id, result: "dismiss", remember: false)
            return
        }
        handler(page, request)
    }
    func engine(_ engine: AircEngine, permissionRequestDismissed requestId: String) {
        Self.permissionDismissedHandler?(requestId)
    }
    func engine(_ engine: AircEngine, extensionSidePanel panel: [String: Any], tab: AircTab) {}
    /// chrome.action.openPopup (ChromiumEngine+ActionPopup.swift): the window showing `tab` presents the popup under
    /// the extension's button. Without a handler (or a window showing that page) Chromium answers "Failed to open popup."
    static var actionPopupHandler: ((ChromiumTab, String) -> Bool)?
    func engine(_ engine: AircEngine, extensionActionPopup popup: [String: Any], tab: AircTab) -> Bool {
        guard let id = popup["extensionId"] as? String, let page = tab.delegate as? ChromiumTab, !page.isClosed,
              let handler = Self.actionPopupHandler else { return false }
        return handler(page, id)
    }
    func engine(_ engine: AircEngine, extensionActionShortcut shortcut: [String: Any], tab: AircTab) -> Bool { false }
    func engineIsReservedKeyEvent(_ event: NSEvent) -> Bool { false }
    func engineIsReservedKey(_ key: String, unshiftedKey: String, modifiers: NSEvent.ModifierFlags) -> Bool { false }
    /// The app's install review (Extensions.swift). Without one every install is refused.
    static var extensionInstallHandler: (([String: Any], @escaping (Bool) -> Void) -> Void)?
    static var extensionInstallFailedHandler: ((String) -> Void)?
    func engine(_ engine: AircEngine, extensionInstallPrompt prompt: [String: Any], profile: AircProfile, tab: AircTab?) {
        guard let id = prompt["requestId"] as? String else { return }
        // Onboarding's password manager step reviews on its own window (there may be no browser window yet).
        guard let handler = ExtensionInstallBatch.reviewer ?? Self.extensionInstallHandler else {
            AircEngine.resolveExtensionInstallPrompt(id, accepted: false); return
        }
        var scoped = prompt
        scoped["profileDirectory"] = URL(fileURLWithPath: profile.path).lastPathComponent
        handler(scoped) { AircEngine.resolveExtensionInstallPrompt(id, accepted: $0) }
    }
    func engine(_ engine: AircEngine, extensionInstallFailed message: String, tab: AircTab?) {
        Self.extensionInstallFailedHandler?(message)
    }
    func engine(_ engine: AircEngine, deviceChooser chooser: [String: Any], tab: AircTab) {
        if let id = chooser["id"] as? NSNumber { AircEngine.cancelDeviceChooser(id.int32Value) }
    }
    func engine(_ engine: AircEngine, castDialog dialog: [String: Any], tab: AircTab) {
        guard let page = tab.delegate as? ChromiumTab else { return }
        tab.profile?.watchCastRoutes()
        DispatchQueue.main.async { CastCenter.shared.receive(dialog, page: page) }
    }
    func engine(_ engine: AircEngine, castRoutes routes: [[String: String]], profile: AircProfile) {
        let directory = profile.path + (profile.offTheRecord ? ":private" : "")
        DispatchQueue.main.async { CastCenter.shared.routes(routes, profile: directory) }
    }
}

// Engine pass 13's adapter (ChromiumEngine+Library.swift) and the call window (Call/CallWindow.swift): the engine
// objects behind the wrappers, an engine window around a window the app made, and the engine's question before a close
// or quit would cancel downloads.
extension ChromiumEngine {
    func core(of profile: EngineProfile) -> AircProfile? { (profile as? ChromiumProfile)?.core }
    func core(of tab: EngineTab) -> AircTab? { (tab as? ChromiumTab)?.core }
    func makeWindow(hosting window: NSWindow) -> EngineWindow {
        window.isReleasedWhenClosed = false
        return ChromiumWindow(engine: self, core: AircWindow(window: window, hostView: PageHostView(frame: .zero)))
    }
}

extension ChromiumWindow {
    @objc func window(_ window: AircWindow, confirmCloseWithDownloads count: Int32, completion: @escaping (Bool) -> Void) {
        guard let ask = ChromiumRuntime.downloadsCloseConfirmation else { return completion(true) }
        ask(Int(count), completion)
    }
}

// The page script's posts (ChromiumEngine+PageScripts.swift; Boosts).
extension ChromiumTab {
    @objc func tab(_ tab: AircTab, didReceivePageMessage kind: String, json: String, frame: String, main: Bool, origin: String) {
        ChromiumPageScripts.received(self, kind: kind, json: json, frame: frame, main: main, origin: origin)
    }
}

// Private windows (Browser/PrivateWindow.swift): the off-the-record profile of a Space's profile, one per profile while
// any private window uses it (Chrome's incognito session), destroyed after the last one closes.
extension ChromiumEngine {
    func offTheRecordProfile(for profile: EngineProfile, completion: @escaping (EngineProfile?) -> Void) {
        guard let p = profile as? ChromiumProfile else { return completion(nil) }
        core.offTheRecordProfile(for: p.core) { [self] otr, error in
            if let error { NSLog("Airc: no off-the-record profile: \(error)") }
            guard let otr else { return completion(nil) }
            let w = wrap(otr)
            // Its DRM pages (HybridEngine.swift) get a store of their own that never touches the disk: by its folder
            // name, an off-the-record profile would get its parent's persistent store.
            if w.hybrid.webKit == nil { w.hybrid.webKit = webKit.makePrivateProfile() }
            completion(w)
        }
    }
    /// The engine destroys it once no window uses it any more; calling again after that does nothing.
    func releaseOffTheRecordProfile(_ profile: EngineProfile) {
        guard let p = profile as? ChromiumProfile, p.core.offTheRecord else { return }
        profiles.removeValue(forKey: ObjectIdentifier(p.core))
        p.hybrid.webKit = nil
        core.release(p.core)
    }
    func isDestroyed(_ profile: EngineProfile) -> Bool { (profile as? ChromiumProfile)?.core.destroyed ?? true }
}
#endif
