// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

/// One connection's window. A tool without a tab argument addresses the last page
/// the agent chose. Detaching that page must never redirect input to a neighbour.
public struct AgentTabAccess: Sendable {
    public static let refusal = "The user took over this tab. Do not act on it or reopen it."
    private var revoked: Set<Int> = []
    private var needsSelection = false
    private var notify = false

    public init() {}

    public mutating func take(_ tab: Int, active: Bool) {
        revoked.insert(tab)
        needsSelection = needsSelection || active
        notify = true
    }

    /// Only a successful explicit selection, new tab or Hand back can retarget page tools.
    public mutating func select(_ tab: Int) {
        guard !revoked.contains(tab) else { return }
        needsSelection = false
        notify = false
    }

    public mutating func handBack(_ tab: Int) {
        revoked.remove(tab)
        select(tab)
    }

    public mutating func refusal(tab: Int?, page: Bool, closed: Bool) -> String? {
        guard !revoked.isEmpty else { return nil }
        if closed { return Self.refusal + " The window is closed." }
        if let tab, revoked.contains(tab) { return Self.refusal }
        guard page && (notify || needsSelection) else { return nil }
        notify = false
        return Self.refusal + (needsSelection ? " Use list_tabs and select_tab to choose another page." : " The current tab is still available.")
    }
}
