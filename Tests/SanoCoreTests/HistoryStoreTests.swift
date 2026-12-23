//
//  HistoryStoreTests.swift
//  SanoCoreTests
//
//  Unit tests for the HistoryStore time-series engine: bucketed downsampling
//  (avg / min / max preserved within a bucket), tiered rollup (res 0 → 1 → 2),
//  and CSV / JSON export formatting with ISO-8601 timestamps. Each test runs
//  against a private on-disk SQLite file in the temp dir (the store needs a real
//  sqlite handle) and tears it down afterwards.
//

import SQLite3
import XCTest
@testable import SanoCore

final class HistoryStoreTests: XCTestCase {

    func testReadOnlyConnectionReadsLiveWALAndCannotCreateOrChangeHistory() async throws {
        XCTAssertThrowsError(try HistoryStore(url: dbURL, readOnly: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.deletingLastPathComponent().path))
        let writer = try HistoryStore(url: dbURL)
        let reader = try HistoryStore(url: dbURL, readOnly: true)
        let now = Date.now
        await writer.ingest([sample(.cpuTotalLoad, 42, now)])
        await reader.clear(metric: .cpuTotalLoad)
        let points = await reader.query(metric: .cpuTotalLoad, range: now.addingTimeInterval(-60)...now,
                                        resolution: .fine, now: now)
        XCTAssertEqual(points.map(\.avg), [42])
    }

    func testReadOnlyConnectionReadsAfterWriterQuitsWithoutCreatingSidecars() async throws {
        let now = Date.now
        do {
            let writer = try HistoryStore(url: dbURL)
            await writer.ingest([sample(.cpuTotalLoad, 23, now)])
        }
        // Some macOS SQLite versions retain empty WAL sidecars after closing.
        // Place just the checkpointed database in a fresh directory.
        let directory = dbURL.deletingLastPathComponent().appending(path: "offline")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let offline = directory.appending(path: dbURL.lastPathComponent)
        try FileManager.default.copyItem(at: dbURL, to: offline)
        let reader = try HistoryStore(url: offline, readOnly: true)
        let points = await reader.query(metric: .cpuTotalLoad, range: now.addingTimeInterval(-60)...now,
                                        resolution: .fine, now: now)
        XCTAssertEqual(points.map(\.avg), [23])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [offline.lastPathComponent])
    }

    private var dbURL: URL!

    override func setUp() {
        super.setUp()
        dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-\(UUID().uuidString)/store.sqlite")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dbURL.deletingLastPathComponent())
        super.tearDown()
    }

    /// A retained hour boundary so bucket math is exact.
    private let base = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970 / 3600) * 3600 - 3600)

    private func sample(_ key: MetricKey, _ value: Double, _ ts: Date, labels: [String: String] = [:]) -> MetricSample {
        MetricSample(metric: key, value: value, timestamp: ts, labels: labels)
    }

    // MARK: Range query performance

    func testRangeQueryBenchmark() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SANO_BENCH"] == "1", "Set SANO_BENCH=1 to run the 2M-row benchmark")
        let store = try HistoryStore(url: dbURL)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &handle), SQLITE_OK)
        let db = try XCTUnwrap(handle)
        defer { sqlite3_close(db) }

        // Two million fine rows in capture order, with no precomputed rollups.
        let keys = MetricKey.allCases.prefix(20).map { "(\($0.rawValue))" }.joined(separator: ",")
        let end = Int64(base.timeIntervalSince1970)
        let seed = """
        WITH RECURSIVE ticks(t) AS (VALUES(0) UNION ALL SELECT t+1 FROM ticks WHERE t<99999),
             metrics(m) AS (VALUES \(keys))
        INSERT INTO samples(metric,ts,value,vmin,vmax,labels,res)
        SELECT m, \(end)-99999+t, t%100, t%100, t%100, '', 0 FROM ticks CROSS JOIN metrics;
        """
        XCTAssertEqual(sqlite3_exec(db, seed, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(db)))
        XCTAssertEqual(sqlite3_changes(db), 2_000_000)

        var plan: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "EXPLAIN QUERY PLAN " + HistoryStore.querySQL, -1, &plan, nil), SQLITE_OK)
        defer { sqlite3_finalize(plan) }
        var details = [String]()
        while sqlite3_step(plan) == SQLITE_ROW {
            details.append(String(cString: sqlite3_column_text(plan, 3)))
        }
        XCTAssertTrue(details.contains { $0.contains("ux_samples (metric=? AND res=? AND ts>? AND ts<?)") },
                      details.joined(separator: "\n"))

        let now = base
        @Sendable func measure(hours: Int) async -> Double {
            let range = now.addingTimeInterval(-Double(hours * 3600))...now
            let start = ContinuousClock.now
            let points = await store.query(metric: .memUsed, range: range,
                                           resolution: hours == 1 ? .fine : .medium, now: now)
            let elapsed = start.duration(to: .now)
            XCTAssertEqual(points.count, hours == 1 ? 61 : 289)
            return elapsed.seconds * 1000
        }

        for hours in [1, 24] {
            var times = [Double]()
            for _ in 0..<5 { times.append(await measure(hours: hours)) }
            let median = times.sorted()[2]
            print("HistoryStore \(hours) h median (5 reads): \(median) ms")
            XCTAssertLessThan(median, 100, "\(hours) h median in ms")
        }
        // Hold the writer for both reads so overlap is independent of task scheduling.
        XCTAssertEqual(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        defer { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) }
        async let hour = measure(hours: 1)
        async let day = measure(hours: 24)
        let busy = await (hour, day)
        print("HistoryStore 1 h / 24 h with an active writer: \(busy.0) / \(busy.1) ms")
    }

    // MARK: Downsampling — avg / min / max within a fine bucket

    func testGPUTemperatureExpiresAfterTwoSensorsIntervals() async {
        let readings = [sample(.sensorTemperature, 40, base, labels: ["key": "Tg0f"]),
                        sample(.sensorTemperature, 60, base, labels: ["key": "Tg1f"]),
                        sample(.sensorTemperature, 75, base, labels: ["key": "Tp01"]),
                        sample(.sensorTemperature, 80, base, labels: ["key": "TG0P"])]
        let sensors = SensorsProvider()
        let gpu = GPUProvider(sensors: sensors)
        let fresh = Date.now
        sensors.recordGPUTemperature(in: readings, at: fresh)
        let gpuSamples = await gpu.sample()
        XCTAssertEqual(gpuSamples.filter { $0.metric == .gpuTemperature }, [sample(.gpuTemperature, 50, fresh)])
        sensors.recordGPUTemperature(in: readings, at: base)
        let cutoff = base.addingTimeInterval(2 * sensors.preferredInterval.seconds)
        XCTAssertEqual(sensors.gpuTemperature(at: cutoff), sample(.gpuTemperature, 50, base))
        XCTAssertNil(sensors.gpuTemperature(at: cutoff.addingTimeInterval(0.001)))
        sensors.recordGPUTemperature(in: readings, at: base)
        let stale = await gpu.sample()
        XCTAssertFalse(stale.contains { $0.metric == .gpuTemperature })
        sensors.recordGPUTemperature(in: readings, at: base)
        sensors.recordGPUTemperature(in: Array(readings.suffix(2)), at: base)
        XCTAssertNil(sensors.gpuTemperature(at: base))
    }

    func testPeakAcrossLabelsUsesHottestSensorInEachBucketBeforeAndAfterRollup() async throws {
        let store = try HistoryStore(url: dbURL)
        let second = base.addingTimeInterval(300)
        let range = base...second.addingTimeInterval(299)
        await store.ingest([
            sample(.sensorTemperature, 40, base, labels: ["key": "Tg0f"]),
            sample(.sensorTemperature, 95, base.addingTimeInterval(2), labels: ["key": "Tg0f"]),
            sample(.sensorTemperature, 75, base, labels: ["key": "Tp01"]),
            sample(.sensorTemperature, 50, second, labels: ["key": "Tg0f"]),
            sample(.sensorTemperature, 85, second, labels: ["key": "Tp01"]),
            sample(.gpuTemperature, 55, base),
        ])
        let metrics: [MetricKey] = [.sensorTemperature, .gpuTemperature]
        let raw = await store.queryMany(metrics, range: range, resolution: .medium, peakAcrossLabels: true)
        await store.compact(now: range.upperBound)
        let rolled = await store.queryMany(metrics, range: range, resolution: .medium, peakAcrossLabels: true)
        XCTAssertEqual(raw, rolled)
        let peaks = try XCTUnwrap(rolled[.sensorTemperature])
        XCTAssertEqual(peaks.map(\.timestamp), [base, second])
        XCTAssertEqual(peaks.map(\.avg), [95, 85])
        XCTAssertEqual(peaks.map(\.min), peaks.map(\.max))
        XCTAssertEqual(peaks.map(\.max), peaks.map(\.avg))
        XCTAssertTrue(peaks.allSatisfy { $0.labels.isEmpty })
        XCTAssertEqual(rolled[.gpuTemperature]?.map(\.avg), [55])
    }

    func testQueryAggregatesAvgMinMaxWithinOneBucket() async throws {
        let store = try HistoryStore(url: dbURL)

        // Three samples inside the same 60s fine bucket (base … base+59).
        await store.ingest([
            sample(.cpuTotalLoad, 10, base),
            sample(.cpuTotalLoad, 30, base.addingTimeInterval(20)),
            sample(.cpuTotalLoad, 50, base.addingTimeInterval(40)),
        ])

        let points = await store.query(
            metric: .cpuTotalLoad,
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(120),
            resolution: .fine
        )

        XCTAssertEqual(points.count, 1, "all three fall in one fine bucket")
        let p = try XCTUnwrap(points.first)
        XCTAssertEqual(p.avg, 30, accuracy: 1e-9)   // (10+30+50)/3
        XCTAssertEqual(p.min, 10, accuracy: 1e-9)
        XCTAssertEqual(p.max, 50, accuracy: 1e-9)
    }

    func testQuerySeparatesDistinctBuckets() async throws {
        let store = try HistoryStore(url: dbURL)

        await store.ingest([
            sample(.cpuTotalLoad, 10, base),                          // bucket 0
            sample(.cpuTotalLoad, 20, base.addingTimeInterval(120)),  // bucket +2min
        ])

        let points = await store.query(
            metric: .cpuTotalLoad,
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(300),
            resolution: .fine
        )

        XCTAssertEqual(points.count, 2, "samples 2 minutes apart land in different 60s buckets")
        // ORDER BY bucket ASC.
        XCTAssertEqual(points[0].avg, 10, accuracy: 1e-9)
        XCTAssertEqual(points[1].avg, 20, accuracy: 1e-9)
    }

    func testQueryRespectsTimeRangeBounds() async throws {
        let store = try HistoryStore(url: dbURL)
        await store.ingest([
            sample(.cpuTotalLoad, 5, base.addingTimeInterval(-600)),  // before range
            sample(.cpuTotalLoad, 7, base),                            // inside
        ])

        let points = await store.query(
            metric: .cpuTotalLoad,
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(60),
            resolution: .fine
        )

        XCTAssertEqual(points.count, 1, "out-of-range samples are excluded")
        XCTAssertEqual(try XCTUnwrap(points.first).avg, 7, accuracy: 1e-9)
    }

    func testQueryKeepsLabelledSeriesSeparate() async throws {
        let store = try HistoryStore(url: dbURL)
        // Two interfaces in the same bucket — grouped by labels, so two points.
        await store.ingest([
            sample(.netDownBytesPerSec, 100, base, labels: ["iface": "en0"]),
            sample(.netDownBytesPerSec, 200, base, labels: ["iface": "en1"]),
        ])

        let points = await store.query(
            metric: .netDownBytesPerSec,
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(60),
            resolution: .fine
        )

        XCTAssertEqual(points.count, 2, "distinct labels are not collapsed into one bucket")
        XCTAssertEqual(Set(points.map(\.avg)), [100, 200])
    }

    func testChartRunsFilterLabelsAndBreakAtRecordingGaps() {
        func point(_ offset: TimeInterval, _ core: String, _ cluster: String) -> AggregatedPoint {
            AggregatedPoint(timestamp: base.addingTimeInterval(offset), avg: offset, min: offset, max: offset,
                            labels: ["cluster": cluster, "core": core])
        }
        let points = [point(0, "0", "E"), point(0, "1", "E"), point(0, "2", "P"),
                      point(120, "1", "E"), point(180, "0", "E")]
        let runs = AggregatedPoint.runs(points, matching: ["cluster": "E"], bucketSeconds: 60)
        XCTAssertEqual(runs, [[points[0]], [points[1], points[3]], [points[4]]])
    }

    // MARK: Rollup — res 0 (fine) → 1 (medium) → 2 (coarse), min/avg/max preserved

    func testOverlappingRollupsDoNotChangeBucketAverages() async throws {
        let store = try HistoryStore(url: dbURL)
        let start = base
        let range = start...start.addingTimeInterval(3599)
        await store.ingest([
            sample(.cpuTotalLoad, 10, start.addingTimeInterval(300)),
            sample(.cpuTotalLoad, 10, start.addingTimeInterval(310)),
            sample(.cpuTotalLoad, 10, start.addingTimeInterval(320)),
            sample(.cpuTotalLoad, 90, start.addingTimeInterval(600)),
        ])

        // Before the first rollup even a coarse query can read the fresh samples.
        let fresh = await store.query(metric: .cpuTotalLoad, range: range, resolution: .coarse)
        XCTAssertEqual(fresh.map(\.avg), [30])
        await store.compact(now: range.upperBound)

        let fine = await store.query(metric: .cpuTotalLoad, range: range, resolution: .fine)
        let coarse = await store.query(metric: .cpuTotalLoad, range: range, resolution: .coarse)
        XCTAssertEqual(fine.map(\.avg), [10, 90])
        XCTAssertEqual(coarse.map(\.avg), [50]) // two five-minute averages in the hourly rollup
        XCTAssertEqual(coarse.map(\.min), [10])
        XCTAssertEqual(coarse.map(\.max), [90])

        // A partial hour excludes its hourly row. Prefer the two medium buckets to the four raw samples.
        let partial = start.addingTimeInterval(300)...range.upperBound
        let fallback = await store.query(metric: .cpuTotalLoad, range: partial, resolution: .coarse)
        XCTAssertEqual(fallback.map(\.avg), [50])

        // Short incident replays still see the surviving tier after fine rows expire.
        let later = start.addingTimeInterval(3 * 86_400)
        await store.compact(now: later)
        let retained = await store.query(metric: .cpuTotalLoad, range: range, resolution: .fine, now: later)
        XCTAssertEqual(retained.map(\.avg), [10, 90])
    }

    func testQueryStitchesMediumAndFineAcross48HourCutoff() async throws {
        let store = try HistoryStore(url: dbURL)
        // The cutoff falls inside the five-minute rollup beginning at base.
        let now = base.addingTimeInterval(48 * 3600 + 30)
        let offsets = [-1800, -600, -300, 0, 60, 300, 360]
        await store.ingest(offsets.map { sample(.cpuTotalLoad, Double($0), base.addingTimeInterval(Double($0))) })
        await store.compact(now: now)

        let points = await store.query(metric: .cpuTotalLoad,
                                       range: base.addingTimeInterval(-1800)...base.addingTimeInterval(360),
                                       resolution: .fine, now: now)
        XCTAssertEqual(points.map { $0.timestamp.timeIntervalSince(base) }, [-1800, -600, -300, 0, 300, 360])
        XCTAssertEqual(points.map(\.avg), [-1800, -600, -300, 30, 300, 360])
        XCTAssertEqual(AggregatedPoint.runs(points, matching: [:], bucketSeconds: 60).map(\.count), [1, 5])
    }

    func testCompactRollsUpFineIntoMediumPreservingExtremes() async throws {
        let store = try HistoryStore(url: dbURL)

        // Several fine samples spread across one 5-minute (medium) bucket.
        await store.ingest([
            sample(.cpuTotalLoad, 10, base),
            sample(.cpuTotalLoad, 90, base.addingTimeInterval(60)),
            sample(.cpuTotalLoad, 50, base.addingTimeInterval(180)),
        ])

        await store.compact(now: base.addingTimeInterval(3600))

        // Query at MEDIUM resolution: the rolled-up bucket must keep the true
        // min (10) and max (90) across the whole 5-minute window, not just one tick.
        let points = await store.query(
            metric: .cpuTotalLoad,
            range: base.addingTimeInterval(-600)...base.addingTimeInterval(600),
            resolution: .medium
        )

        XCTAssertFalse(points.isEmpty, "medium-resolution rollup must produce points")
        let mn = points.map(\.min).min() ?? .infinity
        let mx = points.map(\.max).max() ?? -.infinity
        XCTAssertEqual(mn, 10, accuracy: 1e-9, "rollup preserves the bucket minimum")
        XCTAssertEqual(mx, 90, accuracy: 1e-9, "rollup preserves the bucket maximum")
    }

    func testCompactProducesCoarseTier() async throws {
        let store = try HistoryStore(url: dbURL)
        await store.ingest([
            sample(.cpuTotalLoad, 20, base),
            sample(.cpuTotalLoad, 80, base.addingTimeInterval(1800)),  // 30 min later, same hour bucket
        ])

        await store.compact(now: base.addingTimeInterval(86_400))

        let points = await store.query(
            metric: .cpuTotalLoad,
            range: base.addingTimeInterval(-3600)...base.addingTimeInterval(7200),
            resolution: .coarse
        )

        XCTAssertFalse(points.isEmpty, "res 0 → 1 → 2 cascade yields a coarse (1h) tier")
        let mx = points.map(\.max).max() ?? -.infinity
        XCTAssertEqual(mx, 80, accuracy: 1e-9, "coarse rollup still preserves the extreme")
    }

    // MARK: Export — CSV with ISO-8601 timestamps

    func testCSVExportHasHeaderAndISO8601Timestamps() async throws {
        let store = try HistoryStore(url: dbURL)
        await store.ingest([sample(.cpuTotalLoad, 42, base)])

        let url = try await store.export(
            metrics: [.cpuTotalLoad],
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(60),
            format: .csv
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let csv = try String(contentsOf: url, encoding: .utf8)
        let lines = csv.split(separator: "\n").map(String.init)

        XCTAssertEqual(lines.first, "metric,timestamp,avg,min,max,labels")
        XCTAssertGreaterThanOrEqual(lines.count, 2, "header + at least one data row")

        let dataRow = lines[1]
        let cols = dataRow.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(cols[0], String(MetricKey.cpuTotalLoad.rawValue))

        // Column 1 is the ISO-8601 timestamp — must round-trip through the parser.
        let iso = ISO8601DateFormatter()
        XCTAssertNotNil(iso.date(from: cols[1]), "timestamp column must be valid ISO-8601")
    }

    func testCSVExtensionAndAggregatedValue() async throws {
        let store = try HistoryStore(url: dbURL)
        await store.ingest([
            sample(.cpuTotalLoad, 10, base),
            sample(.cpuTotalLoad, 20, base.addingTimeInterval(10)),
        ])

        let url = try await store.export(
            metrics: [.cpuTotalLoad],
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(60),
            format: .csv
        )
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(url.pathExtension, "csv")
        let csv = try String(contentsOf: url, encoding: .utf8)
        // Both samples are in one fine bucket → avg 15.0 appears in the row.
        XCTAssertTrue(csv.contains("15.0"), "exported avg should reflect the bucket aggregate")
    }

    // MARK: Export — JSON with ISO-8601 timestamps, keyed by metric rawValue

    func testJSONExportIsKeyedByMetricAndDecodes() async throws {
        let store = try HistoryStore(url: dbURL)
        await store.ingest([sample(.cpuTotalLoad, 33, base)])

        let url = try await store.export(
            metrics: [.cpuTotalLoad],
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(60),
            format: .json
        )
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(url.pathExtension, "json")

        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([String: [AggregatedPoint]].self, from: data)

        let key = String(MetricKey.cpuTotalLoad.rawValue)
        let series = try XCTUnwrap(decoded[key], "JSON must be keyed by metric rawValue")
        XCTAssertEqual(try XCTUnwrap(series.first).avg, 33, accuracy: 1e-9)
        // The ISO-8601 strategy round-tripped a real Date.
        XCTAssertNotNil(series.first?.timestamp)
    }

    func testJSONExportRawTextUsesISO8601Strings() async throws {
        let store = try HistoryStore(url: dbURL)
        await store.ingest([sample(.cpuTotalLoad, 1, base)])

        let url = try await store.export(
            metrics: [.cpuTotalLoad],
            range: base.addingTimeInterval(-60)...base.addingTimeInterval(60),
            format: .json
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let json = try String(contentsOf: url, encoding: .utf8)
        // ISO-8601 dates serialize with a 'T' separator and trailing 'Z' (UTC).
        XCTAssertTrue(json.contains("T"))
        XCTAssertTrue(json.contains("Z"))
    }

    // MARK: clear()

    func testClearMetricRemovesOnlyThatSeries() async throws {
        let store = try HistoryStore(url: dbURL)
        await store.ingest([
            sample(.cpuTotalLoad, 1, base),
            sample(.memUsed, 2, base),
        ])

        await store.clear(metric: .cpuTotalLoad)

        let range = base.addingTimeInterval(-60)...base.addingTimeInterval(60)
        let cpu = await store.query(metric: .cpuTotalLoad, range: range, resolution: .fine)
        let mem = await store.query(metric: .memUsed, range: range, resolution: .fine)
        XCTAssertTrue(cpu.isEmpty, "cleared metric is gone")
        XCTAssertFalse(mem.isEmpty, "other metric survives a scoped clear")
    }
}
