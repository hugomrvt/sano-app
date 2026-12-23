import Foundation

extension SystemMonitorHost {

    /// Pure projection from the module snapshots to the compact glance payload.
    /// `nonisolated` so it can be unit-tested off the main actor and reused by any
    /// caller; it touches no instance state.
    ///
    /// Mapping:
    /// - battery %: `batPercent` (7000)
    /// - charging:  `batPowerWatts` (7001) > 0
    /// - cpu load:  `cpuTotalLoad` (1000)
    /// - top °C:    max(`sensorTemperature` 6000, `gpuTemperature` 3020, `batTemperature` 7004)
    /// - net up/down: sum over interfaces of `netUpBytesPerSec` (5001) / `netDownBytesPerSec` (5000)
    public nonisolated static func glance(from all: [ModuleID: ModuleSnapshot], now: Date = .now) -> GlanceSnapshot {
        let battery = all[.battery]
        let cpu = all[.cpu]
        let sensors = all[.sensors]
        let gpu = all[.gpu]

        let isCharging = (battery?.value(.batPowerWatts) ?? 0) > 0

        // Highest reported temperature across all SMC sensors, the GPU, and the
        // battery. `nil` only when not a single source reported.
        let temperatures = sensors?.values(.sensorTemperature) ?? []
        let hottest = temperatures.lazy.compactMap { sample in
            sample.labels["key"].map { CapturedReading(metric: .sensorTemperature, value: sample.value, label: $0) }
        }.max { ($0.value, $0.label) < ($1.value, $1.label) }
        let topTemperatureC = [temperatures.lazy.map(\.value).max(), gpu?.value(.gpuTemperature),
                               battery?.value(.batTemperature)].compactMap { $0 }.max()

        // Throughput summed across every interface that reported this tick.
        let netUp = sum(of: .netUpBytesPerSec, in: all[.network])
        let netDown = sum(of: .netDownBytesPerSec, in: all[.network])

        var glance = GlanceSnapshot(
            batteryPercent: battery?.value(.batPercent),
            isCharging: isCharging,
            cpuLoad: cpu?.value(.cpuTotalLoad),
            memoryUsedBytes: all[.memory]?.value(.memUsed),
            topTemperatureC: topTemperatureC,
            netUpBytesPerSec: netUp,
            netDownBytesPerSec: netDown,
            timestamp: now
        )
        glance.gpuUtilization = gpu?.value(.gpuUtilization)
        glance.hottestSensor = hottest
        if let process = all[.process],
           TelemetryFreshness(lastTick: process.timestamp, now: glance.timestamp, staleAfter: 120) == .live {
            glance.topProcesses = Array(captureProcesses(from: process.samples).prefix(5))
            glance.processesSampledAt = process.timestamp
        }
        if let battery {
            glance.hasBattery = glance.batteryPercent != nil
            glance.batteryHealthPercent = battery.value(.batMaxCapacityPct)
            glance.batteryCycles = battery.value(.batCycleCount)
        }
        return glance
    }

    /// Sum of every sample for `key` in `snapshot`, or `nil` when the module is
    /// absent / reported no such samples (so an idle NIC reads as em dash, not 0).
    nonisolated static func sum(of key: MetricKey, in snapshot: ModuleSnapshot?) -> Double? {
        guard let snapshot else { return nil }
        let samples = snapshot.values(key)
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0) { $0 + $1.value }
    }
}
