// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation
import Darwin

/// quithang: once Chromium's teardown has begun, no thread of this process runs below user-initiated QoS.
///
/// Chromium's teardown waits on its thread pool (`TaskTracker::CompleteShutdown`) for every shutdown-blocking task,
/// and some of them sit on BEST_EFFORT workers at background QoS (priority 4). With every core busy at default
/// priority (a build), those workers stay runnable but don't get the CPU, and their disk writes are throttled, so the
/// quit waited seconds for threads that weren't running (artifacts/quithang: `run_state 1, curpri 4` at 5 s). Chromium
/// raises a background worker to normal priority at shutdown only when the worker itself runs next. A QoS override
/// from another thread applies at once, running or not, and lifts the disk throttling with it.
///
/// Starts from ChromiumEngine.engineWillShutDown (PostMainMessageLoopRun: the quit can't be cancelled any more) and
/// keeps covering threads made later during the teardown until the process exits. The overrides end with the process.
enum QuitPriority {
    nonisolated(unsafe) private static var started = false
    nonisolated(unsafe) private static var covered = Set<UInt64>()
    nonisolated(unsafe) private static var overrides: [pthread_override_t] = []
    private static let lock = NSLock()

    static var enabled: Bool {
        #if AIRC_TESTING
        // A/B (scripts/tests/quitload): the quit as before quithang.
        if ProcessInfo.processInfo.environment["AIRC_QUIT_LEGACY"] == "1" { return false }
        #endif
        return true
    }

    /// Raises every thread now, then again every 50 ms for threads made during the teardown.
    static func begin() {
        guard enabled else { return }
        lock.lock()
        let first = !started
        started = true
        lock.unlock()
        guard first else { return }
        raiseAll()
        let thread = Thread {
            while true {
                usleep(50_000)
                raiseAll()
            }
        }
        thread.qualityOfService = .userInitiated
        thread.name = "AircQuitPriority"
        thread.start()
    }

    /// Overrides each thread not covered yet to user-initiated QoS. Returns how many were newly covered.
    @discardableResult
    static func raiseAll() -> Int {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return 0 }
        defer {
            for i in 0..<Int(count) { mach_port_deallocate(mach_task_self_, list[i]) }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size))
        }
        lock.lock(); defer { lock.unlock() }
        var added = 0
        for i in 0..<Int(count) {
            var info = thread_identifier_info()
            var infoCount = mach_msg_type_number_t(MemoryLayout<thread_identifier_info>.size / MemoryLayout<natural_t>.size)
            let ok = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) {
                    thread_info(list[i], thread_flavor_t(THREAD_IDENTIFIER_INFO), $0, &infoCount)
                }
            } == KERN_SUCCESS
            guard ok, !covered.contains(info.thread_id), let pthread = pthread_from_mach_thread_np(list[i]) else { continue }
            covered.insert(info.thread_id)
            // Kept (never ended): the override lasts until the process exits.
            overrides.append(pthread_override_qos_class_start_np(pthread, QOS_CLASS_USER_INITIATED, 0))
            added += 1
        }
        return added
    }
}
