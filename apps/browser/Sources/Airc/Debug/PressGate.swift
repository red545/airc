// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING // test builds only: public builds compile nothing in Debug/ (App/TestingGate.swift)
import AppKit
import Foundation

/// realclickwait: a real press waits until the window server shows the window it is aimed at on top at the press point.
///
/// AppKit reports a window key and first in its order as soon as `makeKeyAndOrderFront` (or un-minimize) returns, but
/// the window server applies the raise about 50–120 ms later (measured on the build Mac by popuptoast and hapticdrag).
/// A real press sent in between lands on the window that is still on top there: a person clicks what they see, so the
/// check must too. Every driver `--click` / `--drag` goes through `UIDriverClient.run`, which calls `before(_:)` here;
/// checks that know their target window call `wait(at:target:…)` themselves (SignInCheck, ParityPrefsCheck).
///
/// What counts as ready (`--click` / `--drag`, at the press point):
/// - the app is not active, or its key window doesn't cover the point: no expectation, no wait (the check aims at
///   another app, the menu bar or the desktop on purpose);
/// - otherwise the window on top must be the key window, one of its child windows, or one of ours that AppKit itself
///   keeps above it (a higher level, a panel, a menu or a popover, or a window before it in NSApp.orderedWindows).
///   Another of our windows there (one AppKit has behind the key window) is the lag: wait up to 3 s, then FAIL-ENV naming the window on top. Another app's window: wait up to 0.5 s (the same
///   lag after an activation), then press anyway with a note; whether that is an environment problem is the check's
///   own call (SKIP-ENV "covered" etc.), as before.
/// Keys (`--key` / `--keycode` without `--pid`) are routed by AppKit to its key window, not by the window server's
/// order, so they only wait (≤ 1 s, never FAIL-ENV) while the active app's key window is not on screen yet at all.
///
/// Every press's wait goes to `press-wait.tsv` in the run folder; a press that waited or found another window on top
/// also gets a `press-wait:` note in the log. `AIRC_PRESS_NOWAIT=1` (or the older `AIRC_SIGNIN_CLICK_NOWAIT=1`) turns
/// the wait off everywhere for A/B runs: the press goes at once and the log still says what was on top.
enum PressGate {
    static var disabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["AIRC_PRESS_NOWAIT"] == "1" || env["AIRC_SIGNIN_CLICK_NOWAIT"] == "1"
    }

    /// What a wait found: the window on top when it started and when it ended, how long it took (0 when the target
    /// was on top at once), whether the target was there in the end, and whether it had to wait for it.
    struct Outcome {
        let first: Int
        let last: Int
        let ms: Int
        let ready: Bool
        let waited: Bool
    }

    // MARK: windows

    static func onTop(_ p: NSPoint) -> Int { NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0) }

    static func ownerPID(_ n: Int) -> pid_t? {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(n)) as? [[String: Any]] ?? []
        return (list.first?[kCGWindowOwnerPID as String] as? NSNumber).map { pid_t($0.int32Value) }
    }

    static func isOurs(_ n: Int) -> Bool { ownerPID(n) == ProcessInfo.processInfo.processIdentifier }

    /// "SettingsWindow “Settings” window 123", "Finder window 456".
    static func describe(_ n: Int) -> String {
        if n <= 0 { return "no window" }
        if let w = NSApp.windows.first(where: { $0.windowNumber == n }) {
            return "\(type(of: w))\(w.title.isEmpty ? "" : " “\(w.title)”") window \(n)"
        }
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(n)) as? [[String: Any]] ?? []
        return "\(list.first.flatMap { $0[kCGWindowOwnerName as String] as? String } ?? "unknown")'s window \(n)"
    }

    /// The window `target` (or, with `children`, one of its child windows) is the window on top.
    static func isTarget(_ n: Int, _ target: NSWindow, children: Bool) -> Bool {
        n == target.windowNumber || (children && (target.childWindows ?? []).contains { $0.windowNumber == n })
    }

    /// The automatic rule (see the type's comment): the window a press at `p` is aimed at, if AppKit has one there.
    static func expected(at p: NSPoint) -> NSWindow? {
        guard NSApp.isActive, let k = NSApp.keyWindow, k.isVisible, !k.ignoresMouseEvents, k.frame.contains(p) else { return nil }
        return k
    }

    /// Fine for a press aimed at `k`: `k`, its children, or one of our windows that AppKit keeps above it.
    static func acceptable(_ n: Int, for k: NSWindow) -> Bool {
        if isTarget(n, k, children: true) { return true }
        if let w = NSApp.windows.first(where: { $0.windowNumber == n }) {
            if w.level.rawValue != k.level.rawValue || w.parent === k { return w.level.rawValue > k.level.rawValue || w.parent === k }
            // Same level: fine when AppKit too has it above the key window (a panel that stays over it without taking
            // key, the Agent panel say). Panels aren't in NSApp.orderedWindows, so AppKit's order can't be read for
            // them; take the window server's word there. The lag is between two windows AppKit does order.
            if w is NSPanel || k is NSPanel { return true }
            let order = NSApp.orderedWindows
            guard let wi = order.firstIndex(of: w), let ki = order.firstIndex(of: k) else { return true }
            return wi < ki
        }
        return isOurs(n)   // a menu, tooltip or other window of ours that AppKit doesn't list
    }

    // MARK: waiting

    /// Waits on the main queue until `ready(windowOnTop)` (and `also()`), polling every 10 ms, at most `timeout`.
    static func poll(at p: NSPoint, timeout: Double, also: @escaping () -> Bool = { true },
                     ready: @escaping (Int) -> Bool, _ done: @escaping (Outcome) -> Void) {
        let t0 = Date(), first = onTop(p)
        func tick() {
            let now = onTop(p), ok = also() && ready(now)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if ok || Date().timeIntervalSince(t0) >= timeout {
                return done(Outcome(first: first, last: now, ms: ok && ready(first) ? 0 : ms, ready: ok, waited: !ready(first)))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: tick)
        }
        tick()
    }

    /// For checks that know the window their press is aimed at: waits (≤ `timeout`) until `target` (or with `children`
    /// a child window) is on top at `point` (AppKit screen coordinates) and `also()` holds. With the gate off it answers
    /// at once with what is on top. Logs like every other press; the caller decides what a miss means.
    static func wait(at point: NSPoint, target: NSWindow, children: Bool = false, timeout: Double = 3,
                     label: String, also: @escaping () -> Bool = { true }, _ done: @escaping (Outcome) -> Void) {
        let off = disabled
        poll(at: point, timeout: off ? 0 : timeout, also: also, ready: { isTarget($0, target, children: children) }) { o in
            record(kind: "target", label: label, point: point, expected: target, outcome: o, off: off)
            done(o)
        }
    }

    /// `UIDriverClient.run`'s gate: answers on the main queue when the press in `args` may go.
    /// Called off the main thread (a background helper while a menu tracks in its own loop, where the main queue isn't
    /// drained), the press goes at once: hopping to main would hold it until the menu it is meant for has closed.
    static func before(_ args: [String], _ go: @escaping () -> Void) {
        guard Thread.isMainThread else { return go() }
        beforeOnMain(args, go)
    }

    private static func beforeOnMain(_ args: [String], _ go: @escaping () -> Void) {
        guard let op = args.first else { return go() }
        if op == "--click" || op == "--drag", args.count >= 3, let x = Double(args[1]), let y = Double(args[2]),
           let primary = NSScreen.screens.first {
            let p = NSPoint(x: x, y: primary.frame.maxY - y)
            let label = "\(op.dropFirst(2)) at (\(Int(x)), \(Int(y)))"
            guard let k = expected(at: p) else {
                record(kind: "none", label: label, point: p, expected: nil,
                       outcome: Outcome(first: onTop(p), last: onTop(p), ms: 0, ready: true, waited: false), off: disabled)
                return go()
            }
            let off = disabled, first = onTop(p)
            // Another app's window there: only the activation lag is worth waiting for.
            let timeout = off ? 0 : (isOurs(first) || first <= 0 ? 3 : 0.5)
            poll(at: p, timeout: timeout, ready: { acceptable($0, for: k) }) { o in
                record(kind: "auto", label: label, point: p, expected: k, outcome: o, off: off)
                if !off, !o.ready, isOurs(o.last) {
                    note("FAIL-ENV press-wait: \(label): \(describe(o.last)) still on top where the press goes after 3 s "
                         + "(aimed at \(describe(k.windowNumber)); pressing anyway)")
                }
                go()
            }
            return
        }
        if op == "--key" || op == "--keycode", !args.contains("--pid") {
            guard NSApp.isActive, let k = NSApp.keyWindow, k.isVisible else { return go() }
            let off = disabled, t0 = Date()
            func onScreen() -> Bool {
                let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(k.windowNumber)) as? [[String: Any]] ?? []
                return (list.first?[kCGWindowIsOnscreen as String] as? Bool) == true
            }
            let wasOn = onScreen()
            func tick() {
                let on = onScreen(), ms = Int(Date().timeIntervalSince(t0) * 1000)
                if on || off || ms >= 1000 {
                    let o = Outcome(first: wasOn ? k.windowNumber : 0, last: on ? k.windowNumber : 0, ms: ms, ready: on, waited: !wasOn)
                    record(kind: "key", label: "key \(args.count > 1 ? args[1] : "?")", point: nil, expected: k, outcome: o, off: off)
                    return go()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: tick)
            }
            return tick()
        }
        go()
    }

    // MARK: log

    private static var count = 0, waitedCount = 0, maxMs = 0, misses = 0

    static func note(_ s: String) {
        if let r = (NSApp.delegate as? AppDelegate)?.snapshotRunner { r.note(s) } else { print("[snapshot] " + s) }
    }

    /// One line per press in `press-wait.tsv`, a summary in `press-wait.txt`, and a note for presses that waited or
    /// found another window on top.
    static func record(kind: String, label: String, point: NSPoint?, expected: NSWindow?, outcome o: Outcome, off: Bool) {
        count += 1
        if o.waited { waitedCount += 1; maxMs = max(maxMs, o.ms) }
        if !o.ready { misses += 1 }
        let first = kind == "key" ? (o.first > 0 ? "on screen" : "not on screen") : describe(o.first)
        let last = kind == "key" ? (o.last > 0 ? "on screen" : "not on screen") : describe(o.last)
        if o.waited || !o.ready {
            note("press-wait: \(label): \(off ? "gate off, " : "")\(first) on top first"
                 + (expected.map { ", aimed at \(describe($0.windowNumber))" } ?? "")
                 + "; \(o.ready ? "target on top" : "\(last) on top") after \(o.ms) ms")
        }
        guard let dir = (NSApp.delegate as? AppDelegate)?.snapshotRunner?.dir else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = [stamp, kind, off ? "off" : "on", label, point.map { "\(Int($0.x)),\(Int($0.y))" } ?? "-",
                    expected.map { String($0.windowNumber) } ?? "-", first, last, String(o.ms), o.ready ? "ready" : "MISS"]
            .joined(separator: "\t") + "\n"
        let tsv = dir.appendingPathComponent("press-wait.tsv")
        if let h = try? FileHandle(forWritingTo: tsv) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? ("at\tkind\tgate\tpress\tpoint\taimed\tfirst\tlast\tms\tresult\n" + line).write(to: tsv, atomically: true, encoding: .utf8)
        }
        try? "presses \(count), waited \(waitedCount), max \(maxMs) ms, not ready \(misses), gate \(off ? "off" : "on")\n"
            .write(to: dir.appendingPathComponent("press-wait.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
