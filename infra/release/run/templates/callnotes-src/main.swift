// Fake "granola:" handler for Airc's callnotes check: appends every URL it receives to
// $TMPDIR/airc-fake-granola/received.log and quits a moment later. Never a real Granola; no account, no audio.
import AppKit

final class Delegate: NSObject, NSApplicationDelegate {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("airc-fake-granola/received.log")
    func application(_ application: NSApplication, open urls: [URL]) {
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        for url in urls {
            let line = Data((url.absoluteString + "\n").utf8)
            if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(line); try? h.close() }
            else { try? line.write(to: log) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.terminate(nil) }
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { NSApp.terminate(nil) }   // never lingers
    }
}
let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.prohibited)
app.run()
