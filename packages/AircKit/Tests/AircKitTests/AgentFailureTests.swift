// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import AircKit

final class AgentFailureTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Vienna")!
        return c
    }()
    /// 2026-11-28 15:00 in Vienna.
    private var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 15))! }
    private let de = Locale(identifier: "de_AT")
    private let us = Locale(identifier: "en_US")

    private func hm(_ d: Date?) -> String {
        guard let d else { return "nil" }
        let c = cal.dateComponents([.day, .hour, .minute], from: d)
        return "\(c.day!) \(c.hour!):\(String(format: "%02d", c.minute!))"
    }

    func testCodexUsageLimit() {
        let raw = "Codex: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 6:12 PM."
        let f = AgentFailure.classify(raw, provider: "Codex", now: now, calendar: cal)
        XCTAssertEqual(f.kind, .planLimit)
        XCTAssertEqual(hm(f.resetsAt), "28 18:12")
        XCTAssertEqual(f.message(now: now, locale: de, calendar: cal), "Your ChatGPT plan's limit is reached. It resets at 18:12.")
        XCTAssertTrue(f.message(now: now, locale: us, calendar: cal).contains("6:12"), "the person's own clock (12 h)")
        XCTAssertEqual(f.short(now: now, locale: de, calendar: cal), "Plan limit until 18:12")
        XCTAssertFalse(f.canRetry(now: now), "not before it resets")
        XCTAssertTrue(f.canRetry(now: f.resetsAt!.addingTimeInterval(1)))
        let m = f.message(now: now, locale: de, calendar: cal) + f.detail(now: now, hasOtherProvider: true)
        XCTAssertFalse(m.contains("http") || m.contains("Upgrade") || m.contains("credits"), "no provider text or links: \(m)")
    }

    func testClaudeCodeLimitForms() {
        let a = AgentFailure.classify("Claude Code: 5-hour limit reached ∙ resets 6pm", provider: "Claude Code", now: now, calendar: cal)
        XCTAssertEqual(a.kind, .planLimit)
        XCTAssertEqual(hm(a.resetsAt), "28 18:00")
        XCTAssertTrue(a.message(now: now, locale: de, calendar: cal).hasPrefix("Your Claude plan's limit is reached."))
        // A time already past: tomorrow.
        let b = AgentFailure.classify("You've hit your limit · resets 9am (Europe/Vienna)", provider: "Claude Code", now: now, calendar: cal)
        XCTAssertEqual(hm(b.resetsAt), "29 9:00")
        XCTAssertEqual(b.message(now: now, locale: de, calendar: cal), "Your Claude plan's limit is reached. It resets tomorrow at 09:00.")
        XCTAssertEqual(b.short(now: now, locale: de, calendar: cal), "Plan limit until tomorrow 09:00")
        // Another zone than the person's.
        let c = AgentFailure.classify("limit reached · resets 6pm (America/New_York)", provider: "Claude Code", now: now, calendar: cal)
        XCTAssertEqual(hm(c.resetsAt), "29 0:00")
        // The older "|<unix seconds>" form.
        let d = AgentFailure.classify("Claude AI usage limit reached|1764352800", provider: "Claude Code", now: now, calendar: cal)
        XCTAssertEqual(d.resetsAt, Date(timeIntervalSince1970: 1764352800))
        // "in …".
        let e = AgentFailure.classify("You've hit your usage limit. Try again in 2 hours 5 minutes.", provider: "Codex", now: now, calendar: cal)
        XCTAssertEqual(hm(e.resetsAt), "28 17:05")
        // No time given: a plain message, and Try again stays.
        let f = AgentFailure.classify("Codex: You've hit your usage limit.", provider: "Codex", now: now, calendar: cal)
        XCTAssertNil(f.resetsAt)
        XCTAssertEqual(f.message(now: now), "Your ChatGPT plan's limit is reached.")
        XCTAssertTrue(f.canRetry(now: now))
        XCTAssertEqual(f.short(now: now), "Plan limit reached")
    }

    func testOtherKinds() {
        XCTAssertEqual(AgentFailure.classify("Rate limited (429): slow down", provider: "Anthropic").kind, .busy)
        XCTAssertEqual(AgentFailure.classify("Couldn't reach Anthropic: Could not connect to the server.", provider: "Anthropic").kind, .unreachable)
        XCTAssertEqual(AgentFailure.classify("Codex quit unexpectedly (exit 1): boom", provider: "Codex").kind, .crashed)
        XCTAssertEqual(AgentFailure.classify("The key was refused (401). Check it in Settings › AI › Agent.", provider: "OpenAI").kind, .keyRefused)
        XCTAssertEqual(AgentFailure.classify("Not logged in: Sign in… in the agent pane", provider: "Codex").kind, .signedOut)
        let u = AgentFailure.classify("Couldn't reach Anthropic: Could not connect to the server.", provider: "Anthropic")
        XCTAssertEqual(u.message(), "Couldn't reach Anthropic.")
        XCTAssertEqual(u.short(), "Couldn't reach Anthropic")
        XCTAssertEqual(AgentFailure.classify("Codex quit unexpectedly (exit 1): boom", provider: "Codex").short(), "Codex quit unexpectedly")
        let o = AgentFailure.classify("Codex: Something odd happened, see https://example.com/help for more.", provider: "Codex")
        XCTAssertEqual(o.kind, .other)
        XCTAssertEqual(o.message(), "Something odd happened, see for more.")
    }
}
