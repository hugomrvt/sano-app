//
//  FanClampTests.swift
//  SanoCoreTests
//
//  Unit tests for the cooling-side clamp-to-[safe, max] math: FanInfo.clamp,
//  effectiveFloor, and rpm(forPercent:). These are the safety-critical helpers
//  every fan write funnels through — a bogus request must never command a fan
//  below its firmware safe floor or above its maximum.
//

import XCTest
@testable import SanoCore

final class FanClampTests: XCTestCase {

    /// A representative fan: reported envelope 1200…6000, firmware safe floor 1500.
    private func fan(min: Double = 1200, max: Double = 6000, safe: Double = 1500) -> FanInfo {
        FanInfo(id: 0, currentRPM: 2000, minRPM: min, maxRPM: max, safeRPM: safe)
    }

    // MARK: effectiveFloor

    func testEffectiveFloorIsMaxOfMinAndSafe() {
        // safe (1500) > min (1200) → floor is the safe floor.
        XCTAssertEqual(fan().effectiveFloor, 1500, accuracy: 1e-9)
    }

    func testEffectiveFloorUsesReportedMinWhenHigher() {
        // min (1800) > safe (1500) → floor is the reported minimum.
        XCTAssertEqual(fan(min: 1800, safe: 1500).effectiveFloor, 1800, accuracy: 1e-9)
    }

    // MARK: clamp(_:)

    func testClampLeavesInBandValueUnchanged() {
        XCTAssertEqual(fan().clamp(3000), 3000, accuracy: 1e-9)
    }

    func testClampRaisesBelowFloorToSafe() {
        // 800 is below the 1500 safe floor → clamped up to 1500, never written low.
        XCTAssertEqual(fan().clamp(800), 1500, accuracy: 1e-9)
    }

    func testClampLowersAboveMaxToMax() {
        XCTAssertEqual(fan().clamp(9999), 6000, accuracy: 1e-9)
    }

    func testClampAtExactBoundsIsIdentity() {
        XCTAssertEqual(fan().clamp(1500), 1500, accuracy: 1e-9)
        XCTAssertEqual(fan().clamp(6000), 6000, accuracy: 1e-9)
    }

    // MARK: clamp(_:) — degenerate / hostile inputs degrade to the floor

    func testClampNaNDegradesToFloor() {
        XCTAssertEqual(fan().clamp(.nan), 1500, accuracy: 1e-9)
    }

    func testClampInfinityDegradesToFloor() {
        XCTAssertEqual(fan().clamp(.infinity), 1500, accuracy: 1e-9)
        XCTAssertEqual(fan().clamp(-.infinity), 1500, accuracy: 1e-9)
    }

    func testClampInvertedBandDegradesToFloor() {
        // max (1000) < floor (1500): a bogus envelope must collapse to the floor,
        // never command something between an inverted [hi, lo].
        let bogus = fan(min: 1200, max: 1000, safe: 1500)
        XCTAssertEqual(bogus.clamp(1200), bogus.effectiveFloor, accuracy: 1e-9)
    }

    // MARK: rpm(forPercent:)

    func testZeroPercentMapsToFloorNotZero() {
        // 0 % must map to the SAFE floor, never below it — the core safety guarantee.
        XCTAssertEqual(fan().rpm(forPercent: 0), 1500, accuracy: 1e-9)
    }

    func testHundredPercentMapsToMax() {
        XCTAssertEqual(fan().rpm(forPercent: 100), 6000, accuracy: 1e-9)
    }

    func testFiftyPercentIsMidpointOfSafeBand() {
        // Linear across [1500, 6000] → 50 % = 3750.
        XCTAssertEqual(fan().rpm(forPercent: 50), 3750, accuracy: 1e-9)
    }

    func testPercentBelowZeroClampsToFloor() {
        XCTAssertEqual(fan().rpm(forPercent: -25), 1500, accuracy: 1e-9)
    }

    func testPercentAboveHundredClampsToMax() {
        XCTAssertEqual(fan().rpm(forPercent: 150), 6000, accuracy: 1e-9)
    }

    func testPercentWithCollapsedBandReturnsFloor() {
        // floor == max → no band to interpolate; every percent yields the floor.
        let flat = FanInfo(id: 1, currentRPM: 2000, minRPM: 2000, maxRPM: 2000, safeRPM: 2000)
        XCTAssertEqual(flat.rpm(forPercent: 50), 2000, accuracy: 1e-9)
        XCTAssertEqual(flat.rpm(forPercent: 0), 2000, accuracy: 1e-9)
        XCTAssertEqual(flat.rpm(forPercent: 100), 2000, accuracy: 1e-9)
    }
}
