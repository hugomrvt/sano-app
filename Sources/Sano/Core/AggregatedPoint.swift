import Foundation

/// One aggregated (bucketed) data point returned by a history query.
public struct AggregatedPoint: Sendable, Codable, Identifiable, Hashable {
    public var id: Date { timestamp }
    public let timestamp: Date
    public let avg: Double
    public let min: Double
    public let max: Double
    public let labels: [String: String]

    // Query metadata for gap detection. Keep the persisted/exported point format stable.
    var bucketSeconds: TimeInterval?
    private enum CodingKeys: String, CodingKey { case timestamp, avg, min, max, labels }

    public init(timestamp: Date, avg: Double, min: Double, max: Double, labels: [String: String] = [:]) {
        self.timestamp = timestamp
        self.avg = avg
        self.min = min
        self.max = max
        self.labels = labels
    }

    /// Split chronological query results at label changes and recording gaps.
    /// Interleaved sources each keep their own continuous line.
    public static func runs(_ points: [Self], matching labels: [String: String],
                            bucketSeconds: TimeInterval) -> [[Self]] {
        var runs: [[Self]] = []
        var latest: [[String: String]: Int] = [:]
        for point in points where labels.allSatisfy({ point.labels[$0.key] == $0.value }) {
            if let index = latest[point.labels], let last = runs[index].last,
               point.timestamp.timeIntervalSince(last.timestamp) <= 2 * (last.bucketSeconds ?? bucketSeconds) {
                runs[index].append(point)
            } else {
                latest[point.labels] = runs.count
                runs.append([point])
            }
        }
        return runs
    }
}

/// Supported history export formats. `parquet` (R-PARQUET) is a real, self-contained
/// writer (`ParquetWriter.swift`): PAR1 magic, one row group of PLAIN-encoded
/// DataPageV1 chunks, Thrift-compact `FileMetaData` footer, UNCOMPRESSED codec —
/// readable by pandas/pyarrow and DuckDB.
public enum ExportFormat: String, Sendable, CaseIterable { case csv, json, parquet }
