//
//  AlertEngineTests.swift
//  SanoCoreTests
//
//  Unit tests for AlertEngine rule evaluation: hysteresis (does not fire before
//  the condition has held for durationSeconds) and cooldown (does not re-fire
//  within cooldownSeconds). Drives the real public actor with an injected
//  snapshot capture, an isolated UserDefaults suite, and an explicit `now` clock
//  so timing is deterministic (no sleeps).
//

import XCTest
@testable import SanoCore

final class AlertEngineTests: XCTestCase {

    func testLowDiskSpaceOnlyUsesKnownCapacityOnBootOrWritableVolumes() {
        func capacity(boot: Bool = false, readOnly: Bool? = false, writable: Bool? = true,
                      total: Int? = 100, available: Int64? = 0)
            -> (total: Int64, available: Int64, alertEligible: Bool)? {
            VolumeReader.capacity(isBoot: boot, readOnly: readOnly, writable: writable,
                                  total: total, available: available)
        }
        XCTAssertEqual(capacity(readOnly: true)?.available, 0)
        XCTAssertEqual(capacity(readOnly: true)?.alertEligible, false)
        XCTAssertEqual(capacity(writable: false)?.alertEligible, false)
        XCTAssertEqual(capacity(readOnly: nil)?.alertEligible, false)
        XCTAssertEqual(capacity(writable: nil)?.alertEligible, false)
        XCTAssertNil(capacity(total: nil))
        XCTAssertNil(capacity(total: 0))
        XCTAssertNil(capacity(available: nil))
        XCTAssertEqual(capacity(boot: true, readOnly: true, writable: false)?.alertEligible, true)
        XCTAssertEqual(capacity()?.alertEligible, true)
    }

    // MARK: Fixtures

    private var defaultsSuite: String!
    private var incidentURL: URL!

    override func setUp() {
        super.setUp()
        // A fresh, isolated defaults domain per test so seeding / persisted rules
        // never leak between cases or into the real app domain.
        defaultsSuite = "test.alert.\(UUID().uuidString)"
        incidentURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("alert-\(UUID().uuidString).json")
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: incidentURL)
        super.tearDown()
    }

    /// An engine seeded with exactly `rules` (bypassing the first-run defaults).
    /// `defaults` is built locally (not a shared stored property) so it is sent
    /// cleanly into the actor's initializer under strict concurrency.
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

    private func cpuSnapshot(_ load: Double, at ts: Date) -> ModuleSnapshot {
        ModuleSnapshot(module: .cpu, timestamp: ts,
                       samples: [MetricSample(metric: .cpuTotalLoad, value: load, timestamp: ts)])
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: Hysteresis

    func testFiresImmediatelyWhenDurationIsZero() async {
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 0, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0)

        let incidents = await store.all()
        XCTAssertEqual(incidents.count, 1)
        XCTAssertEqual(incidents.first?.triggeringValue, 95)
    }

    func testDoesNotFireBeforeDurationElapses() async {
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 30, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        // Condition starts holding at t0; only 10s and 29s later — still under 30s.
        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0)
        await engine.evaluate(cpuSnapshot(96, at: t0), now: t0.addingTimeInterval(10))
        await engine.evaluate(cpuSnapshot(97, at: t0), now: t0.addingTimeInterval(29))

        let count = await store.all().count
        XCTAssertEqual(count, 0, "must not fire before the hysteresis window elapses")
    }

    func testFiresOnceDurationElapses() async {
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 30, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0)
        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0.addingTimeInterval(31))

        let count = await store.all().count
        XCTAssertEqual(count, 1, "fires once the condition has held past durationSeconds")
    }

    func testHysteresisResetsWhenConditionClears() async {
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 30, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0)              // start holding
        await engine.evaluate(cpuSnapshot(50, at: t0), now: t0.addingTimeInterval(20))  // clears → timer reset
        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0.addingTimeInterval(25))  // re-arm at +25
        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0.addingTimeInterval(50))  // only +25 of new hold

        let count = await store.all().count
        XCTAssertEqual(count, 0, "a dip resets hysteresis; the 30s hold restarts from re-arm")
    }

    func testGapDoesNotResetHysteresis() async {
        // A tick that reports no sample for the metric must NOT reset the holding
        // window (it is a measurement gap, not a condition clear).
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 30, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0)
        // Empty CPU snapshot = gap.
        await engine.evaluate(ModuleSnapshot(module: .cpu, timestamp: t0, samples: []),
                              now: t0.addingTimeInterval(15))
        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0.addingTimeInterval(31))

        let count = await store.all().count
        XCTAssertEqual(count, 1, "a metric gap holds the window; the original t0 hold still satisfies 30s")
    }

    // MARK: Cooldown

    func testColdLaunchPreservesRuleIDsFromBuiltInNotifications() async {
        let store = IncidentStore(url: incidentURL)
        func launch() -> AlertEngine {
            AlertEngine(store: store, capture: {
                CapturedSnapshot(timestamp: $0, processes: [], readings: [])
            }, defaults: UserDefaults(suiteName: defaultsSuite)!)
        }
        let first = launch()
        let rules = await first.allRules()
        let network = await first.allNetworkRules()
        let second = launch()
        let restored = await second.allRules()
        let restoredNetwork = await second.allNetworkRules()
        XCTAssertFalse(rules.isEmpty)
        XCTAssertFalse(network.isEmpty)
        XCTAssertEqual(rules.map(\.id), restored.map(\.id))
        XCTAssertEqual(network.map(\.id), restoredNetwork.map(\.id))
    }

    func testNetworkAlertsOncePerProcessAndRuleInRollingDay() async {
        func engine(_ store: IncidentStore) -> AlertEngine {
            AlertEngine(store: store, capture: {
                CapturedSnapshot(timestamp: $0, processes: [], readings: [])
            }, networkCapture: { event in
                NetworkIncidentContext(kind: event.kind,
                    processName: event.listener?.processName ?? event.connection!.processName,
                    pid: 1, proto: .tcp, localAddress: "127.0.0.1", localPort: 80, firstSeen: event.firstSeen)
            }, defaults: UserDefaults(suiteName: defaultsSuite)!)
        }
        func outbound(_ name: String, _ ip: String) -> NetworkEvent {
            let connection = NetConnection(pid: 1, processName: name, proto: .tcp,
                localAddr: "127.0.0.1", localPort: 80, remoteAddr: ip, remotePort: 443, state: .established)
            return NetworkEvent(kind: .newOutboundPublic, connection: connection, remoteIP: ip, firstSeen: t0)
        }
        let listener = NetworkEvent(kind: .newListener, listener: ListeningPort(
            port: 80, proto: .tcp, processName: "OneDrive", pid: 2, boundToNonLoopback: false), firstSeen: t0)
        let store = IncidentStore(url: incidentURL)
        let alerts = engine(store)
        let repeatHost = outbound("OneDrive", "8.8.8.8")
        let other = outbound("Browser", "9.9.9.9")
        await alerts.ingest([outbound("OneDrive", "1.1.1.1"), other, listener], now: t0)
        await alerts.ingest([repeatHost, listener, other], now: t0.addingTimeInterval(300))
        let contexts = await store.all().compactMap { $0.capturedSnapshot.networkContext }
        XCTAssertEqual(contexts.map(\.processName), ["Browser", "OneDrive", "OneDrive"])
        XCTAssertEqual(contexts.map(\.kind), [.newOutboundPublic, .newListener, .newOutboundPublic])

        let reopened = IncidentStore(url: incidentURL)
        let restored = engine(reopened)
        await restored.ingest([repeatHost], now: t0.addingTimeInterval(86_399))
        await restored.ingest([repeatHost], now: t0.addingTimeInterval(86_400))
        let incidents = await reopened.all()
        XCTAssertEqual(incidents.count, 4)
        XCTAssertEqual(incidents.first?.firedAt, t0.addingTimeInterval(86_400))
    }

    func testOneHourMuteSurvivesRelaunchAndExpiresForMetricAndNetworkRules() async {
        let t0 = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down))
        let cpu = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan, threshold: 90)
        let other = AlertRule(name: "Other", metric: .cpuTotalLoad, op: .greaterThan, threshold: 90)
        let network = NetworkWatchRule(kind: .newListener, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [cpu, other])
        await engine.replaceAllNetworkRules([network])
        await engine.muteForOneHour(ruleID: cpu.id, now: t0)
        await engine.muteForOneHour(ruleID: network.id, now: t0)

        let restored = AlertEngine(store: store, capture: {
            CapturedSnapshot(timestamp: $0, processes: [], readings: [])
        }, networkCapture: {
            NetworkIncidentContext(kind: $0.kind, processName: "test", pid: 1, proto: .tcp,
                                   localAddress: "127.0.0.1", localPort: 80, firstSeen: $0.firstSeen)
        }, defaults: UserDefaults(suiteName: defaultsSuite)!)
        let event = NetworkEvent(kind: .newListener, firstSeen: t0)
        let beforeExpiry = t0.addingTimeInterval(3599)
        let stream = await restored.incidentStream()
        let delivered = expectation(description: "All six fires reach the live journal")
        delivered.expectedFulfillmentCount = 6
        let observer = Task {
            for await incident in stream {
                let shouldMute = incident.firedAt == beforeExpiry && incident.ruleId != other.id
                XCTAssertEqual(incident.bannerMuted, shouldMute)
                delivered.fulfill()
            }
        }
        defer { observer.cancel() }
        await restored.evaluate(cpuSnapshot(95, at: beforeExpiry), now: beforeExpiry)
        await restored.ingest([event], now: beforeExpiry)
        let before = await store.all()
        XCTAssertEqual(Set(before.map(\.ruleId)), [cpu.id, other.id, network.id])

        let expiry = t0.addingTimeInterval(3600)
        await restored.evaluate(cpuSnapshot(95, at: expiry), now: expiry)
        await restored.ingest([event], now: expiry)
        let atExpiry = await store.all().filter { $0.firedAt == expiry }
        XCTAssertEqual(Set(atExpiry.map(\.ruleId)), [cpu.id, other.id, network.id])
        await fulfillment(of: [delivered], timeout: 2)
    }

    func testExpiredAndRemovedRuleMutesArePrunedFromDefaults() async {
        let cpu = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan, threshold: 90)
        let expired = AlertRule(name: "Expired", metric: .cpuTotalLoad, op: .greaterThan, threshold: 90)
        let network = NetworkWatchRule(kind: .newListener)
        let (engine, store) = await makeEngine(rules: [cpu, expired])
        await engine.replaceAllNetworkRules([network])
        await engine.muteForOneHour(ruleID: cpu.id)
        await engine.muteForOneHour(ruleID: network.id)
        await engine.muteForOneHour(ruleID: expired.id, now: t0)
        func persistedIDs() -> Set<String> {
            let defaults = UserDefaults(suiteName: defaultsSuite)!
            return Set((defaults.dictionary(forKey: "sano.alerts.mutedUntil") ?? [:]).keys)
        }
        XCTAssertEqual(persistedIDs().count, 3)
        let restored = AlertEngine(store: store, capture: {
            CapturedSnapshot(timestamp: $0, processes: [], readings: [])
        }, defaults: UserDefaults(suiteName: defaultsSuite)!)
        XCTAssertEqual(persistedIDs(), [cpu.id.uuidString, network.id.uuidString])
        await restored.delete(id: cpu.id)
        XCTAssertEqual(persistedIDs(), [network.id.uuidString])
        await restored.replaceAllNetworkRules([])
        XCTAssertTrue(persistedIDs().isEmpty)
    }

    func testDoesNotRefireWithinCooldown() async {
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 0, cooldownSeconds: 300)
        let (engine, store) = await makeEngine(rules: [rule])

        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0)                          // fires
        await engine.evaluate(cpuSnapshot(96, at: t0), now: t0.addingTimeInterval(100))  // within 300s cooldown
        await engine.evaluate(cpuSnapshot(97, at: t0), now: t0.addingTimeInterval(299))

        let count = await store.all().count
        XCTAssertEqual(count, 1, "must not re-fire while inside the cooldown window")
    }

    func testRefiresAfterCooldownElapses() async {
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 0, cooldownSeconds: 300)
        let (engine, store) = await makeEngine(rules: [rule])

        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0)                          // fire #1
        await engine.evaluate(cpuSnapshot(95, at: t0), now: t0.addingTimeInterval(301))  // cooldown elapsed → fire #2

        let count = await store.all().count
        XCTAssertEqual(count, 2, "re-fires once the cooldown window has passed")
    }

    // MARK: Operators & matching

    func testLessThanOperatorFiresAndPicksMinimumSeries() async {
        // Low-disk style: < threshold; the worst (smallest) series drives the value.
        let rule = AlertRule(name: "Disk", metric: .diskAvailableBytes, op: .lessThan,
                             threshold: 1000, durationSeconds: 0, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        let snap = ModuleSnapshot(module: .disk, timestamp: t0, samples: [
            MetricSample(metric: .diskAvailableBytes, value: 0, timestamp: t0,
                         labels: ["volume": "DMG", "alertEligible": "false"]),
            MetricSample(metric: .diskAvailableBytes, value: 800, timestamp: t0, labels: ["volume": "A"]),
            MetricSample(metric: .diskAvailableBytes, value: 200, timestamp: t0, labels: ["volume": "B"]),
            MetricSample(metric: .diskAvailableBytes, value: 5000, timestamp: t0, labels: ["volume": "C"]),
        ])
        await engine.evaluate(snap, now: t0)

        let incidents = await store.all()
        XCTAssertEqual(incidents.count, 1)
        XCTAssertEqual(incidents.first?.triggeringValue, 200, "smallest crossing series is the trigger")
    }

    func testGreaterThanPicksMaximumSeries() async {
        let rule = AlertRule(name: "Temp", metric: .sensorTemperature, op: .greaterThan,
                             threshold: 90, durationSeconds: 0, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        let snap = ModuleSnapshot(module: .sensors, timestamp: t0, samples: [
            MetricSample(metric: .sensorTemperature, value: 91, timestamp: t0, labels: ["key": "T1"]),
            MetricSample(metric: .sensorTemperature, value: 105, timestamp: t0, labels: ["key": "T2"]),
        ])
        await engine.evaluate(snap, now: t0)

        let incidents = await store.all()
        XCTAssertEqual(incidents.first?.triggeringValue, 105, "hottest crossing series is the trigger")
    }

    func testDisabledRuleNeverFires() async {
        var rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 90, durationSeconds: 0, cooldownSeconds: 0)
        rule.enabled = false
        let (engine, store) = await makeEngine(rules: [rule])

        await engine.evaluate(cpuSnapshot(99, at: t0), now: t0)

        let count = await store.all().count
        XCTAssertEqual(count, 0)
    }

    func testRuleIgnoresOtherModuleSnapshots() async {
        // A CPU rule must not be evaluated against a memory snapshot.
        let rule = AlertRule(name: "CPU", metric: .cpuTotalLoad, op: .greaterThan,
                             threshold: 1, durationSeconds: 0, cooldownSeconds: 0)
        let (engine, store) = await makeEngine(rules: [rule])

        let memSnap = ModuleSnapshot(module: .memory, timestamp: t0,
                                     samples: [MetricSample(metric: .memUsed, value: 9e9, timestamp: t0)])
        await engine.evaluate(memSnap, now: t0)

        let count = await store.all().count
        XCTAssertEqual(count, 0, "module filter prevents cross-module evaluation")
    }

    // MARK: AlertOperator (pure)

    func testAlertOperatorMatches() {
        XCTAssertTrue(AlertOperator.greaterThan.matches(91, 90))
        XCTAssertFalse(AlertOperator.greaterThan.matches(90, 90))
        XCTAssertTrue(AlertOperator.greaterThanOrEqual.matches(90, 90))
        XCTAssertTrue(AlertOperator.lessThan.matches(5, 10))
        XCTAssertFalse(AlertOperator.lessThan.matches(10, 10))
        XCTAssertTrue(AlertOperator.lessThanOrEqual.matches(10, 10))
    }
}
