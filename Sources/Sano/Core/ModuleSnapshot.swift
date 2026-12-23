import Foundation

/// The latest live readings for one module, delivered to view models.
public struct ModuleSnapshot: Sendable, Identifiable {
    public var id: ModuleID { module }
    public let module: ModuleID
    public let timestamp: Date
    public let samples: [MetricSample]

    public init(module: ModuleID, timestamp: Date, samples: [MetricSample]) {
        self.module = module
        self.timestamp = timestamp
        self.samples = samples
    }

    /// First value for `key`, if present.
    public func value(_ key: MetricKey) -> Double? { samples.first { $0.metric == key }?.value }

    /// All samples for `key` (e.g. per-core load, per-interface throughput).
    public func values(_ key: MetricKey) -> [MetricSample] { samples.filter { $0.metric == key } }
}
