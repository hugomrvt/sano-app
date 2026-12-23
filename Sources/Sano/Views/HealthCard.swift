import SwiftUI
import SanoCore

/// Battery health: the condition, maximum capacity as a ring with the two mAh figures
/// behind it, then cycles, charge and temperature as rows.
///
/// Unknown is never drawn as zero: without a maximum-capacity reading there is no
/// ring and no bar, only a line saying so; a row whose reading is missing is not built.
struct BatteryHealthCard: View {
    @Environment(\.localization) private var loc
    let snapshot: BatterySnapshot

    var body: some View {
        // Nil when the full-charge or the design capacity is missing. No fallback to the
        // snapshot's computed ratio: it is the same ratio without the guard against a
        // missing full-charge capacity, so it could only add a false 0 %.
        let maxCapacity = snapshot.maxCapacityPercent

        // The dot is the capacity bar's legend key: no dot when the bar is not drawn.
        ChartCard(title: loc[.batteryHealthTitle],
                  accent: maxCapacity == nil ? nil : Theme.Module.onChart(.battery)) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let condition = BatteryCondition(raw: snapshot.healthCondition) {
                    StatusLabel(word(for: condition), systemImage: condition.glyph, tint: condition.tint,
                                style: .chip)
                        .accessibilityLabel(loc.pick("Condition", "État"))
                        .accessibilityValue(word(for: condition))
                }

                if let maxCapacity {
                    capacity(maxCapacity)
                } else {
                    Label(loc.pick("Maximum capacity isn't reported by this Mac.",
                                   "Ce Mac n'indique pas la capacité maximale."),
                          systemImage: "questionmark.circle")
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                rows(capacityKnown: maxCapacity != nil)
            }
        }
    }

    // MARK: Capacity

    private func capacity(_ percent: Int) -> some View {
        let full = snapshot.fullChargeCapacityMAh
        let design = snapshot.designCapacityMAh

        return HStack(alignment: .center, spacing: Theme.Space.xl) {
            // Smaller than the charge ring on purpose: the pane has one hero.
            RadialGauge(value: Double(percent), range: 0...100, centerLabel: "\(percent)",
                        tint: capacityTint(percent), size: 96, caption: "%")
                .accessibilityLabel(loc[.batteryMaxCapacity])
                .accessibilityValue(PaneFormat.percent(Double(percent)))

            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(loc[.batteryMaxCapacity])
                    .font(Theme.Typo.caption)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.Ink.tertiary)
                    .help(loc.pick(
                        "Full-charge capacity compared with the capacity the battery was designed for.",
                        "Capacité à pleine charge comparée à la capacité d'origine de la batterie."))
                Text(PaneFormat.unit(loc.pick("\(grouped(full)) of \(grouped(design))",
                                        "\(grouped(full)) sur \(grouped(design))"), "mAh"))
                    .font(Theme.Typo.body)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.primary)
                // What ageing took is the remainder. The line above carries it for VoiceOver.
                SegmentedBar(
                    segments: [
                        .init(value: Double(full), color: Theme.Module.onChart(.battery)),
                        .init(value: Double(max(design - full, 0)), color: Theme.Ink.quaternary),
                    ],
                    height: 8
                )
                .accessibilityHidden(true)
            }
        }
    }

    /// 80 % and above healthy, 60 % and above ageing, below that service.
    private func capacityTint(_ percent: Int) -> Color {
        switch percent {
        case 80...:   Theme.Semantic.ok
        case 60..<80: Theme.Semantic.warn
        default:      Theme.Semantic.danger
        }
    }

    // MARK: Rows

    private func rows(capacityKnown: Bool) -> some View {
        let highCycles = snapshot.cycleCount > 1000

        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            // The qualifier word says "high"; the glyph only draws the eye to it.
            ValueRow(loc[.batteryCycles], value: grouped(snapshot.cycleCount),
                     detail: highCycles ? loc[.cyclesHigh] : loc[.cyclesNormal],
                     symbol: highCycles ? "exclamationmark.triangle.fill" : nil,
                     symbolTint: Theme.Semantic.warn)
                .help(loc.pick("Sano marks a count above 1,000 cycles as high.",
                               "Sano signale comme élevé un nombre supérieur à 1 000 cycles."))
            // The core reports a missing mAh reading as 0.
            if snapshot.currentChargeMAh > 0 {
                ValueRow(loc[.batteryCurrentCharge], value: PaneFormat.unit(grouped(snapshot.currentChargeMAh), "mAh"))
            }
            if !capacityKnown, snapshot.designCapacityMAh > 0 {
                ValueRow(loc.pick("Design capacity", "Capacité d'origine"),
                         value: PaneFormat.unit(grouped(snapshot.designCapacityMAh), "mAh"))
            }
            if let temperature = snapshot.temperatureCelsius {
                ValueRow(loc[.batteryTemperatureTitle], value: PaneFormat.celsius(temperature))
            }
        }
    }

    private func grouped(_ value: Int) -> String {
        value.formatted(.number.locale(loc.locale))
    }

    private func word(for condition: BatteryCondition) -> String {
        switch condition {
        case .normal:             BatteryHealthCondition.normal.label(in: loc.language)
        case .service(nil):       BatteryHealthCondition.check.label(in: loc.language)
        case .service(let raw?):  raw
        case .other(let raw):     raw
        }
    }
}

// MARK: - Condition

private enum BatteryCondition {
    case normal
    /// Nil: Sano's own heuristic wording, shown localized. A string: macOS's, shown verbatim.
    case service(String?)
    /// A macOS string Sano does not classify: shown verbatim, with no verdict claimed.
    case other(String)

    /// Nil for an unknown condition: no badge is better than a question mark.
    init?(raw: String) {
        let text = raw.lowercased()
        if text.isEmpty || text == "unknown" || text == "inconnue" { return nil }
        if text.contains("normal") {
            self = .normal
        } else if text.contains("vérifier") || text.contains("check") {
            self = .service(nil)
        } else if text.contains("service") || text.contains("replace") {
            self = .service(raw)
        } else {
            self = .other(raw)
        }
    }

    var glyph: String {
        switch self {
        case .normal:  "checkmark.circle.fill"
        case .service: "exclamationmark.triangle.fill"
        case .other:   "info.circle"
        }
    }

    var tint: Color {
        switch self {
        case .normal:  Theme.Semantic.ok
        case .service: Theme.Semantic.warn
        case .other:   Theme.Ink.secondary
        }
    }
}
