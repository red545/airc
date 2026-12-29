// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation

/// AppKit resolves outstanding promises on *all* pasteboards while posting willTerminate,
/// possibly before our delegate gets the notification. Its nested run loop cannot service
/// the main dispatch queue. Arm on acceptance, but start the budget only inside that loop,
/// so a download question, beforeunload or ordinary teardown never spends it.
///
/// The mode and frame are implementation details observed on macOS 26. If either changes,
/// leave the system alone. Never clear a clipboard (its ownership can change during quit).
final class PasteboardQuitGuard {
    private let mode = RunLoop.Mode("__kCFPasteboardPrivateMode")
    private var observer: CFRunLoopObserver?
    private var deadline: Timer?
    private var depth = 0

    init() {
        let events = CFRunLoopActivity.entry.rawValue | CFRunLoopActivity.exit.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, events, true, 0) { [weak self] _, event in
            self?.observe(event)
        }
        if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, CFRunLoopMode(rawValue: mode.rawValue as CFString)) }
    }

    deinit {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        deadline?.invalidate()
    }

    private func observe(_ event: CFRunLoopActivity) {
        if event == .exit {
            depth -= 1
            if depth == 0 { deadline?.invalidate(); deadline = nil }
            return
        }
        depth += 1
        guard depth == 1 else { return }
        let timer = Timer(timeInterval: 0.75, repeats: false) { _ in
            // Only interrupt the innermost wait while the quit resolver is on the stack.
            // AppKit still owns the quit, including subsequent observers and normal exit.
            guard Thread.callStackSymbols.contains(where: { $0.contains(" CFPasteboardResolveAllPromisedData ") }) else { return }
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        deadline = timer
        RunLoop.main.add(timer, forMode: mode)
    }
}
