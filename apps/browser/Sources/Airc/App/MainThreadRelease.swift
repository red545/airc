// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation
import os

/// littlecrash: windows, views and engine objects may only be freed on the main thread; Chromium's window objects
/// trap when they are (EXC_BREAKPOINT in the ChromiumWindow's AircWindow), and AppKit views aren't safe either. An
/// owner of such objects (a Little Airc window, a Chromium window) can still have its last reference dropped on
/// another queue: a closure that captured it, kept by a network listener, a URL session or a dispatch source, is
/// freed where that queue lets it go (artifacts/littlecrash/REPORT.md).
///
/// The owner calls `track` in its init and `keep` in its deinit with its main-only objects. Off the main thread, `keep`
/// gives them to the owner's token, an associated object: the runtime frees associated objects only after the owner's
/// stored properties (objc_destructInstance: .cxx_destruct, then the associations), so the token sends them to the main
/// queue once the owner has dropped its own references, and main's release is the last one. Nothing on the releasing
/// thread may still hold them once the block can run: sending them from deinit raced (main let go first, then the
/// owner's stored properties went on the releasing thread), and so did a copy sent from the token's deinit (its own
/// array was released after the block ran). So the token moves them into a box owned only by a raw pointer.
enum MainThreadRelease {
    /// How many times an owner was released off the main thread and handed its objects to main (the checks read it).
    static var handedOff: Int { counter.withLock { $0 } }
    private static let counter = OSAllocatedUnfairLock(initialState: 0)
    private static let tokenKey = UnsafeRawPointer(UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1))

    /// Test builds, for the A/B: AIRC_LITTLECRASH_LEGACY=1 is the old behaviour everywhere (objects freed wherever
    /// their owner was, and the checks' page server freeing its callbacks on its queue); `guard` turns off only this
    /// hand-off, `server` only the page server's (Debug/LocalPageServer.swift).
    static let legacy: Bool = legacyMode == "1" || legacyMode == "guard"
    static let legacyServer: Bool = legacyMode == "1" || legacyMode == "server"
    private static var legacyMode: String {
        #if AIRC_TESTING
        return ProcessInfo.processInfo.environment["AIRC_LITTLECRASH_LEGACY"] ?? ""
        #else
        return ""
        #endif
    }

    /// Call from the owner's init (after super.init).
    static func track(_ owner: NSObject) {
        objc_setAssociatedObject(owner, tokenKey, Token(), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Call from the owner's `deinit` with its main-only objects. On the main thread it does nothing (they are freed
    /// right after, as before).
    static func keep(_ objects: [AnyObject?], of owner: NSObject, _ name: StaticString) {
        guard !Thread.isMainThread, !legacy else { return }
        let held = objects.compactMap { $0 }
        counter.withLock { $0 += 1 }
        NSLog("Airc: %@ released off the main thread; its %ld window objects are freed on main", "\(name)", held.count)
        // An owner that didn't call `track` keeps the old behaviour: its stored properties go on this thread anyway.
        (objc_getAssociatedObject(owner, tokenKey) as? Token)?.held = held
    }

    /// Freed after its owner's stored properties; then its objects go to main.
    private final class Token {
        var held: [AnyObject] = []
        deinit {
            guard !held.isEmpty else { return }
            let box = Box.retained(held)   // the box's only owner is this pointer
            held = []
            DispatchQueue.main.async { Unmanaged<Box>.fromOpaque(box).release() }
        }
    }

    private final class Box {
        let objects: [AnyObject]
        private init(_ objects: [AnyObject]) { self.objects = objects }
        static func retained(_ objects: [AnyObject]) -> UnsafeMutableRawPointer {
            Unmanaged.passRetained(Box(objects)).toOpaque()
        }
    }
}
