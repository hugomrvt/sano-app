//
//  SystemMonitorCadenceTests.swift
//  SanoCoreTests
//
//  Regression tests for the window-closed CPU defect: the monitor must default to
//  the cheap `.background` power context (so a menu-bar agent with no window samples
//  on the 3 s floor, not the 1 s foreground floor), and the per-context live floor
//  must match the documented adaptive cadence.
//

import XCTest
@testable import SanoCore

final class SystemMonitorCadenceTests: XCTestCase {

    /// The defect was that the monitor sat in `.foreground` (1 s floor) forever with
    /// the window closed. It must now START in `.background` so the window-closed
    /// common case is cheap, and only be raised to `.foreground` by a visible surface.
    func testMonitorDefaultsToBackgroundContext() async {
        let monitor = SystemMonitor()
        let context = await monitor.powerContext()
        XCTAssertEqual(context, .background)
    }

    /// `setPowerContext` round-trips, so a visible dashboard can raise the cadence and
    /// the window-closed observer can drop it back.
    func testSetPowerContextRoundTrips() async {
        let monitor = SystemMonitor()
        await monitor.setPowerContext(.foreground)
        let raised = await monitor.powerContext()
        XCTAssertEqual(raised, .foreground)
        await monitor.setPowerContext(.background)
        let lowered = await monitor.powerContext()
        XCTAssertEqual(lowered, .background)
    }

    /// The live floor must reflect the adaptive cadence: foreground is fast (1 s),
    /// background is throttled (3 s, the window-closed floor), low-power slower still,
    /// and suspended is unscheduled.
    func testLiveFloorPerContext() {
        XCTAssertEqual(SystemMonitor.PowerContext.foreground.liveFloor, .seconds(1))
        XCTAssertEqual(SystemMonitor.PowerContext.background.liveFloor, .seconds(3))
        XCTAssertEqual(SystemMonitor.PowerContext.lowPower.liveFloor, .seconds(8))
        XCTAssertNil(SystemMonitor.PowerContext.suspended.liveFloor)
    }

    /// Two providers on one module must both reach the module's snapshot. Keying
    /// providers by module made the Bluetooth-battery provider replace the battery
    /// provider, so the dashboard never received a battery reading.
    func testProvidersSharingAModuleAreMerged() async {
        struct Stub: MetricProvider {
            let moduleID: ModuleID = .battery
            let metric: MetricKey
            var preferredInterval: Duration { .seconds(1) }
            func sample() async -> [MetricSample] {
                [MetricSample(metric: metric, value: 1, timestamp: .now)]
            }
        }
        let monitor = SystemMonitor()
        await monitor.register([Stub(metric: .batPercent), Stub(metric: .btDeviceBattery)])
        let samples = await monitor.sampleOnDemand(.battery)
        XCTAssertEqual(Set(samples.map(\.metric)), [.batPercent, .btDeviceBattery])
        let snapshot = await monitor.latestAll()[.battery]
        XCTAssertEqual(snapshot?.samples.count, 2)
    }
}
