// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
import XCTest
@testable import AircKit

final class UpdateDownloadRetryTests: XCTestCase {
    private func sparkle(_ code: Int, _ underlying: NSError? = nil) -> NSError {
        NSError(domain: "SUSparkleErrorDomain", code: code,
                userInfo: underlying.map { [NSUnderlyingErrorKey: $0] } ?? [:])
    }
    private func url(_ code: Int) -> NSError { NSError(domain: NSURLErrorDomain, code: code) }

    /// What Sparkle 2.10.1 reports for a stalled download: SPUDownloadDriver's 2001 around SPUDownloader's NSURLError
    /// (persistent downloads), or around another 2001 (temporary downloads).
    func testTimeoutsAndLostConnectionsRetry() {
        XCTAssertTrue(UpdateDownloadRetry.isRetriable(sparkle(2001, url(NSURLErrorTimedOut))))
        XCTAssertTrue(UpdateDownloadRetry.isRetriable(sparkle(2001, url(NSURLErrorNetworkConnectionLost))))
        XCTAssertTrue(UpdateDownloadRetry.isRetriable(sparkle(2001, sparkle(2001, url(NSURLErrorTimedOut)))))
        XCTAssertTrue(UpdateDownloadRetry.isRetriable(sparkle(2001, NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT)))))
    }

    func testOtherErrorsNeverRetry() {
        // Signature (3001), extraction (3000), installation (4005), appcast (1002), no update (1001).
        for code in [3001, 3000, 4005, 1002, 1001] {
            XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(code, url(NSURLErrorTimedOut))), "\(code)")
        }
        // A download error without a cause, or caused by the disk, HTTP status or being offline.
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(2001)))
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(2001, NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError))))
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(2001, url(NSURLErrorCannotWriteToFile))))
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(2001, url(NSURLErrorNotConnectedToInternet))))
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(2001, url(NSURLErrorBadServerResponse))))
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(2001, url(NSURLErrorCancelled))))
        // A timeout that isn't Sparkle's download error.
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(url(NSURLErrorTimedOut)))
        // A timeout under a non-download layer (e.g. a file error wrapping one) doesn't count.
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: [NSUnderlyingErrorKey: url(NSURLErrorTimedOut)])
        XCTAssertFalse(UpdateDownloadRetry.isRetriable(sparkle(2001, wrapped)))
    }

    func testDeltaRetryOnlyForAutomaticBackgroundTransportFailures() {
        func retry(_ error: Error, delta: Bool = true, background: Bool = true, automatic: Bool = true) -> Bool {
            UpdateDownloadRetry.shouldRetryDelta(error, isDelta: delta, background: background, automatic: automatic)
        }
        let timeout = sparkle(2001, url(NSURLErrorTimedOut))
        XCTAssertTrue(retry(timeout))
        XCTAssertTrue(retry(sparkle(2001, url(NSURLErrorNetworkConnectionLost))))
        XCTAssertTrue(retry(sparkle(2001, NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET)))))
        XCTAssertFalse(retry(timeout, delta: false))
        XCTAssertFalse(retry(timeout, background: false))
        XCTAssertFalse(retry(timeout, automatic: false))
        for failure in [sparkle(3001, timeout), sparkle(3000, timeout), sparkle(2001, url(NSURLErrorCancelled)),
                        sparkle(2001, url(NSURLErrorBadServerResponse)), sparkle(2001, url(NSURLErrorCannotWriteToFile))] {
            XCTAssertFalse(retry(failure))
        }
    }

    func testNewChainHasAnIndependentBudgetAfterManualCheckDuringBackoff() {
        var gate = UpdateDownloadRetry.Gate()
        let timeout = sparkle(2001, url(NSURLErrorTimedOut))
        XCTAssertEqual(gate.cycleEnded(error: timeout, background: true, automatic: true), 5)
        XCTAssertTrue(gate.retryFiring(automatic: true, available: true))
        XCTAssertEqual(gate.cycleEnded(error: timeout, background: true, automatic: true), 30)
        XCTAssertNil(gate.cycleEnded(error: nil, background: false, automatic: true))
        XCTAssertFalse(gate.retryFiring(automatic: true, available: true))
        XCTAssertEqual(gate.cycleEnded(error: timeout, background: true, automatic: true), 5)
    }

    func testRootCause() {
        XCTAssertEqual(UpdateDownloadRetry.rootCause(sparkle(2001, sparkle(2001, url(-1001)))).code, -1001)
        XCTAssertEqual(UpdateDownloadRetry.rootCause(sparkle(2001)).code, 2001)
    }

    func testOnlySmallAutomaticBackgroundDeltasChangeService() {
        let limit: UInt64 = 8 * 1024 * 1024
        func configured(_ bytes: UInt64, service: NSURLRequest.NetworkServiceType = .background,
                        delta: Bool = true, automatic: Bool = true, file: String = "app.delta") -> NSURLRequest.NetworkServiceType {
            let request = NSMutableURLRequest(url: URL(string: "https://example.com/\(file)")!)
            request.networkServiceType = service
            UpdateDownloadRetry.configure(request, isDelta: delta, contentLength: bytes, automatic: automatic)
            XCTAssertEqual(request.timeoutInterval, 20)
            return request.networkServiceType
        }
        XCTAssertEqual(configured(1), .default)
        XCTAssertEqual(configured(limit), .default)
        XCTAssertEqual(configured(0), .background)
        XCTAssertEqual(configured(limit + 1), .background)
        XCTAssertEqual(configured(.max), .background)
        XCTAssertEqual(configured(1, delta: false), .background)
        XCTAssertEqual(configured(1, automatic: false), .background)
        XCTAssertEqual(configured(1, service: .default), .default)
        XCTAssertEqual(configured(1, service: .responsiveData), .responsiveData)
        for file in ["app.zip", "app.dmg", "appcast.xml"] {
            XCTAssertEqual(configured(1, file: file), .background)
        }
    }

    func testThreeRetriesWithBackoffAndFreshBudgetOnNextCheck() {
        var gate = UpdateDownloadRetry.Gate()
        let stall = sparkle(2001, url(NSURLErrorTimedOut))
        let lost = sparkle(2001, NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET)))
        for (index, delay) in [5.0, 30, 120].enumerated() {
            XCTAssertEqual(gate.cycleEnded(error: index == 1 ? lost : stall, background: true, automatic: true), delay)
            XCTAssertEqual(gate.attempt, index + 1)
            XCTAssertEqual(gate.state, .scheduled)
            XCTAssertNil(gate.cycleEnded(error: stall, background: true, automatic: true))
            XCTAssertTrue(gate.retryFiring(automatic: true, available: true))
            XCTAssertEqual(gate.state, .running)
            XCTAssertFalse(gate.retryFiring(automatic: true, available: true))
        }
        XCTAssertNil(gate.cycleEnded(error: stall, background: true, automatic: true))
        XCTAssertEqual(gate, .init())
        XCTAssertFalse(gate.retryFiring(automatic: true, available: true))
        XCTAssertEqual(gate.cycleEnded(error: stall, background: true, automatic: true), 5)
    }

    func testManualChecksAndDisabledAutomaticUpdatesNeverRetry() {
        let stall = sparkle(2001, url(NSURLErrorTimedOut))
        for (background, automatic) in [(false, true), (true, false), (false, false)] {
            var gate = UpdateDownloadRetry.Gate()
            XCTAssertNil(gate.cycleEnded(error: stall, background: background, automatic: automatic))
            XCTAssertEqual(gate.cycleEnded(error: stall, background: true, automatic: true), 5)
            XCTAssertNil(gate.cycleEnded(error: stall, background: background, automatic: automatic))
            XCTAssertFalse(gate.retryFiring(automatic: true, available: true))
            XCTAssertEqual(gate, .init())
        }
    }

    func testDisabledOrBusyDuringBackoffCancelsTheChain() {
        let stall = sparkle(2001, url(NSURLErrorTimedOut))
        for (automatic, available) in [(false, true), (true, false)] {
            var gate = UpdateDownloadRetry.Gate()
            XCTAssertEqual(gate.cycleEnded(error: stall, background: true, automatic: true), 5)
            XCTAssertTrue(gate.retryFiring(automatic: true, available: true))
            XCTAssertEqual(gate.cycleEnded(error: stall, background: true, automatic: true), 30)
            XCTAssertFalse(gate.retryFiring(automatic: automatic, available: available))
            XCTAssertEqual(gate, .init())
        }
    }

    func testSuccessOrNonTransportFailureEndsTheChain() {
        let lost = sparkle(2001, url(NSURLErrorNetworkConnectionLost))
        for error in [nil, sparkle(1001), sparkle(3001), sparkle(2001, url(NSURLErrorCancelled))] {
            var gate = UpdateDownloadRetry.Gate()
            XCTAssertEqual(gate.cycleEnded(error: lost, background: true, automatic: true), 5)
            XCTAssertTrue(gate.retryFiring(automatic: true, available: true))
            XCTAssertNil(gate.cycleEnded(error: error, background: true, automatic: true))
            XCTAssertEqual(gate, .init())
        }
    }
}
