import XCTest
import SanoCore
@testable import SanoApp

final class PresentationTests: XCTestCase {
    func testAnalyticsSeriesReductionAndOrder() {
        let t = Date(timeIntervalSinceReferenceDate: 0)
        let pair = [AggregatedPoint(timestamp: t, avg: 40, min: 30, max: 50, labels: ["s": "a"]),
                    AggregatedPoint(timestamp: t, avg: 60, min: 55, max: 90, labels: ["s": "b"])]
        func averages(_ key: MetricKey) -> [Double] { AnalyticsMetricFormat.reduce(pair, for: key).map(\.avg) }
        XCTAssertEqual(averages(.sensorTemperature), [60])
        XCTAssertEqual(averages(.netDownBytesPerSec), [100])
        XCTAssertEqual(averages(.cpuTotalLoad), [50])
        XCTAssertEqual(AnalyticsMetricFormat.reduce(pair, for: .netDownBytesPerSec).first?.max, 100)
        XCTAssertNil(AnalyticsMetricFormat.reduce([Double](), for: .cpuTotalLoad))
        let later = AggregatedPoint(timestamp: t.addingTimeInterval(60), avg: 1, min: 1, max: 1)
        XCTAssertEqual(AnalyticsMetricFormat.reduce([later] + pair, for: .cpuTotalLoad).map(\.timestamp), [t, later.timestamp])
        XCTAssertEqual(AnalyticsMetricFormat.ordered([.batPercent, .cpuUserLoad, .cpuTotalLoad]), [.cpuTotalLoad, .batPercent, .cpuUserLoad])
    }

    func testActivityGridBucketsByDayAndHour() throws {
        let cal = Calendar.current
        let today = try XCTUnwrap(cal.date(from: DateComponents(year: 2025, month: 1, day: 15)))
        let yesterday = try XCTUnwrap(cal.date(byAdding: .day, value: -1, to: today))
        func at(_ day: Date, _ hour: Int, _ value: Double) throws -> AggregatedPoint {
            let time = try XCTUnwrap(cal.date(bySettingHour: hour, minute: 10, second: 0, of: day))
            return AggregatedPoint(timestamp: time, avg: value, min: value, max: value)
        }
        let now = try XCTUnwrap(cal.date(bySettingHour: 23, minute: 0, second: 0, of: today))
        let grid = try ActivityGrid.build(from: [at(yesterday, 1, 10), at(yesterday, 1, 30),
                                                  at(yesterday, 2, 40), at(today, 1, 60)], span: .week, now: now)
        XCTAssertEqual(grid.days.count, 7)
        XCTAssertEqual(Array(grid.days.suffix(2)), [yesterday, today])
        XCTAssertEqual(grid.value(col: 5, hour: 1), 20)
        XCTAssertEqual(grid.value(col: 5, hour: 2), 40)
        XCTAssertEqual(grid.value(col: 6, hour: 1), 60)
        XCTAssertNil(grid.value(col: 6, hour: 2))
        XCTAssertEqual(Array(grid.hourMeans.prefix(3)), [nil, 40, 40])
        XCTAssertEqual(grid.observedMin, 20)
        XCTAssertEqual(grid.observedMax, 60)
        XCTAssertTrue(grid.isPlottable)
    }

    func testByteUnitsAndRounding() {
        func split(_ bytes: Double, binary: Bool = false, fraction: Int = 1, in language: AppLanguage = .en) -> String {
            let parts = PaneFormat.byteParts(bytes, binary: binary, fraction: fraction, language: language)
            return "\(parts.value) \(parts.unit)"
        }
        XCTAssertEqual(split(0), "0 B")
        XCTAssertEqual(split(957), "957 B")
        XCTAssertEqual(split(12_400), "12 KB")
        XCTAssertEqual(split(872_000), "872 KB")
        XCTAssertEqual(split(872_000, in: .fr), "872 Ko")
        XCTAssertEqual(split(1_400_000), "1.4 MB")
        XCTAssertEqual(split(1_500_000, in: .fr), "1,5 Mo")
        XCTAssertEqual(split(2_500_000_000_000), "2.50 TB")
        XCTAssertEqual(split(103_079_215_104, binary: true, fraction: 0), "96 GB")
        XCTAssertEqual(split(69_148_971_827, binary: true), "64.4 GB")
        XCTAssertEqual(split(457_179_136, binary: true), "436 MB")
    }

    func testPaneLayoutBoundaries() {
        func metrics(_ width: CGFloat) -> PaneMetrics { PaneMetrics(detail: CGSize(width: width, height: 600)) }
        XCTAssertEqual(metrics(500).width, 460)
        XCTAssertEqual(metrics(500).widthClass, .compact)
        XCTAssertEqual(metrics(892).width, 852)
        XCTAssertEqual(metrics(892).widthClass, .regular)
        XCTAssertEqual(metrics(1572).width, 1440)
        XCTAssertEqual(metrics(1572).widthClass, .wide)
        XCTAssertEqual(metrics(20).width, 0)
        XCTAssertEqual(PaneWidth(779.5), .compact)
        XCTAssertEqual(PaneWidth(780), .regular)
        XCTAssertEqual(PaneWidth(1180), .wide)
        XCTAssertLessThan(PaneWidth.compact, .regular)
        XCTAssertLessThan(PaneWidth.regular, .wide)
        XCTAssertTrue(metrics(820).fitsSecondary())
        XCTAssertFalse(metrics(819).fitsSecondary())
        XCTAssertTrue(metrics(1096).fitsSecondary(340, minPrimary: 700))
        XCTAssertFalse(metrics(1095).fitsSecondary(340, minPrimary: 700))
    }

    func testThermalPressureRunsEndAtChangesAndGaps() {
        let t = Date(timeIntervalSinceReferenceDate: 0)
        func point(_ offset: TimeInterval, _ pressure: Double) -> AggregatedPoint {
            AggregatedPoint(timestamp: t.addingTimeInterval(offset), avg: pressure, min: pressure, max: pressure)
        }
        let changed = SystemThermalRun.runs(from: [point(0, 0), point(60, 0), point(660, 2)])
        XCTAssertEqual(changed.map(\.level), [.nominal, .serious])
        XCTAssertEqual(changed.first?.end, t.addingTimeInterval(120))
        XCTAssertEqual(SystemThermalRun.runs(from: [point(0, 0), point(600, 0)]).count, 2)
        XCTAssertTrue(SystemThermalRun.runs(from: []).isEmpty)
    }
}
