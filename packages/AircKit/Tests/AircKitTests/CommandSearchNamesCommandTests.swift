// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import AircKit

/// 0.1.81: extension commands rank below the person's pages unless what's typed names them (4+ characters starting a
/// word of the title).
final class CommandSearchNamesCommandTests: XCTestCase {
    func testNames() {
        XCTAssertTrue(CommandSearch.namesCommand("chrome", title: "Chrome Web Store"))
        XCTAssertTrue(CommandSearch.namesCommand("Web S", title: "Chrome Web Store"))
        XCTAssertTrue(CommandSearch.namesCommand("stor", title: "Chrome Web Store"))
        XCTAssertTrue(CommandSearch.namesCommand("manage ext", title: "Manage Extensions…"))
        XCTAssertTrue(CommandSearch.namesCommand(" exte ", title: "Manage Extensions…"))
    }

    func testDoesNotName() {
        XCTAssertFalse(CommandSearch.namesCommand("chr", title: "Chrome Web Store"))      // fewer than 4
        XCTAssertFalse(CommandSearch.namesCommand("hrome", title: "Chrome Web Store"))    // not at a word start
        XCTAssertFalse(CommandSearch.namesCommand("chrome", title: "Manage Extensions…")) // keyword-only match
        XCTAssertFalse(CommandSearch.namesCommand("store x", title: "Chrome Web Store"))
        XCTAssertFalse(CommandSearch.namesCommand("chrome web store!", title: "Chrome Web Store"))
        XCTAssertFalse(CommandSearch.namesCommand("", title: "Extensions"))
    }
}
