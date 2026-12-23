import Foundation
import SQLite3

/// Generalized time-series store backed by system SQLite3 (WAL). Persists any
/// `MetricSample` and serves tiered, bucketed aggregate queries. The write
/// connection is confined to the actor. Queries use independent WAL snapshots.
public actor HistoryStore {
    public enum StoreError: Error, Sendable { case open, prepare, export }

    // Confined to the actor; `nonisolated(unsafe)` only so `deinit` can close it.
    nonisolated(unsafe) private var db: OpaquePointer?
    private let retention: RetentionPolicy = .default
    private let url: URL

    public init(url: URL, readOnly: Bool = false) throws {
        self.url = url
        let handle: OpaquePointer
        if readOnly {
            handle = try Self.openReadOnly(url.resolvingSymlinksInPath())
        } else {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            handle = try Self.open(url.path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 5000)
        if !readOnly { try Self.configure(handle) }
    }

    private static func open(_ path: String, flags: Int32) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw StoreError.open
        }
        return handle
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private static func openReadOnly(_ url: URL) throws -> OpaquePointer {
        let uri = url.absoluteString + "?mode=ro"
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        func hasJournal() -> Bool {
            FileManager.default.fileExists(atPath: url.path + "-wal")
                || FileManager.default.fileExists(atPath: url.path + "-journal")
        }
        // Avoid creating sidecars for a checkpointed database. If a writer races
        // the open, discard the immutable handle and let SQLite do its locking.
        var before = stat(), after = stat()
        if !hasJournal(), stat(url.path, &before) == 0,
           let handle = try? open(uri + "&immutable=1", flags: flags) {
            // SQLite defers reading the file until the first query.
            if (try? exec(handle, "SELECT count(*) FROM sqlite_master")) != nil,
               stat(url.path, &after) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
               before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
               before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec, !hasJournal() {
                return handle
            }
            sqlite3_close(handle)
        }
        return try open(uri, flags: flags)
    }

    // MARK: Ingest
    public func ingest(_ samples: [MetricSample]) async {
        guard let db, !samples.isEmpty else { return }
        // A failed BEGIN degrades to per-row autocommit — still correct, so keep going.
        if (try? Self.exec(db, "BEGIN IMMEDIATE;")) == nil {
            Diagnostics.shared.report(.history, "ingest: BEGIN failed (\(Self.errmsg(db)))")
        }
        let sql = "INSERT OR REPLACE INTO samples(metric,ts,value,vmin,vmax,labels,res) VALUES(?,?,?,?,?,?,0);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            Diagnostics.shared.report(.history, "ingest: prepare failed (\(Self.errmsg(db)))")
            try? Self.exec(db, "ROLLBACK;")
            return
        }
        defer { sqlite3_finalize(stmt) }
        var stepFailures = 0
        for sample in samples {
            sqlite3_reset(stmt)
            sqlite3_bind_int(stmt, 1, sample.metric.rawValue)
            sqlite3_bind_int64(stmt, 2, Int64(sample.timestamp.timeIntervalSince1970))
            sqlite3_bind_double(stmt, 3, sample.value)
            sqlite3_bind_double(stmt, 4, sample.value)
            sqlite3_bind_double(stmt, 5, sample.value)
            sqlite3_bind_text(stmt, 6, encodeLabels(sample.labels), -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) != SQLITE_DONE { stepFailures += 1 }
        }
        if stepFailures > 0 {
            Diagnostics.shared.report(.history, "ingest: \(stepFailures)/\(samples.count) rows failed (\(Self.errmsg(db)))")
        }
        if (try? Self.exec(db, "COMMIT;")) == nil {
            Diagnostics.shared.report(.history, "ingest: COMMIT failed (\(Self.errmsg(db)))")
        }
    }

    // MARK: Query
    static let querySQL = """
    SELECT (ts/?)*? AS bucket, AVG(value), MIN(vmin), MAX(vmax), labels
    FROM samples WHERE metric=? AND ts>=? AND ts<=? AND res=?
    GROUP BY bucket, labels ORDER BY bucket, labels;
    """

    private static let queryMaxSQL = """
    SELECT (ts/?)*? AS bucket, MAX(vmax), MAX(vmax), MAX(vmax), ''
    FROM samples WHERE metric=? AND ts>=? AND ts<=? AND res=?
    GROUP BY bucket ORDER BY bucket;
    """

    public nonisolated func query(metric: MetricKey, range: ClosedRange<Date>, resolution: Resolution,
                                  now: Date = .now) async -> [AggregatedPoint] {
        await queryMany([metric], range: range, resolution: resolution, now: now)[metric] ?? []
    }

    @concurrent
    public nonisolated func queryMany(_ metrics: [MetricKey], range: ClosedRange<Date>, resolution: Resolution? = nil,
                                      now: Date = .now, peakAcrossLabels: Bool = false) async -> [MetricKey: [AggregatedPoint]] {
        let resolution = resolution ?? Resolution.best(for: range)
        let tiers = retention.tiers
        guard !metrics.isEmpty, let requested = tiers.firstIndex(where: { $0.resolution == resolution }) else { return [:] }
        // All metrics and tiers share one WAL snapshot even if a rollup commits mid-read.
        guard let db = try? Self.openReadOnly(url.resolvingSymlinksInPath()) else { return [:] }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5000)
        guard (try? Self.exec(db, "BEGIN;")) != nil else { return [:] }
        defer { try? Self.exec(db, "ROLLBACK;") }
        var stmt: OpaquePointer?
        let sql = peakAcrossLabels ? Self.queryMaxSQL : Self.querySQL
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }

        var out: [MetricKey: [AggregatedPoint]] = [:]
        for metric in metrics {
            sqlite3_reset(stmt)
            sqlite3_bind_int(stmt, 3, metric.rawValue)
            out[metric] = readBuckets(stmt, range: range, requested: requested, now: now)
        }
        return out
    }

    private nonisolated func readBuckets(_ stmt: OpaquePointer, range: ClosedRange<Date>, requested: Int,
                                         now: Date) -> [AggregatedPoint] {
        let tiers = retention.tiers
        let lo = Int64(range.lowerBound.timeIntervalSince1970)
        var hi = Int64(range.upperBound.timeIntervalSince1970)
        let nowTs = Int64(now.timeIntervalSince1970)

        var segments: [[AggregatedPoint]] = []
        for i in requested..<tiers.count {
            let cutoff = nowTs - tiers[i].retentionSeconds
            guard hi >= cutoff else { continue }
            var lower = max(lo, cutoff)
            if lo < cutoff, i + 1 < tiers.count {
                // A rollup spans its entire bucket. Give the boundary bucket to
                // the older tier if its timestamp is inside the requested window.
                let step = tiers[i + 1].bucketSeconds
                if cutoff / step * step >= lo { lower = (cutoff + step - 1) / step * step }
            }

            var segment: [AggregatedPoint] = []
            var next = lower
            // A new store (or the tail since the last rollup) may only have finer rows.
            for source in tiers[...i].reversed() {
                let start = max(next, nowTs - source.retentionSeconds)
                guard start <= hi else { break }
                let bucket = max(tiers[requested].bucketSeconds, source.bucketSeconds)
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, bucket)
                sqlite3_bind_int64(stmt, 2, bucket)
                sqlite3_bind_int64(stmt, 4, start)
                sqlite3_bind_int64(stmt, 5, hi)
                sqlite3_bind_int(stmt, 6, source.resolution.rawValue)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let ts = sqlite3_column_int64(stmt, 0)
                    let labels = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                    var point = AggregatedPoint(timestamp: Date(timeIntervalSince1970: TimeInterval(ts)),
                                                avg: sqlite3_column_double(stmt, 1), min: sqlite3_column_double(stmt, 2),
                                                max: sqlite3_column_double(stmt, 3), labels: decodeLabels(labels))
                    point.bucketSeconds = TimeInterval(bucket)
                    segment.append(point)
                    next = ts + bucket
                }
            }
            segments.append(segment)
            if lower == lo { break }
            hi = min(hi, lower - 1)
        }
        return segments.reversed().flatMap { $0 }
    }

    // MARK: Export
    public func export(metrics: [MetricKey], range: ClosedRange<Date>, format: ExportFormat) async throws -> URL {
        let res = Resolution.best(for: range)
        let data = await queryMany(metrics, range: range, resolution: res)
        let fileName = "sano-export-\(Int(Date.now.timeIntervalSince1970)).\(format.rawValue)"
        let outURL = FileManager.default.temporaryDirectory.appending(path: fileName)

        switch format {
        case .json:
            var dict: [String: [AggregatedPoint]] = [:]
            for (key, value) in data { dict[String(key.rawValue)] = value }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let encoded = try? encoder.encode(dict) else { throw StoreError.export }
            try encoded.write(to: outURL, options: .atomic)
        case .csv:
            let iso = ISO8601DateFormatter()
            var lines = ["metric,timestamp,avg,min,max,labels"]
            for (key, points) in data.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                for p in points {
                    let labels = encodeLabels(p.labels).replacingOccurrences(of: ",", with: ";")
                    lines.append("\(key.rawValue),\(iso.string(from: p.timestamp)),\(p.avg),\(p.min),\(p.max),\(labels)")
                }
            }
            guard let encoded = lines.joined(separator: "\n").data(using: .utf8) else { throw StoreError.export }
            try encoded.write(to: outURL, options: .atomic)
        case .parquet:
            // R-PARQUET: a real, self-contained Parquet file (PAR1 magic, one row
            // group of PLAIN-encoded DataPageV1 chunks, Thrift-compact FileMetaData
            // footer, UNCOMPRESSED codec). Columns mirror the CSV export so the data
            // is complete: metric INT32, ts INT64, avg/min/max DOUBLE, labels UTF8.
            // Round-trips through pandas/pyarrow and DuckDB. See ParquetWriter.swift.
            var rows: [ParquetWriter.Row] = []
            for (key, points) in data.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                for p in points {
                    rows.append(ParquetWriter.Row(
                        metric: key.rawValue,
                        ts: Int64(p.timestamp.timeIntervalSince1970),
                        avg: p.avg, min: p.min, max: p.max,
                        labels: encodeLabels(p.labels)))
                }
            }
            try ParquetWriter.write(rows: rows).write(to: outURL, options: .atomic)
        }
        return outURL
    }

    // MARK: Annotations (R-ANNOT)

    /// Add (or replace) a manual timeline note.
    public func addAnnotation(_ annotation: TimelineAnnotation) async {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO annotations(id,ts,text) VALUES(?,?,?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            Diagnostics.shared.report(.history, "annotation insert: prepare failed (\(Self.errmsg(db)))")
            return
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, annotation.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 2, Int64(annotation.date.timeIntervalSince1970))
        sqlite3_bind_text(stmt, 3, annotation.text, -1, SQLITE_TRANSIENT)
        if sqlite3_step(stmt) != SQLITE_DONE {
            Diagnostics.shared.report(.history, "annotation insert failed (\(Self.errmsg(db)))")
        }
    }

    /// All notes inside `range`, oldest first.
    public func annotations(in range: ClosedRange<Date>) async -> [TimelineAnnotation] {
        guard let db else { return [] }
        let sql = "SELECT id,ts,text FROM annotations WHERE ts>=? AND ts<=? ORDER BY ts ASC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(range.lowerBound.timeIntervalSince1970))
        sqlite3_bind_int64(stmt, 2, Int64(range.upperBound.timeIntervalSince1970))
        var out: [TimelineAnnotation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idText = sqlite3_column_text(stmt, 0),
                  let id = UUID(uuidString: String(cString: idText)) else { continue }
            let ts = sqlite3_column_int64(stmt, 1)
            let text = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            out.append(TimelineAnnotation(id: id,
                                          date: Date(timeIntervalSince1970: TimeInterval(ts)),
                                          text: text))
        }
        return out
    }

    /// Delete one note by id.
    public func deleteAnnotation(id: UUID) async {
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM annotations WHERE id=?;", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_step(stmt)
    }

    // MARK: Maintenance
    public func compact(now: Date = .now) async {
        guard let db else { return }
        rollup(db, to: .medium)
        rollup(db, to: .coarse)
        rollup(db, to: .archive)
        let nowTs = Int64(now.timeIntervalSince1970)
        for tier in retention.tiers {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM samples WHERE res=? AND ts<?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, tier.resolution.rawValue)
                sqlite3_bind_int64(stmt, 2, nowTs - tier.retentionSeconds)
                if sqlite3_step(stmt) != SQLITE_DONE {
                    Diagnostics.shared.report(.history, "compact: purge res=\(tier.resolution.rawValue) failed (\(Self.errmsg(db)))")
                }
            } else {
                Diagnostics.shared.report(.history, "compact: prepare failed (\(Self.errmsg(db)))")
            }
            sqlite3_finalize(stmt)
        }
    }

    public func clear(metric: MetricKey?) async {
        guard let db else { return }
        if let metric {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM samples WHERE metric=?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, metric.rawValue)
                sqlite3_step(stmt)
            }
            sqlite3_finalize(stmt)
        } else {
            try? Self.exec(db, "DELETE FROM samples;")
        }
    }

    // MARK: Private helpers
    private func rollup(_ db: OpaquePointer, to resolution: Resolution) {
        guard let tier = retention.tiers.first(where: { $0.resolution == resolution }) else { return }
        let from = Resolution(rawValue: resolution.rawValue - 1) ?? .fine
        let bucket = tier.bucketSeconds
        let sql = """
        INSERT OR REPLACE INTO samples(metric,ts,value,vmin,vmax,labels,res)
        SELECT metric, (ts/?)*?, AVG(value), MIN(vmin), MAX(vmax), labels, ?
        FROM samples WHERE res=? GROUP BY metric, (ts/?), labels;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            Diagnostics.shared.report(.history, "rollup(res=\(resolution.rawValue)): prepare failed (\(Self.errmsg(db)))")
            sqlite3_finalize(stmt)
            return
        }
        sqlite3_bind_int64(stmt, 1, bucket)
        sqlite3_bind_int64(stmt, 2, bucket)
        sqlite3_bind_int(stmt, 3, resolution.rawValue)
        sqlite3_bind_int(stmt, 4, from.rawValue)
        sqlite3_bind_int64(stmt, 5, bucket)
        if sqlite3_step(stmt) != SQLITE_DONE {
            Diagnostics.shared.report(.history, "rollup(res=\(resolution.rawValue)): step failed (\(Self.errmsg(db)))")
        }
        sqlite3_finalize(stmt)
    }

    private static func errmsg(_ db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }

    private static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            sqlite3_free(err)
            throw StoreError.prepare
        }
    }

    private static func configure(_ db: OpaquePointer) throws {
        try exec(db, "PRAGMA journal_mode=WAL;")
        try exec(db, "PRAGMA synchronous=NORMAL;")
        try exec(db, """
        CREATE TABLE IF NOT EXISTS samples(
            metric INTEGER NOT NULL, ts INTEGER NOT NULL, value REAL NOT NULL,
            vmin REAL NOT NULL, vmax REAL NOT NULL,
            labels TEXT NOT NULL DEFAULT '', res INTEGER NOT NULL);
        """)
        try exec(db, "CREATE UNIQUE INDEX IF NOT EXISTS ux_samples ON samples(metric,res,ts,labels);")
        // Manual timeline notes (R-ANNOT). Tiny, so no index beyond the PK.
        try exec(db, """
        CREATE TABLE IF NOT EXISTS annotations(
            id TEXT PRIMARY KEY, ts INTEGER NOT NULL, text TEXT NOT NULL);
        """)
    }
}
