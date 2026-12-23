import Foundation
import SanoCore

/// Formatting, labelling and reducing for metrics shown in Analytics. Values are
/// rendered with their real physical unit in the language they are handed; the enum
/// stays nonisolated because the alert notifier and the alert / fan panes call it.
enum AnalyticsMetricFormat {

    /// Metrics the user can co-plot. Restricted to keys that a real provider
    /// actually emits — no fabricated series.
    static let selectableKeys: [MetricKey] = [
        .cpuTotalLoad, .gpuUtilization, .sensorTemperature, .sensorFanRPM,
        .netDownBytesPerSec, .memUsed, .batPercent,
    ]

    /// The one series order of the pane: the picker's order, then any other key by id.
    static func ordered(_ selected: Set<MetricKey>) -> [MetricKey] {
        selectableKeys.filter(selected.contains)
            + selected.subtracting(selectableKeys).sorted { $0.rawValue < $1.rawValue }
    }

    // MARK: - Labels

    /// Short label for menus, legends and matrix axes, in `language`.
    static func label(_ key: MetricKey, _ language: AppLanguage) -> String {
        let fr = language == .fr
        switch key {
        case .cpuTotalLoad:       return fr ? "Charge CPU" : "CPU load"
        case .gpuUtilization:     return fr ? "Charge GPU" : "GPU load"
        case .sensorTemperature:  return fr ? "Température" : "Temperature"
        case .sensorFanRPM:       return fr ? "Ventilateur" : "Fan"
        case .netDownBytesPerSec: return fr ? "Réseau ↓" : "Network ↓"
        case .memUsed:            return fr ? "Mémoire" : "Memory"
        case .batPercent:         return fr ? "Batterie" : "Battery"
        default:                  return String(describing: key)
        }
    }

    // MARK: - Values

    /// Format a raw value with its unit, in `language`. `binary` applies the memory
    /// rules to byte counts (1 GB = 1024³), as the Memory pane does.
    static func string(_ value: Double, unit: MetricUnit, binary: Bool = false, language: AppLanguage) -> String {
        let loc = language.locale
        switch unit {
        case .percent:
            // As `PaneFormat.percent`: "59%" in English, "59 %" in French.
            return "\(decimal(value, fraction: 0, locale: loc))\(language == .fr ? "\u{202F}" : "")%"
        case .celsius:
            return "\(decimal(value, fraction: 1, locale: loc)) °C"
        case .rpm:
            return "\(decimal(value, fraction: 0, locale: loc)) \(language == .fr ? "tr/min" : "rpm")"
        case .watts:
            return "\(decimal(value, fraction: 1, locale: loc)) W"
        case .volts:
            return "\(decimal(value, fraction: 2, locale: loc)) V"
        case .amperes:
            return "\(decimal(value, fraction: 2, locale: loc)) A"
        case .megahertz:
            return "\(decimal(value / 1_000, fraction: 2, locale: loc)) GHz"
        case .bytes, .bytesPerSecond:
            // The same splitter as the module panes, so a value reads the same in both.
            let parts = PaneFormat.byteParts(value, binary: binary, language: language)
            return "\(parts.value) \(parts.unit)\(unit == .bytesPerSecond ? "/s" : "")"
        case .seconds:
            return duration(value, language: language)
        case .scalar:
            return decimal(value, fraction: 2, locale: loc)
        }
    }

    /// Convenience: format a value already keyed to a metric, in `language`.
    static func string(_ value: Double, for key: MetricKey, language: AppLanguage) -> String {
        string(value, unit: key.unit, binary: key.module == .memory, language: language)
    }

    /// An incident's triggering value or threshold in the unit its rule kind tested:
    /// the metric's unit for a threshold, a per-minute rate for a derivative, σ for an
    /// anomaly, r for a correlation.
    static func incidentValue(_ value: Double, incident: Incident, language: AppLanguage) -> String {
        switch incident.kind {
        case .threshold:
            string(value, for: incident.metric, language: language)
        case .derivative:
            string(value, for: incident.metric, language: language) + "/min"
        case .anomaly:
            "\(decimal(value, fraction: 1, locale: language.locale)) σ"
        case .correlation:
            "r = \(decimal(value, fraction: 2, locale: language.locale))"
        }
    }

    // MARK: - Reducing

    /// How the labelled readings of one instant (per sensor, per fan, per interface)
    /// become the one value Analytics shows for a metric.
    enum Reducer { case max, sum, avg }

    static func reducer(for key: MetricKey) -> Reducer {
        switch key {
        case .sensorTemperature, .sensorFanRPM: .max           // hottest sensor, fastest fan
        case .netDownBytesPerSec, .netUpBytesPerSec: .sum      // every interface added up
        default: .avg
        }
    }

    /// One value from the readings of one instant; nil when there is none.
    static func reduce(_ values: [Double], for key: MetricKey) -> Double? {
        guard !values.isEmpty else { return nil }
        switch reducer(for: key) {
        case .max: return values.max()
        case .sum: return values.reduce(0, +)
        case .avg: return values.reduce(0, +) / Double(values.count)
        }
    }

    /// One point per timestamp, oldest first. Only `avg` is reduced; `min` and `max`
    /// repeat it, because a sum of per-interface maxima is not a maximum.
    static func reduce(_ points: [AggregatedPoint], for key: MetricKey) -> [AggregatedPoint] {
        Dictionary(grouping: points, by: \.timestamp)
            .compactMap { timestamp, bucket in
                reduce(bucket.map(\.avg), for: key).map {
                    AggregatedPoint(timestamp: timestamp, avg: $0, min: $0, max: $0)
                }
            }
            .sorted { $0.timestamp < $1.timestamp }
    }

    /// What the shown value stands for when a metric has several sources.
    static func reducerNote(_ key: MetricKey, _ language: AppLanguage) -> String? {
        let fr = language == .fr
        switch key {
        case .sensorTemperature:
            return fr ? "Capteur le plus chaud à chaque instant" : "Hottest sensor at each instant"
        case .sensorFanRPM:
            return fr ? "Ventilateur le plus rapide à chaque instant" : "Fastest fan at each instant"
        case .netDownBytesPerSec, .netUpBytesPerSec:
            return fr ? "Somme de toutes les interfaces" : "All interfaces added up"
        default:
            return nil
        }
    }

    // MARK: - Primitives

    /// Locale-aware decimal string with a fixed fraction count, no grouping.
    static func decimal(_ value: Double, fraction: Int, locale: Locale) -> String {
        value.formatted(
            .number
                .locale(locale)
                .precision(.fractionLength(fraction))
                .grouping(.never)
        )
    }

    /// Seconds → compact uptime-style duration, localized day marker (EN "d", FR "j").
    private static func duration(_ seconds: Double, language: AppLanguage) -> String {
        let day = language == .fr ? "j" : "d"
        let total = Int(max(0, seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days) \(day) \(hours) h" }
        if hours > 0 { return "\(hours) h \(minutes) min" }
        return "\(minutes) min"
    }
}
