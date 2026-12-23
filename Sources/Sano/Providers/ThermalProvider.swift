import Foundation

// MARK: - ThermalProvider

/// A ``MetricProvider`` that samples the system's thermal pressure over time.
///
/// Source: `ProcessInfo.processInfo.thermalState` — the PUBLIC, non-privileged
/// thermal-pressure signal Apple exposes (no entitlement, no SMC, no IOKit). It
/// reflects how aggressively the OS is throttling to manage heat, on a coarse
/// 4-level scale shared by every Mac and SoC variant.
///
/// The reading is encoded as a numeric "pressure level" so it can flow through
/// the normal ``MetricSample`` pipeline and be charted as a step series:
///
///   - `nominal`  → `0`
///   - `fair`     → `1`
///   - `serious`  → `2`
///   - `critical` → `4`
///
/// These values mirror `ProcessInfo.ThermalState.rawValue` exactly and match the
/// ``MetricKey/thermalPressure`` contract. `ProcessInfo.ThermalState` is a closed,
/// known enum, so every case is mapped explicitly — there is no "unknown" reading
/// to fabricate; the metric is simply always available on macOS.
///
/// Belongs to the `.system` module. The state is exposed in the static "Système"
/// pane, but unlike the other static system facts it genuinely changes over time,
/// so it is delivered by this lightweight periodic provider rather than the
/// read-once ``SystemInfoService``.
///
/// Concurrency: a stateless value type. `ProcessInfo` is thread-safe and the
/// provider holds no mutable state, so it is trivially `Sendable`.
public struct ThermalProvider: MetricProvider {

    public init() {}

    public var moduleID: ModuleID { .system }

    /// Thermal state changes slowly (driven by sustained load, not transients),
    /// so a relaxed cadence is plenty and keeps us well under the CPU budget.
    /// `SystemMonitor` may clamp this further via the active power context.
    public var preferredInterval: Duration { .seconds(5) }

    /// A single `ProcessInfo` property read — kept in the periodic loop.
    public var isExpensive: Bool { false }

    /// Reads the current thermal state and emits it as a numeric pressure level.
    /// Never throws; `ProcessInfo` always yields a valid state on macOS.
    public func sample() async -> [MetricSample] {
        let level = Self.pressureLevel(for: ProcessInfo.processInfo.thermalState)
        return [MetricSample(metric: .thermalPressure, value: Double(level))]
    }

    /// Map a `ProcessInfo.ThermalState` to its stable numeric pressure level.
    /// Uses `rawValue` (the contract these numbers are defined against) with an
    /// explicit `@unknown default` so a future Apple-added case degrades to the
    /// raw value rather than silently mis-bucketing.
    static func pressureLevel(for state: ProcessInfo.ThermalState) -> Int {
        switch state {
        case .nominal:  return 0
        case .fair:     return 1
        case .serious:  return 2
        case .critical: return 4
        @unknown default: return state.rawValue
        }
    }
}
