// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import Foundation

/// An immediate retry within an automatic delta download and separate quiet checks after failed cycles.
public enum UpdateDownloadRetry {
    public static let idleTimeout: TimeInterval = 20
    private static let delays: [TimeInterval] = [5, 30, 120]

    /// Called only for archives. Keep Sparkle's choice of service except for small scheduled deltas.
    public static func configure(_ request: NSMutableURLRequest, isDelta: Bool, contentLength: UInt64, automatic: Bool) {
        request.timeoutInterval = idleTimeout
        guard automatic, request.networkServiceType == .background, isDelta,
              request.url?.pathExtension.lowercased() == "delta", (1...8 * 1024 * 1024).contains(contentLength) else { return }
        request.networkServiceType = .default
    }

    /// The driver owns the one-retry limit. Never consume a quiet check or retry a user-approved download.
    public static func shouldRetryDelta(_ error: Error, isDelta: Bool, background: Bool, automatic: Bool) -> Bool {
        isDelta && background && automatic && isRetriable(error)
    }

    /// Sparkle's SUSparkleErrorDomain and SUDownloadError (SUErrors.h), spelled out so AircKit needs no Sparkle.
    static let sparkleDomain = "SUSparkleErrorDomain"
    static let sparkleDownloadError = 2001

    /// A Sparkle download error (2001) caused, somewhere down its underlying errors, by a timeout or a lost connection.
    /// Sparkle wraps the transport error once or twice (SPUDownloadDriver and SPUDownloader both add a 2001 layer).
    public static func isRetriable(_ error: Error) -> Bool {
        let top = error as NSError
        guard top.domain == sparkleDomain, top.code == sparkleDownloadError else { return false }
        var current: NSError? = top
        for _ in 0..<6 {
            guard let e = current else { break }
            if e.domain == NSURLErrorDomain, [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost].contains(e.code) { return true }
            if e.domain == NSPOSIXErrorDomain, [Int(ETIMEDOUT), Int(ECONNRESET)].contains(e.code) { return true }
            // Another 2001 layer: look at its cause. Anything else (a file, signature or HTTP error) never retries.
            guard e.domain == sparkleDomain, e.code == sparkleDownloadError else { return false }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// The lowest error in the chain, for the log line.
    public static func rootCause(_ error: Error) -> NSError {
        var e = error as NSError
        for _ in 0..<6 { guard let next = e.userInfo[NSUnderlyingErrorKey] as? NSError else { break }; e = next }
        return e
    }

    public struct Gate: Equatable, Sendable {
        public enum State: Equatable, Sendable { case idle, scheduled, running }
        public private(set) var state: State = .idle
        public private(set) var attempt = 0
        public init() {}

        /// Return the delay for the next check. A manual check, success or unrelated error ends the chain.
        public mutating func cycleEnded(error: Error?, background: Bool, automatic: Bool) -> TimeInterval? {
            guard background, automatic, let error, UpdateDownloadRetry.isRetriable(error) else {
                self = Gate()
                return nil
            }
            guard state != .scheduled else { return nil }
            guard attempt < delays.count else {
                self = Gate()
                return nil
            }
            let delay = delays[attempt]
            attempt += 1
            state = .scheduled
            return delay
        }

        /// Recheck both preferences and updater availability after the wait.
        public mutating func retryFiring(automatic: Bool, available: Bool) -> Bool {
            guard state == .scheduled else { return false }
            guard automatic, available else {
                self = Gate()
                return false
            }
            state = .running
            return true
        }
    }
}
