// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import AircKit

/// SB-64: closing a tab a page opened goes back to its opener while the person hasn't moved elsewhere (Chrome's rule).
final class OpenerTrailTests: XCTestCase {
    func testALinkOpenedAndClosedGoesBackToItsOpener() {
        var t = OpenerTrail()
        t.opened("b", by: "a")
        t.shown("b", from: "a", byPerson: false)   // the new tab in front
        XCTAssertEqual(t.opener(of: "b"), "a")
    }

    func testSwitchingToAnotherTabForgetsTheOpener() {
        var t = OpenerTrail()
        t.opened("b", by: "a")
        t.shown("b", from: "a", byPerson: false)
        t.shown("x", from: "b", byPerson: true)
        t.shown("b", from: "x", byPerson: true)
        XCTAssertNil(t.opener(of: "b"))
    }

    func testHoppingBetweenATabAndItsOpenerKeepsTheLink() {
        var t = OpenerTrail()
        t.opened("b", by: "a")
        t.shown("a", from: "b", byPerson: true)
        t.shown("b", from: "a", byPerson: true)
        XCTAssertEqual(t.opener(of: "b"), "a")
    }

    func testBackgroundLinksKeepTheirOpenerWhenTheirSiblingsAreVisited() {
        var t = OpenerTrail()
        t.opened("b", by: "a")
        t.opened("c", by: "a")
        t.shown("b", from: "a", byPerson: true)    // the person clicks the first background link's row
        t.shown("c", from: "b", byPerson: true)    // and its sibling's
        XCTAssertEqual(t.opener(of: "c"), "a")
        XCTAssertEqual(t.opener(of: "b"), "a")
    }

    func testTheBrowsersOwnSelectionForgetsNothing() {
        var t = OpenerTrail()
        t.opened("b", by: "a")
        t.shown("x", from: "b", byPerson: false)
        XCTAssertEqual(t.opener(of: "b"), "a")
    }

    func testAChainUnwindsOneTabAtATime() {
        var t = OpenerTrail()
        t.opened("b", by: "a")
        t.shown("b", from: "a", byPerson: false)
        t.opened("c", by: "b")
        t.shown("c", from: "b", byPerson: false)
        XCTAssertEqual(t.opener(of: "c"), "b")
        t.closed("c")
        t.shown("b", from: nil, byPerson: false)
        XCTAssertEqual(t.opener(of: "b"), "a")
    }

    func testAClosedOpenersChildrenTakeItsOpener() {
        var t = OpenerTrail()
        t.opened("b", by: "a")
        t.opened("c", by: "b")
        t.closed("b")
        XCTAssertEqual(t.opener(of: "c"), "a")
        XCTAssertNil(t.opener(of: "b"))
        t.closed("a")
        XCTAssertNil(t.opener(of: "c"))
    }

    func testNoSelfOrNilOpener() {
        var t = OpenerTrail()
        t.opened("a", by: "a")
        t.opened("b", by: nil)
        XCTAssertTrue(t.openers.isEmpty)
    }

    // MARK: The store side: which opener may be selected

    func testAPinnedOpenerIsSelectedInsteadOfTheNeighbour() throws {
        let s = try makeStore()
        let sp = s.selectedSpace.id
        let mail = try s.openTab(url: "https://mail.example.com", inSpace: sp)
        let other = try s.openTab(url: "https://other.example.com", inSpace: sp)
        try s.move(.tab(other.id), to: .pinned(spaceID: sp, parentID: nil, index: 0))
        try s.move(.tab(mail.id), to: .pinned(spaceID: sp, parentID: nil, index: 0))   // first of several pinned tabs
        let x = try s.openTab(url: "https://x.example.com", inSpace: sp)
        let link = try s.openTab(url: "https://link.example.com", inSpace: sp, openerID: mail.id)
        // Today's neighbour rule picks the Today tab below; the opener rule picks the mail tab.
        XCTAssertEqual(s.tabToSelect(afterClosing: link.id, inSpace: sp)?.id, x.id)
        XCTAssertEqual(s.opener(toSelectAfterClosing: link.id, opener: mail.id, inSpace: sp)?.id, mail.id)
    }

    func testAFavoriteOpenerIsSelected() throws {
        let s = try makeStore()
        let sp = s.selectedSpace.id
        let fav = try s.openTab(url: "https://fav.example.com", inSpace: sp)
        try s.move(.tab(fav.id), to: .favorites(profileID: s.profile(ofSpace: sp).id, index: 0))
        let link = try s.openTab(url: "https://link.example.com", inSpace: sp, openerID: fav.id)
        XCTAssertEqual(s.opener(toSelectAfterClosing: link.id, opener: fav.id, inSpace: sp)?.id, fav.id)
    }

    func testAGoneBusyOrOtherSpaceOpenerFallsBack() throws {
        let s = try makeStore()
        let sp = s.selectedSpace.id
        let a = try s.openTab(url: "https://a.example.com", inSpace: sp)
        let link = try s.openTab(url: "https://link.example.com", inSpace: sp, openerID: a.id)
        // Shown in another window.
        XCTAssertNil(s.opener(toSelectAfterClosing: link.id, opener: a.id, inSpace: sp, isFree: { $0.id != a.id }))
        // In another Space.
        let other = try s.createSpace(name: "Other")
        XCTAssertNil(s.opener(toSelectAfterClosing: link.id, opener: a.id, inSpace: other.id))
        // Closed.
        try s.closeTab(a.id)
        XCTAssertNil(s.opener(toSelectAfterClosing: link.id, opener: a.id, inSpace: sp))
        XCTAssertNil(s.opener(toSelectAfterClosing: link.id, opener: nil, inSpace: sp))
    }
}
