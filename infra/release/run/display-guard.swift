// Copyright 2027 The Airc Authors; SPDX-License-Identifier: Apache-2.0
// Window metadata only. No window titles, screen capture or application events.
// Run from the release work folder, including for the independent --once read.
import AppKit
import CoreGraphics

typealias Row = [String: Any]
let root = FileManager.default.currentDirectoryPath
let work = URL(fileURLWithPath: root).deletingLastPathComponent()
let testApps = ["Airc", "Airc-Chromium"].map { root + "/build/\($0).app/Contents/MacOS/Airc" }
let releasePaths = [root + "/", root + "-", work.path + "/launchprep/",
                    work.deletingLastPathComponent().path + "/updates-cache/public/"]
let desktop: Set<String> = ["Finder", "Dock", "Window Server", "WindowServer", "Control Center",
                            "Notification Center", "SystemUIServer", "Spotlight"]

func pid(_ w: Row) -> pid_t { w[kCGWindowOwnerPID as String] as? pid_t ?? -1 }
func owner(_ w: Row) -> String { w[kCGWindowOwnerName as String] as? String ?? "" }
func level(_ w: Row) -> Int { w[kCGWindowLayer as String] as? Int ?? -1 }
func frame(_ w: Row) -> CGRect? {
    guard w[kCGWindowAlpha as String] as? Double != 0,
          let b = w[kCGWindowBounds as String] as? Row,
          let box = CGRect(dictionaryRepresentation: b as CFDictionary),
          box.width > 1, box.height > 1 else { return nil }
    return box
}

func sample() -> Row {
    var status: Row = ["reason": "unreadable", "time": Date().timeIntervalSince1970]
    var st = stat()
    guard stat("/dev/console", &st) == 0, st.st_uid == getuid(),
          let state = CGSessionCopyCurrentDictionary() as? Row,
          state["kCGSessionLoginDoneKey"] as? Bool == true,
          let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [Row],
          !windows.isEmpty else { return status }
    if let lock = state["CGSSessionScreenIsLocked"], lock as? Bool != false {
        status["reason"] = "locked"
        return status
    }
    let unc = windows.filter { owner($0) == "UserNotificationCenter" }.count
    var covering = 0, targets = 0
    var testPIDs = Set<pid_t>()
    var onlyTestApps = true
    for (i, w) in windows.enumerated() where level(w) == 0 && owner(w).hasPrefix("Airc") {
        guard let rect = frame(w),
              let path = NSRunningApplication(processIdentifier: pid(w))?.executableURL?.path,
              releasePaths.contains(where: { path.hasPrefix($0) }) else { continue }
        targets += 1
        if testApps.contains(path) { testPIDs.insert(pid(w)) } else { onlyTestApps = false }
        for above in windows.prefix(i) where level(above) >= 0 && pid(above) != pid(w) {
            guard let box = frame(above), box.intersects(rect), !desktop.contains(owner(above)),
                  owner(above) != "UserNotificationCenter", !(level(above) >= 24 && box.height <= 45) else { continue }
            let app = NSRunningApplication(processIdentifier: pid(above))
            if let p = app?.executableURL?.path, p.hasPrefix(root + "/") || p.hasPrefix(root + "-") || p.hasPrefix("/System/") { continue }
            if app?.bundleIdentifier?.hasPrefix("com.apple.") == true { continue }
            covering += 1
        }
    }
    status["targets"] = targets
    status["pids"] = testPIDs.sorted()
    status["onlyTestApps"] = onlyTestApps
    status["unc"] = unc
    status["covering"] = covering
    status["reason"] = unc > 0 ? "UNC" : covering > 0 ? "covered" : "OK"
    status["thermal"] = ProcessInfo.processInfo.thermalState.rawValue
    status["lowPower"] = ProcessInfo.processInfo.isLowPowerModeEnabled
    return status
}

let once = CommandLine.arguments.contains("--once")
repeat {
    let code: Int32 = autoreleasepool {
        let row = sample()
        let data = try! JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
        return row["reason"] as? String == "OK" ? 0 : 75
    }
    if once { exit(code) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.20))
} while true
