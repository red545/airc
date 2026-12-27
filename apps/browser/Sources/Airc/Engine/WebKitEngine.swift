// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import AppKit
import CryptoKit
#if AIRC_TESTING
import Network
#endif
import WebKit
import AircKit

// The dev engine: WKWebView, one WKWebsiteDataStore per profile. This is the only file that
// imports WebKit.

final class WebKitEngine: BrowserEngine {
    /// Snapshot runs use throwaway data stores (still one per profile, so still separate).
    var linkRouter: ((EngineLinkRequest) -> Bool)?
    let ephemeral: Bool
    /// The Chromium build's WebKit pages (HybridEngine.swift): stores named from the data folder plus the profile, so a
    /// test instance (`--data-dir`) never shares the daily one's. Nil for the dev engine (its names predate this).
    let storeScope: String?
    private var profiles: [String: WebKitProfile] = [:]

    init(ephemeral: Bool, storeScope: String? = nil) {
        self.ephemeral = ephemeral
        self.storeScope = storeScope
    }

    var name: String { "WebKit (dev engine)" }
    var reportsPageShortcuts: Bool { true }

    func loadProfile(directory: String, completion: @escaping (EngineProfile?) -> Void) {
        if let p = profiles[directory] { return completion(p) }
        let store: WKWebsiteDataStore = ephemeral
            ? .nonPersistent()
            : WKWebsiteDataStore(forIdentifier: Self.storeIdentifier(for: directory, scope: storeScope))
        let p = WebKitProfile(directory: directory, dataStore: store)
        profiles[directory] = p
        completion(p)
    }

    func deleteProfile(_ profile: EngineProfile, completion: @escaping (Bool) -> Void) {
        guard let p = profile as? WebKitProfile else { return completion(false) }
        profiles[p.directory] = nil
        if ephemeral { return completion(true) }
        WKWebsiteDataStore.remove(forIdentifier: Self.storeIdentifier(for: p.directory, scope: storeScope)) { error in
            completion(error == nil)
        }
    }

    /// Whether a profile's persistent store is on disk (the drmwebkit check's cleanup).
    func storeExists(directory: String, completion: @escaping (Bool) -> Void) {
        let id = Self.storeIdentifier(for: directory, scope: storeScope)
        WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in completion(ids.contains(id)) }
    }

    /// Deletes a profile's store (its profile deleted; a test's cleanup). WebKit refuses while the store is in use (a
    /// closing page still holds it), so it tries again for a few seconds.
    func deleteStore(directory: String, completion: @escaping (Bool) -> Void) {
        profiles[directory] = nil
        if ephemeral { return completion(true) }
        let id = Self.storeIdentifier(for: directory, scope: storeScope)
        func attempt(_ left: Int) {
            WKWebsiteDataStore.remove(forIdentifier: id) { error in
                guard let error else { return completion(true) }
                guard left > 0 else {
                    NSLog("Airc: removing the WebKit data of %@ failed: %@", directory, error.localizedDescription)
                    return completion(false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { attempt(left - 1) }
            }
        }
        DispatchQueue.main.async { attempt(10) }
    }

    func makeWindow(contentRect: NSRect) -> EngineWindow {
        let window = WebKitWindow(contentRect: contentRect)
        window.linkPolicy = { [weak self] tab, url, disposition in
            self?.linkRouter?(EngineLinkRequest(url: url, source: "page", disposition: disposition,
                sourceBundleID: nil, userGesture: true, opener: tab)) ?? false
        }
        return window
    }

    /// A stable UUID per profile folder name (WebKit names data stores by UUID), and per data folder when `scope` is
    /// one.
    static func storeIdentifier(for directory: String, scope: String? = nil) -> UUID {
        let name = scope.map { "airc-webkit|\($0)|\(directory)" } ?? "airc-profile:" + directory
        var bytes = Array(SHA256.hash(data: Data(name.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50  // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}


extension WebKitEngine {
    func enterPictureInPictureForHost(_ tab: EngineTab, completion: @escaping (String, Bool) -> Void) {
        guard let page = tab as? WebKitTab else { completion("none", false); return }
        page.requestSystemPictureInPicture(forCall: true) { completion($0, false) }
    }
}
final class WebKitProfile: EngineProfile {
    let directory: String
    let dataStore: WKWebsiteDataStore
    let privateSession: Bool
    /// Shared by every tab of the profile, including popups WebKit creates from it.
    let userContent = WKUserContentController()
    let router = ScriptRouter()
    /// Downloads and Media Session tabs (WebKitEngine+Library.swift).
    private(set) lazy var library = WebKitLibrary(profile: self)
    /// Its pages' icons: the app's (on disk), or for a private session one in memory only, emptied when the session ends
    /// (PrivateBrowsing.closed).
    let icons: FaviconCache

    init(directory: String, dataStore: WKWebsiteDataStore, privateSession: Bool = false) {
        self.directory = directory
        self.dataStore = dataStore
        self.privateSession = privateSession
        icons = privateSession ? FaviconCache(memoryOnly: true) : .shared
        // micprompt: first, so every other wrapper (the media bridge binds getUserMedia) calls through it.
        userContent.addUserScript(WKUserScript(source: CaptureConsent.askScript, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: false))
        userContent.add(router, name: CaptureConsent.messageName)
        userContent.addUserScript(WKUserScript(source: Self.keysScript, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: false))
        userContent.add(router, name: "aircKeys")
        // SP-31: the link a context menu is for, from every frame, in a world of its own (pages can't post to it).
        userContent.addUserScript(WKUserScript(source: Self.contextLinkScript, injectionTime: .atDocumentStart,
                                               forMainFrameOnly: false, in: Self.linkWorld))
        userContent.add(router, contentWorld: Self.linkWorld, name: "aircContextLink")
        // wkpasskeyquit: a page's own passkey request never holds a quit or a close (first: the others wrap it).
        WebKitPasskeyGuard.install(in: userContent)
        WebKitPasskeyNotice.install(in: userContent, router: router)   // signinfix: say why a passkey sign-in can't work
        PasteAndMatchStyle.add(to: WKWebView.self)   // Edit › Paste and Match Style (Commands.swift)
        library.installMediaBridge()
        WebKitPageScripts.shared.attach(self)
        #if AIRC_TESTING
        Self.applyTestProxy(dataStore)
        #endif
    }

    #if AIRC_TESTING
    /// Checks whose first page loads at launch (oauthapps' cold start: a link launches the app) set
    /// AIRC_TEST_WEBKIT_PROXY="<port>:<domain>,<domain>": every profile's store sends those hosts to a loopback
    /// CONNECT fixture from the start, as Chromium's --host-resolver-rules does (the multi-host fixture pattern).
    /// Otherwise (wkfixturehosts) an automated launch's stores reach fixture hosts the way Chromium does, through the
    /// launch's own --host-resolver-rules (FixtureHosts.swift). Checks that set a proxy of their own call this again
    /// when they're done, so the rest of the run keeps it.
    static func applyTestProxy(_ store: WKWebsiteDataStore) {
        guard let spec = ProcessInfo.processInfo.environment["AIRC_TEST_WEBKIT_PROXY"], let colon = spec.firstIndex(of: ":"),
              let port = NWEndpoint.Port(String(spec[..<colon])) else { return FixtureHosts.applyWebKitProxy(store) }
        var config = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        config.matchDomains = spec[spec.index(after: colon)...].split(separator: ",").map(String.init)
        config.allowFailover = false
        store.proxyConfigurations = [config]
    }

    /// A check's own proxy is done: the store goes back to the launch's (above), not to none.
    static func resetTestProxy(_ store: WKWebsiteDataStore) {
        store.proxyConfigurations = []
        applyTestProxy(store)
    }
    #endif

    /// WebKit has no spare to warm. (littleaircfast measured WebKit's own prewarmed process, SPI `_warmInitialProcess`,
    /// at profile load: ~39 ms more main thread before the launch window for ~16 ms less before the page's first
    /// navigation, and one link in ten whose first navigation came 6 s late; left out.)
    func warmSpareRenderer() {}

    func clearBrowsingData(completion: @escaping () -> Void) {
        dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast,
                             completionHandler: completion)
    }

    func makeConfiguration() -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = dataStore
        c.userContentController = userContent
        c.preferences.isElementFullscreenEnabled = true
        // WebKit keeps picture in picture for Safari unless the app turns it on: requestPictureInPicture() answers
        // NotSupportedError without it (docs/user/protected-media.md).
        if c.preferences.responds(to: NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")) {
            c.preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
        }
        c.applicationNameForUserAgent = Self.safariProduct
        c.allowsAirPlayForMediaPlayback = true
        // The page's context menu has Inspect Element on every page, as Chrome's and Arc's have Inspect (WebKit shows it
        // only with developer extras on). It opens Web Inspector attached to the window (WebKitPageContextMenu.swift).
        if c.preferences.responds(to: NSSelectorFromString("_setDeveloperExtrasEnabled:")) {
            c.preferences.setValue(true, forKey: "developerExtrasEnabled")
        }
        return c
    }

    /// Safari's own product token with this Mac's Safari version, so sites see Safari (the DRM services pick FairPlay
    /// by browser and refuse ones they don't know). This and the picture in picture preference above are adapted from
    /// Cra's WebKitBrowser.swift (MIT License; see NOTICE).
    static let safariProduct: String = {
        let paths = ["/Applications/Safari.app", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"]
        let version = paths.lazy.compactMap { Bundle(path: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }.first
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let parts = (version ?? "\(max(os.majorVersion, 18)).0").split(separator: ".")
        return "Version/\(parts.prefix(2).joined(separator: ".")) Safari/605.1.15"
    }()

    /// CB-3: after a ⌘/⌃ shortcut reaches the page, reports whether the page used it (`preventDefault`), once every
    /// handler has run. The app then runs the browser's command, or waits for a second press.
    static let keysScript = """
    (function(){
      if (window.__aircKeys) return; window.__aircKeys = true;
      window.addEventListener('keydown', function(e){
        if (!(e.metaKey || e.ctrlKey)) return;
        // ⌥ changes the character (⌥⌘V is "√"): then the letter's key, as the app and Chromium name it.
        var key = e.altKey && /^Key[A-Z]$/.test(e.code) ? e.code.slice(3) : (e.key || '');
        var modifiers = (e.metaKey ? 'cmd+' : '') + (e.ctrlKey ? 'ctrl+' : '') + (e.altKey ? 'alt+' : '') + (e.shiftKey ? 'shift+' : '');
        var combo = modifiers + key.toLowerCase();
        setTimeout(function(){
          // Chrome's own ⌘B ⌘I ⌘U in a rich text field the page left alone (WebKit has no such keys).
          var format = e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey && {b: 'bold', i: 'italic', u: 'underline'}[key.toLowerCase()];
          if (format && !e.defaultPrevented && e.target && e.target.isContentEditable) document.execCommand(format);
          try { window.webkit.messageHandlers.aircKeys.postMessage({combo: combo, code: e.code, modifiers: modifiers, option: e.altKey, shift: e.shiftKey, prevented: e.defaultPrevented}); } catch (x) {}
        }, 0);
      }, true);
    })();
    """

    /// DOM key values include Option's character. Match the native command's
    /// spelling on the current layout, including French/Swiss shifted brackets.
    /// These DOM positions correspond to macOS virtual key codes 0...50.
    static let shortcutKeyCodes = ["KeyA", "KeyS", "KeyD", "KeyF", "KeyH", "KeyG", "KeyZ", "KeyX", "KeyC", "KeyV", "IntlBackslash", "KeyB", "KeyQ", "KeyW",
        "KeyE", "KeyR", "KeyY", "KeyT", "Digit1", "Digit2", "Digit3", "Digit4", "Digit6", "Digit5", "Equal", "Digit9", "Digit7",
        "Minus", "Digit8", "Digit0", "BracketRight", "KeyO", "KeyU", "BracketLeft", "KeyI", "KeyP", "Enter", "KeyL", "KeyJ", "Quote", "KeyK",
        "Semicolon", "Backslash", "Comma", "Slash", "KeyN", "KeyM", "Period", "Tab", "Space", "Backquote"]

    static func shortcutCombo(_ body: [String: Any], layout: ShortcutCenter.Layout? = ShortcutCenter.currentLayout()) -> String {
        let fallback = body["combo"] as? String ?? ""
        guard body["option"] as? Bool == true, let code = body["code"] as? String,
              let index = shortcutKeyCodes.firstIndex(of: code), let modifiers = body["modifiers"] as? String,
              let key = layout?(UInt16(index), body["shift"] as? Bool == true, false) else { return fallback }
        return modifiers + key.lowercased()
    }

    static let linkWorld = WKContentWorld.world(name: "airc-context-link")
    /// Sent before WebKit shows its menu (same connection, in order): the link under the pointer, "" for none.
    static let contextLinkScript = """
    (function(){
      if (window.__aircContextLink) return; window.__aircContextLink = true;
      window.addEventListener('contextmenu', function(e){
        var href = '';
        var path = e.composedPath ? e.composedPath() : [];
        for (var i = 0; i < path.length; i++) {
          var n = path[i];
          if (n && n.nodeType === 1 && (n.localName === 'a' || n.localName === 'area') && n.href) { href = String(n.href); break; }
        }
        try { window.webkit.messageHandlers.aircContextLink.postMessage(href); } catch (x) {}
      }, true);
    })();
    """

    /// Reports whether any audible media plays, so the sidebar can show the speaker (SB-44).
    static let audioScript = """
    (function(){
      if (window.__aircAudio) return; window.__aircAudio = true;
      function report(){
        var playing = Array.prototype.some.call(document.querySelectorAll('audio,video'), function(m){
          return !m.paused && !m.ended && !m.muted && m.volume > 0 && m.readyState > 2; });
        try { window.webkit.messageHandlers.aircAudio.postMessage(playing); } catch (e) {}
      }
      ['play','playing','pause','ended','volumechange','emptied'].forEach(function(e){
        document.addEventListener(e, report, true); });
    })();
    """
}

/// Routes script messages to the tab whose web view sent them.
final class ScriptRouter: NSObject, WKScriptMessageHandler {
    private let tabs = NSMapTable<WKWebView, WebKitTab>.weakToWeakObjects()

    func register(_ tab: WebKitTab) {
        tabs.setObject(tab, forKey: tab.webView)
        WebKitPasskeyGuard.register(tab)
    }
    func tab(for webView: WKWebView) -> WebKitTab? { tabs.object(forKey: webView) }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let wv = message.webView, let tab = tabs.object(forKey: wv) else { return }
        if message.name == CaptureConsent.messageName, let raw = message.body as? String, let kind = CaptureConsent.Kind(rawValue: raw),
           let origin = CaptureConsent.origin(of: message.frameInfo.securityOrigin) {
            CaptureConsent.pageAsked(kind, tab: tab, origin: origin)
        }
        if message.name == "aircAudio", let playing = message.body as? Bool {
            tab.setAudible(playing)
        }
        if message.name == "aircContextLink", let href = message.body as? String {
            (tab.webView as? PageMenuWebView)?.noteContextLink(href)
        }
        if message.name == WebKitPasskeyNotice.messageName {
            NotificationCenter.default.post(name: WebKitPasskeyNotice.didFail, object: tab)
        }
        if message.name == "aircKeys", let body = message.body as? [String: Any], let prevented = body["prevented"] as? Bool {
            tab.delegate?.tab(tab, didReceiveShortcut: WebKitProfile.shortcutCombo(body), pageUsedIt: prevented)
        }
    }
}

final class WebKitWindow: EngineWindow {
    let window: NSWindow
    let hostView: NSView
    weak var delegate: EngineWindowDelegate?
    var activeProfile: EngineProfile?
    private(set) var tabs: [WebKitTab] = []
    private weak var shown: WebKitTab?
    /// The Chromium build (HybridEngine.swift): a link a page follows, before WebKit does (`newTab` for target=_blank and
    /// ⌘-click, with `background` for ⌘-click). True: the window took it and the page doesn't navigate.
    /// A link the person clicked, with its disposition as Chromium names it (LinkRouting.webKitDisposition): true when
    /// the app took it (Peek, a rule's Space, another engine), so the page doesn't follow it.
    var linkPolicy: ((_ tab: WebKitTab, _ url: URL, _ disposition: String) -> Bool)?

    convenience init(contentRect: NSRect) {
        self.init(window: BrowserHostWindow(contentRect: contentRect,
                                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                              backing: .buffered, defer: false))
    }

    /// Around a window the app made (the call window's panel).
    convenience init(window: NSWindow) {
        let host = PageHostView(frame: NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size))
        host.wantsLayer = true
        host.autoresizesSubviews = true
        self.init(window: window, hostView: host)
    }

    /// Around another engine's window and its page host (the Chromium build's WebKit pages).
    init(window: NSWindow, hostView: NSView) {
        self.window = window
        window.isReleasedWhenClosed = false
        self.hostView = hostView
    }

    func prepareProfile(_ profile: EngineProfile) {}

    func openTab(url: URL?, profile: EngineProfile, foreground: Bool) -> EngineTab {
        openTab(url: url, profile: profile as! WebKitProfile, hostProfile: nil, foreground: foreground)
    }

    /// `hostProfile`: the Chromium build's profile the page counts as (its `profile`).
    func openTab(url: URL?, profile p: WebKitProfile, hostProfile: EngineProfile?, foreground: Bool) -> WebKitTab {
        let tab = WebKitTab(configuration: p.makeConfiguration(), profile: p, window: self, hostProfile: hostProfile)
        tabs.append(tab)
        if let url { tab.load(url) }
        if foreground { activateTab(tab) }
        return tab
    }

    /// PK-1: a link in Peek over the page, in `host`, in the opener's profile.
    func openPeek(url: URL, opener: EngineTab, in host: NSView) throws -> EngineTab {
        guard let o = opener as? WebKitTab, !o.isClosed, host.window === window else { throw EngineHostingError.rejected("invalidPeek") }
        return openPeek(url: url, profile: o.webKitProfile, hostProfile: o.hostProfile, in: host)
    }

    func openPeek(url: URL, profile: WebKitProfile, hostProfile: EngineProfile?, in host: NSView) -> WebKitTab {
        let tab = WebKitTab(configuration: profile.makeConfiguration(), profile: profile, window: self, hostProfile: hostProfile)
        tabs.append(tab)
        tab.webView.frame = host.bounds
        tab.webView.autoresizingMask = [.width, .height]
        host.addSubview(tab.webView)
        tab.load(url)
        return tab
    }

    /// A tab WebKit created for a popup or target=_blank link.
    func adopt(configuration: WKWebViewConfiguration, opener: WebKitTab, disposition: TabDisposition) -> WKWebView {
        let tab = WebKitTab(configuration: configuration, profile: opener.webKitProfile, window: self, hostProfile: opener.hostProfile)
        tabs.append(tab)
        delegate?.engineWindow(self, didInsertTab: tab, opener: opener, disposition: disposition)
        return tab.webView
    }

    /// A tab created by us on the page's behalf (⌘-click), announced like a WebKit-created one.
    func adoptExisting(_ tab: WebKitTab, opener: WebKitTab, disposition: TabDisposition) {
        tabs.append(tab)
        delegate?.engineWindow(self, didInsertTab: tab, opener: opener, disposition: disposition)
    }

    /// Recently shown pages stay in the window, hidden: showing one again is a visibility flip instead of re-hosting
    /// a web view (the bulk of a Space switch's frame). Older ones are taken out.
    private var attached: [WebKitTab] = []
    static let keepAttached = 6

    /// SV-1: the tabs shown in a split's panes (each web view in its pane's host view), in pane order.
    private var paneTabs: [WebKitTab] = []

    func presentPanes(_ panes: [(tab: EngineTab, host: NSView)], focused: EngineTab) throws {
        let tabs = panes.compactMap { $0.tab as? WebKitTab }
        guard (1...4).contains(panes.count), tabs.count == panes.count,
              Set(tabs.map(ObjectIdentifier.init)).count == panes.count,
              Set(panes.map { ObjectIdentifier($0.host) }).count == panes.count,
              tabs.allSatisfy({ $0.window === self && !$0.isClosed }),
              panes.allSatisfy({ $0.host.window === window }), tabs.contains(where: { $0 === focused }) else {
            throw EngineHostingError.rejected("invalidPanes")
        }
        attachPanes(zip(tabs, panes).map { (tab: $0, host: $1.host) })
        focusPane(focused)
    }

    /// Shows these panes (the Chromium build: a split's WebKit panes) and hides the page shown alone.
    func attachPanes(_ panes: [(tab: WebKitTab, host: NSView)]) {
        for old in visibleTabs where !panes.contains(where: { $0.tab === old }) { old.leaveElementFullscreen() }
        shown?.webView.isHidden = true
        shown = nil
        for old in paneTabs where !panes.contains(where: { $0.tab === old }) { old.webView.removeFromSuperview() }
        for (t, host) in panes {
            attached.removeAll { $0 === t }
            if t.webView.superview !== host {
                t.webView.frame = host.bounds
                t.webView.autoresizingMask = [.width, .height]
                host.addSubview(t.webView)
            }
            t.webView.isHidden = false
        }
        paneTabs = panes.map(\.tab)
        WebKitInspectorDock.follow(tabs)
    }

    /// The pages on screen: the one shown alone, or a split's panes.
    var visibleTabs: [WebKitTab] { (shown.map { [$0] } ?? []) + paneTabs }

    /// Puts a page in a host the app keeps itself (Peek's card), as `openPeek` does.
    func place(_ t: WebKitTab, in host: NSView) {
        guard t.webView.superview !== host else { return }
        t.webView.removeFromSuperview()
        t.webView.frame = host.bounds
        t.webView.autoresizingMask = [.width, .height]
        host.addSubview(t.webView)
        t.webView.isHidden = false
    }

    func focusPane(_ tab: EngineTab) {
        guard let t = tab as? WebKitTab, paneTabs.contains(where: { $0 === t }) else { return }
        t.focus()
    }

    /// Back to one page: the panes' web views leave their pane hosts.
    private func leavePanes(except keep: WebKitTab? = nil) {
        for t in paneTabs where t !== keep { t.leaveElementFullscreen(); t.webView.removeFromSuperview(); t.webView.isHidden = false }
        paneTabs = []
    }

    func activateTab(_ tab: EngineTab) {
        guard let t = tab as? WebKitTab else { return }
        if !paneTabs.isEmpty { leavePanes(except: t) }
        // WebKit temporarily moves its view into its fullscreen window. Reselecting the same tab must not
        // steal it from there; WebKit restores its placeholder when the presentation ends.
        if shown === t, t.webView.fullscreenState != .notInFullscreen { return }
        guard shown !== t || t.webView.superview !== hostView else { return }
        t.closeMediaPresentations()
        shown?.leaveElementFullscreen()
        shown?.webView.isHidden = true
        // wkfsflip: a page switched back to while it still leaves element full screen is in WebKit's full-screen window.
        // Taking its view now pulls it out mid-exit; WebKit puts it back here when the exit ends, so place it then.
        if WebKitTab.singleFullscreenExit, t.webView.superview !== hostView, t.webView.fullscreenState != .notInFullscreen,
           let w = t.webView.window, w !== hostView.window {
            t.noteFullscreen("show waits for the exit")
            t.leaveElementFullscreen { [weak self, weak t] in
                guard let self, let t, self.shown === t, t.webView.superview !== self.hostView else { return }
                t.webView.frame = self.hostView.bounds
                t.webView.autoresizingMask = [.width, .height]
                self.hostView.addSubview(t.webView)
                t.webView.isHidden = false
            }
        } else if t.webView.superview !== hostView {
            t.webView.frame = hostView.bounds
            t.webView.autoresizingMask = [.width, .height]
            hostView.addSubview(t.webView)
        }
        t.webView.isHidden = false
        attached.removeAll { $0 === t }
        attached.append(t)
        while attached.count > Self.keepAttached {
            let old = attached.removeFirst()
            if old.inspectorView != nil { old.closeDevTools() }   // its attached Inspector goes with its page
            old.webView.removeFromSuperview()
            old.webView.isHidden = false
        }
        shown = t
        WebKitInspectorDock.follow(tabs)
    }

    func deactivateAll() {
        shown?.leaveElementFullscreen()
        shown?.webView.isHidden = true
        shown = nil
        leavePanes()
        WebKitInspectorDock.follow(tabs)
    }

    func tabs(for profile: EngineProfile) -> [EngineTab] {
        tabs.filter { $0.profile === profile }
    }

    func remove(_ tab: WebKitTab) {
        if shown === tab { deactivateAll() }
        paneTabs.removeAll { $0 === tab }
        attached.removeAll { $0 === tab }
        tabs.removeAll { $0 === tab }
    }

    /// The same live page into this window (Little Arc's Open in, the call window): its web view changes host, and its
    /// scripts, media and calls go on. Into `hostView` it is the shown page.
    func moveTab(_ tab: EngineTab, profile: EngineProfile, to host: NSView) throws {
        guard let t = tab as? WebKitTab, !t.isClosed else { throw EngineHostingError.rejected("closedTab") }
        guard t.profile === profile else { throw EngineHostingError.rejected("profileMismatch") }
        guard host.window === window, host !== t.webView, !host.isDescendant(of: t.webView) else {
            throw EngineHostingError.rejected("invalidHost")
        }
        t.window?.remove(t)
        t.window = self
        tabs.append(t)
        if host === hostView { return activateTab(t) }
        t.webView.frame = host.bounds
        t.webView.autoresizingMask = [.width, .height]
        host.addSubview(t.webView)
        t.webView.isHidden = false
    }
}

final class WebKitTab: NSObject, EngineTab, WKNavigationDelegate, WKUIDelegate {
    /// littleaircfast: the process's first navigation decision is on the launch timeline (web process start).
    private static var askedFirstNavigation = false
    /// Web Inspector's page while attached next to this tab's web view (WebKitInspectorDock).
    weak var inspectorView: NSView?
    /// Bumped by every show and close: a late attach or re-close from an older one does nothing.
    var inspectorGeneration = 0
    private var closingMediaPresentations = false
    private var mediaPresentationCloseCompletions: [() -> Void] = []

    /// One exit transaction owns the page until WebKit reports that its native
    /// presentations have ended. A native Return button is already exiting;
    /// selecting its tab must not start another native close transaction.
    var nativePictureInPictureReturnInFlight = false

    /// System picture in picture open/close serialization (SystemPictureInPicture in WebKitMediaControls.swift):
    /// tray/teardown closes still running, including their playback step, and the entry being requested now.
    var systemPictureInPictureCloses = 0
    /// An open came after a pausing close: the close leaves playback alone (the newer request wants the video).
    var systemPictureInPicturePauseSuperseded = false
    // Keep the reason with this entry, including while its script waits for WebKit's native notification.
    // A skipped automatic entry (e.g. muted video) must not mark the next manual player as automatic.
    var systemPictureInPictureEntry: (automatic: Bool, completions: [((String) -> Void)?])?
    /// A close, Return or teardown still owns this page's presentation; an open waits for it.
    var isClosingSystemPictureInPicture: Bool {
        systemPictureInPictureCloses > 0 || closingMediaPresentations || nativePictureInPictureReturnInFlight
    }

    /// Closes the page's picture in picture, video presentation modes and element full screen, then calls back once
    /// WebKit has ended them. fskeys: the wait covers only what was there when this close began (or what its script
    /// asked to end). Showing a tab starts a close (activateTab); a page entering full screen right after used to keep
    /// that close waiting for it forever, and every later leave of that tab (⌘T, a tab or Space switch) was a no-op,
    /// the page left in WebKit's full-screen window. A full screen that doesn't end is asked again in the top document
    /// (the media frame may be another frame), and after 4 s the close ends anyway: never a stuck tab.
    func closeMediaPresentations(completion: (() -> Void)? = nil) {
        SystemPictureInPicture.track(self)
        if let completion { mediaPresentationCloseCompletions.append(completion) }
        guard !closingMediaPresentations else { return }
        closingMediaPresentations = true
        let frame = webKitProfile.library.mediaFrame(of: self)
        let start = CACurrentMediaTime()
        var waitsForFullscreen = webView.fullscreenState != .notInFullscreen
        var waiting = false, reasked = false
        func end(_ how: String) {
            #if AIRC_TESTING
            Self.presentationCloses.append(String(format: "%@ %.0f ms (full screen %@)", how, (CACurrentMediaTime() - start) * 1000,
                                                  waitsForFullscreen ? "waited" : "not waited"))
            #endif
            // The delegate can announce inline from inside WebKit's exit
            // callback. Leave that stack before a caller detaches the view.
            DispatchQueue.main.async { [self] in
                nativePictureInPictureReturnInFlight = false
                closingMediaPresentations = false
                let callbacks = mediaPresentationCloseCompletions
                mediaPresentationCloseCompletions.removeAll()
                callbacks.forEach { $0() }
                SystemPictureInPicture.closeFinished()
            }
        }
        func waitForNativeExit() {
            if Self.unboundedPresentationClose {   // the before arm (test builds): wait for whatever is open, for ever
                guard !SystemPictureInPicture.isOpen(self), webView.fullscreenState == .notInFullscreen else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: waitForNativeExit)
                    return
                }
                return end("closed")
            }
            let fullscreen = waitsForFullscreen && webView.fullscreenState != .notInFullscreen
            // Picture in picture: as before, whatever is open (a player opening during the close is closed by its script).
            let pip = SystemPictureInPicture.isOpen(self)
            guard fullscreen || pip else { return end("closed") }
            let elapsed = CACurrentMediaTime() - start
            if elapsed > 4 { return end("gave up after") }
            if fullscreen, !reasked, elapsed > 1, !Self.singleFullscreenExit || webView.fullscreenState == .inFullscreen {
                reasked = true
                noteFullscreen("close: exit asked again after 1 s")
                webView.evaluateJavaScript(Self.exitFullscreenScript, completionHandler: nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: waitForNativeExit)
        }
        func startWaiting() {
            guard !waiting else { return }
            waiting = true
            waitForNativeExit()
        }
        DispatchQueue.main.async { [self] in
            if nativePictureInPictureReturnInFlight { return startWaiting() }
            // The full screen may be the top document's while the media plays in a frame.
            // wkfsflip: WebKit already leaving the full screen (Esc, ⌘T, an earlier close) gets no second exit: one sent now
            // reached WebKit just after its exit ended and started an exit that never ends (fullscreenState 3, no window).
            let askExit = !Self.singleFullscreenExit || webView.fullscreenState != .exitingFullscreen
            if !askExit { noteFullscreen("close: exit already running, not asked again") }
            if waitsForFullscreen, askExit, !Self.unboundedPresentationClose, let frame, !frame.isMainFrame {
                noteFullscreen("close: exit asked (top document)")
                webView.evaluateJavaScript(Self.exitFullscreenScript, completionHandler: nil)
            }
            // A page script that never settles doesn't hold the close: it waits for WebKit itself after 1.5 s.
            if !Self.unboundedPresentationClose {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { startWaiting() }
            }
            if waitsForFullscreen, askExit { noteFullscreen("close: exit asked") }
            // Use the page's single exit promise, shared with tray Hide/Close.
            // Calling closeAllMediaPresentations while this exit (or PIPAgent's
            // Return) is pending creates a second WebKit completion aggregator.
            // Each step waits at most 1.5 s, so a promise that never settles can't keep the shared one forever.
            webView.callAsyncJavaScript("""
                if (!window.__aircPresentationExit) {
                    const bounded = p => Promise.race([Promise.resolve(p).catch(() => {}), new Promise(r => setTimeout(r, 1500))]);
                    window.__aircPresentationExit = (async () => {
                        const videos = Array.from(document.querySelectorAll('video'));
                        await bounded(Promise.all(videos.map(v => Promise.resolve(v.__aircPiPEntry).catch(() => {}))));
                        if (document.pictureInPictureElement && document.exitPictureInPicture) {
                            await bounded(document.exitPictureInPicture());
                        }
                        // redfix: a video in the element full screen (itself, or inside it) reads 'fullscreen' here too; its
                        // own inline request started a second exit next to the element exit below, and WebKit's
                        // full-screen window stayed up ~1 s after leaving (a tab or Space switch). The element exit ends it.
                        const fs = document.fullscreenElement || document.webkitFullscreenElement;
                        for (const v of videos) {
                            if (oneVideoExit && fs && (fs === v || fs.contains(v))) continue;
                            if (v.webkitPresentationMode && v.webkitPresentationMode !== 'inline')
                                v.webkitSetPresentationMode('inline');
                        }
                        if (document.fullscreenElement && document.exitFullscreen) {
                            if (!askExit) return true;
                            const exit = document.exitFullscreen();
                            await bounded(exit);
                            return true;
                        } else if (document.webkitFullscreenElement && document.webkitExitFullscreen) {
                            if (askExit) document.webkitExitFullscreen();
                            return true;
                        }
                        return false;
                    })().finally(() => { delete window.__aircPresentationExit; });
                }
                return await window.__aircPresentationExit;
                """, arguments: ["askExit": askExit, "oneVideoExit": Self.oneVideoExit], in: frame, in: .page) { result in
                if case .success(let asked) = result, (asked as? Bool) == true { waitsForFullscreen = true }
                startWaiting()
            }
        }
    }

    /// The top document's own exit, as Esc or the page's button: what a stuck presentation exit asks again.
    static let exitFullscreenScript = """
        (document.fullscreenElement && document.exitFullscreen ? document.exitFullscreen().catch(() => {}) :
         document.webkitFullscreenElement && document.webkitExitFullscreen && document.webkitExitFullscreen()), true
        """

    /// redfix: a video in the element full screen leaves with the element exit only (no inline request of its own).
    /// `AIRC_REDFIX_VIDEOEXIT_OFF=1` (test builds) is the before arm.
    #if AIRC_TESTING
    static let oneVideoExit = ProcessInfo.processInfo.environment["AIRC_REDFIX_VIDEOEXIT_OFF"] != "1"
    #else
    static let oneVideoExit = true
    #endif

    #if AIRC_TESTING
    /// wkfsflip: `AIRC_WKFSFLIP_OFF=1` sends element full-screen exits as before (the before arm): a close, a leave's retry
    /// and the 1 s re-ask ask again while WebKit is still leaving, and a page shown mid-exit is taken out of WebKit's window.
    static let singleFullscreenExit = ProcessInfo.processInfo.environment["AIRC_WKFSFLIP_OFF"] != "1"
    /// Every fullscreenState change (KVO) and every exit this tab sent, with its time (`--script cbfocus` fsflip).
    static var fullscreenTrail: [(time: Double, tab: Int, what: String)] = []
    /// Every window's native full-screen transition and key change (WebKit's own WebCoreFullScreenWindow included), in the
    /// trail as tab -1 (wkfsnative: its window stayed up and key after WebKit reached state 0).
    private static var windowWatchers: [NSObjectProtocol] = []
    static func watchFullscreenWindows() {
        guard windowWatchers.isEmpty else { return }
        let names: [(Notification.Name, String)] = [
            (NSWindow.willEnterFullScreenNotification, "willEnter"), (NSWindow.didEnterFullScreenNotification, "didEnter"),
            (NSWindow.willExitFullScreenNotification, "willExit"), (NSWindow.didExitFullScreenNotification, "didExit"),
            (NSWindow.didBecomeKeyNotification, "key"), (NSWindow.willCloseNotification, "close"),
            (NSWindow.didChangeOcclusionStateNotification, "occlusion"),
        ]
        for (n, tag) in names {
            windowWatchers.append(NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { note in
                guard let w = note.object as? NSWindow else { return }
                let cls = String(describing: type(of: w))
                guard cls.contains("FullScreen") || tag == "key" else { return }
                fullscreenTrail.append((CACurrentMediaTime(), -1, "\(cls) \(tag) (visible \(w.isVisible), full \(w.styleMask.contains(.fullScreen)))"))
            })
        }
    }
    /// The visible full-screen windows that aren't a browser window: class, full screen, key, alpha (the checks' stuck lines).
    static func fullscreenWindowsDescription() -> String {
        NSApp.windows.filter { $0.isVisible && String(describing: type(of: $0)).contains("FullScreen") }
            .map { "\(type(of: $0))(full \($0.styleMask.contains(.fullScreen)), key \($0.isKeyWindow), alpha \($0.alphaValue), "
                + "on Space \($0.isOnActiveSpace), \(Int($0.frame.width))x\(Int($0.frame.height)))" }
            .joined(separator: " ")
    }
    func noteFullscreen(_ what: String) {
        Self.fullscreenTrail.append((CACurrentMediaTime(), tabID, what + " [state \(webView.fullscreenState.rawValue)]"))
    }
    /// Each presentation close: how it ended ("closed", "gave up after") and how long it took (`--script cbfocus`).
    static var presentationCloses: [String] = []
    /// `AIRC_FSKEYS_BEFORE=1`: the close waits for any open presentation without a bound, as before fskeys.
    static let unboundedPresentationClose = ProcessInfo.processInfo.environment["AIRC_FSKEYS_BEFORE"] == "1"
    #else
    static let unboundedPresentationClose = false
    static let singleFullscreenExit = true
    @inline(__always) func noteFullscreen(_ what: @autoclosure () -> String) {}
    #endif

    /// End only an element presentation, never the browser's native fullscreen or a standalone PiP player.
    /// Use WebKit's presentation API so its temporary window and placeholder are cleaned up too.
    private var closingElementFullscreen = false
    private var fullscreenExitCompletions: [() -> Void] = []

    func leaveElementFullscreen(completion: (() -> Void)? = nil) {
        #if AIRC_TESTING
        elementFullscreenExitRequests += 1
        #endif
        if let completion { fullscreenExitCompletions.append(completion) }
        guard !closingElementFullscreen else { return }
        func finished() {
            closingElementFullscreen = false
            let callbacks = fullscreenExitCompletions
            fullscreenExitCompletions.removeAll()
            callbacks.forEach { $0() }
        }
        guard webView.fullscreenState != .notInFullscreen else { return finished() }
        closingElementFullscreen = true
        // fskeys: a close already running (a tab just shown) may not be waiting for this full screen: once it ends with
        // the page still in full screen, a close of this leave's own asks for it (within 4 s of the request).
        let start = CACurrentMediaTime()
        func attempt() {
            noteFullscreen("leave: close (state \(webView.fullscreenState.rawValue))")
            closeMediaPresentations { [self] in settle() }
        }
        func settle() {
            guard !Self.unboundedPresentationClose, webView.fullscreenState != .notInFullscreen, CACurrentMediaTime() - start < 4 else {
                return finished()
            }
            // wkfsflip: WebKit is still leaving: wait for that exit, never start a second one over it.
            if Self.singleFullscreenExit, webView.fullscreenState == .exitingFullscreen {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: settle)
            }
            attempt()
        }
        attempt()
    }

    #if AIRC_TESTING
    private(set) var elementFullscreenExitRequests = 0
    #endif

    private static var nextID = 1
    let tabID: Int
    let webView: WKWebView
    let webKitProfile: WebKitProfile
    var developerNavigationGeneration = 0
    weak var window: WebKitWindow?
    weak var delegate: EngineTabDelegate?
    /// The Chromium build: the app's profile this page counts as (its WebKit store is `webKitProfile`'s).
    let hostProfile: EngineProfile?
    private var observations: [NSKeyValueObservation] = []

    private(set) var favicon: NSImage?
    private(set) var faviconURL: URL?
    private(set) var isAudible = false
    private(set) var isClosed = false
    /// tailreds8: the main-frame GET this page was opening and hasn't committed yet. When its web content process ends
    /// before the commit (0.1.71's tail: WebKit's GPU process hung three times and WebKit ended the page's process,
    /// "GPUProcessCrashedTooManyTimes"), reload() has no item to reload, or reloads the page it was leaving, and the
    /// navigation is lost: an agent's task page stayed about:blank. That request is opened again instead, once.
    var pendingRequest: URLRequest?
    var pendingRetried = false

    /// wkfsnative part 2: WebKit sometimes leaves its element full-screen window (WebCoreFullScreenWindow) up after the page
    /// is out of full screen: AppKit's didExit came, WebKit reached `.notInFullscreen` and put the page back in the browser
    /// window, but never ordered its window out. It stayed on screen over the browser window, screen-sized and key (3 of 18
    /// fsflip rounds on buildmac; after ⌘T the Command Bar's keys went to it). Normally WebKit orders it out 0.6-1.6 s after
    /// its state 0 (but it had the page back already). `fullscreenWindowGrace` (the next turns) after state 0, such a window (no longer in full screen, not holding this
    /// page) is ordered out here, and if it had the keyboard, the page's browser window gets it back.
    /// `AIRC_WKFSWIN_OFF=1` (test builds) is the before arm; `AIRC_WKFSWIN_GRACE=<s>` tunes the wait.
    #if AIRC_TESTING
    static let ordersOutLeftFullscreenWindow = ProcessInfo.processInfo.environment["AIRC_WKFSWIN_OFF"] != "1"
    static let fullscreenWindowGrace = ProcessInfo.processInfo.environment["AIRC_WKFSWIN_GRACE"].flatMap(Double.init) ?? 0.05
    #else
    static let ordersOutLeftFullscreenWindow = true
    static let fullscreenWindowGrace = 0.05
    #endif
    private var fullscreenWindowCheck: DispatchWorkItem?

    private func fullscreenStateChanged() {
        fullscreenWindowCheck?.cancel()
        guard Self.ordersOutLeftFullscreenWindow, webView.fullscreenState == .notInFullscreen else { return }
        let work = DispatchWorkItem { [weak self] in self?.orderOutLeftFullscreenWindow() }
        fullscreenWindowCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fullscreenWindowGrace, execute: work)
    }

    private func orderOutLeftFullscreenWindow() {
        guard webView.fullscreenState == .notInFullscreen, let home = webView.window,
              !String(describing: type(of: home)).contains("FullScreen") else { return }
        for w in NSApp.windows where w.isVisible && w !== home && String(describing: type(of: w)) == "WebCoreFullScreenWindow"
            && !w.styleMask.contains(.fullScreen) && !webView.isDescendant(of: w.contentView ?? NSView()) {
            let wasKey = w.isKeyWindow
            noteFullscreen("full-screen window left up \(Int(Self.fullscreenWindowGrace * 1000)) ms after state 0: ordered out (key \(wasKey))")
            w.orderOut(nil)
            if wasKey, NSApp.isActive { home.makeKey() }
        }
    }
    #if AIRC_TESTING
    /// AIRC_WK_PENDING_RELOAD_OFF=1: the old reload() only (test builds, for an A/B).
    static var retriesPendingLoad = ProcessInfo.processInfo.environment["AIRC_WK_PENDING_RELOAD_OFF"] != "1"
    #else
    static let retriesPendingLoad = true
    #endif

    init(configuration: WKWebViewConfiguration, profile: WebKitProfile, window: WebKitWindow, hostProfile: EngineProfile? = nil) {
        tabID = Self.nextID
        Self.nextID += 1
        webKitProfile = profile
        self.hostProfile = hostProfile
        self.window = window
        webView = PageMenuWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        super.init()
        (webView as? PageMenuWebView)?.pageTab = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        if #available(macOS 13.3, *) { webView.isInspectable = true }
        profile.router.register(self)
        observations = [
            webView.observe(\.title) { [weak self] _, _ in self.map { $0.delegate?.tabDidChangeTitle($0) } },
            webView.observe(\.url) { [weak self] _, _ in self.map { $0.delegate?.tabDidChangeURL($0) } },
            webView.observe(\.isLoading) { [weak self] _, _ in self.map { $0.delegate?.tabDidChangeLoading($0) } },
            webView.observe(\.estimatedProgress) { [weak self] _, _ in self.map { $0.delegate?.tabDidChangeLoading($0) } },
            webView.observe(\.canGoBack) { [weak self] _, _ in self.map { $0.delegate?.tabDidChangeNavigationState($0) } },
            webView.observe(\.canGoForward) { [weak self] _, _ in self.map { $0.delegate?.tabDidChangeNavigationState($0) } },
            webView.observe(\.themeColor) { [weak self] _, _ in self.map { $0.delegate?.tabDidChangeThemeColor($0) } },
        ]
        observations.append(webView.observe(\.fullscreenState) { [weak self] _, _ in self?.fullscreenStateChanged() })
        #if AIRC_TESTING
        observations.append(webView.observe(\.fullscreenState) { [weak self] _, _ in self?.noteFullscreen("kvo") })
        Self.watchFullscreenWindows()
        #endif
    }

    var view: NSView { webView }
    var profile: EngineProfile { hostProfile ?? webKitProfile }
    var url: URL? { webView.url }
    var title: String { webView.title ?? "" }
    var isLoading: Bool { webView.isLoading }
    var progress: Double { webView.estimatedProgress }
    var canGoBack: Bool { webView.canGoBack }
    var canGoForward: Bool { webView.canGoForward }
    var themeColor: NSColor? { webView.themeColor }

    var isMuted = false {
        didSet {
            webKitProfile.library.mute(self)
            delegate?.tabDidChangeAudio(self)
        }
    }

    func setAudible(_ audible: Bool) {
        guard audible != isAudible else { return }
        isAudible = audible
        delegate?.tabDidChangeAudio(self)
    }

    func load(_ url: URL) {
        WebKitPasskeyGuard.cancel(self, reason: "navigation")   // wkpasskeyquit: another address: the old page's sheet goes
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }
    func stop() { webView.stopLoading() }

    func focus() { webView.window?.makeFirstResponder(webView) }

    func evaluate(_ script: String, completion: ((Any?) -> Void)?) {
        webView.evaluateJavaScript(script) { result, _ in completion?(result) }
    }

    func snapshot(completion: @escaping (NSImage?) -> Void) {
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        webView.takeSnapshot(with: config) { image, _ in completion(image) }
    }

    func discard() -> Bool { false }

    // MARK: Page commands (CB-2)

    func reloadIgnoringCache() { webView.reloadFromOrigin() }
    var history: (back: [EngineHistoryEntry], forward: [EngineHistoryEntry]) {
        let list = webView.backForwardList
        let back = list.backList.reversed().enumerated().map { i, item in
            EngineHistoryEntry(offset: -(i + 1), url: item.url.absoluteString, title: item.title ?? "")
        }
        let forward = list.forwardList.enumerated().map { i, item in
            EngineHistoryEntry(offset: i + 1, url: item.url.absoluteString, title: item.title ?? "")
        }
        return (back, forward)
    }
    func go(offset: Int) { if let item = webView.backForwardList.item(at: offset) { webView.go(to: item) } }

    /// Chrome's zoom levels.
    private static let zoomLevels: [Double] = [0.25, 0.33, 0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4, 5]

    func zoom(step: Int) {
        guard step != 0 else { webView.pageZoom = 1; return }
        let levels = Self.zoomLevels
        let now = Double(webView.pageZoom)
        let next = step > 0 ? levels.first { $0 > now + 0.001 } : levels.last { $0 < now - 0.001 }
        if let next { webView.pageZoom = CGFloat(next) }
    }

    var zoomFactor: Double { Double(webView.pageZoom) }

    /// ⌥⌘I / ⌥⌘J: Web Inspector, in its own window (WebKit has no public call for it; without the private one, only
    /// the page's Inspect Element opens it).
    var isDevToolsOpen: Bool {
        guard webView.responds(to: NSSelectorFromString("_inspector")),
              let inspector = webView.value(forKey: "_inspector") as? NSObject,
              inspector.responds(to: NSSelectorFromString("isVisible")) else { return false }
        return inspector.value(forKey: "visible") as? Bool ?? false
    }
    /// ⌥⌘I toggles Web Inspector, ⌥⌘J shows its Console; both attach it to the window (WebKitInspectorDock.swift).
    func showDevTools(console: Bool) -> Bool {
        // isInspectable enables remote inspection; the local inspector also needs developer extras.
        let preferences = webView.configuration.preferences
        guard preferences.responds(to: NSSelectorFromString("_setDeveloperExtrasEnabled:")) else { return false }
        preferences.setValue(true, forKey: "developerExtrasEnabled")
        guard let inspector = WebKitInspectorDock.inspector(self) else { return false }
        if !console, isDevToolsOpen { closeDevTools(); return true }
        let selector = NSSelectorFromString(console ? "showConsole" : "show")
        guard inspector.responds(to: selector) else { return false }
        WebKitInspectorDock.prepare(self)
        inspectorGeneration += 1
        inspector.perform(selector)
        WebKitInspectorDock.attach(self)
        return true
    }

    func printPage(from window: NSWindow) -> Bool {
        let op = webView.printOperation(with: NSPrintInfo.shared)
        op.view?.frame = webView.bounds
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        return true
    }

    func find(_ text: String, forward: Bool, completion: @escaping (Bool, Int?) -> Void) {
        guard !text.isEmpty else { return completion(false, nil) }
        let c = WKFindConfiguration()
        c.backwards = !forward
        c.wraps = true
        webView.find(text, configuration: c) { [weak self] result in
            // WKWebView doesn't count matches; the find bar shows how many the page's text has (case-insensitive).
            guard let self, result.matchFound,
                  let data = try? JSONSerialization.data(withJSONObject: [text]),
                  let quoted = String(data: data, encoding: .utf8) else { return completion(result.matchFound, nil) }
            let js = "(function(t){t=t.toLowerCase();var s=((document.body&&document.body.innerText)||'').toLowerCase();"
                + "var n=0,i=0;while((i=s.indexOf(t,i))>=0){n++;i+=t.length;}return n;})(\(quoted)[0])"
            self.webView.evaluateJavaScript(js) { v, _ in completion(true, (v as? NSNumber)?.intValue) }
        }
    }

    func stopFinding() { webView.evaluateJavaScript("window.getSelection().removeAllRanges()") }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        // wkpasskeyquit: the page's passkey requests end first, and a system passkey sheet with them.
        WebKitPasskeyGuard.cancel(self, reason: "tab")
        SystemPictureInPicture.cancelQueuedOpen(for: self, because: "its tab closed")
        webView.pauseAllMediaPlayback(completionHandler: nil)
        // PiP closes asynchronously. Keep the tab/view alive until WebKit has
        // finished its presentation callbacks, then leave that callback's stack
        // before removing the last window/media references to the view.
        closeMediaPresentations { [self] in
            DispatchQueue.main.async { [self] in
                observations = []
                webView.stopLoading()
                webView.navigationDelegate = nil
                webView.uiDelegate = nil
                webView.removeFromSuperview()
                window?.remove(self)
            }
        }
        // closeMediaPresentations captured the media frame before removing its
        // session, including protected/embedded video in a child frame.
        webKitProfile.library.clearSession(of: self)
    }

    // MARK: Favicons

    private static let faviconScript = """
    (function(){
      var best = null, bestScore = -1;
      document.querySelectorAll('link[rel]').forEach(function(l){
        var rel = (l.getAttribute('rel') || '').toLowerCase();
        if (rel.indexOf('icon') < 0) return;
        var sizes = l.getAttribute('sizes') || '', type = l.getAttribute('type') || '';
        var m = sizes.match(/(\\d+)x(\\d+)/), px = m ? parseInt(m[1]) : 0, s;
        if (px >= 32 && px <= 96) s = 600 + px; else if (px > 96) s = 500 - px / 100;
        else if (type.indexOf('svg') >= 0 || /\\.svg(\\?|$)/.test(l.href)) s = 450;
        else if (px > 0) s = 300 + px; else s = 350;
        if (rel.indexOf('apple-touch') >= 0) s -= 100;
        if (s > bestScore) { bestScore = s; best = l.href; }
      });
      return best || (location.origin + '/favicon.ico');
    })()
    """

    private func refreshFavicon() {
        guard let pageURL = webView.url, pageURL.scheme?.hasPrefix("http") == true else { return }
        webView.evaluateJavaScript(Self.faviconScript) { [weak self] result, _ in
            guard let self, let s = result as? String, let u = URL(string: s), u != self.faviconURL else { return }
            self.webKitProfile.icons.load(u) { [weak self] image in
                guard let self, let image else { return }
                self.favicon = image
                self.faviconURL = u
                self.delegate?.tabDidChangeFavicon(self)
            }
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // Another app's link (a desktop app's sign-in callback, zoommtg:, mailto:): WebKit can't load it, so the app asks
        // "Open “App”?" as Chrome does, and opens it (WebKitEngine+ExternalApps.swift).
        if let url = action.request.url, WebKitExternalApps.isExternal(url, in: webView) {
            decisionHandler(.cancel, preferences)
            WebKitExternalApps.handle(self, url: url, source: action.value(forKey: "sourceFrame") as? WKFrameInfo)
            return
        }
        // The Chromium build picks the engine for links that open tabs, and Peek for its pinned tabs.
        if action.navigationType == .linkActivated, let url = action.request.url, let policy = window?.linkPolicy {
            let disposition = LinkRouting.webKitDisposition(newFrame: action.targetFrame == nil,
                                                            command: action.modifierFlags.contains(.command),
                                                            shift: action.modifierFlags.contains(.shift))
            if action.targetFrame?.isMainFrame ?? true, policy(self, url, disposition) {
                decisionHandler(.cancel, preferences)
                return
            }
        }
        // ⌘-click opens a background tab in the same Space and profile.
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command),
           let url = action.request.url, let window {
            decisionHandler(.cancel, preferences)
            let tab = WebKitTab(configuration: webKitProfile.makeConfiguration(), profile: webKitProfile, window: window,
                                hostProfile: hostProfile)
            window.adoptExisting(tab, opener: self, disposition: action.modifierFlags.contains(.shift) ? .foreground : .background)
            tab.load(url)
            return
        }
        if action.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        if !Self.askedFirstNavigation { Self.askedFirstNavigation = true; LaunchTimeline.mark("webkit first navigation asked") }
        // linklaunch: a Chromium profile's WebKit page made before its WebKit rules are in waits for them here.
        WebKitBlocking.whenNavigable(webKitProfile) { [weak self] in
            guard let self else { return decisionHandler(.cancel, preferences) }
            WebKitBlocking.navigation(self, action: action, preferences: preferences)
            if action.targetFrame?.isMainFrame ?? true, (action.request.httpMethod ?? "GET").uppercased() == "GET",
               let scheme = action.request.url?.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) {
                if self.pendingRequest?.url != action.request.url { self.pendingRetried = false }
                self.pendingRequest = action.request
            }
            decisionHandler(.allow, preferences)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // An attachment downloads even when WebKit could show it (a text file, an image).
        let attachment = ((response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? "")
            .lowercased().hasPrefix("attachment")
        decisionHandler(response.canShowMIMEType && !(attachment && response.isForMainFrame) ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        pendingRequest = nil
        webKitProfile.library.track(download, from: self)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        pendingRequest = nil
        webKitProfile.library.track(download, from: self)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A failed load (an error page, a cancel) isn't opened again by a later process end.
        pendingRequest = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webKitProfile.library.mute(self)
        refreshFavicon()
        delegate?.tabDidChangeLoading(self)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        pendingRequest = nil
        pendingRetried = false
        WebKitBlocking.committed(self)
        setAudible(false)
        webKitProfile.library.clearSession(of: self)
        delegate?.tabDidChangeURL(self)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if Self.retriesPendingLoad, let request = pendingRequest, !pendingRetried {
            pendingRetried = true
            NSLog("Airc WebKit: the page's web content process ended before %@ committed; opening it again",
                  request.url?.host ?? "(no host)")
            webView.load(request)
            return
        }
        webView.reload()
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let window else { return nil }
        let isPopup = windowFeatures.width != nil || windowFeatures.height != nil
        // A target=_blank link the Chromium build opens itself (window.open keeps this engine: popups keep their opener's).
        if !isPopup, action.navigationType == .linkActivated, let url = action.request.url, let policy = window.linkPolicy,
           policy(self, url, LinkRouting.webKitDisposition(newFrame: true, command: action.modifierFlags.contains(.command),
                                                           shift: action.modifierFlags.contains(.shift))) {
            return nil
        }
        let disposition: TabDisposition = isPopup ? .popup
            : action.modifierFlags.contains(.command) && !action.modifierFlags.contains(.shift) ? .background : .foreground
        return window.adopt(configuration: configuration, opener: self, disposition: disposition)
    }

    func webViewDidClose(_ webView: WKWebView) {
        window.map { $0.delegate?.engineWindow($0, tabRequestedClose: self) }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let w = webView.window {
            alert.beginSheetModal(for: w) { _ in completionHandler() }
        } else {
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        if let w = webView.window {
            alert.beginSheetModal(for: w) { completionHandler($0 == .alertFirstButtonReturn) }
        } else {
            completionHandler(false)
        }
    }

    /// Camera and microphone: Airc's card (CaptureConsent.swift), never WebKit's own alert.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        CaptureConsent.decide(tab: isClosed ? nil : self, frame: frame, type: type, decisionHandler)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        // An agent's upload_file (Agent/AgentFiles.swift) answers its own page's panel; nothing shows.
        if let files = WebKitAgentFiles.take(for: webView) { return completionHandler(files) }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        if let w = webView.window {
            panel.beginSheetModal(for: w) { completionHandler($0 == .OK ? panel.urls : nil) }
        } else {
            completionHandler(nil)
        }
    }
}

