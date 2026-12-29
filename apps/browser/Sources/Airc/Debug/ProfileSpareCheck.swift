// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit

extension SnapshotRunner {
    /// SP-11. Use the card's Create action, without the time it takes to enter a name or click.
    /// The second spare has to be loaded *before* opening the next card. A recorded folder
    /// alone doesn't tell us whether the engine has actually loaded it.
    func profileSpareScenario() {
        let host = c.profiles
        var first: EngineProfile?
        var firstCreate: CFTimeInterval?
        run { [self] in
            check(host.spareForCheck == nil && host.spareDirectory == nil, "profilespare: no preloaded spare at launch")
            c.openCreateProfile(forSpace: nil)
        }
        for name in ["Cedar", "Maple"] {
            step { [self] done in
                waitUntil({ host.spareForCheck != nil }, timeout: first == nil ? 2 : 0.75) { [self] in
                    guard let spare = host.spareForCheck else {
                        check(false, "profilespare \(name): engine spare loaded before Create")
                        return done()
                    }
                    if let first, let firstCreate {
                        note(String(format: "profilespare: observed the second spare %.1f ms after the first Create",
                                    (CACurrentMediaTime() - firstCreate) * 1000))
                        check(c.createProfilePanel == nil && spare !== first && spare.directory != first.directory,
                              "profilespare: the first Create prepared a distinct spare with no card open")
                        c.openCreateProfile(forSpace: nil)
                    } else { first = spare }
                    guard let model = c.createProfilePanel?.model else {
                        check(false, "profilespare \(name): Create Profile opened")
                        return done()
                    }
                    model.name = name
                    model.step = .spaces
                    if firstCreate == nil { firstCreate = CACurrentMediaTime() }
                    model.onCreate?()
                    guard let p = c.store.orderedProfiles.first(where: { $0.name == name }) else {
                        check(false, "profilespare \(name): Create made the profile")
                        return done()
                    }
                    check(p.engineDirectory == spare.directory && host.spareForCheck == nil,
                          "profilespare \(name): Create adopted the prepared directory")
                    let protected = MainActor.assumeIsolated { BlockingCenter.shared?.contextID(for: spare) == p.id }
                    check(protected, "profilespare \(name): the protection gate belongs to the new profile")
                    var readyAtCommit: Bool?
                    FrameProbe.onCommitPhase(1) {
                        readyAtCommit = host.isReady(p.id) && host.engineProfile(for: p.id) === spare
                    }
                    waitUntil({ readyAtCommit != nil }, timeout: 1) { [self] in
                        check(readyAtCommit == true,
                              "profilespare \(name): the same engine profile is ready in Create’s frame")
                        done()
                    }
                }
            }
        }
        run { [self] in
            check(host.loadedProfiles.contains { $0 === first }, "profilespare: the first engine profile remains loaded")
        }
    }
}
#endif
