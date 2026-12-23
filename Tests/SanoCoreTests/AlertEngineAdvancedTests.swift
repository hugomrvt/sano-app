//
//  AlertEngineAdvancedTests.swift
//  SanoCoreTests
//
//  Unit tests for the advanced AlertRule kinds: derivative (rate of change per
//  minute), anomaly (z-score vs the rule's own rolling baseline), correlation
//  (Pearson r against a secondary metric), plus backward-compatible decoding of
//  rule sets persisted before `kind` existed. Same deterministic harness as
//  AlertEngineTests: injected capture, isolated defaults, explicit `now`.
//

import XCTest
@testable import SanoCore

final class AlertEngineAdvancedTests: XCTestCase {

    // MARK: Fixtures

    private var defaultsSuite: String!
    private var incidentURL: URL!

    override func setUp() {
        super.setUp()
        defaultsSuite = "test.alert.advanced.\(UUID().uuidString)"
        incidentURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("alert-advanced-\(UUID().uuidString).json")
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: incidentURL)
        super.tearDown()
    }

    private func makeEngine(rules: [AlertRule]) async -> (AlertEngine, IncidentStore) {
        let store = IncidentStore(url: incidentURL)
        let capture: AlertEngine.SnapshotCapture = { firedAt in
            CapturedSnapshot(timestamp: firedAt, processes: [], readings: [])
        }
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        let engine = AlertEngine(store: store, capture: capture, defaults: defaults)
        await engine.replaceAll(rules)
        return (engine, store)
    }

    private func snapshot(_ metric: MetricKey, _ value: Double, at ts: Date) -> ModuleSnapshot {
        ModuleSnapshot(module: metric.module, timestamp: ts,
                       samples: [MetricSample(metric: metric, value: value, timestamp: ts)])
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: Derivative

    func testDerivativeFiresOnSustainedClimb() async {
        // memUsed climbing 60 MB every 30 s = 120 MB/min; threshold 100 MB/min.
        let mb = 1024.0 * 1024.0
        let rule = AlertRule(name: "Memory climbing", metric: .memUsed, op: .greaterThan,
                             threshold: 100 * mb, durationSeconds: 0, cooldownSeconds: 3600,
                             kind: .derivative, windowSeconds: 300)
        let (engine, store) = await makeEngine(rules: [rule])

        var value = 4_000.0 * mb
        for i in 0..<4 {
            let now = t0.addingTimeInterval(Double(i) * 30)
            await engine.evaluate(snapshot(.memUsed, value, at: now), now: now)
            value += 60 * mb
        }

        let incidents = await store.all()
        XCTAssertEqual(incidents.count, 1, "a sustained 120 MB/min climb must fire the 100 MB/min rule")
        XCTAssertEqual(incidents.first?.kind, .derivative)
        // Triggering value is the computed rate per minute.
        XCTAssertEqual(incidents.first!.triggeringValue, 120 * mb, accuracy: mb)
    }

    func testDerivativeStaysQuietOnFlatSeries() async {
        let rule = AlertRule(name: "Memory climbing", metric: .memUsed, op: .greaterThan,
                             threshold: 100 * 1024 * 1024, kind: .derivative, windowSeconds: 300)
        let (engine, store) = await makeEngine(rules: [rule])

        for i in 0..<6 {
            let now = t0.addingTimeInterval(Double(i) * 30)
            await engine.evaluate(snapshot(.memUsed, 4_000_000_000, at: now), now: now)
        }

        let count = await store.all().count
        XCTAssertEqual(count, 0)
    }

    func testDerivativeWindowTrimsOldPoints() async {
        // A spike older than the window must not contribute to the rate.
        let mb = 1024.0 * 1024.0
        let rule = AlertRule(name: "Memory climbing", metric: .memUsed, op: .greaterThan,
                             threshold: 100 * mb, kind: .derivative, windowSeconds: 60)
        let (engine, store) = await makeEngine(rules: [rule])

        // Big jump at t0 … then perfectly flat well past the 60 s window.
        await engine.evaluate(snapshot(.memUsed, 1_000 * mb, at: t0), now: t0)
        for i in 1...5 {
            let now = t0.addingTimeInterval(60 + Double(i) * 30)
            await engine.evaluate(snapshot(.memUsed, 5_000 * mb, at: now), now: now)
        }

        let count = await store.all().count
        XCTAssertEqual(count, 0, "the pre-window jump must have been trimmed out")
    }

    // MARK: Anomaly

    func testAnomalyFiresOnSpikeAgainstStableBaseline() async {
        // Noisy-but-stable baseline around 40 %, then a 95 % spike: |z| >> 3.
        let rule = AlertRule(name: "CPU anomaly", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 3, durationSeconds: 0, cooldownSeconds: 0,
                             kind: .anomaly, windowSeconds: 600)
        let (engine, store) = await makeEngine(rules: [rule])

        let baseline: [Double] = [40, 41, 39, 40, 42, 38, 40, 41, 39, 40]
        for (i, v) in baseline.enumerated() {
            let now = t0.addingTimeInterval(Double(i) * 10)
            await engine.evaluate(snapshot(.cpuTotalLoad, v, at: now), now: now)
        }
        let spikeAt = t0.addingTimeInterval(Double(baseline.count) * 10)
        await engine.evaluate(snapshot(.cpuTotalLoad, 95, at: spikeAt), now: spikeAt)

        let incidents = await store.all()
        XCTAssertEqual(incidents.count, 1)
        XCTAssertEqual(incidents.first?.kind, .anomaly)
        XCTAssertGreaterThan(incidents.first!.triggeringValue, 3, "triggering value is the z-score")
    }

    func testAnomalyNeverFiresOnFlatBaseline() async {
        // Zero variance: sigma undefined — must observe silently even on a jump
        // within the first points, and must not fire before enough history.
        let rule = AlertRule(name: "CPU anomaly", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 3, kind: .anomaly, windowSeconds: 600)
        let (engine, store) = await makeEngine(rules: [rule])

        for i in 0..<12 {
            let now = t0.addingTimeInterval(Double(i) * 10)
            await engine.evaluate(snapshot(.cpuTotalLoad, 40, at: now), now: now)
        }

        let count = await store.all().count
        XCTAssertEqual(count, 0)
    }

    func testAnomalyRequiresMinimumHistory() async {
        // A spike with only a handful of baseline points must not fire yet.
        let rule = AlertRule(name: "CPU anomaly", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 3, kind: .anomaly, windowSeconds: 600)
        let (engine, store) = await makeEngine(rules: [rule])

        for (i, v) in [40.0, 41, 39, 40].enumerated() {
            let now = t0.addingTimeInterval(Double(i) * 10)
            await engine.evaluate(snapshot(.cpuTotalLoad, v, at: now), now: now)
        }
        let spikeAt = t0.addingTimeInterval(50)
        await engine.evaluate(snapshot(.cpuTotalLoad, 95, at: spikeAt), now: spikeAt)

        let count = await store.all().count
        XCTAssertEqual(count, 0)
    }

    // MARK: Correlation

    func testCorrelationFiresWhenTwoMetricsMoveTogether() async {
        // cpuTotalLoad and sensorTemperature ramp in lockstep → r ≈ 1 > 0.9.
        // The two metrics live in DIFFERENT modules (cpu / sensors), exercising
        // the cross-module snapshot routing.
        let rule = AlertRule(name: "CPU drives heat", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 0.9, durationSeconds: 0, cooldownSeconds: 3600,
                             kind: .correlation, secondaryMetric: .sensorTemperature,
                             windowSeconds: 600)
        let (engine, store) = await makeEngine(rules: [rule])

        for i in 0..<8 {
            let now = t0.addingTimeInterval(Double(i) * 10)
            let load = 20.0 + Double(i) * 8         // 20 → 76
            let temp = 45.0 + Double(i) * 4         // 45 → 73
            await engine.evaluate(snapshot(.cpuTotalLoad, load, at: now), now: now)
            await engine.evaluate(snapshot(.sensorTemperature, temp, at: now), now: now)
        }

        let incidents = await store.all()
        XCTAssertEqual(incidents.count, 1)
        XCTAssertEqual(incidents.first?.kind, .correlation)
        XCTAssertGreaterThan(incidents.first!.triggeringValue, 0.9, "triggering value is Pearson r")
    }

    func testCorrelationStaysQuietOnUnrelatedSeries() async {
        // One ramps, the other alternates — |r| far from 1.
        let rule = AlertRule(name: "CPU drives heat", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 0.9, kind: .correlation,
                             secondaryMetric: .sensorTemperature, windowSeconds: 600)
        let (engine, store) = await makeEngine(rules: [rule])

        for i in 0..<10 {
            let now = t0.addingTimeInterval(Double(i) * 10)
            let load = 20.0 + Double(i) * 8
            let temp = (i % 2 == 0) ? 50.0 : 70.0
            await engine.evaluate(snapshot(.cpuTotalLoad, load, at: now), now: now)
            await engine.evaluate(snapshot(.sensorTemperature, temp, at: now), now: now)
        }

        let count = await store.all().count
        XCTAssertEqual(count, 0)
    }

    func testCorrelationWithoutSecondaryMetricIsInert() async {
        let rule = AlertRule(name: "Broken", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 0.9, kind: .correlation, secondaryMetric: nil)
        let (engine, store) = await makeEngine(rules: [rule])

        for i in 0..<6 {
            let now = t0.addingTimeInterval(Double(i) * 10)
            await engine.evaluate(snapshot(.cpuTotalLoad, Double(20 + i * 10), at: now), now: now)
        }

        let count = await store.all().count
        XCTAssertEqual(count, 0)
    }

    // MARK: Hysteresis applies to advanced kinds too

    func testDerivativeRespectsHysteresisDuration() async {
        let mb = 1024.0 * 1024.0
        let rule = AlertRule(name: "Memory climbing", metric: .memUsed, op: .greaterThan,
                             threshold: 100 * mb, durationSeconds: 120, cooldownSeconds: 0,
                             kind: .derivative, windowSeconds: 600)
        let (engine, store) = await makeEngine(rules: [rule])

        // Rate exceeds the threshold from the second point on, but the condition
        // has to HOLD 120 s before firing.
        var value = 4_000.0 * mb
        for i in 0..<3 {   // spans 60 s — not enough
            let now = t0.addingTimeInterval(Double(i) * 30)
            await engine.evaluate(snapshot(.memUsed, value, at: now), now: now)
            value += 60 * mb
        }
        var count = await store.all().count
        XCTAssertEqual(count, 0, "held only 30 s of the 120 s hysteresis")

        for i in 3..<8 {   // now well past 120 s of held condition
            let now = t0.addingTimeInterval(Double(i) * 30)
            await engine.evaluate(snapshot(.memUsed, value, at: now), now: now)
            value += 60 * mb
        }
        count = await store.all().count
        XCTAssertEqual(count, 1)
    }

    // MARK: Backward compatibility

    func testLegacyRuleJSONDecodesAsThresholdKind() throws {
        // A rule persisted before kind/secondaryMetric/windowSeconds existed.
        let legacy = """
        {"id":"6F1E9E9A-3D5B-4A6B-8C4C-2C9B1A0D8E11","name":"Old rule",
         "metric":\(MetricKey.cpuTotalLoad.rawValue),"op":">","threshold":95,
         "durationSeconds":60,"cooldownSeconds":300,"enabled":true}
        """.data(using: .utf8)!

        let rule = try JSONDecoder().decode(AlertRule.self, from: legacy)
        XCTAssertEqual(rule.kind, .threshold)
        XCTAssertNil(rule.secondaryMetric)
        XCTAssertEqual(rule.windowSeconds, 300)
        XCTAssertEqual(rule.threshold, 95)
    }

    func testRuleRoundTripsAllAdvancedFields() throws {
        let rule = AlertRule(name: "Corr", metric: .cpuTotalLoad, op: .lessThan,
                             threshold: 0.2, kind: .correlation,
                             secondaryMetric: .sensorTemperature, windowSeconds: 900)
        let data = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(AlertRule.self, from: data)
        XCTAssertEqual(decoded, rule)
    }
}
