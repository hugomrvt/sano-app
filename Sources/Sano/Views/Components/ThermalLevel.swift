import SwiftUI

/// Severity ladder mirroring `ProcessInfo.ThermalState` (nominal/fair/serious/
/// critical), plus `.unknown` for the pre-seed frame. Shared by the three panes
/// that show the macOS thermal state, so they show it the same way.
enum ThermalLevel: Equatable, Sendable {
    case unknown, nominal, fair, serious, critical

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal:  self = .nominal
        case .fair:     self = .fair
        case .serious:  self = .serious
        case .critical: self = .critical
        @unknown default: self = .unknown
        }
    }

    /// For the glyph and chart marks only; text stays in ink.
    var color: Color {
        switch self {
        case .unknown:  Theme.Ink.tertiary
        case .nominal:  Theme.Semantic.ok
        case .fair:     Theme.Semantic.info
        case .serious:  Theme.Semantic.warn
        case .critical: Theme.Semantic.danger
        }
    }

    var symbol: String {
        switch self {
        case .unknown:  "questionmark"
        case .nominal:  "thermometer.low"
        case .fair:     "thermometer.medium"
        case .serious:  "thermometer.high"
        case .critical: "flame.fill"
        }
    }

    @MainActor func label(_ loc: Localization) -> String {
        switch self {
        case .unknown:  loc[.thermalUnknown]
        case .nominal:  loc[.thermalNominal]
        case .fair:     loc[.thermalFair]
        case .serious:  loc[.thermalSerious]
        case .critical: loc[.thermalCritical]
        }
    }

    /// One-line explanation under the headline; sourced from the localized labels
    /// so it stays EN/FR without new deck keys.
    @MainActor func caption(_ loc: Localization) -> String {
        let fr = loc.language == .fr
        switch self {
        case .unknown:
            return fr ? "État thermique en cours de lecture."
                      : "Reading the current thermal state."
        case .nominal:
            return fr ? "Aucune contrainte thermique — pleine performance."
                      : "No thermal constraint — full performance."
        case .fair:
            return fr ? "Légère montée en température, performance préservée."
                      : "Slightly warm, performance unaffected."
        case .serious:
            return fr ? "Le système réduit la performance pour refroidir."
                      : "The system is throttling to cool down."
        case .critical:
            return fr ? "Limitation thermique importante en cours."
                      : "Significant thermal throttling in effect."
        }
    }
}

/// The macOS thermal state as a headline: glyph, word, one explaining sentence.
///
/// `level` is computed by the caller, in a body that re-runs with the telemetry or
/// from the `thermalStateDidChangeNotification` observer: a view that read
/// `ProcessInfo` itself would have no observed dependency and would never refresh.
struct ThermalStateLine: View {
    @Environment(\.localization) private var loc

    let level: ThermalLevel
    /// Caption on its own line under the word (narrow layouts, or inside a tile).
    var stacked = false
    /// The "Thermal pressure" eyebrow; false inside a card that already has that title.
    var showsEyebrow = true

    var body: some View {
        let provenance = loc.pick("Reported by macOS, not derived from a single sensor.",
                                  "Indiqué par macOS, pas déduit d’un seul capteur.")
        let caption = Text("\(level.caption(loc)) \(provenance)")
            .font(Theme.Typo.callout)
            .foregroundStyle(Theme.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if showsEyebrow {
                Text(loc[.thermalPressureHeader])
                    .font(Theme.Typo.caption.weight(.medium))
                    .foregroundStyle(Theme.Ink.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                Image(systemName: level.symbol)
                    .font(Theme.Typo.title)
                    .foregroundStyle(level.color)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)   // the word carries the level
                Text(level.label(loc))
                    .font(Theme.Typo.title)
                    .foregroundStyle(Theme.Ink.primary)
                    .contentTransition(.opacity)
                if !stacked { caption }
            }
            if stacked { caption }
        }
        .sanoAnimation(Theme.Motion.outQuick, value: level)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
