import Foundation

/// The minimal, at-a-glance system summary shared from the app to the WidgetKit
/// appex across the App Group container.
///
/// Lives in `SanoCore` (pure Foundation) so the app and the appex import the
/// *identical* `Codable` type — there is no second, drifting definition. Every
/// telemetry field is optional: a freshly-launched monitor, a sensor that never
/// reports, or an unprovisioned container all degrade to `nil`, and the widget
/// renders an em dash rather than a wrong number.
public struct GlanceSnapshot: Codable, Sendable, Equatable {

    /// Bumped whenever the wire format changes incompatibly. The reader discards
    /// any payload whose `schema` does not match and falls back to missing readings,
    /// so a stale writer can never feed garbage into a newer widget.
    public static let schemaVersion = 1

    public var schema: Int
    public var batteryPercent: Double?       // 0...100
    public var isCharging: Bool
    public var cpuLoad: Double?              // raw cpuTotalLoad (percent)
    public var memoryUsedBytes: Double?
    public var cpuHistory: [Double]?         // recent readings, oldest first
    public var languageCode: String?         // app preference, absent for system language
    public var topTemperatureC: Double?      // max(sensor, gpu, battery) in °C
    public var netUpBytesPerSec: Double?
    public var netDownBytesPerSec: Double?
    public var timestamp: Date

    // Additive fields: older widgets ignore them and older payloads decode with nils.
    public var gpuUtilization: Double?
    public var hottestSensor: CapturedReading?
    public var topProcesses: [CapturedProcess]?
    public var processesSampledAt: Date?
    public var hasBattery: Bool?
    public var batteryHealthPercent: Double?
    public var batteryCycles: Double?

    public init(schema: Int = GlanceSnapshot.schemaVersion,
                batteryPercent: Double? = nil,
                isCharging: Bool = false,
                cpuLoad: Double? = nil,
                memoryUsedBytes: Double? = nil,
                cpuHistory: [Double]? = nil,
                languageCode: String? = nil,
                topTemperatureC: Double? = nil,
                netUpBytesPerSec: Double? = nil,
                netDownBytesPerSec: Double? = nil,
                timestamp: Date = .now) {
        self.schema = schema
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.cpuLoad = cpuLoad
        self.memoryUsedBytes = memoryUsedBytes
        self.cpuHistory = cpuHistory
        self.languageCode = languageCode
        self.topTemperatureC = topTemperatureC
        self.netUpBytesPerSec = netUpBytesPerSec
        self.netDownBytesPerSec = netDownBytesPerSec
        self.timestamp = timestamp
    }

    public enum WidgetSize: Int, Sendable {
        case small = 1, medium = 2, large = 4
    }

    public var staleDate: Date { timestamp.addingTimeInterval(2 * 60) }

    /// Compare with the last requested timeline so small changes can accumulate.
    func shouldReloadWidget(since previous: GlanceSnapshot?) -> Bool {
        guard let previous else { return true }
        let elapsed = timestamp.timeIntervalSince(previous.timestamp)
        if elapsed >= 5 * 60 { return true }
        // Bound reloads even when a busy CPU repeatedly crosses the threshold.
        guard elapsed >= 60 else { return false }

        func changed(_ current: Double?, _ old: Double?, by threshold: Double) -> Bool {
            guard let current, let old else { return current != old }
            return abs(current - old) >= threshold
        }
        return changed(cpuLoad, previous.cpuLoad, by: 10)
            // ponytail: integer tenth keeps the threshold exact whatever the RAM size.
            || changed(memoryUsedBytes, previous.memoryUsedBytes, by: Double(ProcessInfo.processInfo.physicalMemory / 10))
            || changed(topTemperatureC, previous.topTemperatureC, by: 5)
            || changed(batteryPercent, previous.batteryPercent, by: 5)
    }

    public func widgetModules(primary: ModuleID, size: WidgetSize) -> [ModuleID] {
        let primary: ModuleID = primary == .battery && batteryPercent == nil ? .cpu : primary
        let companions: [ModuleID] = [.cpu, .memory, .sensors, .battery, .network]
        let available = companions.filter {
            $0 != primary && ($0 != .battery || batteryPercent != nil)
        }
        return Array(([primary] + available).prefix(size.rawValue))
    }

    public func widgetLocale(systemLanguage: String? = Locale.preferredLanguages.first) -> Locale {
        if let languageCode, ["en", "fr"].contains(languageCode) { return Locale(identifier: languageCode) }
        return Locale(identifier: systemLanguage?.lowercased().hasPrefix("fr") == true ? "fr" : "en")
    }

    /// Sample data is reserved for widget gallery previews.
    public static let placeholder = GlanceSnapshot(
        batteryPercent: 76,
        isCharging: true,
        cpuLoad: 18,
        memoryUsedBytes: 8_589_934_592,
        cpuHistory: [15, 20, 12, 16, 29, 22, 18],
        topTemperatureC: 41,
        netUpBytesPerSec: 128_000,
        netDownBytesPerSec: 1_024_000,
        timestamp: .now
    )
}
