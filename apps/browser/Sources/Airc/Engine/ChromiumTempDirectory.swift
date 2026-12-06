// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation
import Darwin

/// quithang: Chromium's temporary folder is a small one of its own, `<per-user temp>/org.airc.chromium`, instead of the
/// per-user temp folder every app shares.
///
/// At startup Chromium's component updater lists that whole folder for its stale downloads
/// (`update_client::UpdateClientImpl::CleanupStaleDownloads`, posted from CrxUpdateService's constructor, so Airc's
/// five-minute `initial-delay` doesn't defer it). A quit can't finish while that listing runs: a pool task that has
/// started blocks `TaskTracker::CompleteShutdown` even when it is SKIP_ON_SHUTDOWN. With tens of thousands of entries
/// (other apps' and tools' leftovers: 55k on the build Mac) and a busy disk, the listing took over 10 s, and Chromium's
/// Mac teardown watchdog ended the quit with exit 2 (release gates of 5 Dec, artifacts/quithang).
///
/// The folder stays inside the per-user temp folder, so every sandboxed helper that may use the temp folder may use it
/// too, and the process singleton's socket path stays short. Chromium's own `MAC_CHROMIUM_TMPDIR` (base::GetTempDir)
/// points there; helpers inherit it. An existing MAC_CHROMIUM_TMPDIR is kept.
enum ChromiumTempDirectory {
    static let folderName = "org.airc.chromium"

    /// Sets MAC_CHROMIUM_TMPDIR before the engine starts. Returns the folder, or nil when Chromium keeps the default.
    @discardableResult
    static func prepare(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let existing = environment["MAC_CHROMIUM_TMPDIR"], !existing.isEmpty { return nil }
        #if AIRC_TESTING
        // A/B (scripts/tests/quitload): the shared per-user temp folder, as before quithang.
        if environment["AIRC_QUIT_LEGACY"] == "1" { return nil }
        #endif
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // Only a real folder of ours (not a link someone else put there).
        var info = stat()
        guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { return nil }
        setenv("MAC_CHROMIUM_TMPDIR", dir.path, 1)
        return dir
    }
}
