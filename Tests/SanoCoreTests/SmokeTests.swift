//
//  SmokeTests.swift
//  SanoCoreTests
//
//  Skeleton smoke test (PRD §9) — proves `swift test` compiles + runs against the
//  importable SanoCore engine. Later waves fill in the pure-logic suites (SMC
//  decoding, delta math, HistoryStore rollups, Pearson, hysteresis, clamps, …).
//

import XCTest
@testable import SanoCore

final class SmokeTests: XCTestCase {

    /// The self-measurement series (R-PERF) exist with the expected units and
    /// route to the System module. Locks in the 9000-range contract.
    func testSelfMetricKeysContract() {
        XCTAssertEqual(MetricKey.selfCPU.rawValue, 9000)
        XCTAssertEqual(MetricKey.selfResidentBytes.rawValue, 9001)
        XCTAssertEqual(MetricKey.selfCPU.unit, .percent)
        XCTAssertEqual(MetricKey.selfResidentBytes.unit, .bytes)
        XCTAssertEqual(MetricKey.selfCPU.module, .system)
        XCTAssertEqual(MetricKey.selfResidentBytes.module, .system)
    }

    /// SelfMetricsProvider samples our own process and emits non-negative CPU% and
    /// a positive resident-memory reading. Validates the provider wiring end to end.
    func testSelfMetricsProviderSamples() async {
        let provider = SelfMetricsProvider()
        await provider.warmUp()
        let samples = await provider.sample()

        XCTAssertFalse(samples.isEmpty, "self provider should emit at least memory")

        if let cpu = samples.first(where: { $0.metric == .selfCPU }) {
            XCTAssertGreaterThanOrEqual(cpu.value, 0)
        }
        let mem = samples.first(where: { $0.metric == .selfResidentBytes })
        XCTAssertNotNil(mem, "self provider must report resident memory")
        XCTAssertGreaterThan(mem?.value ?? 0, 0, "our own RSS is always > 0")
    }
}
