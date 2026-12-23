import SwiftUI
import SanoCore

// Battery pane cards that take a `BatterySnapshot`: the Charge card (the pane's one
// hero) and the Cells card. Real readings only: a missing reading hides its row.
// Motion answers a value change, never a clock, and drops off screen through
// `\.batteryAnimationsLive` (`BatteryMonitor` keeps ticking while the window is hidden).

// MARK: - Charge card

/// The pane's answer: how much charge, in which state, for how long. Charge ring,
/// state word, the time estimate when there is one to give, then the electrical
/// readings as rows.
struct BatteryHeroCard: View {
    @Environment(\.localization) private var loc
    @Environment(\.batteryAnimationsLive) private var animationsLive
    let snapshot: BatterySnapshot
    /// Rows sit beside the ring instead of under it.
    let roomy: Bool

    var body: some View {
        // No title dot: the ring's tint is a state (glyph and word say it too), not a series.
        ChartCard(title: loc[.batteryCharge]) {
            if roomy {
                HStack(alignment: .center, spacing: Theme.Space.xl) {
                    BatteryChargeRing(snapshot: snapshot)
                    state.fixedSize(horizontal: true, vertical: false)
                    Divider()
                    rows.frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    HStack(alignment: .center, spacing: Theme.Space.xl) {
                        BatteryChargeRing(snapshot: snapshot)
                        state
                        Spacer(minLength: 0)
                    }
                    Divider()
                    rows
                }
            }
        }
    }

    // MARK: State and time

    private var state: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: stateGlyph)
                    .font(Theme.Typo.headline)
                    .foregroundStyle(stateColor)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
                Text(stateWord)
                    .font(Theme.Typo.headline)
                    .foregroundStyle(Theme.Ink.primary)
                    .contentTransition(.opacity)
            }

            // A full or idle battery has no countdown: the block is not drawn.
            if let timeCaption {
                VStack(alignment: .leading, spacing: 2) {
                    Text(timeCaption)
                        .font(Theme.Typo.caption)
                        .textCase(.uppercase)
                        .foregroundStyle(Theme.Ink.tertiary)
                    Text(timeValue ?? loc[.timeEstimating])
                        .font(Theme.Typo.title)
                        .monospacedDigit()
                        .foregroundStyle(timeValue == nil ? Theme.Ink.secondary : Theme.Ink.primary)
                        .contentTransition(.numericText())
                        .sanoAnimation(animationsLive ? Theme.Motion.value : nil,
                                       value: snapshot.timeRemainingMinutes)
                }
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
        // On the stack that holds the conditional block, so the block fades with the state.
        .sanoAnimation(animationsLive ? Theme.Motion.outQuick : nil, value: snapshot.statusRank)
    }

    private var stateWord: String {
        switch snapshot.status {
        // The wattage is the Power row a few points away.
        case .charging:           loc.pick("Charging", "En charge")
        case .full:               loc[.heroFull]
        case .pluggedNotCharging: loc[.heroPluggedNotCharging]
        case .onBattery:          loc[.heroOnBattery]
        }
    }

    /// Bolt when charging, plug when externally powered, battery glyph on battery.
    private var stateGlyph: String {
        if snapshot.isCharging { return "bolt.fill" }
        if snapshot.externalConnected { return "powerplug.fill" }
        return "battery.50percent"
    }

    private var stateColor: Color {
        switch snapshot.status {
        case .charging:           Theme.Semantic.info
        case .full:               Theme.Semantic.ok
        case .pluggedNotCharging: Theme.Ink.tertiary
        case .onBattery:          Theme.Module.onChart(.battery)
        }
    }

    private var timeCaption: String? {
        switch snapshot.status {
        case .charging:                  loc.pick("Time to full", "Temps avant pleine charge")
        case .onBattery:                 loc[.batteryTimeRemaining]
        case .full, .pluggedNotCharging: nil
        }
    }

    /// Nil while macOS has no estimate: the caller then shows "estimating…".
    private var timeValue: String? {
        guard let minutes = snapshot.timeRemainingMinutes else { return nil }
        let hours = minutes / 60
        return hours > 0 ? loc.string(.timeHoursMinutes, hours, minutes % 60)
                         : loc.string(.timeMinutes, minutes)
    }

    // MARK: Rows

    private var rows: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Theme.Space.xl)],
                  alignment: .leading, spacing: Theme.Space.s) {
            // The core reports a missing voltage as 0 and may derive power from it:
            // a zero power beside a missing voltage is not a reading.
            if snapshot.voltage > 0 || snapshot.powerWatts != 0 {
                ValueRow(loc[.batteryPower], value: powerSigned(snapshot.powerWatts, fraction: 1, unit: "W"))
                    .help(loc.pick("Positive while charging, negative while discharging.",
                                   "Positive en charge, négative en décharge."))
            }
            if snapshot.voltage > 0 {
                ValueRow(loc[.batteryVoltage],
                         value: PaneFormat.unit(PaneFormat.decimal(snapshot.voltage, fraction: 2), "V"))
            }
            ValueRow(loc[.batteryCurrent], value: powerSigned(snapshot.amperage, fraction: 2, unit: "A"))
            ValueRow(loc[.batterySource], value: sourceText)
            if snapshot.externalConnected, let watts = snapshot.adapterWatts {
                ValueRow(loc[.batteryAdapterPower], value: adapterText(watts))
            }
        }
    }

    private var sourceText: String {
        guard snapshot.externalConnected else { return loc[.batteryBattery] }
        if let name = snapshot.adapterName, !name.isEmpty { return name }
        return loc[.batteryACPower]
    }

    private func adapterText(_ watts: Int) -> String {
        let rating = PaneFormat.unit("\(watts)", "W")
        guard let maker = snapshot.adapterManufacturer, !maker.isEmpty else { return rating }
        return "\(rating) · \(maker)"
    }
}

// MARK: - Charge ring

/// The hero charge indicator: `RadialGauge` with a state-driven tint and the pane's
/// one 40 pt numeral laid over it (the gauge's own centre label stays empty: it is
/// capped at 26 pt).
struct BatteryChargeRing: View {
    @Environment(\.localization) private var loc
    @Environment(\.batteryAnimationsLive) private var animationsLive
    let snapshot: BatterySnapshot

    var body: some View {
        RadialGauge(
            value: Double(snapshot.percent),
            range: 0...100,
            centerLabel: "",
            tint: tint,
            size: 150
        )
        .overlay { centerLabel }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc[.batteryCharge])
        .accessibilityValue(PaneFormat.percent(Double(snapshot.percent)))
    }

    /// Charging is info, full is ok, otherwise the battery hue, dropping to warn at
    /// 40 % and danger at 20 % on battery. The state glyph and word beside the ring
    /// say the same thing, so colour is never the only signal.
    private var tint: Color {
        switch snapshot.status {
        case .charging:           return Theme.Semantic.info
        case .full:               return Theme.Semantic.ok
        case .pluggedNotCharging: return Theme.Module.onChart(.battery)
        case .onBattery:
            switch snapshot.percent {
            case ...20: return Theme.Semantic.danger
            case ...40: return Theme.Semantic.warn
            default:    return Theme.Module.onChart(.battery)
            }
        }
    }

    // ponytail: overlay instead of RadialGauge's own label (foundation 5.7 item 5) because
    // that label is capped at 26 pt; drop this once RadialGauge takes a label font.
    private var centerLabel: some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text("\(snapshot.percent)")
                .font(Theme.Typo.display)
                .tracking(Theme.Tracking.display)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.primary)
                // Same token as the gauge's arc, so numeral and arc land together.
                .contentTransition(.numericText(value: Double(snapshot.percent)))
                .sanoAnimation(animationsLive ? Theme.Motion.value : nil, value: snapshot.percent)
            Text("%")
                .font(.system(size: 16, weight: .regular, design: .rounded))
                .foregroundStyle(Theme.Ink.secondary)
        }
    }
}

// MARK: - Cells card

/// Per-cell pack voltages as bars on a 3.0 to 4.4 V window, plus the balance gap on
/// a fixed 0 to 100 mV scale with a marker at the 60 mV "good" limit. The lowest
/// cell is marked with a glyph and a warn-tinted bar; every value is in ink.
/// Omits itself when the Mac exposes no per-cell data (the common case).
struct BatteryCellsCard: View {
    @Environment(\.localization) private var loc
    let snapshot: BatterySnapshot

    private var accent: Color { Theme.Module.onChart(.battery) }

    private let balanceCeilingMV: Double = 100
    private let goodThresholdMV: Double = 60

    var body: some View {
        if !snapshot.cellVoltagesMV.isEmpty {
            ChartCard(title: loc[.batteryCellsTitle], accent: accent) {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    ForEach(Array(snapshot.cellVoltagesMV.enumerated()), id: \.offset) { index, mv in
                        cellRow(index: index + 1, millivolts: mv)
                    }

                    if let imbalance = snapshot.cellImbalanceMV {
                        Divider()
                        balanceSummary(imbalance)
                    }
                }
            }
        }
    }

    private func cellRow(index: Int, millivolts: Int) -> some View {
        // The lowest cell drives the imbalance.
        let isWeakest = millivolts == snapshot.cellVoltagesMV.min() && (snapshot.cellImbalanceMV ?? 0) > 0

        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.s) {
                if isWeakest {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(Theme.Semantic.warn)
                        .accessibilityLabel(loc.pick("Lowest cell", "Cellule la plus basse"))
                }
                Text(loc.string(.batteryCell, index))
                    .font(Theme.Typo.callout)
                    .foregroundStyle(Theme.Ink.secondary)
                Spacer(minLength: Theme.Space.m)
                Text(PaneFormat.unit(PaneFormat.decimal(Double(millivolts) / 1000, fraction: 3), "V"))
                    .font(Theme.Typo.callout)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.primary)
            }
            ThresholdBar(
                fraction: cellFraction(millivolts),
                tint: isWeakest ? Theme.Semantic.warn : accent,
                height: 6
            )
        }
        .accessibilityElement(children: .combine)
    }

    private func balanceSummary(_ imbalance: Int) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            // The quality word in the sentence carries the verdict; the bar's tint repeats it.
            Text(loc.string(.batteryCellsImbalance, imbalance, qualityLabel(imbalance)))
                .font(Theme.Typo.callout)
                .foregroundStyle(Theme.Ink.primary)
            ThresholdBar(
                fraction: min(Double(imbalance) / balanceCeilingMV, 1),
                tint: balanceColor(imbalance),
                marker: goodThresholdMV / balanceCeilingMV,
                height: 6
            )
        }
        .accessibilityElement(children: .combine)
    }

    /// 3.0 to 4.4 V onto 0…1, with a small floor so a near-empty bar still reads as present.
    private func cellFraction(_ mv: Int) -> Double {
        min(max((Double(mv) - 3000) / (4400 - 3000), 0.04), 1)
    }

    private func qualityLabel(_ mv: Int) -> String {
        switch mv {
        case ...30: loc[.cellsQualityExcellent]
        case ...60: loc[.cellsQualityGood]
        default:    loc[.cellsQualityWatch]
        }
    }

    private func balanceColor(_ mv: Int) -> Color {
        switch mv {
        case ...30: Theme.Semantic.ok
        case ...60: accent
        default:    Theme.Semantic.warn
        }
    }
}

// MARK: - Animation key for the charge status

private extension BatterySnapshot {
    /// `ChargeStatus` is not `Equatable` and the model is not ours to edit: this gives
    /// the state-change animation a value to key on.
    var statusRank: Int {
        switch status {
        case .charging:           0
        case .full:               1
        case .pluggedNotCharging: 2
        case .onBattery:          3
        }
    }
}
