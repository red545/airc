// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

import AppKit
import AircKit

/// SB-64 (closeopener): closing a tab a page opened (a target=_blank link, window.open, ⌘⇧-click, Open Link in New Tab)
/// shows the tab that opened it again (a pinned tab, a Favorite or a Today tab), as Chrome and Arc do, while the person
/// hasn't switched elsewhere in between (AircKit OpenerTrail has Chrome's rule). Otherwise the neighbour rule stays.
/// Little Airc, private windows and agent windows keep their own rules; a split's pane still hands over to its pane.
extension WindowController {
    /// A/B in test builds: AIRC_CLOSE_OPENER_OFF=1 brings back the neighbour rule alone.
    static let closeReturnsToOpener: Bool = {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_CLOSE_OPENER_OFF"] != "1"
        #else
        return true
        #endif
    }()

    func noteShownForOpenerTrail(_ id: String) {
        openerTrail.shown(id, from: openerTrailLastShown, byPerson: !browserPicksShownTab)
        openerTrailLastShown = id
    }

    /// Runs `body` as the browser's own choice of tab: the opener trail forgets nothing.
    func browserPicks(_ body: () -> Void) {
        let was = browserPicksShownTab
        browserPicksShownTab = true
        defer { browserPicksShownTab = was }
        body()
    }

    /// The opener to show after the shown `tabID` closes, or nil for the neighbour rule.
    func openerToReturnTo(afterClosing tabID: String, inSpace spaceID: String) -> LiveTab? {
        guard Self.closeReturnsToOpener else { return nil }
        return store.opener(toSelectAfterClosing: tabID, opener: openerTrail.opener(of: tabID), inSpace: spaceID) {
            [weak self] t in
            guard let self, let app = self.app else { return true }
            return app.window(showing: t.id, except: self) == nil
        }
    }
}
