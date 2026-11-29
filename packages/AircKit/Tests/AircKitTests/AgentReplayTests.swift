// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import AircKit

final class AgentReplayTests: XCTestCase {
    private func step(_ key: String, _ caption: String, _ host: String? = "shop.example.com") -> AgentReplay.Step {
        .init(key: key, caption: caption, host: host)
    }

    func testOwnPicturesAndCarriedReads() {
        let steps = [step("a", "Opening shop.example.com"), step("b", "Reading the page"), step("c", "Clicking ‘Compare’"),
                     step("d", "Looking at the page"), step("e", "Typing in ‘Search’"), step("f", "Pressing Return")]
        let f = AgentReplay.frames(steps) { ["a", "c", "e", "f"].contains($0) }
        XCTAssertEqual(f.map(\.picture), ["a", "a", "c", "c", "e", "f"])
        XCTAssertEqual(f.map(\.carried), [false, true, false, true, false, false])
        XCTAssertEqual(f.map(\.label), ["Opened shop.example.com", "Read the page", "Clicked ‘Compare’", "Looked at the page",
                                        "Typed in ‘Search’", "Pressed Return"])
        XCTAssertFalse(f.contains { $0.hidden })
    }

    func testAChangeWithoutAPictureIsNotCoveredByAnOlderOne() {
        let steps = [step("a", "Opening shop.example.com"), step("b", "Clicking ‘Next’"), step("c", "Reading the page")]
        let f = AgentReplay.frames(steps) { $0 == "a" }
        XCTAssertEqual(f.map(\.picture), ["a", nil, nil])
    }

    func testSensitiveTypingHidesThatPageUntilANewOne() {
        let steps = [step("a", "Opening shop.example.com"), step("b", "Typing in ‘Card number’ (hidden)"), step("c", "Clicking ‘Use card’"),
                     step("d", "Reading the page"), step("e", "Opening mail.example.com", "mail.example.com"), step("f", "Clicking ‘Inbox’", "mail.example.com")]
        // As AgentTaskThumbs keeps them: nothing of the card page after the typing.
        let f = AgentReplay.frames(steps) { ["a", "e", "f"].contains($0) }
        XCTAssertEqual(f.map(\.picture), ["a", nil, nil, nil, "e", "f"])
        XCTAssertEqual(f.map(\.hidden), [false, true, true, true, false, false])
        XCTAssertEqual(f[1].label, "Typed in ‘Card number’ (hidden)")
    }

    func testAPictureAfterTheSecretPageShows() {
        // The card form, then Pay: the confirmation page is another page, so it has its own picture and the stretch ends.
        let steps = [step("a", "Opening shop.example.com"), step("b", "Typing in ‘Card number’ (hidden)"), step("c", "Clicking ‘Pay €79.00’"),
                     step("d", "Reading the page")]
        let f = AgentReplay.frames(steps) { ["a", "b", "c"].contains($0) }
        XCTAssertEqual(f.map(\.picture), ["a", nil, "c", "c"])
        XCTAssertEqual(f.map(\.hidden), [false, true, false, false])
    }

    func testSavedLoginAndPasswordCaptionsAreSensitive() {
        XCTAssertTrue(AgentReplay.isSensitive("Typing a password"))
        XCTAssertTrue(AgentReplay.isSensitive("Filling a saved login"))
        XCTAssertTrue(AgentReplay.isSensitive("Typing in ‘Password’ (hidden)"))
        XCTAssertFalse(AgentReplay.isSensitive("Typing in ‘Search’"))
    }

    func testChangesPage() {
        XCTAssertTrue(AgentReplay.changesPage("Clicking"))
        XCTAssertTrue(AgentReplay.changesPage("Scrolling"))
        XCTAssertFalse(AgentReplay.changesPage("Read 3 pages"))
        XCTAssertFalse(AgentReplay.changesPage("Searched your history: ‘kyoto’ · 4 results"))
        XCTAssertFalse(AgentReplay.changesPage("Waiting for the page"))
    }

    func testPositionAndUnknownCaption() {
        XCTAssertEqual(AgentReplay.position(2, of: 6), "Step 3 of 6")
        XCTAssertEqual(AgentReplay.past("Something new"), "Something new")
    }
}
