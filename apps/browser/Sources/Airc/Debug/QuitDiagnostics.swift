// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import Foundation
import Darwin

/// Quit timeline for a scripted check, on only with AIRC_QUIT_DIAG=1 (quitflush). From the moment the check asks to
/// quit, it records when each child process (Chromium's renderers, GPU, network and other utility processes) exits,
/// and, at 2 s, 5 s and 9 s, samples this process and every child still alive and takes the main thread's backtrace. Written to
/// quit-diag-<pid>.txt next to the check's log. No AppKit and no main-queue work: the main thread is the one quitting.
enum QuitDiagnostics {
    static var enabled: Bool { ProcessInfo.processInfo.environment["AIRC_QUIT_DIAG"] == "1" }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var lines: [String] = []
    nonisolated(unsafe) private static var file: URL?
    nonisolated(unsafe) private static var t0: UInt64 = 0

    // Count only this process's observed writer calls. No pasteboard names, types or contents.
    nonisolated(unsafe) private static var generalWrites = 0, otherWrites = 0
    static func pasteboardWrite(general: Bool) {
        lock.lock(); defer { lock.unlock() }
        if general { generalWrites += 1 } else { otherWrites += 1 }
    }

    private static func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9 }

    private static func note(_ s: String) {
        lock.lock(); defer { lock.unlock() }
        guard let file else { return }
        lines.append(String(format: "t=%6.3f ", elapsed()) + s)
        try? lines.joined(separator: "\n").appending("\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// A step of the quit path (engine returned, willTerminate, exit), once the recorder runs; from any thread.
    static func mark(_ step: String) { note("quit path: " + step) }

    /// Starts the recorder. `mainBacktrace(path)` writes the main thread's backtrace to `path`.
    static func begin(directory: URL, mainBacktrace: @escaping @Sendable (String) -> Void) {
        let pid = getpid()
        lock.lock()
        file = directory.appendingPathComponent("quit-diag-\(pid).txt")
        t0 = DispatchTime.now().uptimeNanoseconds
        lines = [String(format: "quit requested at %.3f (wall clock), pid %d", Date().timeIntervalSince1970, pid),
                 "observed pasteboard writer calls before quit: general \(generalWrites), other \(otherWrites)"]
        lock.unlock()
        atexit { QuitDiagnostics.mark("exit() handlers") }
        Thread.detachNewThread {
            var kinds: [pid_t: String] = [:]
            var alive = Set<pid_t>()
            var sampled: Set<Int> = []
            while elapsed() < 40 {
                let now = Set(children(of: pid).filter(isRunning))
                let new = now.subtracting(kinds.keys)
                if !new.isEmpty {
                    for (p, k) in describe(Array(new)) { kinds[p] = k }
                    for p in new.sorted() { note("child \(p) running: \(kinds[p] ?? "?")") }
                }
                for p in alive.subtracting(now).sorted() { note("child \(p) exited: \(kinds[p] ?? "?")") }
                alive = now
                for mark in [2, 5, 9] where elapsed() >= Double(mark) && !sampled.contains(mark) {
                    sampled.insert(mark)
                    note("\(mark) s: \(alive.count) children alive: " + alive.sorted().map { "\($0) \(kinds[$0] ?? "?")" }.joined(separator: " | "))
                    let main = directory.appendingPathComponent("quit-main-\(mark)s-\(pid).txt").path
                    mainBacktrace(main)
                    note("\(mark) s: main thread backtrace in \((main as NSString).lastPathComponent)")
                    // quithang: `sample` can't read this process's threads (no task port for it), so every thread
                    // writes its own name, QoS, disk I/O policy and backtrace from a signal handler.
                    let all = directory.appendingPathComponent("quit-threads-\(mark)s-\(pid).txt").path
                    let answered = allThreadBacktraces(to: all)
                    note("\(mark) s: \(answered) threads' backtraces in \((all as NSString).lastPathComponent)")
                    // Not the recorder's own `sample` runs or macOS helpers it starts (code-sign-clone-cleanup).
                    for p in [pid] + alive.sorted() where kinds[p].map({ $0.hasPrefix("utility") || $0.hasPrefix("gpu") || $0.hasPrefix("renderer") }) ?? (p == pid) {
                        let out = directory.appendingPathComponent("quit-sample-\(mark)s-\(p).txt").path
                        // Detached so it finishes even if this process exits meanwhile (sample writes on its own).
                        let s = Process()
                        s.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                        s.arguments = ["\(p)", "1", "-mayDie", "-file", out]
                        s.standardOutput = FileHandle.nullDevice
                        s.standardError = FileHandle.nullDevice
                        s.standardInput = FileHandle.nullDevice
                        try? s.run()
                        note("\(mark) s: sampling \(p) into \((out as NSString).lastPathComponent)")
                    }
                }
                usleep(20_000)
            }
        }
    }

    /// Every thread but the caller, from outside: its name, run state and scheduling priority (4 = background QoS, 20
    /// utility, 31 default, 37+ user-initiated/interactive), and a frame-pointer backtrace read while it is suspended (no
    /// allocation while a thread is stopped). Works for threads blocked in the kernel (a throttled write), which a signal
    /// can't reach. Frames are "image+offset" for atos. Returns the number of threads written.
    static func allThreadBacktraces(to path: String) -> Int {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return 0 }
        defer {
            for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
        }
        let me = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, me) }
        let frames = UnsafeMutablePointer<UInt64>.allocate(capacity: 64)
        defer { frames.deallocate() }
        var text = ""
        var written = 0
        for i in 0..<Int(count) where list[i] != me {
            let thread = list[i]
            var name = "?"
            if let p = pthread_from_mach_thread_np(thread) {
                var buffer = [CChar](repeating: 0, count: 64)
                pthread_getname_np(p, &buffer, buffer.count)
                name = String(cString: buffer)
            }
            var info = thread_extended_info()
            var infoCount = mach_msg_type_number_t(MemoryLayout<thread_extended_info>.size / MemoryLayout<natural_t>.size)
            let infoOK = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { thread_info(thread, thread_flavor_t(THREAD_EXTENDED_INFO), $0, &infoCount) }
            } == KERN_SUCCESS
            // Stopped only between these two lines: registers, then the frame chain into a preallocated buffer.
            var n = 0
            if thread_suspend(thread) == KERN_SUCCESS {
                var state = arm_thread_state64_t()
                var stateCount = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
                let ok = withUnsafeMutablePointer(to: &state) {
                    $0.withMemoryRebound(to: natural_t.self, capacity: Int(stateCount)) { thread_get_state(thread, ARM_THREAD_STATE64, $0, &stateCount) }
                } == KERN_SUCCESS
                if ok {
                    let mask: UInt64 = 0x0000_7FFF_FFFF_FFFF
                    frames[0] = state.__pc & mask; frames[1] = state.__lr & mask; n = 2
                    var fp = state.__fp & mask
                    while n < 64, fp != 0, fp & 7 == 0 {
                        var pair: (UInt64, UInt64) = (0, 0)
                        var got: mach_vm_size_t = 0
                        guard mach_vm_read_overwrite(mach_task_self_, mach_vm_address_t(fp), 16,
                                                     mach_vm_address_t(UInt(bitPattern: withUnsafeMutablePointer(to: &pair) { UnsafeMutableRawPointer($0) })), &got) == KERN_SUCCESS,
                              got == 16 else { break }
                        let next = pair.0 & mask
                        if pair.1 != 0 { frames[n] = pair.1 & mask; n += 1 }
                        guard next > fp else { break }
                        fp = next
                    }
                }
                thread_resume(thread)
            }
            text += "\nthread \(i) [\(name)]" + (infoOK ? " run_state \(info.pth_run_state) curpri \(info.pth_curpri) pri \(info.pth_priority)" : "") + "\n"
            for k in 0..<n {
                let address = UInt(frames[k])
                var dl = Dl_info()
                if dladdr(UnsafeRawPointer(bitPattern: address), &dl) != 0, let base = dl.dli_fbase {
                    let image = dl.dli_fname.map { (String(cString: $0) as NSString).lastPathComponent } ?? "?"
                    let symbol = dl.dli_sname.map { " " + String(cString: $0) } ?? ""
                    text += String(format: "  %@ +0x%lx%@\n", image, address - UInt(bitPattern: base), symbol)
                } else {
                    text += String(format: "  0x%lx\n", address)
                }
            }
            written += 1
        }
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        return written
    }

    /// Child PIDs of `pid` (zombies included; isRunning drops them).
    private static func children(of pid: pid_t) -> [pid_t] {
        var buffer = [pid_t](repeating: 0, count: 256)
        let n = proc_listchildpids(pid, &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        return n > 0 ? Array(buffer.prefix(Int(n))).filter { $0 > 0 } : []
    }

    /// A process that still has a task (an exited child waiting to be reaped has none).
    private static func isRunning(_ pid: pid_t) -> Bool {
        var info = proc_taskinfo()
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size)) > 0
    }

    /// "renderer", "gpu-process", "utility network.mojom.NetworkService", … from each child's command line.
    private static func describe(_ pids: [pid_t]) -> [pid_t: String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "pid=,args=", "-p", pids.map(String.init).joined(separator: ",")]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        var result: [pid_t: String] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard fields.count == 2, let pid = pid_t(fields[0]) else { continue }
            let args = fields[1].split(separator: " ")
            func value(_ key: String) -> String? { args.first { $0.hasPrefix("--\(key)=") }.map { String($0.dropFirst(key.count + 3)) } }
            result[pid] = [value("type"), value("utility-sub-type")].compactMap { $0 }.joined(separator: " ").nonEmpty
                ?? String((args.first.map { ($0 as NSString).lastPathComponent } ?? "?").prefix(40))
        }
        return result
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
#endif
