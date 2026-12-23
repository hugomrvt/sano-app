//
//  CoolingRuleEngineTests.swift
//  SanoCoreTests
//
//  Unit tests for CoolingRuleEngine: engage/disengage hysteresis and the
//  clamp-to-[safe, max] target computation. Uses a fake FanController so the
//  engine never touches real SMC hardware — the fake reports a fixed fan
//  envelope and records the targets the engine asks to write, letting us assert
//  the engine's desired-target math deterministically with an explicit clock.
//

import XCTest
import os
@testable import SanoCore

/// A deterministic FanController test double: a fixed fan envelope, no real SMC.
private actor FakeFanController: FanController {
    let statusReads = OSAllocatedUnfairLock(initialState: 0)
    let available = OSAllocatedUnfairLock(initialState: true)
    nonisolated var controlAvailable: Bool {
        statusReads.withLock { $0 += 1 }
        return available.withLock { $0 }
    }

    private var fan: FanInfo
    private var duringTargetWrite: (@Sendable () async -> Void)?
    private(set) var written: [FanTarget] = []

    init(fan: FanInfo) { self.fan = fan }

    private(set) var fanReads = 0
    func readFans() async -> [FanInfo] {
        fanReads += 1
        return [fan]
    }

    func delayNextTarget(until action: @escaping @Sendable () async -> Void) {
        duringTargetWrite = action
    }

    func setTarget(_ target: FanTarget, for fan: FanInfo) async throws {
        let action = duringTargetWrite
        duringTargetWrite = nil
        await action?()
        written.append(target)
        setRPM(target.rpm)
    }

    private(set) var autoCalls: [Int?] = []
    func setAuto(fanID: Int?) async throws {
        autoCalls.append(fanID)
        setRPM(nil)
    }

    private func setRPM(_ rpm: Double?) {
        fan = FanInfo(id: fan.id, currentRPM: fan.currentRPM, minRPM: fan.minRPM, maxRPM: fan.maxRPM,
                      safeRPM: fan.safeRPM, targetRPM: rpm, mode: rpm == nil ? .auto : .manual)
    }

    func lastWritten() -> FanTarget? { written.last }
    func writeCount() -> Int { written.count }
    func handedBack() -> [Int?] { autoCalls }
}

final class CoolingRuleEngineTests: XCTestCase {

    private var defaultsSuite: String!
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    /// Fan: envelope 1200…6000, firmware safe floor 1500.
    private let fan = FanInfo(id: 0, currentRPM: 2000, minRPM: 1200, maxRPM: 6000, safeRPM: 1500)

    override func setUp() {
        super.setUp()
        defaultsSuite = "test.cooling.\(UUID().uuidString)"
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
        super.tearDown()
    }

    /// `defaults` is built locally (not a shared stored property) so it is sent
    /// cleanly into the actor's initializer under strict concurrency.
    private func makeEngine(rules: [CoolingRule]) async -> (CoolingRuleEngine, FakeFanController) {
        let controller = FakeFanController(fan: fan)
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        let engine = CoolingRuleEngine(controller: controller, defaults: defaults)
        await engine.replaceAll(rules)
        return (engine, controller)
    }

    private func tempSnapshot(_ celsius: Double, at ts: Date) -> ModuleSnapshot {
        ModuleSnapshot(module: .sensors, timestamp: ts, samples: [
            MetricSample(metric: .sensorTemperature, value: celsius, timestamp: ts, labels: ["key": "TC0P"])
        ])
    }

    // MARK: Engagement hysteresis

    func testRegistrationStatusCachesEnabledForThirtySecondsAndOtherStatusesForTwo() {
        var cache = FanControlAvailability()
        let start = ContinuousClock.now
        XCTAssertNil(cache.value(at: start))
        XCTAssertFalse(cache.store(false, at: start))
        XCTAssertEqual(cache.value(at: start + .seconds(1)), false)
        XCTAssertNil(cache.value(at: start + .seconds(2)))
        XCTAssertTrue(cache.store(true, at: start + .seconds(2)))
        XCTAssertFalse(cache.store(false, at: start)) // Late result: answered, not stored.
        XCTAssertEqual(cache.value(at: start + .seconds(31)), true)
        XCTAssertNil(cache.value(at: start + .seconds(32)))
    }

    func testDisabledRulesLeaveFanReadsAndHelperStatusIdle() async {
        let rule = CoolingRule(name: "Off", tempThreshold: 40, enabled: false)
        let (engine, controller) = await makeEngine(rules: [rule])
        let initialChecks = controller.statusReads.withLock { $0 }
        for offset in 0..<20 {
            let now = t0.addingTimeInterval(Double(offset))
            await engine.evaluate(tempSnapshot(95, at: now), now: now)
        }
        let reads = await controller.fanReads
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(controller.statusReads.withLock { $0 }, initialChecks)
        _ = await engine.fans()
        _ = await engine.fans()
        let paneReads = await controller.fanReads
        XCTAssertEqual(paneReads, 1)
    }

    func testDisablingLastRuleHandsBackEvenBeforeTheReadoutShowsManual() async {
        let rule = CoolingRule(name: "Hot", tempThreshold: 60, hysteresisSeconds: 0)
        let (engine, controller) = await makeEngine(rules: [rule])
        await engine.acknowledgeWarning()
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0)
        await engine.setEnabled(false, id: rule.id)
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0.addingTimeInterval(1))
        let handbacks = await controller.handedBack()
        XCTAssertEqual(handbacks, [fan.id])
        let desired = await engine.currentDesiredTargets()
        XCTAssertTrue(desired.isEmpty)
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0.addingTimeInterval(5))
        let confirmed = await controller.fanReads
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0.addingTimeInterval(10))
        let idle = await controller.fanReads
        XCTAssertEqual(idle, confirmed)
    }

    func testReadDuringTargetWriteCannotConfirmHandback() async {
        let rule = CoolingRule(name: "Hot", tempThreshold: 60, hysteresisSeconds: 0)
        let (engine, controller) = await makeEngine(rules: [rule])
        await engine.acknowledgeWarning()
        await controller.delayNextTarget {
            let fans = await engine.fans()
            XCTAssertEqual(fans.first?.mode, .auto)
            await engine.setEnabled(false, id: rule.id)
        }

        let hot = tempSnapshot(95, at: t0)
        await engine.evaluate(hot, now: t0) // The pane refreshes this old read during the write.
        await engine.evaluate(hot)
        let reads = await controller.fanReads
        let handbacks = await controller.handedBack()
        XCTAssertGreaterThanOrEqual(reads, 2)
        XCTAssertEqual(handbacks, [fan.id])
    }

    func testDoesNotEngageBeforeHysteresisElapses() async {
        let rule = CoolingRule(name: "Hot", metric: .sensorTemperature, tempThreshold: 90,
                               fanTargetPercent: 100, hysteresisSeconds: 10)
        let (engine, _) = await makeEngine(rules: [rule])

        await engine.evaluate(tempSnapshot(95, at: t0), now: t0)                          // start hold
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0.addingTimeInterval(9))    // still < 10s

        let targets = await engine.currentDesiredTargets()
        XCTAssertTrue(targets.isEmpty, "rule must not engage before hysteresis window")
    }

    func testEngagesAfterHysteresisAndClampsToMax() async {
        let rule = CoolingRule(name: "Hot", metric: .sensorTemperature, tempThreshold: 90,
                               fanTargetPercent: 100, hysteresisSeconds: 10)
        let (engine, _) = await makeEngine(rules: [rule])

        await engine.evaluate(tempSnapshot(95, at: t0), now: t0)
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0.addingTimeInterval(11))

        let targets = await engine.currentDesiredTargets()
        // 100% duty → the fan's max RPM (6000), clamped within [safe, max].
        XCTAssertEqual(targets[fan.id]?.rpm ?? -1, 6000, accuracy: 1e-9)
    }

    func testEngagedDutyClampsIntoSafeBand() async {
        // 0% duty must resolve to the SAFE floor (1500), never below it.
        let rule = CoolingRule(name: "Floor", metric: .sensorTemperature, tempThreshold: 50,
                               fanTargetPercent: 0, hysteresisSeconds: 0)
        let (engine, _) = await makeEngine(rules: [rule])

        await engine.evaluate(tempSnapshot(60, at: t0), now: t0)

        let targets = await engine.currentDesiredTargets()
        XCTAssertEqual(targets[fan.id]?.rpm ?? -1, fan.safeRPM, accuracy: 1e-9)
    }

    func testExplicitRPMTargetIsClampedToBand() async {
        // An explicit 99999 RPM must clamp down to max (6000).
        let rule = CoolingRule(name: "Explicit", metric: .sensorTemperature, tempThreshold: 50,
                               fanTargetPercent: 100, fanTargetRPM: 99999, hysteresisSeconds: 0)
        let (engine, _) = await makeEngine(rules: [rule])

        await engine.evaluate(tempSnapshot(60, at: t0), now: t0)

        let targets = await engine.currentDesiredTargets()
        XCTAssertEqual(targets[fan.id]?.rpm ?? -1, 6000, accuracy: 1e-9)
    }

    func testBelowThresholdNeverEngages() async {
        let rule = CoolingRule(name: "Hot", metric: .sensorTemperature, tempThreshold: 90,
                               fanTargetPercent: 100, hysteresisSeconds: 0)
        let (engine, _) = await makeEngine(rules: [rule])

        await engine.evaluate(tempSnapshot(70, at: t0), now: t0)
        await engine.evaluate(tempSnapshot(70, at: t0), now: t0.addingTimeInterval(60))

        let targets = await engine.currentDesiredTargets()
        XCTAssertTrue(targets.isEmpty, "below threshold no rule drives the fan")
    }

    // MARK: Disengage hysteresis (falling edge debounced too)

    func testDoesNotDisengageBeforeFallingHysteresisElapses() async {
        let rule = CoolingRule(name: "Hot", metric: .sensorTemperature, tempThreshold: 90,
                               fanTargetPercent: 100, hysteresisSeconds: 10)
        let (engine, _) = await makeEngine(rules: [rule])

        // Engage.
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0)
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0.addingTimeInterval(11))
        let engaged = await engine.currentDesiredTargets()
        XCTAssertFalse(engaged.isEmpty, "precondition: rule engaged")

        // Temperature drops, but for less than the falling hysteresis window.
        await engine.evaluate(tempSnapshot(70, at: t0), now: t0.addingTimeInterval(12))  // start falling hold
        await engine.evaluate(tempSnapshot(70, at: t0), now: t0.addingTimeInterval(18))  // only +6s < 10s

        let stillEngaged = await engine.currentDesiredTargets()
        XCTAssertFalse(stillEngaged.isEmpty, "must hold engaged through the falling-edge debounce")
    }

    func testDisengagesAfterFallingHysteresisElapses() async {
        let rule = CoolingRule(name: "Hot", metric: .sensorTemperature, tempThreshold: 90,
                               fanTargetPercent: 100, hysteresisSeconds: 10)
        let (engine, _) = await makeEngine(rules: [rule])

        await engine.evaluate(tempSnapshot(95, at: t0), now: t0)
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0.addingTimeInterval(11))   // engaged
        await engine.evaluate(tempSnapshot(70, at: t0), now: t0.addingTimeInterval(12))   // start falling hold
        await engine.evaluate(tempSnapshot(70, at: t0), now: t0.addingTimeInterval(23))   // +11s > 10s → disengage

        let targets = await engine.currentDesiredTargets()
        XCTAssertTrue(targets.isEmpty, "disengages once the falling-edge hold elapses")
    }

    // MARK: Highest-duty-wins across rules

    func testHighestDutyWinsAcrossEngagedRules() async {
        let warm = CoolingRule(name: "Warm", metric: .sensorTemperature, tempThreshold: 70,
                               fanTargetPercent: 50, hysteresisSeconds: 0)
        let hot  = CoolingRule(name: "Hot", metric: .sensorTemperature, tempThreshold: 90,
                               fanTargetPercent: 100, hysteresisSeconds: 0)
        let (engine, _) = await makeEngine(rules: [warm, hot])

        // 95°C crosses both; cooling fails upward → the 100% rule (max RPM) wins.
        await engine.evaluate(tempSnapshot(95, at: t0), now: t0)

        let targets = await engine.currentDesiredTargets()
        XCTAssertEqual(targets[fan.id]?.rpm ?? -1, 6000, accuracy: 1e-9)
    }

    // MARK: On-demand override beats the rules

    func testMaxCoolOverrideDrivesFanToMax() async {
        let (engine, _) = await makeEngine(rules: [])   // no rules at all

        await engine.maxCool(for: 300)

        let targets = await engine.currentDesiredTargets()
        XCTAssertEqual(targets[fan.id]?.rpm ?? -1, 6000, accuracy: 1e-9, "max-cool → 100% → max RPM")
    }

    func testBoostOverrideMapsPercentIntoBand() async {
        let (engine, _) = await makeEngine(rules: [])

        await engine.boost(percent: 50, for: 300)

        let targets = await engine.currentDesiredTargets()
        // 50% of [1500, 6000] = 3750.
        XCTAssertEqual(targets[fan.id]?.rpm ?? -1, 3750, accuracy: 1e-9)
    }

    func testOverrideExpiryWithoutEnabledRulesHandsBackFan() async {
        let (engine, controller) = await makeEngine(rules: [])
        await engine.acknowledgeWarning()
        await engine.maxCool(for: 60)
        let target = await controller.lastWritten()
        XCTAssertEqual(target?.rpm, fan.maxRPM)

        let expired = Date.now.addingTimeInterval(61)
        await engine.evaluate(tempSnapshot(40, at: expired), now: expired)
        let handbacks = await controller.handedBack()
        let targets = await engine.currentDesiredTargets()
        XCTAssertEqual(handbacks, [fan.id])
        XCTAssertTrue(targets.isEmpty)
    }

    // MARK: Real-write guardrails (live backend)

    private func engine(for fan: FanInfo) -> (CoolingRuleEngine, FakeFanController) {
        let controller = FakeFanController(fan: fan)
        return (CoolingRuleEngine(controller: controller, defaults: UserDefaults(suiteName: defaultsSuite)!), controller)
    }

    func testNothingIsWrittenBeforeTheWarningIsAcknowledged() async {
        let (engine, controller) = engine(for: fan)
        await engine.replaceAll([])

        await engine.maxCool(for: 300)
        let before = await controller.writeCount()
        XCTAssertEqual(before, 0, "unacknowledged: the target is previewed, never written")

        await engine.acknowledgeWarning()
        await engine.maxCool(for: 300)
        let after = await controller.lastWritten()
        XCTAssertEqual(after?.rpm ?? -1, 6000, accuracy: 1e-9)

        // The readout has not caught up yet: the same command is not resent.
        await engine.maxCool(for: 300)
        let writes = await controller.writeCount()
        XCTAssertEqual(writes, 1)
    }

    func testTargetAlreadyHeldByTheSMCIsNotRewritten() async {
        let held = FanInfo(id: 0, currentRPM: 6000, minRPM: 1200, maxRPM: 6000, safeRPM: 1500,
                           targetRPM: 6000, mode: .manual)
        let (engine, controller) = engine(for: held)
        await engine.replaceAll([])
        await engine.acknowledgeWarning()

        await engine.maxCool(for: 300)
        let writes = await controller.writeCount()
        XCTAssertEqual(writes, 0)
    }

    func testManualFanHandbackWaitsForWriteAccessAndSensorTick() async {
        let stuck = FanInfo(id: 0, currentRPM: 4000, minRPM: 1200, maxRPM: 6000, safeRPM: 1500,
                            targetRPM: 4000, mode: .manual)
        let (engine, controller) = engine(for: stuck)
        await engine.replaceAll([])
        await engine.acknowledgeWarning()

        controller.available.withLock { $0 = false }
        await engine.evaluate(tempSnapshot(40, at: t0), now: t0)
        let unavailable = await controller.handedBack()
        XCTAssertTrue(unavailable.isEmpty)

        controller.available.withLock { $0 = true }
        let next = t0.addingTimeInterval(5)
        await engine.evaluate(ModuleSnapshot(module: .cpu, timestamp: next, samples: []), now: next)
        let reads = await controller.fanReads
        XCTAssertEqual(reads, 1)
        await engine.evaluate(tempSnapshot(40, at: next), now: next)
        let handedBack = await controller.handedBack()
        XCTAssertEqual(handedBack, [0])
    }

    func testClearedOverrideReturnsToNoTarget() async {
        let (engine, _) = await makeEngine(rules: [])
        await engine.maxCool(for: 300)
        await engine.clearOverride()

        let targets = await engine.currentDesiredTargets()
        XCTAssertTrue(targets.isEmpty, "with no rules and override cleared, nothing drives the fan")
    }
}
