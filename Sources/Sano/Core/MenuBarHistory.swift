import Foundation

/// One minute of scalar glance readings shared by all status items and their panels.
public struct MenuBarHistory {
    public struct Sample {
        public let glance: GlanceSnapshot
        let memory, gpu, diskRead, diskWrite: Double?

        public func value(for module: ModuleID) -> Double? {
            switch module {
            case .cpu: glance.cpuLoad
            case .memory: memory
            case .gpu: gpu
            case .sensors: glance.topTemperatureC
            case .network: glance.netDownBytesPerSec
            case .disk: diskRead
            case .battery: glance.batteryPercent
            default: nil
            }
        }

        public func secondValue(for module: ModuleID) -> Double? {
            switch module {
            case .network: glance.netUpBytesPerSec
            case .disk: diskWrite
            default: nil
            }
        }
    }

    public private(set) var samples: [Sample] = []
    public private(set) var temperatureTrend: [Double] = []

    public init() {}

    public mutating func record(_ glance: GlanceSnapshot, memory: Double? = nil, gpu: Double? = nil,
                                disk: ModuleSnapshot? = nil) -> Bool {
        if let last = samples.last {
            let elapsed = glance.timestamp.timeIntervalSince(last.glance.timestamp)
            guard elapsed >= 2 else { return false }
            if elapsed > 15 { samples.removeAll() } // Break the trace after a sampling gap.
        }
        samples.removeAll { glance.timestamp.timeIntervalSince($0.glance.timestamp) > 60 }
        samples.append(Sample(glance: glance, memory: memory, gpu: gpu,
                              diskRead: SystemMonitorHost.sum(of: .diskReadBytesPerSec, in: disk),
                              diskWrite: SystemMonitorHost.sum(of: .diskWriteBytesPerSec, in: disk)))
        temperatureTrend = samples.compactMap(\.glance.topTemperatureC)
        return true
    }
}
