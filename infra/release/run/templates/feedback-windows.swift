// release030 Send Feedback smoke helper: read-only window facts, no screen capture, no AppleEvents.
//   feedback-windows PID   → JSON {frontmostPID, windows:[{number,layer,x,y,width,height,onscreen}]} for PID
import AppKit

guard CommandLine.arguments.count == 2, let pid = Int(CommandLine.arguments[1]) else { exit(2) }
let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
var rows: [[String: Any]] = []
for w in all where (w[kCGWindowOwnerPID as String] as? Int) == pid {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    rows.append(["number": w[kCGWindowNumber as String] as? Int ?? 0, "layer": w[kCGWindowLayer as String] as? Int ?? -1,
                 "x": b["X"] ?? 0, "y": b["Y"] ?? 0, "width": b["Width"] ?? 0, "height": b["Height"] ?? 0,
                 "onscreen": w[kCGWindowIsOnscreen as String] as? Bool ?? false])
}
let front = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
let data = try! JSONSerialization.data(withJSONObject: ["frontmostPID": Int(front), "windows": rows])
print(String(data: data, encoding: .utf8)!)
