// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import AircKit

final class AgentTabAccessTests: XCTestCase {
    func testTakingCurrentPageNeedsDeliberateRetargeting() {
        var access = AgentTabAccess()
        access.take(7, active: true)
        XCTAssertNil(access.refusal(tab: nil, page: false, closed: false)) // list_tabs
        for _ in 1...3 {
            XCTAssertTrue(access.refusal(tab: nil, page: true, closed: false)?.contains("user took over this tab") == true)
            XCTAssertNotNil(access.refusal(tab: 7, page: false, closed: false))
            access.select(7)
        }
        access.select(9)
        XCTAssertNil(access.refusal(tab: nil, page: true, closed: false))
        XCTAssertNotNil(access.refusal(tab: 7, page: false, closed: false))
    }

    func testTakingBackgroundTabOnlyInterruptsOnce() {
        var access = AgentTabAccess()
        access.take(2, active: false)
        XCTAssertNotNil(access.refusal(tab: nil, page: true, closed: false))
        XCTAssertNil(access.refusal(tab: nil, page: true, closed: false))
        XCTAssertNotNil(access.refusal(tab: 2, page: false, closed: false))
        access.take(3, active: true)
        access.take(4, active: false)
        access.handBack(3)
        XCTAssertNil(access.refusal(tab: 3, page: true, closed: false))
        XCTAssertNotNil(access.refusal(tab: 4, page: false, closed: false))
    }

    func testLastTabKeepsRefusingAfterWindowCloses() {
        var access = AgentTabAccess()
        access.take(1, active: true)
        for _ in 1...3 {
            XCTAssertNotNil(access.refusal(tab: nil, page: true, closed: true))
            XCTAssertNotNil(access.refusal(tab: 1, page: false, closed: true))
        }
        var other = AgentTabAccess()
        XCTAssertNil(other.refusal(tab: 1, page: true, closed: false))
    }
}
