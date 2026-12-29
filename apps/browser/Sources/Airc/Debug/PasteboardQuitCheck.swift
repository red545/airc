// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit

extension SnapshotRunner {
    func pasteboardQuitScenario() {
        run { [self] in
            let fixture = PasteboardQuitCheck()
            let item = NSPasteboardItem()
            let board = fixture.board
            board.clearContents()
            let promised = item.setDataProvider(fixture, forTypes: [PasteboardQuitCheck.type])
            let written = item.setString("fixture", forType: .string) && board.writeObjects([item])
            check(promised && written && board.string(forType: .string) == "fixture",
                  "pbquit: the private pasteboard has the immediate representation")
            check(board.types?.contains(PasteboardQuitCheck.type) == true && !fixture.delivered,
                  "pbquit: a second representation is still promised at quit")
            fixture.arm(log: dir.appendingPathComponent("log.txt"))
        }
    }
}

/// Keep the item outstanding through the ordinary finish/terminate path. Only a normal exit
/// can supply the last PASS. A signal, abort or watchdog _exit cannot satisfy the catalog floor.
private final class PasteboardQuitCheck: NSObject, NSPasteboardItemDataProvider {
    static let type = NSPasteboard.PasteboardType("org.airc.test.quit-promise")
    let board = NSPasteboard.withUniqueName()
    private(set) var delivered = false

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        // Model a slow provider waiting for a reply in the resolver's mode. The reply
        // would miss the quit budget. When interrupted, serve the local fallback.
        guard let mode = CFRunLoopCopyCurrentMode(CFRunLoopGetCurrent()) else { return }
        let reply = Timer(timeInterval: 3, repeats: false) { _ in }
        RunLoop.current.add(reply, forMode: RunLoop.Mode(mode.rawValue as String))
        defer { reply.invalidate() }
        let result = CFRunLoopRunInMode(mode, 3, false)
        delivered = result == .stopped && type == Self.type && item.setData(Data("fixture".utf8), forType: type)
    }

    func arm(log: URL) {
        let start = DispatchTime.now()
        atexit_b { [self] in
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
            defer { board.releaseGlobally() }
            guard let file = try? FileHandle(forWritingTo: log) else { return }
            defer { try? file.close() }
            file.seekToEndOfFile()
            let verdict = delivered && elapsed < 2 ? "PASS" : "FAIL"
            let seconds = String(format: "%.3f", elapsed)
            file.write(Data("\(verdict) pbquit: normal exit within 2 s (\(seconds) s, promise delivered \(delivered))\n".utf8))
        }
    }
}
#endif
