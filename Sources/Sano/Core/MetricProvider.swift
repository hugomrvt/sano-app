import Foundation

/// A source of one module's metrics. Implementations gather samples from the OS
/// and never throw — an API failure degrades gracefully to an empty array.
public protocol MetricProvider: Sendable {
    var moduleID: ModuleID { get }
    var preferredInterval: Duration { get }
    var isExpensive: Bool { get }          // true => excluded from periodic loop, on-demand only
    func warmUp() async                    // one-time prep (SMC #KEY enumeration, NWPathMonitor subscribe)
    func sample() async -> [MetricSample]  // never throws; API failure => [] (graceful degradation)
}

public extension MetricProvider {
    var isExpensive: Bool { false }
    func warmUp() async {}
}
