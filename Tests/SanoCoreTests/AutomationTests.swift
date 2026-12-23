import XCTest
@testable import SanoCore

final class AutomationTests: XCTestCase {
    func testCommandsAcceptOnlyTheirOwnArguments() {
        for flag in ["--help", "-h", "help"] {
            XCTAssertEqual(AutomationCommand([flag]), .help)
        }
        for command in ["now", "history", "open"] {
            XCTAssertEqual(AutomationCommand([command, "--help"]), .help)
        }
        XCTAssertEqual(AutomationCommand(["now", "--json", "-h"]), .help)
        XCTAssertEqual(AutomationCommand(["history", "memUsed", "--help", "--range", "24h"]), .help)
        XCTAssertEqual(AutomationCommand(["open", "cpu", "--help"]), .help)
        XCTAssertNil(AutomationCommand(["unknown", "--help"]))
        XCTAssertEqual(AutomationCommand(["now"]), .now(json: false))
        XCTAssertEqual(AutomationCommand(["now", "--json"]), .now(json: true))
        for metric in MetricKey.allCases {
            XCTAssertEqual(AutomationCommand(["history", String(describing: metric)]), .history(metric, .hour, json: false))
        }
        for range in [AutomationCommand.HistoryRange.hour, .day, .week, .month] {
            for options in [["--json", "--range", range.rawValue], ["--range", range.rawValue, "--json"]] {
                XCTAssertEqual(AutomationCommand(["history", "memUsed"] + options), .history(.memUsed, range, json: true))
            }
        }
        for route in DetailRoute.allCases {
            guard case .open(let url) = AutomationCommand(["open", route.id]) else {
                return XCTFail("Missing pane \(route.id)")
            }
            XCTAssertEqual(DeepLink(url: url), .pane(route))
        }
        for invalid in [[], ["bad"], ["--help", "--json"], ["now", "cpu"], ["now", "--json", "--json"],
                        ["open"], ["open", "cpu?x"], ["open", "CPU"], ["open", "cpu", "--json"], ["history"],
                        ["history", "cpu"], ["history", "memUsed", "--range"], ["history", "memUsed", "--range", "5m"],
                        ["history", "memUsed", "--json", "--json"], ["history", "memUsed", "--range", "1h", "--range", "7d"]] {
            XCTAssertNil(AutomationCommand(invalid), invalid.joined(separator: " "))
        }
    }

    func testNowOutputPreservesNullsAndOmitsWidgetFields() throws {
        let snapshot = GlanceSnapshot(cpuLoad: 0, cpuHistory: [0], languageCode: "fr")
        let data = try JSONEncoder().encode(NowOutput(snapshot: snapshot))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(fields["cpuLoad"] as? Double, 0)
        XCTAssertEqual(fields["isCharging"] as? Bool, false)
        XCTAssertEqual(fields["schema"] as? Int, 1)
        XCTAssertNotNil(fields["timestamp"])
        for key in ["memoryUsedBytes", "gpuUtilization", "topTemperatureC", "hottestSensor", "topProcesses",
                    "processesSampledAt", "netUpBytesPerSec", "netDownBytesPerSec", "batteryPercent",
                    "hasBattery", "batteryCycles", "batteryHealthPercent"] {
            XCTAssertTrue(fields[key] is NSNull, key)
        }
        XCTAssertNil(fields["cpuHistory"])
        XCTAssertNil(fields["languageCode"])
    }

    func testSnapshotProjectsRankedProcessesNamedSensorAndCurrentReadings() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        func module(_ id: ModuleID, _ samples: [MetricSample]) -> ModuleSnapshot {
            ModuleSnapshot(module: id, timestamp: date, samples: samples)
        }
        let processes = (1...7).map { pid in
            MetricSample(metric: .procCPU, value: Double(pid * 20), labels: ["pid": "\(pid)", "name": "Process \(pid)"])
        }
        let snapshot = SystemMonitorHost.glance(from: [
            .cpu: module(.cpu, [.init(metric: .cpuTotalLoad, value: 23.2)]),
            .memory: module(.memory, [.init(metric: .memUsed, value: 1_610_612_736)]),
            .gpu: module(.gpu, [.init(metric: .gpuUtilization, value: 0), .init(metric: .gpuTemperature, value: 71)]),
            .sensors: module(.sensors, [.init(metric: .sensorTemperature, value: 52, labels: ["key": "TB1T"]),
                                        .init(metric: .sensorTemperature, value: 68, labels: ["key": "Tp0A"])]),
            .network: module(.network, [.init(metric: .netDownBytesPerSec, value: 1000),
                                        .init(metric: .netUpBytesPerSec, value: 50)]),
            .battery: module(.battery, [.init(metric: .batPercent, value: 74), .init(metric: .batMaxCapacityPct, value: 89),
                                        .init(metric: .batCycleCount, value: 240)]),
            .process: module(.process, processes),
        ], now: date)
        XCTAssertEqual(snapshot.hottestSensor?.label, "Tp0A")
        XCTAssertEqual(snapshot.hottestSensor?.value, 68)
        XCTAssertEqual(snapshot.hasBattery, true)
        XCTAssertEqual(snapshot.batteryHealthPercent, 89)
        XCTAssertEqual(snapshot.batteryCycles, 240)
        XCTAssertEqual(snapshot.topProcesses?.map(\.pid), [7, 6, 5, 4, 3])
        XCTAssertEqual(snapshot.processesSampledAt, date)
        XCTAssertEqual(snapshot.commandLineText, """
        CPU 23 %
        Memory used 1.5 GiB
        GPU 0 %
        Hottest temperature 71.0 °C
        Network down 1000 B/s  up 50 B/s
        Battery 74 %
        """)
        let desktop = SystemMonitorHost.glance(from: [.battery: module(.battery, [])])
        XCTAssertTrue(desktop.commandLineText.hasSuffix("\nNo battery"))
        let collecting = SystemMonitorHost.glance(from: [:])
        XCTAssertTrue(collecting.commandLineText.hasSuffix("Battery —"))
        XCTAssertNil(collecting.topProcesses)
    }

    func testGlanceDropsProcessesOnlyAfterTwoMinutes() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let process = ModuleSnapshot(module: .process, timestamp: date, samples: [
            .init(metric: .procCPU, value: 10, labels: ["pid": "7"])
        ])
        let cutoff = SystemMonitorHost.glance(from: [.process: process], now: date.addingTimeInterval(120))
        XCTAssertEqual(cutoff.topProcesses?.first?.pid, 7)
        XCTAssertEqual(cutoff.processesSampledAt, date)

        let stale = SystemMonitorHost.glance(from: [.process: process], now: date.addingTimeInterval(120.001))
        XCTAssertNil(stale.topProcesses)
        XCTAssertNil(stale.processesSampledAt)
    }

    func testLiveReaderRejectsMissingCorruptStaleAndIncompatibleSnapshots() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertNil(SnapshotBridge.readLive(at: url, now: now))
        try Data("invalid".utf8).write(to: url)
        XCTAssertNil(SnapshotBridge.readLive(at: url, now: now))
        let oldPayload = #"{"schema":1,"isCharging":false,"cpuLoad":23,"timestamp":"2023-11-14T22:13:20Z"}"#
        try Data(oldPayload.utf8).write(to: url)
        let live = try XCTUnwrap(SnapshotBridge.readLive(at: url, now: now))
        XCTAssertEqual(live.cpuLoad, 23)
        XCTAssertNil(live.memoryUsedBytes)
        XCTAssertNil(SnapshotBridge.readLive(at: url, now: now.addingTimeInterval(60)))
        XCTAssertNil(SnapshotBridge.readLive(at: url, now: now.addingTimeInterval(-60)))
        try Data(oldPayload.replacingOccurrences(of: #""schema":1"#, with: #""schema":2"#).utf8).write(to: url)
        XCTAssertNil(SnapshotBridge.readLive(at: url, now: now))
    }

    func testNonFiniteReadingsDoNotDropTheLiveSnapshot() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let glance = GlanceSnapshot(batteryPercent: 70, cpuLoad: .nan, netUpBytesPerSec: .infinity,
                                    netDownBytesPerSec: -.infinity, timestamp: now)
        _ = SnapshotBridge.write(glance, automationURL: url, widgetURL: nil)
        let live = try XCTUnwrap(SnapshotBridge.readLive(at: url, now: now))
        XCTAssertEqual(live.batteryPercent, 70)
        XCTAssertTrue(live.cpuLoad?.isNaN == true)
        XCTAssertEqual(live.netUpBytesPerSec, .infinity)
        XCTAssertEqual(live.netDownBytesPerSec, -.infinity)
    }
}
