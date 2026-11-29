// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation

/// agentpolish (agentuxreview, delight #1): "a receipt, not a paragraph". When a task ends after the person allowed a
/// consequential step (pay, send, post, delete, an account change), the answer leads with a small card: what was done,
/// where, and the key facts the agent already wrote in its answer (order number, total, date). Nothing is read from the
/// page again: the facts come from the agent's own final text, so the card never shows more than the answer does.
public struct AgentReceipt: Equatable, Sendable {
    public struct Fact: Equatable, Sendable {
        public let label: String
        public let value: String
        public init(label: String, value: String) { self.label = label; self.value = value }
    }

    /// "Paid", "Sent", "Posted", "Deleted", "Changed your account".
    public let done: String
    /// The site the step was allowed on ("shop.example.com"), if known.
    public let site: String?
    public let facts: [Fact]

    public init(done: String, site: String?, facts: [Fact]) {
        self.done = done
        self.site = site
        self.facts = facts
    }

    /// "Paid on shop.example.com".
    public var title: String { site.map { "\(done) on \($0)" } ?? done }

    /// The card's text for Copy: the title and one line per fact.
    public var copyText: String { ([title] + facts.map { "\($0.label): \($0.value)" }).joined(separator: "\n") }

    /// The past tense of an approval's verb.
    public static func done(_ c: AgentRiskCategory) -> String {
        switch c {
        case .payment: return "Paid"
        case .send: return "Sent"
        case .post: return "Posted"
        case .delete: return "Deleted"
        case .account: return "Changed your account"
        }
    }

    /// The category from a decision step's text ("Allowed: Pay on shop.example.com"), with its site.
    public static func allowed(_ decision: String) -> (category: AgentRiskCategory, site: String?)? {
        let prefix = "Allowed: "
        guard decision.hasPrefix(prefix) else { return nil }
        let rest = String(decision.dropFirst(prefix.count))
        for c in [AgentRiskCategory.payment, .send, .post, .delete, .account] where rest.hasPrefix(c.verb) {
            let tail = rest.dropFirst(c.verb.count)
            var site: String?
            if tail.hasPrefix(" on ") {
                let s = tail.dropFirst(4).trimmingCharacters(in: .whitespaces)
                site = s.isEmpty || s == "this page" ? nil : s
            }
            return (c, site)
        }
        return nil
    }

    /// A receipt for a run whose decisions include an allowed step and that ended with `answer`; nil otherwise. The
    /// last allowed step names the receipt (a task that paid, then sent the receipt by mail, reads "Sent").
    public static func make(decisions: [String], answer: String) -> AgentReceipt? {
        guard let last = decisions.compactMap(allowed).last else { return nil }
        // A run that refused or failed at the end says so in its answer; no receipt then.
        let lower = answer.lowercased()
        let failed = ["couldn't", "could not", "wasn't able", "was not able", "failed", "didn't go through", "did not go through", "declined"]
        if failed.contains(where: lower.contains) { return nil }
        return AgentReceipt(done: done(last.category), site: last.site, facts: facts(in: answer))
    }

    // MARK: Facts

    /// The order (booking, confirmation) number, the total and the date the answer names, at most one of each, in that
    /// order. Plain text and Markdown (`**`, backticks) both work.
    public static func facts(in answer: String) -> [Fact] {
        let text = answer.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "__", with: "")
        var out: [Fact] = []
        if let n = reference(in: text) { out.append(n) }
        if let t = total(in: text) { out.append(Fact(label: "Total", value: t)) }
        if let d = date(in: text) { out.append(Fact(label: d.label, value: d.value)) }
        return out
    }

    private static func firstMatch(_ pattern: String, in s: String, group: Int = 1) -> (String, Range<String.Index>)? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.range(at: group).location != NSNotFound,
              let r = Range(m.range(at: group), in: s) else { return nil }
        return (String(s[r]), r)
    }

    private static func reference(in s: String) -> Fact? {
        // "order number SW-10428", "Order #10428", "booking reference: ABC123", "confirmation no. 7781-22".
        let kinds = "(order|booking|confirmation|reservation|reference|ticket)"
        let pattern = "\\b\(kinds)\\s*(?:number|no\\.?|nr\\.?|id|code|reference|ref\\.?)?\\s*(?:is|was)?\\s*[:#]?\\s*#?([A-Z0-9][A-Z0-9-]{2,24}[0-9][A-Z0-9-]*|[0-9]{3,})"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let kind = ns.substring(with: m.range(at: 1)).lowercased()
            let value = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            // A number needs a digit ("Order confirmed" isn't one).
            guard value.contains(where: \.isNumber), value.count >= 3 else { continue }
            let label: String
            switch kind {
            case "booking", "reservation": label = "Booking"
            case "confirmation": label = "Confirmation"
            case "ticket": label = "Ticket"
            case "reference": label = "Reference"
            default: label = "Order"
            }
            return Fact(label: label, value: value)
        }
        return nil
    }

    /// An amount with its currency ("€79.00", "79,00 €", "$1,249.50", "EUR 79", "£12").
    static let amount = "(?:[€$£¥]\\s?[0-9][0-9.,]*|[0-9][0-9.,]*\\s?(?:€|EUR|USD|GBP|CHF)|(?:EUR|USD|GBP|CHF)\\s?[0-9][0-9.,]*)"

    private static func total(in s: String) -> String? {
        // The amount after "total" (or "paid", "charged") wins; else the only amount in the text.
        if let (v, _) = firstMatch("\\b(?:total|paid|charged|amount)\\b[^0-9€$£¥\\n]{0,24}(\(amount))", in: s) { return clean(v) }
        guard let re = try? NSRegularExpression(pattern: amount) else { return nil }
        let ns = s as NSString
        let all = re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
        let distinct = Array(Set(all.map(clean)))
        return distinct.count == 1 ? distinct[0] : nil
    }

    private static func clean(_ v: String) -> String {
        var v = v.trimmingCharacters(in: .whitespaces)
        while let last = v.last, last == "." || last == "," { v.removeLast() }
        return v
    }

    private static func date(in s: String) -> (label: String, value: String)? {
        let months = "(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|June?|July?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)"
        let day = "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*,?\\s+"
        let forms = [
            "(?:\(day))?\(months)\\.?\\s+[0-9]{1,2}(?:st|nd|rd|th)?(?:,?\\s+[0-9]{4})?",
            "(?:\(day))?[0-9]{1,2}(?:st|nd|rd|th)?\\.?\\s+\(months)\\.?(?:\\s+[0-9]{4})?",
            "[0-9]{4}-[0-9]{2}-[0-9]{2}",
            "[0-9]{1,2}\\.[0-9]{1,2}\\.[0-9]{2,4}",
        ]
        var best: (String, Range<String.Index>)?
        for f in forms {
            if let m = firstMatch("\\b(\(f))\\b", in: s), best.map({ m.1.lowerBound < $0.1.lowerBound }) ?? true { best = m }
        }
        guard let (value, r) = best else { return nil }
        // "arrives on …", "delivery …": a delivery date; else just a date.
        let before = s[s.startIndex..<r.lowerBound].suffix(40).lowercased()
        let label = ["arriv", "deliver", "ship"].contains(where: before.contains) ? "Arrives" : "Date"
        return (label, value)
    }
}
