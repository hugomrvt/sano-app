import XCTest
import SwiftUI
@testable import SanoCore
@testable import SanoApp

final class SensorTelemetryTests: XCTestCase {
    private func time(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    func testBurstSamplesKeepOnlyTheNewest601Points() {
        var history = SensorHistory()
        for i in 0..<2000 { history.append(Double(i), at: time(Double(i) / 10)) }
        XCTAssertEqual(history.map(\.value), (1399..<2000).map(Double.init))
    }

    @MainActor
    func testSparklineLeavesARecordingGapTransparent() throws {
        var history = SensorHistory()
        for t in [0, 2, 8, 10] { history.append(50, at: time(Double(t))) }
        let view = Sparkline(points: history, color: .orange, cadence: 2).frame(width: 100, height: 20)
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
        func alpha(_ x: Int) -> CGFloat { image.colorAt(x: x, y: 10)?.alphaComponent ?? 0 }
        XCTAssertGreaterThan(alpha(10), 0)
        XCTAssertEqual(alpha(50), 0)
        XCTAssertGreaterThan(alpha(90), 0)
    }

    func testRingWrapGrowthAndWallClockExpiry() {
        var history = SensorHistory()
        for t in [0, 300, 600, 700, 901, 902, 903] { history.append(Double(t), at: time(Double(t))) }
        // Three slots wrap, then grow while the oldest slot is in the middle.
        XCTAssertEqual(history.map(\.value), [600, 700, 901, 902, 903])
        history.append(999, at: time(903))
        history.append(999, at: time(800))
        history.append(.nan, at: time(904))
        XCTAssertEqual(history.count, 5)
        history.expire(at: time(1300))
        XCTAssertEqual(history.statistics?.minimum, 700)
        XCTAssertEqual(history.statistics?.maximum, 903)
        XCTAssertEqual(history.statistics?.average, 851.5)
        history.append(7, at: time(2000))
        XCTAssertEqual(history.map(\.value), [7])
    }

    func testTrendFitsTimedReadingsWithinTheLastThirtySeconds() {
        var history = SensorHistory()
        for (t, value) in [(0, 500.0), (50, 20), (51, 10), (75, 35), (80, 19)] {
            history.append(value, at: time(Double(t)))
        }
        // Last < first, but the fitted line rises over the irregularly sampled window.
        XCTAssertEqual(history.trend(at: time(80), resolution: 0.1), .rising)
        XCTAssertEqual(history.trend(at: time(81.5), resolution: 0.1), .falling)
        XCTAssertEqual(history.trend(at: time(81.5), resolution: 20), .steady)
        XCTAssertNil(history.trend(at: time(110), resolution: 0.1))
        XCTAssertNil(history.trend(at: time(49), resolution: 0.1))
    }

    func testZoneStatisticsPreserveDuplicateTicksAndClampEndpoints() throws {
        XCTAssertNil(SensorZoneStatistics([]))
        let stats = try XCTUnwrap(SensorZoneStatistics([("A", 10), ("C", 65), ("B", 65), ("Z", 120), ("X", .nan)]))
        XCTAssertEqual(stats.hottestKey, "Z")
        XCTAssertEqual(stats.hottest, 120)
        XCTAssertEqual(stats.median, 65)
        XCTAssertEqual(stats.distribution, [0, 0.5, 0.5, 1])
        XCTAssertEqual(SensorZoneStatistics([("A", 10), ("B", 20)])?.median, 15)
        XCTAssertEqual(SensorZoneStatistics([("A", 50), ("B", 10), ("C", 60)])?.median, 50)
        XCTAssertEqual(SensorZoneStatistics([("B", 30), ("A", 30), ("C", 10)])?.hottestKey, "B")
    }

    func testNameConfidenceAndCPUDieAreCaseSensitive() {
        for (key, name): (String, SMCSensorIdentity.Name) in [
            ("TaRF", .air), ("Ts0P", .palmRest), ("TW0P", .wifi), ("TH0x", .ssd)
        ] {
            XCTAssertEqual(SMCSensorIdentity(key: key).name, name)
            XCTAssertEqual(SMCSensorIdentity(key: key).confidence, .known)
        }
        for (key, name): (String, SMCSensorIdentity.Name) in [
            ("TB2T", .battery), ("TH0A", .ssd), ("Te04", .efficiencyDie), ("Tp0A", .performanceDie), ("Tg0f", .gpu)
        ] {
            XCTAssertEqual(SMCSensorIdentity(key: key).name, name)
            XCTAssertEqual(SMCSensorIdentity(key: key).confidence, .likely)
        }
        for key in ["Tp", "TP0A", "Ts0C", "Ta0A", "???"] {
            XCTAssertNil(SMCSensorIdentity(key: key).name)
            XCTAssertEqual(SMCSensorIdentity(key: key).confidence, .undocumented)
        }
        XCTAssertTrue(SMCSensorIdentity(key: "Tp0A").isCPUDie)
        XCTAssertFalse(SMCSensorIdentity(key: "TC0P").isCPUDie)
    }

    func testSlowRailsSurviveInterveningTicksWithoutInventingSamples() {
        var session = SensorSession()
        func record(_ t: Double, _ readings: [(String, MetricKey, Double)]) {
            session.record(ModuleSnapshot(module: .sensors, timestamp: time(t), samples: readings.map {
                MetricSample(metric: $0.1, value: $0.2, timestamp: time(t), labels: ["key": $0.0])
            }))
        }
        record(0, [("Tp0A", .sensorTemperature, 50), ("PSTR", .sensorPower, 12), ("P123", .sensorPower, 3)])
        for t in [3.0, 6, 9, 12] { record(t, [("PSTR", .sensorPower, 11)]) }
        record(12, [("PSTR", .sensorPower, 11)])
        XCTAssertEqual(session.readings(.sensorPower).first { $0.id == "P123" }?.history.count, 1)
        XCTAssertEqual(session.readings(.sensorPower).first { $0.id == "PSTR" }?.history.count, 5)
        XCTAssertTrue(session.readings(.sensorTemperature).isEmpty)
        record(15, [("PSTR", .sensorPower, 10)])
        XCTAssertEqual(session.readings(.sensorPower).first { $0.id == "P123" }?.history.count, 1)
        record(20, [("PSTR", .sensorPower, 10)])
        XCTAssertEqual(session.readings(.sensorPower).map(\.id), ["PSTR"])
        session.pause()
        record(75, [("Tp0A", .sensorTemperature, 55)])
        XCTAssertTrue(session.readings(.sensorPower).isEmpty)
        XCTAssertEqual(session.readings(.sensorTemperature).first?.history.map(\.value), [50, 55])
        record(700, [("Tp0A", .sensorTemperature, 60)])
        XCTAssertTrue(session.readings(.sensorPower).isEmpty)
        XCTAssertEqual(session.readings(.sensorTemperature).first?.history.map(\.value), [60])
    }

    func testRailVisibilityOnResumeUsesTheLastRealSampleTime() {
        let rails: [(String, MetricKey)] = [("V123", .sensorVoltage), ("I123", .sensorCurrent), ("P123", .sensorPower)]
        let sweep = ModuleSnapshot(module: .sensors, timestamp: time(1), samples: rails.map { key, metric in
            MetricSample(metric: metric, value: 1, timestamp: time(2), labels: ["key": key])
        })
        let fast = ModuleSnapshot(module: .sensors, timestamp: time(16), samples: [
            MetricSample(metric: .sensorTemperature, value: 50, timestamp: time(16), labels: ["key": "Tp0A"])
        ])
        var session = SensorSession()
        session.record(fast, seedingFrom: [sweep, fast], at: time(16))
        for (_, metric) in rails {
            XCTAssertEqual(session.readings(metric).first?.history.map(\.time), [time(2)])
        }

        session.pause()
        session.record(fast, at: time(21.9))
        for (_, metric) in rails {
            XCTAssertEqual(session.readings(metric).first?.history.map(\.time), [time(2)])
        }

        session.pause()
        session.record(fast, seedingFrom: [sweep], at: time(22))
        for (_, metric) in rails { XCTAssertTrue(session.readings(metric).isEmpty) }
        XCTAssertEqual(session.readings(.sensorTemperature).first?.history.count, 1)
    }

    func testFanPercentageUsesReportedMinimumAndMaximum() {
        let fan = FanInfo(id: 1, currentRPM: 3000, minRPM: 1000, maxRPM: 5000, safeRPM: 1500, mode: .auto)
        XCTAssertEqual(fan.rangePercent(at: 3000), 50)
        XCTAssertEqual(fan.rangePercent(at: 0), 0)
        XCTAssertEqual(fan.rangePercent(at: 5500), 100)
        let missing = FanInfo(id: 0, currentRPM: 0, minRPM: 0, maxRPM: 0, safeRPM: 0, mode: .auto)
        XCTAssertNil(missing.rangePercent(at: 0))
    }
}
