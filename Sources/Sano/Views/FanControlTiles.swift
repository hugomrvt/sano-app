import SwiftUI
import SanoCore

// MARK: - Fan gauge tile

/// One fan: its speed as a share of the maximum, who is driving it, and only the
/// facts that are real on this Mac (a row whose reading is missing is not built).
struct FanGaugeTile: View {
    @Environment(\.localization) private var loc

    let fan: FanInfo
    /// What the cooling engine wants for this fan, when it wants anything.
    let desired: FanTarget?
    /// Fan control is not unlocked: `desired` is a preview, nothing is commanded.
    let locked: Bool
    /// Ring beside the facts (a single fan in a wide slot) instead of above them.
    let horizontal: Bool

    /// How hard the fan works within its commandable band (idle = ok, near max = danger).
    private var tint: Color {
        let span = max(fan.maxRPM - fan.effectiveFloor, 1)
        return loadHeat((fan.currentRPM - fan.effectiveFloor) / span)
    }

    private var title: String { loc.string(.fanLabel, fan.id + 1) }
    private var unit: String { loc.pick("RPM", "tr/min") }
    private var previewWord: String { loc.pick("preview", "aperçu") }

    var body: some View {
        let layout = horizontal
            ? AnyLayout(HStackLayout(spacing: Theme.Space.l))
            : AnyLayout(VStackLayout(spacing: Theme.Space.m))
        GroupBox {
            layout {
                speed
                VStack(spacing: Theme.Space.xs) { facts }
            }
            .frame(maxWidth: .infinity)
        } label: {
            HStack {
                Text(title)
                    .font(Theme.Typo.callout)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.Ink.primary)
                Spacer(minLength: Theme.Space.s)
                FanModeBadge(mode: fan.mode)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spokenValue)
    }

    @ViewBuilder
    private var speed: some View {
        let figure = grouped(fan.currentRPM)
        if fan.maxRPM > 0 {
            // From 0, so the arc is the share of maximum speed and is never empty
            // while the fan spins.
            RadialGauge(value: fan.currentRPM, range: 0...fan.maxRPM, centerLabel: figure,
                        tint: tint, size: 112, caption: unit)
        } else {
            // The SMC did not report this fan's maximum: a ring would invent its share.
            VStack(spacing: 1) {
                Text(figure)
                    .font(Theme.Typo.figure)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.primary)
                Text(unit)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
    }

    @ViewBuilder
    private var facts: some View {
        if fan.maxRPM > fan.effectiveFloor {
            fact(loc.pick("Range", "Plage"), "\(grouped(fan.effectiveFloor))–\(rpmText(fan.maxRPM))")
        }
        // The key reads 0 where the firmware has no separate safe floor: not a fact.
        if fan.safeRPM > 0, fan.safeRPM != fan.minRPM {
            fact(loc[.fanSafeRPM], rpmText(fan.safeRPM))
        }
        if let target = fan.targetRPM {
            fact(loc[.fanTargetRPM], rpmText(target))
        }
        if let desired {
            fact(loc[.fanDesiredRPM], rpmText(desired.rpm), valueColor: Theme.Ink.primary,
                 note: locked ? previewWord : nil)
                .help(locked ? loc.pick("What the cooling rules would command. Not applied while fan control is locked.",
                                        "Ce que les règles de refroidissement commanderaient. Non appliqué tant que le contrôle est verrouillé.") : "")
        }
    }

    private func fact(_ label: String, _ value: String, valueColor: Color = Theme.Ink.secondary,
                      note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(Theme.Ink.tertiary)
            Spacer(minLength: Theme.Space.s)
            VStack(alignment: .trailing, spacing: 1) {
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(valueColor)
                if let note {
                    Text(note)
                        .font(Theme.Typo.caption2)
                        .foregroundStyle(Theme.Ink.tertiary)
                }
            }
        }
        .font(Theme.Typo.caption)
    }

    private var spokenValue: String {
        var parts = [rpmText(fan.currentRPM), fanModeLabel(fan.mode, loc)]
        if fan.maxRPM > fan.effectiveFloor {
            parts.append(loc.pick("range \(grouped(fan.effectiveFloor)) to \(rpmText(fan.maxRPM))",
                                  "plage de \(grouped(fan.effectiveFloor)) à \(rpmText(fan.maxRPM))"))
        }
        if let target = fan.targetRPM {
            parts.append("\(loc[.fanTargetRPM]) \(rpmText(target))")
        }
        if let desired {
            let wants = "\(loc[.fanDesiredRPM]) \(rpmText(desired.rpm))"
            parts.append(locked ? "\(wants) (\(previewWord))" : wants)
        }
        return parts.joined(separator: ", ")
    }

    private func grouped(_ rpm: Double) -> String {
        Int(rpm.rounded()).formatted(.number.locale(loc.locale))
    }

    private func rpmText(_ rpm: Double) -> String {
        loc.string(.fanRPMUnit, Int(rpm.rounded()))
    }
}

@MainActor
private func fanModeLabel(_ mode: FanMode, _ loc: Localization) -> String {
    switch mode {
    case .auto:   loc[.fanModeAuto]
    case .manual: loc[.fanModeManual]
    case .curve:  loc[.fanModeCurve]
    }
}

/// Who is driving a fan: glyph plus word, the word in ink.
private struct FanModeBadge: View {
    @Environment(\.localization) private var loc
    let mode: FanMode

    var body: some View {
        StatusLabel(fanModeLabel(mode, loc), systemImage: symbol, tint: tint)
            .help(help)
    }

    private var symbol: String {
        switch mode {
        case .auto: "a.circle"
        case .manual: "hand.raised"
        case .curve: "chart.xyaxis.line"
        }
    }

    private var tint: Color {
        switch mode {
        case .auto:   Theme.Semantic.info
        case .manual: Theme.Semantic.warn
        case .curve:  Theme.Semantic.brand
        }
    }

    private var help: String {
        switch mode {
        case .auto:   loc.pick("The firmware controls this fan.", "Le firmware contrôle ce ventilateur.")
        case .manual: loc.pick("Sano is commanding this fan.", "Sano commande ce ventilateur.")
        case .curve:  loc.pick("A cooling rule is driving this fan.", "Une règle de refroidissement pilote ce ventilateur.")
        }
    }
}

// MARK: - Cooling-rule row

/// One cooling rule: its switch, then a row button that opens the editor. The same
/// actions are in the context menu, so nothing depends on opening the sheet.
struct FanRuleRow: View {
    @Environment(\.localization) private var loc

    let rule: CoolingRule
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Toggle("", isOn: Binding(get: { rule.enabled }, set: { onToggle($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(rule.name)

            Button(action: onEdit) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: Theme.Space.s) {
                        Text(rule.name)
                            .font(Theme.Typo.body)
                            .fontWeight(.medium)
                            .foregroundStyle(rule.enabled ? Theme.Ink.primary : Theme.Ink.tertiary)
                        if rule.enabled {
                            FanRuleConditionTag(rule: rule)
                        }
                    }
                    Text(FanRuleFormat.condition(rule, loc))
                        .font(Theme.Typo.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.tertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(VerreRowButtonStyle())
        }
        .contextMenu {
            Button(loc.pick("Edit…", "Modifier…"), action: onEdit)
            Button(rule.enabled ? loc.pick("Disable", "Désactiver") : loc.pick("Enable", "Activer")) {
                onToggle(!rule.enabled)
            }
            Divider()
            Button(loc[.fanRuleDelete], role: .destructive, action: onDelete)
        }
    }
}

/// "Above threshold" while the live reading meets the rule's condition. The only part
/// of a row that reads telemetry, so a tick re-evaluates this tag and not the list.
/// It reports the condition, not engagement: the rule's hold may still be running.
private struct FanRuleConditionTag: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    let rule: CoolingRule

    var body: some View {
        // The engine's own test (`CoolingRuleEngine.updateEngagement`): the worst
        // matching series against the threshold. No sample, no tag.
        let worst = dashboard.samples(rule.metric)
            .lazy
            .filter { rule.sensorKey == nil || $0.labels["key"] == rule.sensorKey }
            .map(\.value)
            .max()
        if let worst, worst >= rule.tempThreshold {
            StatusLabel(loc.pick("Above threshold", "Seuil dépassé"), systemImage: "arrow.up.to.line")
                .help(loc.pick("The live reading is at or above this rule's threshold.",
                               "La mesure actuelle atteint ou dépasse le seuil de cette règle."))
        }
    }
}
