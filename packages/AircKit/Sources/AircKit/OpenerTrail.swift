// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

/// SB-64 (closeopener): closing a tab a page opened goes back to the tab that opened it, as in Chrome and Arc, while
/// the person hasn't moved elsewhere in between.
///
/// Chrome's rule (TabStripModel): every tab a page opens remembers its opener. When the person switches tabs, all of
/// those links are forgotten, unless the switch is between a tab and its own opener (in either direction) or both
/// tabs have the same opener. A switch the browser makes itself (selecting the next tab after a close, showing a new
/// foreground tab) forgets nothing. A closed tab's children take its opener. One trail per window, in memory only.
public struct OpenerTrail: Equatable, Sendable {
    /// tab → the tab that opened it, for links still remembered.
    public private(set) var openers: [String: String] = [:]

    public init() {}

    /// A page in `opener` opened `tab` (a target=_blank link, window.open, ⌘-click, a menu's Open Link in New Tab).
    public mutating func opened(_ tab: String, by opener: String?) {
        guard let opener, opener != tab else { return }
        openers[tab] = opener
    }

    /// The shown tab changed from `old` to `new`. `byPerson` is false when the browser chose it (after a close, a new
    /// foreground tab a page opened).
    public mutating func shown(_ new: String, from old: String?, byPerson: Bool) {
        guard byPerson, new != old else { return }
        let newOpener = openers[new], oldOpener = old.flatMap { openers[$0] }
        // Chrome's condition, word for word: forgotten unless it's a hop along an opener link or between siblings.
        if newOpener != oldOpener, newOpener != old || old == nil, oldOpener != new { openers.removeAll() }
    }

    /// `tab` closed: its own link goes, and the tabs it opened now count as opened by its opener.
    public mutating func closed(_ tab: String) {
        let up = openers.removeValue(forKey: tab)
        for (child, o) in openers where o == tab {
            if let up, up != child { openers[child] = up } else { openers[child] = nil }
        }
    }

    /// The tab that opened `tab`, while that link is remembered.
    public func opener(of tab: String) -> String? { openers[tab] }
}

extension SpacesStore {
    /// The tab to show after `tabID` closes, given its remembered opener: the opener when it's still open and listed in
    /// this Space's sidebar (its Favorites, pinned tabs or Today) and `isFree` says no other window shows it; otherwise
    /// nil, and today's neighbour rule (`tabToSelect(afterClosing:inSpace:)`) applies.
    public func opener(toSelectAfterClosing tabID: String, opener: String?, inSpace spaceID: String,
                       isFree: (LiveTab) -> Bool = { _ in true }) -> LiveTab? {
        guard let opener, opener != tabID, let t = tab(opener), isFree(t) else { return nil }
        let listed = sidebarEntries(ofSpace: spaceID, skippingCollapsed: false).contains { $0.liveTab?.id == opener }
        return listed ? t : nil
    }
}
