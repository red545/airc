// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

import XCTest
@testable import AircKit

/// littleflow: per-app and local-address choices for links from other apps.
final class ExternalLinkTargetTests: XCTestCase {
    private let url = { (s: String) in URL(string: s)! }

    func testLocalDevelopmentAddresses() {
        for s in ["http://localhost:3000/", "https://LOCALHOST", "http://app.localhost:5173/x", "http://127.0.0.1:8080",
                  "http://127.1.2.3/", "http://[::1]:4000/", "http://0.0.0.0:8000", "http://printer.local/",
                  "http://localhost./"] {
            XCTAssertTrue(LinkRouting.isLocalDevelopment(url(s)), s)
        }
        for s in ["https://example.com", "https://localhost.example.com", "http://128.0.0.1", "http://127.0.0.1.example.com",
                  "https://locality.test", "file:///tmp/x.html", "mailto:a@example.com", "http://192.0.2.4:3000"] {
            XCTAssertFalse(LinkRouting.isLocalDevelopment(url(s)), s)
        }
    }

    func testDefaultIsUnchangedWithoutChoices() {
        let r = LinkRouting.externalTarget(for: url("http://localhost:3000"), sourceBundleID: "com.example.editor",
                                           defaultTarget: .littleArc, appRoutes: [], localTarget: .asOthers)
        XCTAssertEqual(r.target, .littleArc)
        XCTAssertEqual(r.reason, .defaultSetting)
    }

    func testLocalChoiceAppliesOnlyToLocalAddresses() {
        let local = LinkRouting.externalTarget(for: url("http://127.0.0.1:5000"), sourceBundleID: nil, defaultTarget: .littleArc,
                                               appRoutes: [], localTarget: .recentSpace)
        XCTAssertEqual(local.target, .recentSpace)
        XCTAssertEqual(local.reason, .local)
        let web = LinkRouting.externalTarget(for: url("https://example.com"), sourceBundleID: nil, defaultTarget: .littleArc,
                                             appRoutes: [], localTarget: .recentSpace)
        XCTAssertEqual(web.target, .littleArc)
        let toLittle = LinkRouting.externalTarget(for: url("http://localhost"), sourceBundleID: nil, defaultTarget: .recentSpace,
                                                  appRoutes: [], localTarget: .littleArc)
        XCTAssertEqual(toLittle.target, .littleArc)
    }

    func testAppChoiceWinsAndMatchesAnyCase() {
        let routes = [AppLinkRoute(bundleID: "com.example.Mail", name: "Mail", target: .recentSpace),
                      AppLinkRoute(bundleID: "com.example.terminal", name: "Terminal", target: .littleArc)]
        let mail = LinkRouting.externalTarget(for: url("https://example.com/a"), sourceBundleID: "com.example.mail",
                                              defaultTarget: .littleArc, appRoutes: routes, localTarget: .asOthers)
        XCTAssertEqual(mail.target, .recentSpace)
        XCTAssertEqual(mail.reason, .app)
        let term = LinkRouting.externalTarget(for: url("http://localhost:3000"), sourceBundleID: "com.example.terminal",
                                              defaultTarget: .littleArc, appRoutes: routes, localTarget: .recentSpace)
        XCTAssertEqual(term.target, .littleArc, "the app's own choice is more specific than the local-address choice")
        let other = LinkRouting.externalTarget(for: url("https://example.com"), sourceBundleID: "com.example.chat",
                                               defaultTarget: .littleArc, appRoutes: routes, localTarget: .asOthers)
        XCTAssertEqual(other.reason, .defaultSetting)
    }

    func testRoutesRoundTrip() throws {
        let r = [AppLinkRoute(bundleID: "com.example.chat", name: "Chat", target: .recentSpace)]
        XCTAssertEqual(try JSONDecoder().decode([AppLinkRoute].self, from: JSONEncoder().encode(r)), r)
        XCTAssertEqual(try JSONDecoder().decode(LocalLinkTarget.self, from: Data("\"recentSpace\"".utf8)), .recentSpace)
    }
}
