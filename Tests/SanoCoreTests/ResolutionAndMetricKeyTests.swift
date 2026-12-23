//
//  ResolutionAndMetricKeyTests.swift
//  SanoCoreTests
//
//  Unit tests for the resolution-tier selection that drives downsampling
//  (Resolution.best + the default RetentionPolicy bucket/retention windows) and
//  for the MetricKey unit / module classification — the byte / temperature /
//  percent unit semantics every formatter and the SQLite schema rely on.
//

import XCTest
@testable import SanoCore

final class ResolutionAndMetricKeyTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: Resolution.best — span → tier

    func testShortRangeSelectsFine() {
        // < 48h → fine (1/min).
        let range = now.addingTimeInterval(-3600)...now            // 1 hour
        XCTAssertEqual(Resolution.best(for: range), .fine)
    }

    func testJustUnder48HoursIsFine() {
        let range = now.addingTimeInterval(-(47 * 3600))...now
        XCTAssertEqual(Resolution.best(for: range), .fine)
    }

    func testMidRangeSelectsMedium() {
        // 48h … 30d → medium (5 min).
        let range = now.addingTimeInterval(-(7 * 86_400))...now    // 7 days
        XCTAssertEqual(Resolution.best(for: range), .medium)
    }

    func testBoundaryAt48HoursIsMedium() {
        // The fine tier is strictly `< 48h`; exactly 48h falls to medium.
        let range = now.addingTimeInterval(-(48 * 3600))...now
        XCTAssertEqual(Resolution.best(for: range), .medium)
    }

    func testLongRangeSelectsCoarse() {
        // 30d … 90d → coarse (1h).
        let range = now.addingTimeInterval(-(60 * 86_400))...now   // 60 days
        XCTAssertEqual(Resolution.best(for: range), .coarse)
    }

    func testVeryLongRangeSelectsArchive() {
        // ≥ 90d → archive (1d).
        let range = now.addingTimeInterval(-(180 * 86_400))...now  // 180 days
        XCTAssertEqual(Resolution.best(for: range), .archive)
    }

    func testBoundaryAt90DaysIsArchive() {
        // The coarse tier is strictly `< 90d`; exactly 90d falls to archive.
        let range = now.addingTimeInterval(-(90 * 86_400))...now
        XCTAssertEqual(Resolution.best(for: range), .archive)
    }

    // MARK: RetentionPolicy default tiers

    func testDefaultRetentionTierBuckets() {
        let tiers = RetentionPolicy.default.tiers
        let byRes = Dictionary(uniqueKeysWithValues: tiers.map { ($0.resolution, $0) })

        XCTAssertEqual(byRes[.fine]?.bucketSeconds, 60)
        XCTAssertEqual(byRes[.fine]?.retentionSeconds, 48 * 3600)

        XCTAssertEqual(byRes[.medium]?.bucketSeconds, 300)
        XCTAssertEqual(byRes[.medium]?.retentionSeconds, 30 * 86_400)

        XCTAssertEqual(byRes[.coarse]?.bucketSeconds, 3600)
        XCTAssertEqual(byRes[.coarse]?.retentionSeconds, 90 * 86_400)

        XCTAssertEqual(byRes[.archive]?.bucketSeconds, 86_400)
        XCTAssertEqual(byRes[.archive]?.retentionSeconds, 365 * 86_400)
    }

    func testResolutionRawValuesAreStableForRollupCascade() {
        // The rollup cascade depends on res 0 → 1 → 2 → 3 ordering.
        XCTAssertEqual(Resolution.fine.rawValue, 0)
        XCTAssertEqual(Resolution.medium.rawValue, 1)
        XCTAssertEqual(Resolution.coarse.rawValue, 2)
        XCTAssertEqual(Resolution.archive.rawValue, 3)
    }

    // MARK: MetricKey unit classification (byte / temperature / etc.)

    func testByteUnits() {
        XCTAssertEqual(MetricKey.memUsed.unit, .bytes)
        XCTAssertEqual(MetricKey.diskAvailableBytes.unit, .bytes)
        XCTAssertEqual(MetricKey.netDownTotalBytes.unit, .bytes)
        XCTAssertEqual(MetricKey.selfResidentBytes.unit, .bytes)
    }

    func testBytesPerSecondUnits() {
        XCTAssertEqual(MetricKey.netDownBytesPerSec.unit, .bytesPerSecond)
        XCTAssertEqual(MetricKey.diskReadBytesPerSec.unit, .bytesPerSecond)
    }

    func testTemperatureUnits() {
        XCTAssertEqual(MetricKey.sensorTemperature.unit, .celsius)
        XCTAssertEqual(MetricKey.gpuTemperature.unit, .celsius)
        XCTAssertEqual(MetricKey.batTemperature.unit, .celsius)
    }

    func testPercentAndRPMUnits() {
        XCTAssertEqual(MetricKey.cpuTotalLoad.unit, .percent)
        XCTAssertEqual(MetricKey.selfCPU.unit, .percent)
        XCTAssertEqual(MetricKey.sensorFanRPM.unit, .rpm)
    }

    func testWattAndFrequencyUnits() {
        XCTAssertEqual(MetricKey.cpuPackagePower.unit, .watts)
        XCTAssertEqual(MetricKey.sensorPower.unit, .watts)
        XCTAssertEqual(MetricKey.cpuFrequency.unit, .megahertz)
    }

    // MARK: MetricKey module routing (drives which pane / engine sees a metric)

    func testModuleRouting() {
        XCTAssertEqual(MetricKey.cpuTotalLoad.module, .cpu)
        XCTAssertEqual(MetricKey.memUsed.module, .memory)
        XCTAssertEqual(MetricKey.gpuUtilization.module, .gpu)
        XCTAssertEqual(MetricKey.diskAvailableBytes.module, .disk)
        XCTAssertEqual(MetricKey.netDownBytesPerSec.module, .network)
        XCTAssertEqual(MetricKey.sensorTemperature.module, .sensors)
        XCTAssertEqual(MetricKey.batPercent.module, .battery)
        XCTAssertEqual(MetricKey.procCPU.module, .process)
        XCTAssertEqual(MetricKey.cpuPackagePower.module, .power)
        XCTAssertEqual(MetricKey.selfCPU.module, .system)
        XCTAssertEqual(MetricKey.thermalPressure.module, .system)
    }

    func testRawValuesAreStable() {
        // The SQLite `metric` column persists these — they must never drift.
        XCTAssertEqual(MetricKey.cpuTotalLoad.rawValue, 1000)
        XCTAssertEqual(MetricKey.memUsed.rawValue, 2000)
        XCTAssertEqual(MetricKey.sensorTemperature.rawValue, 6000)
        XCTAssertEqual(MetricKey.sensorFanRPM.rawValue, 6010)
    }
}
