//
//  DiagnosticsTests.swift
//  SanoCoreTests
//
//  Unit tests for the central runtime-health registry: failure counting,
//  last-message capture, degraded-capability flags, and reset.
//

import XCTest
@testable import SanoCore

final class DiagnosticsTests: XCTestCase {

    func testReportCountsAndKeepsLastMessage() {
        let diag = Diagnostics()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        diag.report(.history, "first failure", now: t0)
        diag.report(.history, "second failure", now: t0.addingTimeInterval(60))

        let snap = diag.snapshot()
        XCTAssertEqual(snap.failures[.history]?.count, 2)
        XCTAssertEqual(snap.failures[.history]?.lastMessage, "second failure")
        XCTAssertEqual(snap.failures[.history]?.lastAt, t0.addingTimeInterval(60))
        XCTAssertNil(snap.failures[.alerts])
        XCTAssertFalse(snap.isHealthy)
    }

    func testReportAppendsErrorDescription() {
        struct Boom: Error {}
        let diag = Diagnostics()
        diag.report(.incidents, "flush failed", error: Boom())
        let message = diag.snapshot().failures[.incidents]?.lastMessage ?? ""
        XCTAssertTrue(message.hasPrefix("flush failed: "))
        XCTAssertTrue(message.contains("Boom"))
    }

    func testCapabilityFlagsAreIdempotentAndClearable() {
        let diag = Diagnostics()
        diag.flag(.appGroupUnavailable)
        diag.flag(.appGroupUnavailable)
        XCTAssertEqual(diag.snapshot().degraded, [.appGroupUnavailable])
        XCTAssertFalse(diag.snapshot().isHealthy)

        diag.unflag(.appGroupUnavailable)
        XCTAssertTrue(diag.snapshot().degraded.isEmpty)
        XCTAssertTrue(diag.snapshot().isHealthy)
    }

    func testResetClearsEverything() {
        let diag = Diagnostics()
        diag.report(.cooling, "encode failed")
        diag.flag(.fanControlUnavailable)
        diag.reset()
        let snap = diag.snapshot()
        XCTAssertTrue(snap.failures.isEmpty)
        XCTAssertTrue(snap.degraded.isEmpty)
        XCTAssertTrue(snap.isHealthy)
    }
}
