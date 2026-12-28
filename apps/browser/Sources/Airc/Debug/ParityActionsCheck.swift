// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit

/// A short path through the page, the sidebar and the Library, with posted or real input.
/// Reuse the pixel and archive fixtures without running the long-page and Boost import suites.
extension SnapshotRunner {
    func parityActionsScenario() {
        guard !UIDriverClient.requested || realPointerInput else {
            note("FAIL-ENV parityactions: real input needs the UI driver in a dedicated session")
            return
        }
        pointerInWindow("parityactions")
        captureScenario(regionOnly: true)
        plusMenuActions()
        archBoostArchive { [self] ok, title in check(ok, "parityactions: \(title)") }
    }

    /// One press, both actions from the exact menu that AppKit tracked. Posting a second
    /// mouse-down as the first menu dismisses can lose it to AppKit's tracking loop.
    private func plusMenuActions() {
        var tracked: NSMenu?
        step { [self] done in
            let button = c.sidebar.footer.plusButton
            let p = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                guard let menu = n.object as? NSMenu, menu !== NSApp.mainMenu else { return }
                let timer = Timer(timeInterval: 0.15, repeats: false) { _ in
                    menu.cancelTracking()
                    DispatchQueue.main.async { tracked = menu }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            func after() {
                waitUntil({ tracked != nil }, timeout: 3) {
                    NotificationCenter.default.removeObserver(token)
                    self.check(tracked != nil, "parityactions: \(self.realPointerInput ? "real" : "posted") click opens the sidebar + menu")
                    done()
                }
            }
            guard realPointerInput else { return click(at: p, in: c.window, after) }
            eventsRealClick(p) { good, why in
                if !good { self.check(false, "parityactions: driver click on + failed: \(why.prefix(140))") }
                after()
            }
        }
        step { [self] done in
            if let menu = tracked { note("parityactions: sidebar + items: \(menu.items.map(\.title))") }
            guard let menu = tracked,
                  let boost = menu.items.firstIndex(where: { $0.title == "New Boost…" && $0.isEnabled }),
                  let files = menu.items.firstIndex(where: { $0.title == "Add Files…" && $0.isEnabled }) else {
                check(false, "parityactions: + offers New Boost and Add Files")
                return done()
            }
            check(boost < files, "parityactions: New Boost precedes Add Files in the + menu")
            menu.performActionForItem(at: boost)
            check(c.boostEditor?.model.domain == "localhost", "parityactions: + → New Boost opens the editor for the loopback page")
            c.closeBoostEditor(animated: false)
            let tabs = Set(c.store.state.tabs.keys)
            guard c.window.attachedSheet == nil else {
                check(false, "parityactions: no other sheet before Add Files")
                return done()
            }
            menu.performActionForItem(at: files)
            tracked = nil
            waitUntil({ self.c.window.attachedSheet is NSOpenPanel }, timeout: 4) {
                let panel = self.c.window.attachedSheet as? NSOpenPanel
                self.check(panel?.canChooseFiles == true && panel?.canChooseDirectories == true && panel?.allowsMultipleSelection == true,
                           "parityactions: + → Add Files opens a file and folder picker")
                panel?.cancel(nil)
                self.waitUntil({ self.c.window.attachedSheet == nil }, timeout: 3) {
                    self.check(self.c.window.attachedSheet == nil && Set(self.c.store.state.tabs.keys) == tabs,
                               "parityactions: cancelling the picker leaves tabs unchanged")
                    done()
                }
            }
        }
    }

    func captureKey(_ combo: String, _ chars: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) {
        guard realPointerInput else { return key(chars, code, modifiers) }
        step { [self] done in
            UIDriverClient.run(["--key", combo, "--pid", String(getpid())]) { ok, out in
                self.check(ok, "parityactions: driver sends \(combo)" + (ok ? "" : " \(out.prefix(140))"))
                done()
            }
        }
    }

    /// Select a region spanning the four colours. Whole-point endpoints avoid a different
    /// rounding of the first and last mouse event on odd-sized cards.
    func captureDrag() {
        step { [self] done in
            guard let overlay = CaptureSession.active(in: c.window)?.overlay else {
                check(false, "parityactions: overlay ready for a drag")
                return done()
            }
            let center = NSPoint(x: floor(overlay.bounds.midX), y: floor(overlay.bounds.midY))
            let a = overlay.convert(NSPoint(x: center.x - 100, y: center.y - 60), to: nil)
            let b = overlay.convert(NSPoint(x: center.x + 100, y: center.y + 60), to: nil)
            if realPointerInput {
                eventsRealDrag(from: a, to: b) { ok, why in
                    self.check(ok, "parityactions: real region drag \(why)")
                    done()
                }
            } else {
                for (type, point) in [(NSEvent.EventType.leftMouseDown, a), (.leftMouseDragged, b), (.leftMouseUp, b)] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: c.window.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
                waitUntil({ overlay.selection?.size == CGSize(width: 200, height: 120) }, then: done)
            }
        }
    }
}
#endif
