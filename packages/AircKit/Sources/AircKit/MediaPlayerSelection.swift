// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

/// In-memory media priority, shared by the sidebar and system playback commands.
/// Engine clock/metadata updates do not count as interaction. Nothing is persisted.
public struct MediaPlayerSelection {
    private struct Entry {
        var playing: Bool
        var activity: UInt64
        var started: UInt64
    }
    private var entries: [String: Entry] = [:]
    private var sequence: UInt64 = 0
    private var dismissedThrough: UInt64?

    public init() {}

    /// Record a playback transition, including a pause performed inside the page.
    public mutating func update(_ id: String, playing: Bool) {
        guard entries[id]?.playing != playing else { return }
        sequence += 1
        entries[id] = Entry(playing: playing, activity: sequence,
                            started: playing ? sequence : (entries[id]?.started ?? 0))
    }

    /// A seek, track change or mute counts even when playback state stays the same.
    public mutating func interact(_ id: String) {
        guard entries[id] != nil else { return }
        sequence += 1
        entries[id]?.activity = sequence
    }

    public mutating func remove(_ id: String) { entries[id] = nil }

    /// Closing the one card must not expose another old paused session underneath it.
    /// Only a new playback start can make a session eligible again, including after
    /// observer teardown/re-registration or navigation back to a paused page.
    public mutating func dismissSidebar() { dismissedThrough = sequence }

    public func selected<S: Sequence>(from ids: S, forSidebar: Bool = false) -> String? where S.Element == String {
        ids.filter { id in
            guard let entry = entries[id] else { return false }
            return !forSidebar || (dismissedThrough.map { entry.started > $0 } ?? true)
        }.max { a, b in
            guard let lhs = entries[a], let rhs = entries[b] else { return a < b }
            if lhs.playing != rhs.playing { return !lhs.playing }
            if lhs.activity != rhs.activity { return lhs.activity < rhs.activity }
            return a < b
        }
    }
}
