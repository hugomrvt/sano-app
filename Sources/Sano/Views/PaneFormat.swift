import Foundation
import SanoCore

/// Localization-aware formatting for live values shown in module detail panes.
///
/// Every helper goes through value-type `FormatStyle` calls with an explicit
/// locale — no shared `NumberFormatter` — and reads the same process-wide
/// `Localization` instance injected into the SwiftUI scenes. It only formats real
/// readings handed to it; it never substitutes a placeholder number for missing
/// data (callers gate on `nil` and render the localized collecting state instead).
@MainActor
enum PaneFormat {
    private static var localization: Localization { .shared }
    private static var language: AppLanguage { localization.language }
    private static var locale: Locale { localization.locale }

    /// EN uses a thin space before units; FR uses a narrow non-breaking space.
    private static var unitSeparator: String {
        language == .en ? "\u{2009}" : "\u{202F}"
    }

    static var kilobyteUnit: String { language == .en ? "KB" : "Ko" }
    static var megabyteUnit: String { language == .en ? "MB" : "Mo" }
    static var gigabyteUnit: String { language == .en ? "GB" : "Go" }

    /// Generic decimal, e.g. `1,84`.
    static func decimal(_ value: Double, fraction: Int = 2) -> String {
        value.formatted(.number.precision(.fractionLength(fraction)).locale(locale))
    }

    /// Percentage spacing follows the active language: `18%` / `18 %`.
    static func percent(_ value: Double, fraction: Int = 0) -> String {
        let separator = language == .fr ? "\u{202F}" : ""
        return "\(decimal(value, fraction: fraction))\(separator)%"
    }

    /// Bytes → gigabytes (SI, base 1000), e.g. `12.4 GB` / `12,4 Go`.
    static func gigabytes(_ bytes: Double) -> String {
        "\(decimal(bytes / 1_000_000_000, fraction: 1))\(unitSeparator)\(gigabyteUnit)"
    }

    /// Bytes → megabytes (SI, base 1000), e.g. `512.0 MB` / `512,0 Mo`.
    static func megabytes(_ bytes: Double) -> String {
        "\(decimal(bytes / 1_000_000, fraction: 1))\(unitSeparator)\(megabyteUnit)"
    }

    /// Bytes → kilobytes (SI, base 1000), e.g. `512.0 KB` / `512,0 Ko`.
    static func kilobytes(_ bytes: Double) -> String {
        "\(decimal(bytes / 1_000, fraction: 1))\(unitSeparator)\(kilobyteUnit)"
    }

    /// Adaptive bytes (SI): `957 B`, `12 KB`, `1.4 MB`, `1.2 GB`, `1.25 TB`.
    static func bytes(_ bytes: Double) -> String { joined(byteParts(bytes)) }

    /// Storage, files, transfers, SI, tiers B / KB / MB / GB / TB.
    static func byteParts(_ bytes: Double) -> (value: String, unit: String) {
        byteParts(bytes, binary: false, language: language)
    }

    /// Byte rate, SI: "957 B/s", "12 KB/s", "1.4 MB/s" · "957 o/s", "12 Ko/s", "1,4 Mo/s".
    static func rate(_ bytesPerSecond: Double) -> String { joined(rateParts(bytesPerSecond)) }

    static func rateParts(_ bytesPerSecond: Double) -> (value: String, unit: String) {
        let parts = byteParts(bytesPerSecond)
        return (parts.value, parts.unit + "/s")
    }

    /// Memory, binary (1 GB = 1 073 741 824 bytes), labelled GB / MB like macOS: "64.4 GB", "436 MB".
    static func memory(_ bytes: Double, fraction: Int = 1) -> String {
        joined(memoryParts(bytes, fraction: fraction))
    }

    static func memoryParts(_ bytes: Double, fraction: Int = 1) -> (value: String, unit: String) {
        byteParts(bytes, binary: true, fraction: fraction, language: language)
    }

    /// "61.2 °C" / "61,2 °C".
    static func celsius(_ value: Double, fraction: Int = 1) -> String {
        "\(decimal(value, fraction: fraction))\(unitSeparator)°C"
    }

    /// "18.4 W" / "18,4 W".
    static func watts(_ value: Double, fraction: Int = 1) -> String {
        unit(decimal(value, fraction: fraction), "W")
    }

    /// A formatted number and its unit, with the separator of every unit above.
    static func unit(_ number: String, _ unit: String) -> String { joined((number, unit)) }

    /// Clock time in the app language, so no call site can forget the locale.
    /// The hour cycle is the Mac's, not the app language's: the fixed `en_US` behind
    /// English would otherwise read "2:32 PM" on a Mac set to 24-hour time.
    static func clock(_ date: Date, seconds: Bool = false) -> String {
        var parts = Locale.Components(locale: locale)
        parts.hourCycle = Locale.autoupdatingCurrent.hourCycle
        return date.formatted(Date.FormatStyle(date: .omitted, time: seconds ? .standard : .shortened)
            .locale(Locale(components: parts)))
    }

    private static func joined(_ parts: (value: String, unit: String)) -> String {
        "\(parts.value)\(unitSeparator)\(parts.unit)"
    }

    /// The one byte splitter behind `rate`, `rateParts`, `byteParts`, `bytes`, `memory` and
    /// `memoryParts`. `binary: true` applies the memory rules (base 1024, MB and below
    /// without a fraction digit, GB with `fraction`, no TB tier); `false` the SI rules
    /// (B and KB without a fraction digit, MB and GB with `fraction`, TB with one more).
    /// Nonisolated with an explicit language so `AnalyticsMetricFormat`, which is not
    /// main-actor isolated, can call it. Pane code calls the functions above, not this one.
    nonisolated static func byteParts(_ bytes: Double, binary: Bool, fraction: Int = 1,
                                      language: AppLanguage) -> (value: String, unit: String) {
        let base: Double = binary ? 1024 : 1000
        let units = language == .en ? ["B", "KB", "MB", "GB", "TB"] : ["o", "Ko", "Mo", "Go", "To"]
        // ponytail: the tier comes from the raw value, so 999.96 MB reads "1000.0 MB"
        // for one sample. Pick the tier after rounding if that flicker is ever seen.
        var tier = 0
        var scaled = bytes
        while abs(scaled) >= base, tier < (binary ? 3 : 4) {
            scaled /= base
            tier += 1
        }
        let digits = switch tier {
        case 0, 1: 0
        case 2: binary ? 0 : fraction
        case 3: fraction
        default: fraction + 1
        }
        return (scaled.formatted(.number.precision(.fractionLength(digits)).locale(language.locale)), units[tier])
    }

    /// Megahertz → gigahertz, e.g. `3.40 GHz` / `3,40 GHz`.
    static func gigahertz(_ megahertz: Double) -> String {
        "\(decimal(megahertz / 1000, fraction: 2))\(unitSeparator)GHz"
    }

    /// Seconds → coarse, localized uptime (`4d 6h` / `4 j 6 h`).
    static func uptime(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0).rounded(.down))
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(durationDays(days)) \(durationHours(hours))" }
        if hours > 0 { return "\(durationHours(hours)) \(durationMinutes(minutes))" }
        return durationMinutes(minutes)
    }

    private static func durationDays(_ value: Int) -> String {
        language == .en ? "\(value)d" : "\(value) j"
    }

    private static func durationHours(_ value: Int) -> String {
        language == .en ? "\(value)h" : "\(value) h"
    }

    private static func durationMinutes(_ value: Int) -> String {
        language == .en ? "\(value)min" : "\(value) min"
    }
}

extension Localization {
    /// English first, always: `loc.pick("Filter", "Filtrer")`.
    func pick(_ en: String, _ fr: String) -> String { language.pick(en, fr) }
}
