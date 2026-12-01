// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation

/// launchfix2's before/after switches on one test binary: AIRC_LAUNCHFIX2_BASELINE=1 turns every change off, or a
/// comma-separated list turns off only those. Always on in public builds.
/// - `calaccess`: Live Calendar's EventKit access (EKEventStore.authorizationStatus, a synchronous round trip to tccd,
///   29–38 ms) is read off the main thread, not while the first window's Space page renders. It never asks; what the
///   person is asked, and when, is unchanged (the question still comes only from Turn On).
/// - `keeper`: Chromium's profile keeper (a hidden engine window holding a browser per loaded profile,
///   AppDelegate.keepProfilesLoaded, ~26 ms) is made after the launch's first idle instead of while the first window is
///   made (its main-queue block ran before "window on screen"). A window closing before then makes it at once, as
///   before; a launch without a browser window (Little Airc for a link) makes it at once.
/// - `spell`: Edit › Spelling and Grammar › Show Spelling and Grammar and Edit › Substitutions › Show Substitutions
///   validate without making AppKit's spell checker UI (its spelling, substitutions and languages panels: a nib and a
///   SwiftUI layout, 105–160 ms the first time): the menu's update, and with it the Command Bar's first key and its
///   index, no longer make it. It is made when the person shows either panel, as before. The index's slice that made
///   it ahead of time makes only the shared spell checker now (4–7 ms, which the bar's first typed key needs).
enum LaunchFix2 {
    #if AIRC_TESTING
    private static let off: Set<String> = {
        let v = ProcessInfo.processInfo.environment["AIRC_LAUNCHFIX2_BASELINE"] ?? ""
        return v == "1" ? ["calaccess", "keeper", "spell"] : Set(v.split(separator: ",").map { String($0) })
    }()
    static func on(_ change: String) -> Bool { !off.contains(change) }
    #else
    static func on(_ change: String) -> Bool { true }
    #endif
    static var calendarAccessOffMain: Bool { on("calaccess") }
    static var deferProfileKeeper: Bool { on("keeper") }
    static var spellingPanelOnDemand: Bool { on("spell") }
}
