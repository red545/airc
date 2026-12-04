// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

import Foundation

/// AT-1 Air Traffic Control: links from other apps go to a Space by rules ("URL contains / is equal to … → Space"),
/// and otherwise to Little Arc or the most recent Space. A Space carries its profile, so a routed link opens signed in.
public struct LinkRule: Codable, Hashable, Sendable, Identifiable {
    public enum Match: String, Codable, Hashable, Sendable, CaseIterable {
        /// The URL contains the text (any case).
        case contains
        /// The URL is the text (any case in the scheme and host, a missing "https://" and a trailing "/" don't count).
        case equals
    }

    public var id: String
    public var match: Match
    public var pattern: String
    public var spaceID: String

    public init(id: String = UUID().uuidString, match: Match = .contains, pattern: String, spaceID: String) {
        self.id = id
        self.match = match
        self.pattern = pattern
        self.spaceID = spaceID
    }

    /// Whether `url` matches. An empty pattern matches nothing.
    public func matches(_ url: URL) -> Bool {
        let p = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return false }
        switch match {
        case .contains:
            return url.absoluteString.range(of: p, options: [.caseInsensitive]) != nil
        case .equals:
            return Self.normalized(url.absoluteString) == Self.normalized(p)
        }
    }

    /// "HTTPS://Example.com/" and "example.com" alike: scheme and host lowercased, "https://" assumed, one trailing "/"
    /// dropped. Path and query keep their case.
    static func normalized(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.contains("://") { t = "https://" + t }
        guard var c = URLComponents(string: t) else { return t.lowercased() }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        var out = c.string ?? t
        if out.hasSuffix("/") { out.removeLast() }
        return out
    }
}

/// Where a link from another app goes when no rule matches.
public enum ExternalLinkTarget: String, Codable, Hashable, Sendable {
    /// LA-1: a Little Arc window in the most recent Space's profile.
    case littleArc
    /// A new tab in the most recent Space.
    case recentSpace
}

/// littleflow: where links from one app go, ahead of the default (Settings › Links › "Links from these apps").
/// Arc's Air Traffic Control routed by source app too; Airc offers Little Airc or the main window per app.
public struct AppLinkRoute: Codable, Hashable, Sendable, Identifiable {
    public var id: String { bundleID }
    /// The sending app's bundle identifier (the GURL Apple event's sender).
    public var bundleID: String
    /// The app's name as Finder shows it, for the list.
    public var name: String
    public var target: ExternalLinkTarget

    public init(bundleID: String, name: String, target: ExternalLinkTarget) {
        self.bundleID = bundleID
        self.name = name
        self.target = target
    }
}

/// littleflow: where local and development links (localhost, 127.0.0.1, ::1, *.localhost, *.local) from other apps go.
public enum LocalLinkTarget: String, Codable, Hashable, Sendable {
    /// As any other link (the default; Airc's behaviour before the setting).
    case asOthers
    case littleArc
    case recentSpace
}

/// Why a link from another app goes where it goes (Links.log and the checks).
public enum ExternalLinkReason: String, Sendable {
    case app, local, defaultSetting
}

public enum LinkRouting {
    /// PSL site identity shared with Boosts, including private suffixes and exact-host fallbacks.
    /// Missing/non-web origins are not a known same site.
    public static func sameSite(_ a: URL?, _ b: URL, suffixes: PublicSuffixList = .shared) -> Bool {
        guard let left = BoostDomain.key(for: a, suffixes: suffixes),
              let right = BoostDomain.key(for: b, suffixes: suffixes) else { return false }
        return left == right
    }

    /// `newTab`: a new foreground tab in the opener's Space (a meeting link a pinned tab would have Peeked).
    public enum PageTarget: Equatable { case engine, peek, newTab, space(String) }

    /// Air Traffic Control also routes Peek links, as in Arc: a user-followed link leaving its site that would open in
    /// Peek, or one followed inside Peek, goes to the first matching rule's Space instead. Other page links never
    /// consult the rules; same-site links keep the engine's behavior (or an explicitly requested Peek).
    /// Meeting links (Meet, Zoom, Teams, Webex, Around) skip Peek, as in Arc: a call doesn't belong in a card. A ⇧-click
    /// (`explicitPeek`) still Peeks them.
    public static func pageTarget(from origin: URL?, to url: URL, userGesture: Bool,
                                  wantsPeek: Bool, explicitPeek: Bool = false, fromPeek: Bool = false, rules: [LinkRule],
                                  existingSpaces: Set<String>, suffixes: PublicSuffixList = .shared) -> PageTarget {
        guard userGesture, BoostDomain.webHost(of: url) != nil else { return .engine }
        if wantsPeek || fromPeek, !sameSite(origin, url, suffixes: suffixes),
           let id = space(for: url, rules: rules, existingSpaces: existingSpaces) { return .space(id) }
        if wantsPeek, !explicitPeek, MeetingLink.service(of: url) != nil { return .newTab }
        return wantsPeek ? .peek : .engine
    }

    /// P06d: Arc's "Open Little Arc when clicking on links with ⌥⌘ held" (optionCommandClickLittleArcEntryPointEnabled,
    /// on by default). A web link a person followed with ⌥⌘ held opens in Little Arc, ahead of Peek and the rules: they
    /// asked for it. Only a new-tab or split-view link (Chromium reports ⌥⌘ as split_view), so the
    /// page's own navigations and popups stay. Links from other apps never come here: Arc has no modifier for them.
    public static func opensInLittleArc(url: URL, userGesture: Bool, disposition: String, heldOptionCommand: Bool,
                                        enabled: Bool) -> Bool {
        enabled && heldOptionCommand && userGesture && BoostDomain.webHost(of: url) != nil
            && ["background_tab", "foreground_tab", "split_view"].contains(disposition)
    }

    /// The engine disposition of a WebKit link click, named as Chromium names it, so Peek and the rules see one request
    /// shape on both engines: ⇧ alone is Chromium's ⇧-click ("window", which Airc opens in Peek), ⌘ a background tab,
    /// ⌘⇧ a foreground tab, a target=_blank link a foreground tab, anything else the page's own frame.
    public static func webKitDisposition(newFrame: Bool, command: Bool, shift: Bool) -> String {
        if command { return shift ? "foreground_tab" : "background_tab" }
        if shift { return "window" }
        return newFrame ? "foreground_tab" : "current_tab"
    }

    /// littleflow: a local or development address: localhost and its subdomains, the loopback range 127.0.0.0/8, ::1,
    /// 0.0.0.0, and mDNS names (*.local). A link from a dev server, a terminal or an IDE usually points at one.
    public static func isLocalDevelopment(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), var host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if host == "::1" || host == "0:0:0:0:0:0:0:1" || host == "0.0.0.0" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts[0] == "127", parts.allSatisfy({ p in UInt8(p) != nil }) { return true }
        return false
    }

    /// littleflow: where a link from another app goes once no Air Traffic Control rule sent it to a Space. The sending
    /// app's own choice wins (it's the most specific thing the person set), then the local-links choice for a local
    /// address, then the default ("Open links from other apps in").
    public static func externalTarget(for url: URL, sourceBundleID: String?, defaultTarget: ExternalLinkTarget,
                                      appRoutes: [AppLinkRoute], localTarget: LocalLinkTarget)
        -> (target: ExternalLinkTarget, reason: ExternalLinkReason) {
        if let source = sourceBundleID?.lowercased(), let route = appRoutes.first(where: { $0.bundleID.lowercased() == source }) {
            return (route.target, .app)
        }
        if localTarget != .asOthers, isLocalDevelopment(url) {
            return (localTarget == .littleArc ? .littleArc : .recentSpace, .local)
        }
        return (defaultTarget, .defaultSetting)
    }

    /// The Space the first matching rule names (rules whose Space is gone are passed over), else nil.
    public static func space(for url: URL, rules: [LinkRule], existingSpaces: Set<String>) -> String? {
        rules.first { existingSpaces.contains($0.spaceID) && $0.matches(url) }?.spaceID
    }
}
