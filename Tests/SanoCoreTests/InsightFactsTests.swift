import XCTest
@testable import SanoCore

final class InsightFactsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// 1-second series from an array of values.
    private func series(_ values: [Double], step: TimeInterval = 1) -> [AggregatedPoint] {
        values.enumerated().map { i, v in
            AggregatedPoint(timestamp: t0.addingTimeInterval(Double(i) * step), avg: v, min: v, max: v)
        }
    }

    func testEpisodeSkipsRampUpAndDropsShortBursts() {
        // idle 10 s · ramp 20→40 (5 s, never above the threshold) · busy 80 % for 20 s
        // · idle 10 s · short burst 90 % for 10 s · idle 5 s
        let ramp: [Double] = [20, 25, 30, 35, 40]
        let values = Array(repeating: 5, count: 10) + ramp + Array(repeating: 80, count: 20)
            + Array(repeating: 5, count: 10) + Array(repeating: 90, count: 10) + Array(repeating: 5, count: 5)
        let temp = series(values.map { 40 + $0 / 2 })
        let episodes = InsightRules.loadEpisodes(load: series(values), temperature: temp)

        XCTAssertEqual(episodes.count, 1, "the 10 s burst is under the 15 s floor")
        let e = try! XCTUnwrap(episodes.first)
        XCTAssertEqual(e.start, t0.addingTimeInterval(15), "starts after the ramp, not at its foot")
        XCTAssertEqual(e.duration, 20)
        XCTAssertEqual(e.averageLoad, 80, accuracy: 1e-9, "ramp samples do not dilute the average")
        XCTAssertEqual(e.peakTemperature ?? 0, 85, accuracy: 1e-9, "heat tail reaches the later 90 % burst")
    }

    func testEpisodeAtFloorIsKept() {
        let values = Array(repeating: 5.0, count: 3) + Array(repeating: 60, count: 15) + [5]
        XCTAssertEqual(InsightRules.loadEpisodes(load: series(values)).count, 1)
        let shorter = Array(repeating: 5.0, count: 3) + Array(repeating: 60, count: 14) + [5]
        XCTAssertTrue(InsightRules.loadEpisodes(load: series(shorter)).isEmpty)
    }

    func testThermalLagFindsTheShift() {
        // Load: irregular square wave. Temperature: the same shape, 12 s later.
        let pattern: [Double] = (0..<240).map { i in (i / 17) % 3 == 0 || (i / 29) % 2 == 0 ? 90 : 10 }
        let lag = 12
        let temp = (0..<240).map { i in i >= lag ? 50 + pattern[i - lag] / 4 : 50 }
        let result = try! XCTUnwrap(InsightRules.thermalLag(load: series(pattern), temperature: series(temp)))
        XCTAssertEqual(result.seconds, 12)
        XCTAssertGreaterThan(result.correlation, 0.9)
    }

    func testBatteryDrainUsesTrailingDischarge() {
        // Charging up to 80, then −1 % every 3 min for 30 min (one point per minute).
        let charge: [Double] = [70, 75, 80]
        let discharge = (1...30).map { 80 - Double($0 / 3) }
        let drain = try! XCTUnwrap(InsightRules.batteryDrain(percent: series(charge + discharge, step: 60)))
        // Starts on the last 80 % point before the first drop: 10 % in 28 min.
        XCTAssertEqual(drain.since, t0.addingTimeInterval(240))
        XCTAssertEqual(drain.percentNow, 70)
        XCTAssertEqual(drain.percentPerHour, 10 / (28.0 / 60), accuracy: 1e-9)
        XCTAssertNil(InsightRules.batteryDrain(percent: series([50, 60, 70], step: 600)), "charging")

        // Five hours plugged in at 100 %, then −1 % every 6 min for an hour: the
        // plateau must not dilute the pace (it would read 1.7 %/h instead of ~10).
        let plugged = [Double](repeating: 100, count: 300)
        let unplugged = (1...60).map { 100 - Double($0 / 6) }
        let afterAC = try! XCTUnwrap(InsightRules.batteryDrain(percent: series(plugged + unplugged, step: 60)))
        XCTAssertEqual(afterAC.percentPerHour, 10 / (55.0 / 60), accuracy: 1e-9)
        XCTAssertNil(InsightRules.batteryDrain(percent: series(plugged, step: 60)), "flat on AC")
    }

    func testNumbersMustComeFromTheFacts() {
        let en = "It held the CPU around 78% for 14 min; fans went up to 4,200 rpm (r 0.82)."
        XCTAssertTrue(InsightRules.numbersAreGrounded("Fans hit 4200 rpm, CPU 78%.", in: en, frenchSeparators: false))
        XCTAssertFalse(InsightRules.numbersAreGrounded("CPU near 80%.", in: en, frenchSeparators: false))
        XCTAssertFalse(InsightRules.numbersAreGrounded("r is 0.8", in: en, frenchSeparators: false))
        let negative = "They moved in opposite directions (correlation -0.62) between 6-8 pm."
        XCTAssertTrue(InsightRules.numbersAreGrounded("r = −0.62, from 6 to 8", in: negative, frenchSeparators: false))
        XCTAssertFalse(InsightRules.numbersAreGrounded("a correlation of 0.62", in: negative, frenchSeparators: false))
        let fr = "Corrélation de 1,00 ; ventilateurs à 4\u{202F}200 tr/min."
        XCTAssertTrue(InsightRules.numbersAreGrounded("1,0 et 4 200 tr/min", in: fr, frenchSeparators: true))
        XCTAssertFalse(InsightRules.numbersAreGrounded("4 300 tr/min", in: fr, frenchSeparators: true))
    }
}
