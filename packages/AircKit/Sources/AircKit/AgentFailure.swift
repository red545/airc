// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation

/// Why an Airc Agent task ended without an answer, in the person's words (agentcopy, docs/design/agent-ux.md §9). The
/// pane's banner, the sidebar row and the All tasks page read it; the provider's own text (with its links and upgrade
/// offers) stays in the log. A plan's usage limit says when it resets, in the person's own clock.
public struct AgentFailure: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The subscription's usage limit (ChatGPT through Codex, Claude through Claude Code).
        case planLimit
        /// The service is busy: a rate limit or an overloaded service, after Airc's own waits.
        case busy
        case signedOut
        /// The API key was refused.
        case keyRefused
        /// The CLI's process quit.
        case crashed
        /// The provider couldn't be reached at all.
        case unreachable
        case other
    }

    public var kind: Kind
    /// "Codex", "Claude Code", "Anthropic", "OpenAI".
    public var provider: String
    /// When a plan's limit resets (parsed from the provider's text), if it said.
    public var resetsAt: Date?
    /// The text as it came (the log's; never shown as it is for a plan limit).
    public var raw: String

    public init(kind: Kind, provider: String, resetsAt: Date? = nil, raw: String) {
        self.kind = kind
        self.provider = provider
        self.resetsAt = resetsAt
        self.raw = raw
    }

    // MARK: Reading the provider's text

    /// `raw`: the failed run's message ("Codex: You've hit your usage limit…", "Couldn't reach Anthropic: …").
    public static func classify(_ raw: String, provider: String, now: Date = Date(), calendar: Calendar = .current) -> AgentFailure {
        let t = raw.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        let kind: Kind
        if has(["usage limit", "hit your limit", "limit reached", "limit will reset", "usage_limit", "usagelimitexceeded",
                "out of credits", "purchase more credits", "plan limit", "weekly limit", "5-hour limit", "session limit"]) {
            kind = .planLimit
        } else if has(["key was refused", "invalid x-api-key", "incorrect api key", "(401)"]) {
            kind = .keyRefused
        } else if AgentCLIAuth.looksLikeLogin(raw) || t.contains("signed out") || t.hasPrefix("not logged in") {
            kind = .signedOut
        } else if has(["rate limit", "rate_limit", "(429)", "too many requests", "overloaded", "is busy", "(529)", "(503)"]) {
            kind = .busy
        } else if has(["quit unexpectedly", "crashed", "exited with", "has no conversation"]) {
            kind = .crashed
        } else if has(["couldn't reach", "could not connect", "connection refused", "dropped mid-answer", "network connection was lost",
                       "timed out", "not connected to the internet", "could not be found"]) {
            kind = .unreachable
        } else {
            kind = .other
        }
        return AgentFailure(kind: kind, provider: provider, resetsAt: kind == .planLimit ? resetTime(in: raw, now: now, calendar: calendar) : nil, raw: raw)
    }

    /// When the provider says the limit resets: "try again at 6:12 PM", "resets at 18:12", "resets 6pm (Europe/Vienna)",
    /// "try again in 2 hours 5 minutes", or Claude Code's "…|1764352800" (seconds since 1970). A time of day already
    /// past means tomorrow.
    public static func resetTime(in raw: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let t = raw.lowercased()
        // Claude Code's older form: "Claude AI usage limit reached|<unix seconds>".
        if let bar = t.range(of: "|") {
            let digits = t[bar.upperBound...].prefix { $0.isNumber }
            if digits.count >= 9, let s = Double(digits) { return Date(timeIntervalSince1970: s) }
        }
        // "in 2 hours 5 minutes", "in 45 minutes", "in 3 days".
        if let r = t.range(of: #"(try again|resets?|available) in [0-9][0-9a-z ,]*"#, options: .regularExpression) {
            var total: TimeInterval = 0
            let parts = t[r].replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
            var i = 0
            while i < parts.count - 1 {
                if let n = Double(parts[i]) {
                    let u = parts[i + 1]
                    if u.hasPrefix("day") { total += n * 86400 } else if u.hasPrefix("h") { total += n * 3600 }
                    else if u.hasPrefix("min") || u == "m" { total += n * 60 } else if u.hasPrefix("s") { total += n }
                }
                i += 1
            }
            if total > 0 { return now.addingTimeInterval(total) }
        }
        // "at 6:12 pm", "at 18:12", "resets 6pm", "resets at 6:30 p.m.".
        let pattern = #"(?:try again at|resets? at|resets?|reset at|until)\s+([0-9]{1,2})(?::([0-9]{2}))?\s*(a\.?m\.?|p\.?m\.?)?"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let hr = Range(m.range(at: 1), in: t), var hour = Int(t[hr]) else { return nil }
        let minute = Range(m.range(at: 2), in: t).flatMap { Int(t[$0]) } ?? 0
        let ampm = Range(m.range(at: 3), in: t).map { t[$0].replacingOccurrences(of: ".", with: "") }
        // A bare number with neither minutes nor am/pm ("resets 5 hours…" is handled above) isn't a time.
        if Range(m.range(at: 2), in: t) == nil, ampm == nil { return nil }
        if let ampm {
            guard (1...12).contains(hour) else { return nil }
            if ampm == "pm", hour != 12 { hour += 12 }
            if ampm == "am", hour == 12 { hour = 0 }
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        var cal = calendar
        // "(Europe/Vienna)": the provider's zone for that time.
        if let z = t.range(of: #"\(([a-z_]+/[a-z_/]+)\)"#, options: .regularExpression) {
            let name = raw[z].dropFirst().dropLast()
            if let zone = TimeZone(identifier: String(name)) { cal.timeZone = zone }
        }
        var d = cal.dateComponents([.year, .month, .day], from: now)
        d.hour = hour
        d.minute = minute
        guard var at = cal.date(from: d) else { return nil }
        if at <= now.addingTimeInterval(-60) { at = cal.date(byAdding: .day, value: 1, to: at) ?? at }
        return at
    }

    // MARK: Words

    /// "ChatGPT" for Codex, "Claude" for Claude Code: whose plan it is.
    private var plan: String {
        switch provider {
        case "Codex": return "ChatGPT"
        case "Claude Code": return "Claude"
        default: return provider
        }
    }

    /// Whether the person can try again now (not before a plan's limit resets).
    public func canRetry(now: Date = Date()) -> Bool {
        switch kind {
        case .planLimit: return resetsAt.map { $0 <= now } ?? true
        case .signedOut, .keyRefused: return false
        default: return true
        }
    }

    /// The banner's sentence.
    public func message(now: Date = Date(), locale: Locale = .current, calendar: Calendar = .current) -> String {
        switch kind {
        case .planLimit:
            guard let r = resetsAt, r > now else { return resetsAt == nil ? "Your \(plan) plan's limit is reached." : "Your \(plan) plan's limit has reset." }
            return "Your \(plan) plan's limit is reached. It resets \(Self.when(r, now: now, locale: locale, calendar: calendar))."
        case .busy: return "\(provider) is busy right now."
        case .signedOut: return "\(provider) is signed out."
        case .keyRefused: return "\(provider) didn't accept your API key."
        case .crashed: return "\(provider) quit unexpectedly."
        case .unreachable: return "Couldn't reach \(provider)."
        case .other: return Self.plain(raw)
        }
    }

    /// The line under it: what the person can do.
    public func detail(now: Date = Date(), hasOtherProvider: Bool) -> String {
        let other = hasOtherProvider ? ", or use another way to connect" : ""
        switch kind {
        case .planLimit: return canRetry(now: now) ? "The task is kept. Try again now\(other)." : "The task is kept. Try again then\(other)."
        case .busy: return "Too many requests at once. Try again in a minute\(other)."
        case .signedOut: return "Sign in again, and the task goes on."
        case .keyRefused: return "Check the key in Settings › AI › Agent."
        case .crashed, .unreachable, .other: return "The task is kept. Try again\(other)."
        }
    }

    /// The sidebar row's and the All tasks page's short line: "Plan limit until 18:12", "Codex quit unexpectedly".
    public func short(now: Date = Date(), locale: Locale = .current, calendar: Calendar = .current) -> String {
        switch kind {
        case .planLimit:
            guard let r = resetsAt, r > now else { return "Plan limit reached" }
            return "Plan limit until " + Self.when(r, now: now, locale: locale, calendar: calendar, bare: true)
        case .busy: return "\(provider) was busy"
        case .signedOut: return "Signed out of \(provider)"
        case .keyRefused: return "API key not accepted"
        case .crashed: return "\(provider) quit unexpectedly"
        case .unreachable: return "Couldn't reach \(provider)"
        case .other:
            let p = Self.plain(raw)
            return p.count <= 48 ? p.trimmingCharacters(in: CharacterSet(charactersIn: ".")) : String(p.prefix(47)) + "…"
        }
    }

    /// "at 18:12" today, "tomorrow at 18:12", else "on Sat at 18:12" (`bare`: without "at"/"on" for the row).
    static func when(_ d: Date, now: Date, locale: Locale, calendar: Calendar, bare: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = calendar.timeZone
        f.dateStyle = .none
        f.timeStyle = .short
        let time = f.string(from: d)
        if calendar.isDate(d, inSameDayAs: now) { return bare ? time : "at " + time }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(d, inSameDayAs: tomorrow) {
            return "tomorrow" + (bare ? " " : " at ") + time
        }
        f.setLocalizedDateFormatFromTemplate("EEE")
        return (bare ? "" : "on ") + f.string(from: d) + (bare ? " " : " at ") + time
    }

    /// A provider's text without its links and the "Codex: " lead, one line, at most 200 characters.
    public static func plain(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"\s*\(?https?://[^\s)]+\)?"#, with: "", options: .regularExpression)
        s = s.split(whereSeparator: \.isNewline).joined(separator: " ")
        for lead in ["Codex: ", "Claude Code: "] where s.hasPrefix(lead) { s = String(s.dropFirst(lead.count)) }
        s = s.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        s = s.replacingOccurrences(of: " ,", with: ",").replacingOccurrences(of: " .", with: ".")
        if s.count > 200 { s = String(s.prefix(199)) + "…" }
        return s.isEmpty ? "The task stopped with an error." : s
    }
}
