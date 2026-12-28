// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import AircKit

final class MediaPlayerSelectionTests: XCTestCase {
    func testPlayingWinsOverMoreRecentPauseAndInteraction() {
        var selection = MediaPlayerSelection()
        selection.update("one", playing: true)
        selection.update("two", playing: true)
        selection.update("two", playing: false)
        selection.interact("two")
        XCTAssertEqual(selection.selected(from: ["two", "one"]), "one")
        selection.update("one", playing: false)
        XCTAssertEqual(selection.selected(from: ["one", "two"]), "one")
        selection.interact("two")
        XCTAssertEqual(selection.selected(from: ["one", "two"]), "two")
    }

    func testThreePlayersChooseLatestTransitionNotRepeatedObserverUpdates() {
        var selection = MediaPlayerSelection()
        for id in ["one", "two", "three"] { selection.update(id, playing: true) }
        selection.update("one", playing: true)
        XCTAssertEqual(selection.selected(from: ["three", "two", "one"]), "three")
        selection.update("three", playing: false)
        XCTAssertEqual(selection.selected(from: ["one", "two", "three"]), "two")
        selection.update("two", playing: false)
        selection.update("one", playing: false)
        selection.update("three", playing: false)
        XCTAssertEqual(selection.selected(from: ["three", "two", "one"]), "one")
    }

    func testOpeningAPlayerSelectsItAmongConcurrentStreams() {
        var selection = MediaPlayerSelection()
        let ids = ["one", "two"]
        for id in ids { selection.update(id, playing: true) }
        selection.interact("one")
        selection.update("two", playing: true)
        XCTAssertEqual(selection.selected(from: ids, forSidebar: true), "one")
        XCTAssertEqual(selection.selected(from: ids), "one")
        selection.interact("two")
        XCTAssertEqual(selection.selected(from: ids, forSidebar: true), "two")
    }

    func testDismissalDoesNotPeelBackStaleCards() {
        var selection = MediaPlayerSelection()
        let ids = ["one", "two", "three"]
        for id in ids { selection.update(id, playing: true); selection.update(id, playing: false) }
        selection.dismissSidebar()
        XCTAssertNil(selection.selected(from: ids, forSidebar: true))
        XCTAssertEqual(selection.selected(from: ids), "three", "system Play can still resume the last session")
        selection.interact("one")
        selection.remove("two")
        selection.update("two", playing: false)
        XCTAssertNil(selection.selected(from: ids, forSidebar: true))
        selection.update("two", playing: true)
        XCTAssertEqual(selection.selected(from: ids, forSidebar: true), "two")
        selection.update("two", playing: false)
        XCTAssertEqual(selection.selected(from: ids, forSidebar: true), "two")
        selection.remove("two")
        XCTAssertNil(selection.selected(from: ids, forSidebar: true))
    }

    func testDismissalWaitsForNewStartNotPauseAcknowledgement() {
        var selection = MediaPlayerSelection()
        selection.update("one", playing: true)
        selection.update("two", playing: true)
        selection.dismissSidebar()
        selection.update("two", playing: false)
        selection.update("one", playing: true)
        XCTAssertNil(selection.selected(from: ["one", "two"], forSidebar: true))
        selection.update("one", playing: false)
        selection.update("one", playing: true)
        XCTAssertEqual(selection.selected(from: ["one", "two"], forSidebar: true), "one")
    }

    func testVisibilityAndSessionRemovalConstrainSelection() {
        var selection = MediaPlayerSelection()
        XCTAssertNil(selection.selected(from: ["missing"]))
        selection.update("one", playing: true)
        selection.update("two", playing: true)
        XCTAssertEqual(selection.selected(from: ["one"]), "one")
        selection.remove("two")
        XCTAssertEqual(selection.selected(from: ["one", "two"]), "one")
        selection.remove("one")
        XCTAssertNil(selection.selected(from: ["one", "two"]))
    }
}
