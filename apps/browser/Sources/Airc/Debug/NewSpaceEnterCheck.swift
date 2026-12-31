// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircDesign

extension SnapshotRunner {
    /// SP-10. One first Create per launch, on the same loaded window as --script frames.
    /// Return goes through the name field. Time starts at keyDown, before AppKit dispatch.
    func newSpaceEnterScenario() {
        if ProcessInfo.processInfo.environment["AIRC_NEW_SPACE_INPUT"] == "1" {
            return newSpaceInputChecks()
        }
        let clock = FrameClock()
        let name = "Orchard"
        seedFramesWorkload()
        run { [self] in
            clock.start(on: c.root)
            c.openNewSpacePanel()
        }
        wait(0.35)
        run { [self] in typeText(name) }
        wait(0.6)
        step { [self] done in
            guard c.store.orderedSpaces.count == 6, c.store.state.tabs.count == 30,
                  let panel = c.newSpacePanel, panel.model.name == name,
                  let editor = c.window.firstResponder as? NSTextView, editor.string == name,
                  let create = panel.model.onCreate, let root = c.background.layer,
                  let interval = clock.interval, clock.isTicking, c.window.isKeyWindow,
                  framesEnvironmentProblem() == nil else {
                clock.stop()
                check(false, "newspaceenter: foreground name field and display link \(framesEnvironment())")
                return done()
            }
            let theme = panel.model.resolved
            let profile = panel.model.profileID
            let original = c.currentSpaceID
            let count = c.store.orderedSpaces.count
            let pager = c.sidebar.pager
            // The card already previews the target image. Require it on the primary layer,
            // with the preview gone, in the same frame as the unparked new sidebar page.
            func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
            guard let image = AircBackgroundCache.shared.cachedColorLayer(for: theme, size: c.background.bounds.size),
                  let preview = layers(root).first(where: { $0.contents as AnyObject? === image && $0.opacity == 1 }),
                  let siblings = preview.superlayer?.sublayers, let index = siblings.firstIndex(of: preview), index >= 2 else {
                clock.stop()
                check(false, "newspaceenter: the card previews a different theme")
                return done()
            }
            let primary = siblings[index - 2]
            let sections = ProcessInfo.processInfo.environment["AIRC_FRAMES_SECTIONS"] == "1"
            let power = ProcessInfo.processInfo.isLowPowerModeEnabled
            note("newspaceenter: \(1 / interval) Hz, low power \(power), load \(Self.loadAverage())")
            var posted: Double?
            var received: Double?
            var started: Double?
            var returned: Double?
            var committed: Double?
            var layout: Double?
            var precommit: Double?
            var samples: [(tick: Double, read: Double, x: CGFloat?, sidebar: Bool, background: Bool)] = []
            KeyMonitor.testKeyDown = { event in
                guard posted != nil, event.keyCode == 36, received == nil else { return }
                received = CACurrentMediaTime()
                if sections { Perf.reset(); Perf.enabled = true }
            }
            panel.model.onCreate = {
                started = CACurrentMediaTime()
                create()
                returned = CACurrentMediaTime()
                // Installing at keyDown can catch an unrelated commit in the middle of Create.
                if sections {
                    FrameProbe.onCommitPhase(0) { layout = CACurrentMediaTime() }
                    FrameProbe.onCommitPhase(1) { precommit = CACurrentMediaTime() }
                }
                FrameProbe.onCommitPhase(2) { committed = CACurrentMediaTime() }
                Perf.enabled = false
            }
            clock.everyFrame { [self] tick in
                if posted == nil {
                    posted = CACurrentMediaTime()
                    postKey("\r", keyCode: 36)
                    return true
                }
                guard let start = received else { return true }
                let read = CACurrentMediaTime()
                var x: CGFloat?
                var sidebar = false
                if c.currentSpaceID != original, let page = c.pageView(for: c.currentSpaceID),
                   page.header.spaceID == c.currentSpaceID, page.header.spokenTitle == name,
                   page.superview === pager.strip,
                   let p = page.layer?.presentation(), let strip = pager.strip.layer?.presentation() {
                    let offset = p.frame.minX + strip.frame.minX
                    x = offset
                    sidebar = abs(offset) < 1 && p.sublayerTransform.m41 == 0 && !p.isHidden
                        && p.opacity == 1 && p.bounds.width == pager.pageWidth
                }
                let background = primary.presentation()?.contents as AnyObject? === image
                    && preview.presentation()?.opacity == 0
                samples.append((tick, read, x, sidebar, background))
                return tick < start + 0.1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [self] in
                clock.stop()
                KeyMonitor.testKeyDown = nil
                panel.model.onCreate = create
                Perf.enabled = false
                guard let start = received, let posted, let started, let returned, let committed else {
                    check(false, "newspaceenter: missing Enter, Create or CA commit")
                    return done()
                }
                func ms(_ t: Double) -> Double { (t - start) * 1000 }
                let shown = samples.first { $0.tick >= committed && $0.sidebar && $0.background }
                let latency = shown.map { ms($0.tick) } ?? -1
                let before = clock.ticks.last { $0 <= start }
                let frames = before.flatMap { t in shown.map { Int((($0.tick - t) / interval).rounded()) } } ?? -1
                note(String(format: "newspaceenter: post %.3f start %.3f workEnd %.3f commit %.3f shown %.6f frames %d",
                            ms(posted), ms(started), ms(returned), ms(committed), latency, frames))
                if sections {
                    note(String(format: "newspaceenter: layout %.3f precommit %.3f", layout.map(ms) ?? -1, precommit.map(ms) ?? -1))
                    note("newspaceenter: sections " + Perf.reportTotals())
                }
                note("newspaceenter: display ms " + clock.ticks.filter { $0 > start - 0.025 && $0 < start + 0.12 }
                    .map { String(format: "%.3f", ms($0)) }.joined(separator: " "))
                note("newspaceenter: tick/read/x/sidebar/background " + samples.map {
                    String(format: "%.3f/%.3f/%.1f/%d/%d", ms($0.tick), ms($0.read), $0.x ?? -9999,
                           $0.sidebar ? 1 : 0, $0.background ? 1 : 0)
                }.joined(separator: " "))
                check(NSApp.isActive && c.window.isKeyWindow && framesEnvironmentProblem() == nil && abs(1 / interval - 120) < 2,
                      "newspaceenter: foreground on a visible 120 Hz display")
                let space = c.store.space(c.currentSpaceID)
                check(c.newSpacePanel == nil && c.store.orderedSpaces.count == count + 1 && space?.name == name
                      && space?.profileID == profile && c.card.showsEmptyState && c.card.emptySpace.name == name
                      && c.background.current == theme,
                      "newspaceenter: Return created and selected one Space with the chosen profile and theme")
                check(shown != nil, "newspaceenter: sidebar and background presented together after commit")
                // infra/perf/newspaceenter.py scores the median and p90 across fresh launches.
                check(latency > 0 && latency <= 60,
                      String(format: "newspaceenter: Enter to presentation %.3f ms (≤60 ms)", latency))
                done()
            }
        }
    }

    /// Separate from timing. Queue the follow-up keys together so they can beat the
    /// deferred field-editor resignation and the end of the card's exit animation.
    private func newSpaceInputChecks() {
        seedFramesWorkload()
        var original = ""
        var tab: String?
        var theme: ResolvedTheme?
        run { [self] in
            original = c.currentSpaceID
            tab = c.shownTabID
            theme = c.background.current
            c.openNewSpacePanel()
        }
        wait(0.35)
        run { [self] in typeText("Cancel") }
        wait(0.6)
        run { [self] in
            check(c.newSpacePanel?.model.name == "Cancel" && c.card.emptySpace.name == "Cancel"
                  && !c.card.showsEmptyState, "newspaceenter: prepared offscreen over a loaded tab")
            postKey("\u{1b}", keyCode: 53)
        }
        wait(0.45)
        run { [self] in
            check(c.newSpacePanel == nil && c.store.orderedSpaces.count == 6 && c.currentSpaceID == original
                  && tab != nil && c.shownTabID == tab && !c.card.showsEmptyState && c.background.current == theme,
                  "newspaceenter: Escape restored the original tab and theme without creating")
            c.openNewSpacePanel()
        }
        wait(0.35)
        run { [self] in
            guard let panel = c.newSpacePanel, let editor = c.window.firstResponder as? NSTextView,
                  editor.isDescendant(of: panel) else { return check(false, "newspaceenter: name editor focused") }
            let selection = NSRange(location: NSNotFound, length: 0)
            for text in ["と", "とう", "とうきょう", "東京"] {
                editor.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0),
                                     replacementRange: selection)
                check(editor.hasMarkedText() && editor.string == text && !c.submitNewSpaceName()
                      && c.newSpacePanel === panel, "newspaceenter: leave marked \(text) to the input method")
            }
            editor.insertText("東京", replacementRange: selection)
            check(!editor.hasMarkedText() && editor.string == "東京", "newspaceenter: composition committed")
        }
        wait(0.6)
        run { [self] in
            theme = c.newSpacePanel?.model.resolved
            check(c.newSpacePanel?.model.name == "東京", "newspaceenter: the card received the composed name")
            postKey("\r", keyCode: 36)
            postKey("\r", keyCode: 36)
            postKey("\u{1b}", keyCode: 53)
            postKey("t", keyCode: 17, modifiers: .command)
            typeText("ab")
        }
        wait(0.5)
        run { [self] in
            check(c.store.orderedSpaces.count == 7 && c.newSpacePanel == nil && c.card.showsEmptyState
                  && c.card.emptySpace.name == "東京" && c.background.current == theme
                  && c.pageView(for: c.currentSpaceID)?.header.spokenTitle == "東京",
                  "newspaceenter: two Returns and Escape left exactly one new Space with its theme")
            check(c.commandBar?.query == "ab", "newspaceenter: the next Command Bar kept both keys")
            c.closeCommandBar()
            c.switchToSpace(original, animated: false)
            c.openNewSpacePanel()
            c.newSpacePanel?.model.name = "Grove"
        }
        wait(0.6)
        run { [self] in
            if let model = c.newSpacePanel?.model { c.openCreateProfile(forNewSpace: model) }
        }
        step { [self] done in
            waitUntil({ self.c.profiles.spareForCheck != nil }, timeout: 3) { [self] in
                guard let profile = c.createProfilePanel?.model, let space = c.newSpacePanel?.model,
                      let spare = c.profiles.spareForCheck else {
                    check(false, "newspaceenter: one-step profile and spare ready")
                    return done()
                }
                profile.name = "Cedar"
                profile.onCreate?()
                // Submit in the same turn, before the spare page can be prepared again.
                space.onCreate?()
                check(c.createProfilePanel == nil && c.newSpacePanel == nil && c.store.orderedSpaces.count == 8
                      && c.store.space(c.currentSpaceID)?.profileID == space.profileID
                      && c.profiles.engineProfile(for: space.profileID) === spare,
                      "newspaceenter: immediate Create used the just-created profile")
                done()
            }
        }
        wait(0.5)
        run { [self] in
            check(c.card.showsEmptyState && c.card.emptySpace.name == "Grove" && c.card.emptySpace.profile?.name == "Cedar"
                  && c.pageView(for: c.currentSpaceID)?.header.spokenTitle == "Grove",
                  "newspaceenter: header and empty view reflect the new profile and Space")
        }
        capture("new-space-new-profile")
    }
}
#endif
