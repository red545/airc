// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0

import AppKit
import CoreGraphics
// window PID           wait for the first normal window, then hide the app (background runs)
// window PID keep      wait for it and leave it up (run.py --foreground)
// window PID state     report current visibility without hiding or waiting
// window PID hide      hide the app now and report "hidden" or "visible" (no normal window on screen a second later)
func isBrowserWindow(_ row: [String: Any], pid: pid_t, onscreen: Bool) -> Bool {
    let bounds = row[kCGWindowBounds as String] as? [String: Any] ?? [:]
    return row[kCGWindowOwnerPID as String] as? Int == Int(pid) &&
        row[kCGWindowLayer as String] as? Int == 0 &&
        (bounds["Width"] as? Double ?? 0) > 100 && (bounds["Height"] as? Double ?? 0) > 100 &&
        (!onscreen || (row[kCGWindowAlpha as String] as? Double ?? 1) > 0)
}
if CommandLine.arguments.dropFirst().first == "--self-test" {
    var row: [String: Any] = [kCGWindowOwnerPID as String: 42, kCGWindowLayer as String: 0,
                             kCGWindowBounds as String: ["Width": 1200.0, "Height": 1040.0], kCGWindowAlpha as String: 1.0]
    precondition(isBrowserWindow(row, pid: 42, onscreen: true))
    precondition(!isBrowserWindow(row, pid: 43, onscreen: true))
    row[kCGWindowAlpha as String] = 0.0 // Hidden Chrome: ordered in, but fully transparent.
    precondition(!isBrowserWindow(row, pid: 42, onscreen: true))
    precondition(isBrowserWindow(row, pid: 42, onscreen: false))
    row[kCGWindowBounds as String] = ["Width": 1728.0, "Height": 33.0] // Chrome's menu-bar window.
    precondition(!isBrowserWindow(row, pid: 42, onscreen: false))
    print("window probe: 5 checks passed"); exit(0)
}
let pid = pid_t(CommandLine.arguments[1])!
let mode = CommandLine.arguments.dropFirst(2).first ?? ""
func windows(onscreen: Bool) -> Bool {
    let options: CGWindowListOption = onscreen ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
    let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
    // Hidden Chrome may keep a zero-alpha window ordered in. Its menu-bar windows are not browser windows either.
    return list.contains { isBrowserWindow($0, pid: pid, onscreen: onscreen) }
}
if mode == "hide" || mode == "state" {
    if mode == "hide" {
        NSRunningApplication(processIdentifier: pid)?.hide()
        Thread.sleep(forTimeInterval: 1)
    }
    print(windows(onscreen: true) ? "visible" : "hidden")
    exit(0)
}
let deadline = Date().addingTimeInterval(20)
while Date() < deadline {
    if windows(onscreen: false) {
        print("window")
        if mode != "keep" { NSRunningApplication(processIdentifier: pid)?.hide() }
        exit(0)
    }
    Thread.sleep(forTimeInterval: 0.01)
}
exit(3)
