import Foundation

/// Identifies a top-level monitoring subsystem (one tab / card group in the UI).
public enum ModuleID: String, Sendable, Codable, Hashable, CaseIterable {
    case cpu, memory, gpu, disk, network, sensors, battery
    case process     // top-process tab (deferred, on-demand)
    case power       // Alimentation: CPU/GPU/package watts + per-cluster frequency (IOReport), battery power flow
    case system      // System info + thermal pressure — a static-info pane, NOT a periodic provider
}
