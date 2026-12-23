//
//  SnapshotBridgeTests.swift
//  SanoCoreTests
//
//  Tests for the app ↔ widget glance transport: `GlanceSnapshot` Codable
//  round-trip over the bridge's ISO-8601 wire format, optional-field
//  degradation, and the bridge's never-throws read contract — empty
//  fallback without an App Group and live round-trips to both destinations.
//

import XCTest
@testable import SanoCore

final class SnapshotBridgeTests: XCTestCase {

    // Whole seconds: ISO-8601 encoding drops sub-second precision.
    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeSnapshot() -> GlanceSnapshot {
        GlanceSnapshot(batteryPercent: 55,
                       isCharging: false,
                       cpuLoad: 33.5,
                       memoryUsedBytes: 8_000_000_000,
                       cpuHistory: [10, 20, 33.5],
                       languageCode: "fr",
                       topTemperatureC: 61,
                       netUpBytesPerSec: 12_000,
                       netDownBytesPerSec: 340_000,
                       timestamp: t0)
    }

    func testGlanceSnapshotRoundTripsThroughISO8601JSON() throws {
        let snapshot = makeSnapshot()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(GlanceSnapshot.self, from: try encoder.encode(snapshot))
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.schema, GlanceSnapshot.schemaVersion)
    }

    func testMissingTelemetryFieldsDecodeToNil() throws {
        // A minimal payload — every telemetry field absent must degrade to nil,
        // not fail the decode (the widget renders an em dash for nil).
        let json = """
        { "schema": \(GlanceSnapshot.schemaVersion),
          "isCharging": true,
          "timestamp": "2023-11-14T22:13:20Z" }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(GlanceSnapshot.self, from: Data(json.utf8))
        XCTAssertNil(decoded.batteryPercent)
        XCTAssertNil(decoded.cpuLoad)
        XCTAssertNil(decoded.memoryUsedBytes)
        XCTAssertNil(decoded.cpuHistory)
        XCTAssertNil(decoded.languageCode)
        XCTAssertNil(decoded.topTemperatureC)
        XCTAssertNil(decoded.netUpBytesPerSec)
        XCTAssertNil(decoded.netDownBytesPerSec)
        XCTAssertTrue(decoded.isCharging)
        XCTAssertEqual(decoded.timestamp, t0)
    }

    func testWidgetFamiliesKeepSelectedMetricFirstAndOmitAbsentCompanionBattery() {
        let desktop = GlanceSnapshot()
        let sizes: [(GlanceSnapshot.WidgetSize, Int)] = [(.small, 1), (.medium, 2), (.large, 4)]
        for primary in [ModuleID.cpu, .memory, .sensors, .battery, .network] {
            for (size, count) in sizes {
                let modules = desktop.widgetModules(primary: primary, size: size)
                XCTAssertEqual(modules.first, primary == .battery ? .cpu : primary)
                XCTAssertEqual(Set(modules).count, count)
                XCTAssertEqual(modules.count, count)
                XCTAssertFalse(modules.contains(.battery))
            }
        }
        XCTAssertTrue(makeSnapshot().widgetModules(primary: .cpu, size: .large).contains(.battery))
        XCTAssertEqual(makeSnapshot().widgetModules(primary: .battery, size: .small), [.battery])
    }

    func testWidgetReloadCadenceAndMeaningfulChanges() {
        let last = makeSnapshot()
        var next = last
        XCTAssertTrue(next.shouldReloadWidget(since: nil))
        next.timestamp = t0.addingTimeInterval(299)
        next.cpuLoad! += 9
        next.batteryPercent! -= 4
        next.topTemperatureC! += 4
        XCTAssertFalse(next.shouldReloadWidget(since: last))
        next.timestamp = t0.addingTimeInterval(300)
        XCTAssertTrue(next.shouldReloadWidget(since: last))

        let changes: [(WritableKeyPath<GlanceSnapshot, Double?>, Double)] = [
            (\.cpuLoad, -10), (\.memoryUsedBytes, Double(ProcessInfo.processInfo.physicalMemory / 10)),
            (\.topTemperatureC, 5), (\.batteryPercent, -5)
        ]
        for (field, delta) in changes {
            next = last
            next[keyPath: field]! += delta
            next.timestamp = t0.addingTimeInterval(59)
            XCTAssertFalse(next.shouldReloadWidget(since: last))
            next.timestamp = t0.addingTimeInterval(60)
            XCTAssertTrue(next.shouldReloadWidget(since: last))
        }
    }

    @MainActor
    func testWidgetCPUHistorySamplesTenMinutesAndDropsOldReadingsAfterSleep() {
        let host = SystemMonitorHost()
        var history: [Double] = []
        for second in 0...600 {
            let now = t0.addingTimeInterval(Double(second))
            let cpu = MetricSample(metric: .cpuTotalLoad, value: Double(second), timestamp: now)
            history = host.updateWidgetCPUHistory(with: cpu, now: now)
        }
        XCTAssertEqual(history, stride(from: 20, through: 600, by: 20).map(Double.init))
        let cached = MetricSample(metric: .cpuTotalLoad, value: 30, timestamp: t0)
        XCTAssertTrue(host.updateWidgetCPUHistory(with: cached, now: t0.addingTimeInterval(1201)).isEmpty)
    }

    func testWidgetLanguagePrefersSavedChoiceThenSystemThenEnglish() {
        XCTAssertEqual(GlanceSnapshot(languageCode: "en").widgetLocale(systemLanguage: "fr-CA").identifier, "en")
        XCTAssertEqual(GlanceSnapshot(languageCode: "fr").widgetLocale(systemLanguage: "en-US").identifier, "fr")
        XCTAssertEqual(GlanceSnapshot().widgetLocale(systemLanguage: "fr-CA").identifier, "fr")
        XCTAssertEqual(GlanceSnapshot().widgetLocale(systemLanguage: "de-DE").identifier, "en")
    }

    func testAutomationAndWidgetPublishIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let automation = directory.appending(path: "Sano/glance.json")
        let widget = directory.appending(path: "glance.json")
        let snapshot = makeSnapshot()
        XCTAssertFalse(SnapshotBridge.write(snapshot, automationURL: automation, widgetURL: nil))
        XCTAssertEqual(SnapshotBridge.readLive(at: automation, now: t0), snapshot)
        XCTAssertEqual(SnapshotBridge.read(at: nil), GlanceSnapshot(timestamp: .distantPast))

        XCTAssertTrue(SnapshotBridge.write(snapshot, automationURL: automation, widgetURL: widget))
        XCTAssertEqual(try Data(contentsOf: widget), try Data(contentsOf: automation))
        let failures = Diagnostics.shared.snapshot().failures[.glanceBridge]?.count ?? 0
        XCTAssertTrue(SnapshotBridge.write(snapshot, automationURL: directory, widgetURL: widget))
        XCTAssertTrue(SnapshotBridge.write(snapshot, automationURL: directory, widgetURL: widget))
        XCTAssertEqual(Diagnostics.shared.snapshot().failures[.glanceBridge]?.count, failures + 1)
        XCTAssertEqual(SnapshotBridge.read(at: widget), snapshot)
    }

    func testMissingCorruptAndIncompatiblePayloadsAreStale() throws {
        var future = makeSnapshot()
        future.schema = GlanceSnapshot.schemaVersion + 1
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for data in [nil, Data("invalid".utf8), try encoder.encode(future)] {
            try data?.write(to: url)
            let snapshot = SnapshotBridge.read(at: url)
            XCTAssertEqual(snapshot.timestamp, .distantPast)
            XCTAssertLessThan(snapshot.staleDate, t0)
        }
        XCTAssertEqual(makeSnapshot().staleDate, t0.addingTimeInterval(120))
    }
}
