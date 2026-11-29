// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
@testable import AircKit
import XCTest

final class AgentReceiptTests: XCTestCase {
    func testAllowedParsesVerbAndSite() {
        let a = AgentReceipt.allowed("Allowed: Pay on shop.example.com")
        XCTAssertEqual(a?.category, .payment)
        XCTAssertEqual(a?.site, "shop.example.com")
        XCTAssertEqual(AgentReceipt.allowed("Allowed: Send on this page")?.site, nil)
        XCTAssertEqual(AgentReceipt.allowed("Allowed: Change your account on example.com")?.category, .account)
        XCTAssertNil(AgentReceipt.allowed("Declined: Pay on shop.example.com"))
    }

    func testNoReceiptWithoutAnAllowedStep() {
        XCTAssertNil(AgentReceipt.make(decisions: [], answer: "The cheapest kettle is €64."))
    }

    func testNoReceiptWhenTheAnswerSaysItFailed() {
        XCTAssertNil(AgentReceipt.make(decisions: ["Allowed: Pay on shop.example.com"], answer: "The payment didn't go through: the card was declined."))
    }

    func testOrderTotalAndDelivery() {
        let r = AgentReceipt.make(decisions: ["Allowed: Pay on shop.example.com"],
                                  answer: "Done: I ordered the **Pour gooseneck kettle** (Slate). Order number **SW-10428**, total €79.00. It arrives on Tuesday, December 2.")
        XCTAssertEqual(r?.title, "Paid on shop.example.com")
        XCTAssertEqual(r?.facts, [
            .init(label: "Order", value: "SW-10428"),
            .init(label: "Total", value: "€79.00"),
            .init(label: "Arrives", value: "Tuesday, December 2"),
        ])
    }

    func testOtherForms() {
        XCTAssertEqual(AgentReceipt.facts(in: "Booking reference: ABC123. You paid 1.249,50 € on 12.03.2027."),
                       [.init(label: "Booking", value: "ABC123"), .init(label: "Total", value: "1.249,50 €"), .init(label: "Date", value: "12.03.2027")])
        XCTAssertEqual(AgentReceipt.facts(in: "Order #10428 confirmed."), [.init(label: "Order", value: "10428")])
        // "Order confirmed" has no number; two different amounts without "total" say nothing.
        XCTAssertEqual(AgentReceipt.facts(in: "Order confirmed. The kettle was $64 and the filter $12."), [])
        XCTAssertEqual(AgentReceipt.facts(in: "Sent the message to the shop on 2027-01-04."), [.init(label: "Date", value: "2027-01-04")])
    }

    func testCopyText() {
        let r = AgentReceipt(done: "Paid", site: "shop.example.com", facts: [.init(label: "Total", value: "€79.00")])
        XCTAssertEqual(r.copyText, "Paid on shop.example.com\nTotal: €79.00")
    }
}
