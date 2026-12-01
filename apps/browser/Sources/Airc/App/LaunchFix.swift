// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation

/// launchfix's before/after switches on one test binary: AIRC_LAUNCHFIX_BASELINE=1 turns every change off, or a
/// comma-separated list turns off only those. Always on in public builds.
/// - `rules`: a Chromium profile's hybrid WebKit-side rules are prepared at the launch's first idle (or when the side is
///   made, whichever comes first) instead of right at the profile's first install, on the way to the first window.
/// - `updater`: Sparkle's updater (release builds with SPARKLE_ROOT) is made at the launch's first idle instead of while
///   the main menu is built ("Check for Updates…" targets a forwarder, UpdateMenuTarget).
/// - `cbindex`: the Command Bar's menu index (CommandIndex, its spelling-panel slice and warm paths) starts after the
///   launch's first idle instead of on its own timer, which could land between the first window and that idle.
/// - `keychain`: the Safe Storage key check (SafeStorageKey.prepareForEngine) reads this build's signature only when the
///   executable file changed since the last read, not on every launch (15–40 ms of Security calls on a Developer ID build).
/// - `agents`: the agent server's start and the notification center's delegate come at the launch's first idle
///   (AgentCenter.launch) instead of before the first window.
enum LaunchFix {
    #if AIRC_TESTING
    private static let off: Set<String> = {
        let v = ProcessInfo.processInfo.environment["AIRC_LAUNCHFIX_BASELINE"] ?? ""
        return v == "1" ? ["rules", "agents", "updater", "cbindex", "keychain"] : Set(v.split(separator: ",").map { String($0) })
    }()
    static func on(_ change: String) -> Bool { !off.contains(change) }
    #else
    static func on(_ change: String) -> Bool { true }
    #endif
    static var deferHybridRules: Bool { on("rules") }
    static var deferUpdater: Bool { on("updater") }
    static var agentsOffLaunchPath: Bool { on("agents") }
    static var deferCommandIndex: Bool { on("cbindex") }
}
