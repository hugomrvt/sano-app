import Foundation

/// A single point-in-time reading of one metric series.
public struct MetricSample: Sendable, Codable, Hashable {
    public let metric: MetricKey
    public let value: Double
    public let timestamp: Date
    public let labels: [String: String]

    public init(metric: MetricKey, value: Double, timestamp: Date = .now, labels: [String: String] = [:]) {
        self.metric = metric
        self.value = value
        self.timestamp = timestamp
        self.labels = labels
    }
}
