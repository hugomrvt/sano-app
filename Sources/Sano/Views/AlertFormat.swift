import Foundation
import SanoCore

/// Formatting + grouping helpers for the Alerts surface (rule editor + journal).
///
/// Threshold entry is unit-aware: byte-typed metrics (disk free, memory) are
/// entered/edited in GB so the user types "10" not "10737418240"; every other
/// metric uses its raw value directly. Display formatting reuses
/// `AnalyticsMetricFormat` so units flip with the language exactly as the
/// Analytics surface does.
///
/// `@MainActor` because every helper reads the `@MainActor` `Localization`
/// service and is only ever called from the (main-actor) Alerts SwiftUI views.
@MainActor
enum AlertFormat {

    /// One GiB in bytes — the entry unit for byte-typed thresholds.
    private static let giB: Double = 1024 * 1024 * 1024

    // MARK: - Metric grouping (for the editor picker)

    struct MetricGroup {
        let module: ModuleID
        let keys: [MetricKey]
    }

    /// Selectable metrics grouped by module, in sidebar order. Restricted to keys
    /// a real provider continuously emits (no on-demand-only process metrics, no
    /// label-less internal series) so a rule can actually evaluate against the
    /// live stream.
    static let metricGroups: [MetricGroup] = {
        let selectable: [MetricKey] = [
            // CPU
            .cpuTotalLoad, .cpuUserLoad, .cpuSystemLoad, .cpuFrequency,
            // Memory
            .memUsed, .memAvailable, .memSwapUsed,
            // GPU
            .gpuUtilization, .gpuTemperature, .gpuMemoryInUse,
            // Disk
            .diskAvailableBytes, .diskReadBytesPerSec, .diskWriteBytesPerSec,
            // Network
            .netDownBytesPerSec, .netUpBytesPerSec,
            // Sensors
            .sensorTemperature, .sensorFanRPM, .sensorPower,
            // Battery
            .batPercent, .batTemperature, .batPowerWatts,
        ]
        let order: [ModuleID] = [.cpu, .memory, .gpu, .disk, .network, .sensors, .battery]
        return order.compactMap { module in
            let keys = selectable.filter { $0.module == module }
            return keys.isEmpty ? nil : MetricGroup(module: module, keys: keys)
        }
    }()

    // MARK: - Labels

    /// Localized module name for the editor picker sections.
    static func moduleName(_ module: ModuleID, _ loc: Localization) -> String {
        switch module {
        case .cpu:     loc[.moduleCPU]
        case .memory:  loc[.moduleMemory]
        case .gpu:     loc[.moduleGPU]
        case .disk:    loc[.moduleDisk]
        case .network: loc[.moduleNetwork]
        case .sensors: loc[.moduleSensors]
        case .battery: loc[.moduleBattery]
        case .process: loc[.moduleProcess]
        case .power:   loc[.modulePower]
        case .system:  loc[.moduleSystem]
        }
    }

    /// A human metric label for the editor. Reuses the Analytics labels where they
    /// exist, otherwise derives a readable name from the key + unit so every
    /// selectable metric reads cleanly without inventing new loc keys.
    static func metricLabel(_ key: MetricKey, _ loc: Localization) -> String {
        let lang = loc.language
        switch key {
        case .cpuTotalLoad, .gpuUtilization, .sensorTemperature, .sensorFanRPM,
             .netDownBytesPerSec, .memUsed, .batPercent:
            return AnalyticsMetricFormat.label(key, lang)
        case .cpuUserLoad:        return lang == .fr ? "Charge CPU (utilisateur)" : "CPU load (user)"
        case .cpuSystemLoad:      return lang == .fr ? "Charge CPU (système)" : "CPU load (system)"
        case .cpuFrequency:       return lang == .fr ? "Fréquence CPU" : "CPU frequency"
        case .memAvailable:       return lang == .fr ? "Mémoire disponible" : "Memory available"
        case .memSwapUsed:        return lang == .fr ? "Swap utilisé" : "Swap used"
        case .gpuTemperature:     return lang == .fr ? "Température GPU" : "GPU temperature"
        case .gpuMemoryInUse:     return lang == .fr ? "Mémoire graphique utilisée" : "Graphics memory in use"
        case .diskAvailableBytes: return lang == .fr ? "Espace disque libre" : "Disk free"
        case .diskReadBytesPerSec:  return lang == .fr ? "Disque ↓ (lecture)" : "Disk read"
        case .diskWriteBytesPerSec: return lang == .fr ? "Disque ↑ (écriture)" : "Disk write"
        case .netUpBytesPerSec:   return lang == .fr ? "Réseau ↑" : "Network ↑"
        case .sensorPower:        return lang == .fr ? "Puissance" : "Power"
        case .batTemperature:     return lang == .fr ? "Température batterie" : "Battery temperature"
        case .batPowerWatts:      return lang == .fr ? "Puissance batterie" : "Battery power"
        default:                  return AnalyticsMetricFormat.label(key, lang)
        }
    }

    /// The unit suffix shown next to the threshold field. Byte-typed metrics show
    /// "GB"/"Go" since they are entered in gigabytes.
    static func unitLabel(_ key: MetricKey, _ loc: Localization) -> String {
        switch key.unit {
        case .percent:        return "%"
        case .celsius:        return "°C"
        case .rpm:            return loc.language == .fr ? "tr/min" : "rpm"
        case .watts:          return "W"
        case .volts:          return "V"
        case .amperes:        return "A"
        case .megahertz:      return "MHz"
        case .bytes:          return loc.language == .fr ? "Go" : "GB"
        case .bytesPerSecond: return loc.language == .fr ? "Mo/s" : "MB/s"
        case .seconds:        return "s"
        case .scalar:         return ""
        }
    }

    // MARK: - Threshold entry / parse (unit-aware)

    /// Convert a stored raw threshold to the value shown in the editor field:
    /// bytes → GiB, bytes/s → MiB/s, everything else unchanged.
    static func thresholdEntry(_ raw: Double, _ key: MetricKey) -> String {
        let shown: Double
        switch key.unit {
        case .bytes:          shown = raw / giB
        case .bytesPerSecond: shown = raw / (1024 * 1024)
        default:              shown = raw
        }
        // Trim trailing zeros for a clean field ("10" not "10.000").
        if shown == shown.rounded() {
            return String(Int(shown))
        }
        return String(shown)
    }

    /// Parse the editor field back to a raw threshold in the metric's native unit.
    /// Accepts both '.' and ',' decimal separators regardless of locale so entry is
    /// forgiving. Returns `nil` for non-numeric / empty input.
    static func parseThreshold(_ text: String, for key: MetricKey, locale: Locale) -> Double? {
        let normalized = text
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        guard !normalized.isEmpty, let entered = Double(normalized) else { return nil }
        switch key.unit {
        case .bytes:          return entered * giB
        case .bytesPerSecond: return entered * (1024 * 1024)
        default:              return entered
        }
    }

    // MARK: - Condition summary (rule row)

    /// One-line human summary of a rule: "Temperature > 90 °C · hold 30 s · cooldown 5 min".
    /// Advanced kinds swap the value phrase for what they actually test:
    /// "Δ Memory used > 100 MB/min", "Total load anomaly > 3 σ",
    /// "Total load ↔ Temperature r > 0.9".
    static func condition(_ rule: AlertRule, _ loc: Localization) -> String {
        let metric = metricLabel(rule.metric, loc)
        let fr = loc.language == .fr
        var parts: [String]
        switch rule.kind {
        case .threshold:
            let value = AnalyticsMetricFormat.string(rule.threshold, for: rule.metric, language: loc.language)
            parts = ["\(metric) \(rule.op.rawValue) \(value)"]
        case .derivative:
            let value = AnalyticsMetricFormat.string(rule.threshold, for: rule.metric, language: loc.language)
            parts = ["Δ \(metric) \(rule.op.rawValue) \(value)/min"]
        case .anomaly:
            let anomaly = fr ? "anomalie" : "anomaly"
            parts = ["\(metric) \(anomaly) \(rule.op.rawValue) \(Self.plain(rule.threshold, loc)) σ"]
        case .correlation:
            let secondary = rule.secondaryMetric.map { metricLabel($0, loc) } ?? "?"
            parts = ["\(metric) ↔ \(secondary) · r \(rule.op.rawValue) \(Self.plain(rule.threshold, loc))"]
        }
        if rule.durationSeconds > 0 {
            parts.append("\(loc[.alertsHoldFor].lowercased()) \(compactSeconds(rule.durationSeconds, loc))")
        }
        if rule.cooldownSeconds > 0 {
            parts.append("\(loc[.alertsRuleCooldown].lowercased()) \(compactSeconds(rule.cooldownSeconds, loc))")
        }
        return parts.joined(separator: " · ")
    }

    /// Trim-trailing-zero rendering for unitless thresholds (σ, r).
    private static func plain(_ value: Double, _ loc: Localization) -> String {
        value == value.rounded() ? String(Int(value))
            : AnalyticsMetricFormat.decimal(value, fraction: 2, locale: loc.locale)
    }

    /// Compact "30 s" / "5 min" / "1 h": the one duration wording of the Alerts surface
    /// (condition summaries, network summaries, steppers).
    static func compactSeconds(_ seconds: Double, _ loc: Localization) -> String {
        let s = Int(seconds.rounded())
        if s >= 3600, s % 3600 == 0 { return "\(s / 3600) h" }
        if s >= 60, s % 60 == 0 { return "\(s / 60) min" }
        return loc.string(.alertsDurationSeconds, s)
    }

    // MARK: - Dates

    /// Short absolute timestamp for the journal ("14:32" today, "Jun 24 14:32"
    /// otherwise). The time goes through `PaneFormat.clock`, so it follows the Mac's
    /// hour cycle like every other clock time in the app.
    static func firedAt(_ date: Date, _ loc: Localization) -> String {
        let time = PaneFormat.clock(date)
        guard !Calendar.current.isDateInToday(date) else { return time }
        return date.formatted(.dateTime.month(.abbreviated).day().locale(loc.locale)) + " " + time
    }

    // MARK: - Live state

    /// The reading the engine tests for a threshold rule: the worst series in the
    /// operator's direction (mirrors `AlertEngine.triggeringSample`). nil without a sample.
    static func liveValue(_ values: [Double], op: AlertOperator) -> Double? {
        switch op {
        case .greaterThan, .greaterThanOrEqual: values.max()
        case .lessThan, .lessThanOrEqual:       values.min()
        }
    }

    /// The operator in words, for VoiceOver (the visible form stays the symbol).
    static func operatorSpoken(_ op: AlertOperator, _ loc: Localization) -> String {
        switch op {
        case .greaterThan:        loc.pick("Greater than", "Supérieur à")
        case .greaterThanOrEqual: loc.pick("Greater than or equal to", "Supérieur ou égal à")
        case .lessThan:           loc.pick("Less than", "Inférieur à")
        case .lessThanOrEqual:    loc.pick("Less than or equal to", "Inférieur ou égal à")
        }
    }

    /// The pane's status line: how many rules can fire right now, and the last time one did.
    static func statusLine(active: Int, total: Int, last: Date?, _ loc: Localization) -> String {
        let fired = last.map { firedAt($0, loc) }
        return loc.pick(
            "Active rules: \(active) of \(total) · " + (fired.map { "last incident \($0)" } ?? "no incidents recorded"),
            "Règles actives : \(active) sur \(total) · " + (fired.map { "dernier incident : \($0)" } ?? "aucun incident enregistré"))
    }
}
