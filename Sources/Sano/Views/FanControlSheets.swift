import SwiftUI
import SanoCore

// MARK: - Cooling-rule editor (B)

/// What the editor sheet is editing.
enum FanRuleEditorTarget: Identifiable {
    case new
    case edit(CoolingRule)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let rule): rule.id.uuidString
        }
    }
}

/// The outcome the editor hands back to the pane.
enum FanRuleEditorResult {
    case save(CoolingRule, isNew: Bool)
    case delete(id: UUID)
}

/// Modal cooling-rule editor: name, driving metric (reusing the Alerts metric
/// grouping), the temperature threshold, the desired fan duty (% or an explicit
/// RPM override), the hold (hysteresis), and an enable toggle. Validates a
/// non-empty name + finite threshold before allowing save. The engine re-clamps
/// any target into the fan's safe band, so the editor never has to.
struct FanRuleEditorSheet: View {
    @Environment(\.localization) private var loc
    @Environment(\.dismiss) private var dismiss

    let target: FanRuleEditorTarget
    /// Live fans, for the RPM a duty maps to. Empty hides that read-back.
    let fans: [FanInfo]
    let onCommit: (FanRuleEditorResult) -> Void

    @State private var name: String
    @State private var metric: MetricKey
    @State private var thresholdText: String
    @State private var targetPercent: Double
    @State private var useRPMOverride: Bool
    @State private var rpmOverrideText: String
    @State private var hysteresis: Double
    @State private var enabled: Bool

    private let isNew: Bool
    private let ruleId: UUID
    private let sensorKey: String?
    private let fanID: Int?

    init(target: FanRuleEditorTarget, fans: [FanInfo], onCommit: @escaping (FanRuleEditorResult) -> Void) {
        self.target = target
        self.fans = fans
        self.onCommit = onCommit
        switch target {
        case .new:
            isNew = true
            ruleId = UUID()
            sensorKey = nil
            fanID = nil
            _name = State(initialValue: "")
            _metric = State(initialValue: .sensorTemperature)
            _thresholdText = State(initialValue: "")
            _targetPercent = State(initialValue: 80)
            _useRPMOverride = State(initialValue: false)
            _rpmOverrideText = State(initialValue: "")
            _hysteresis = State(initialValue: 5)
            _enabled = State(initialValue: true)
        case .edit(let rule):
            isNew = false
            ruleId = rule.id
            sensorKey = rule.sensorKey
            fanID = rule.fanID
            _name = State(initialValue: rule.name)
            _metric = State(initialValue: rule.metric)
            _thresholdText = State(initialValue: AlertFormat.thresholdEntry(rule.tempThreshold, rule.metric))
            _targetPercent = State(initialValue: rule.fanTargetPercent)
            _useRPMOverride = State(initialValue: rule.fanTargetRPM != nil)
            _rpmOverrideText = State(initialValue: rule.fanTargetRPM.map { String(Int($0.rounded())) } ?? "")
            _hysteresis = State(initialValue: rule.hysteresisSeconds)
            _enabled = State(initialValue: rule.enabled)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().overlay(Theme.Stroke.hairline)

            Form {
                Section {
                    TextField(loc[.fanRuleName], text: $name)
                    if !name.isEmpty && name.trimmingCharacters(in: .whitespaces).isEmpty {
                        validationMessage(loc.pick("Enter a rule name.", "Saisissez un nom de règle."))
                    }
                    metricPicker
                }

                Section {
                    HStack {
                        Text(loc[.fanRuleThreshold])
                        Spacer()
                        TextField("", text: $thresholdText)
                            .accessibilityLabel(loc[.fanRuleThreshold])
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 120)
                        Text(AlertFormat.unitLabel(metric, loc))
                            .foregroundStyle(Theme.Ink.tertiary)
                            .font(Theme.Typo.callout)
                    }
                    if !thresholdText.trimmingCharacters(in: .whitespaces).isEmpty,
                       !(parsedThreshold?.isFinite ?? false) {
                        validationMessage(loc.pick("Enter a valid threshold.", "Saisissez un seuil valide."))
                    }
                }

                Section {
                    Picker(loc.pick("Fan target", "Cible ventilateur"), selection: $useRPMOverride) {
                        Text(loc.pick("Percent", "Pourcentage")).tag(false)
                        Text(loc.pick("RPM", "tr/min")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    if useRPMOverride {
                        HStack {
                            Text(loc[.fanRuleTargetRPM])
                            Spacer()
                            TextField("", text: $rpmOverrideText)
                                .accessibilityLabel(loc[.fanRuleTargetRPM])
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(maxWidth: 120)
                            Text(loc.language == .fr ? "tr/min" : "rpm")
                                .foregroundStyle(Theme.Ink.tertiary)
                                .font(Theme.Typo.callout)
                        }
                        if !rpmOverrideText.trimmingCharacters(in: .whitespaces).isEmpty,
                           parsedRPMOverride == nil {
                            validationMessage(loc.pick("Enter a positive RPM value.",
                                                       "Saisissez une vitesse positive en tr/min."))
                        }
                    } else {
                        VStack(alignment: .leading, spacing: Theme.Space.xs) {
                            HStack {
                                Text(loc[.fanRuleTargetPercent])
                                Spacer()
                                Text(PaneFormat.percent(targetPercent))
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.Ink.secondary)
                            }
                            Slider(value: $targetPercent, in: 0...100, step: 5)
                                .tint(Theme.Semantic.brand)
                            if let rpm = FanRuleFormat.rpm(forPercent: targetPercent, fans: targetedFans, loc) {
                                Text("→ \(rpm)")
                                    .font(Theme.Typo.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(Theme.Ink.tertiary)
                            }
                        }
                    }
                }

                Section {
                    hysteresisStepper
                    Toggle(loc[.fanRuleEnabled], isOn: $enabled)
                        .tint(Theme.Semantic.brand)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider().overlay(Theme.Stroke.hairline)
            actionBar
        }
        .frame(width: 460, height: 560)
        .background(Theme.Backdrop.canvas)
    }

    private var titleBar: some View {
        HStack {
            Text(isNew ? loc[.fanRuleAdd] : loc.pick("Edit rule", "Modifier la règle"))
                .font(Theme.Typo.title)
                .foregroundStyle(Theme.Ink.primary)
            Spacer()
        }
        .padding(Theme.Space.l)
    }

    private var metricPicker: some View {
        Picker(loc[.fanRuleMetric], selection: $metric) {
            ForEach(AlertFormat.metricGroups, id: \.module) { group in
                Section(AlertFormat.moduleName(group.module, loc)) {
                    ForEach(group.keys, id: \.self) { key in
                        Text(AlertFormat.metricLabel(key, loc)).tag(key)
                    }
                }
            }
        }
    }

    private var hysteresisStepper: some View {
        HStack {
            Text(loc[.fanRuleHysteresis])
            Spacer()
            Text(loc.string(.alertsDurationSeconds, Int(hysteresis.rounded())))
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
                .frame(minWidth: 70, alignment: .trailing)
            Stepper("", value: $hysteresis, in: 0...300, step: hysteresis < 60 ? 5 : 15)
                .labelsHidden()
                .accessibilityLabel(loc[.fanRuleHysteresis])
        }
    }

    private var actionBar: some View {
        HStack(spacing: Theme.Space.m) {
            if !isNew {
                Button(loc[.fanRuleDelete], role: .destructive) {
                    onCommit(.delete(id: ruleId))
                    dismiss()
                }
                .tint(Theme.Semantic.danger)
            }
            Spacer()
            Button(loc[.alertsRuleCancel]) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(loc[.alertsRuleSave]) { commit() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(Theme.Semantic.brand)
                .disabled(!isValid)
        }
        .padding(Theme.Space.l)
    }

    private var parsedThreshold: Double? {
        AlertFormat.parseThreshold(thresholdText, for: metric, locale: loc.locale)
    }

    private var parsedRPMOverride: Double? {
        guard useRPMOverride else { return nil }
        let normalized = rpmOverrideText
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        guard let v = Double(normalized), v.isFinite, v > 0 else { return nil }
        return v
    }

    /// The fans this rule drives: its own fan when it names one, else all of them.
    private var targetedFans: [FanInfo] {
        fanID.map { id in fans.filter { $0.id == id } } ?? fans
    }

    private func validationMessage(_ message: String) -> some View {
        Label {
            Text(message).foregroundStyle(Theme.Ink.primary)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.Semantic.danger)
        }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var isValid: Bool {
        let nameOK = !name.trimmingCharacters(in: .whitespaces).isEmpty
        let thresholdOK = parsedThreshold?.isFinite ?? false
        // If the RPM override is on, it must parse to a positive finite value.
        let overrideOK = !useRPMOverride || (parsedRPMOverride != nil)
        return nameOK && thresholdOK && overrideOK
    }

    private func commit() {
        guard let threshold = parsedThreshold, isValid else { return }
        let rule = CoolingRule(
            id: ruleId,
            name: name.trimmingCharacters(in: .whitespaces),
            metric: metric,
            sensorKey: sensorKey,
            tempThreshold: threshold,
            fanTargetPercent: min(max(targetPercent, 0), 100),
            fanTargetRPM: parsedRPMOverride,
            fanID: fanID,
            hysteresisSeconds: max(0, hysteresis),
            enabled: enabled
        )
        onCommit(.save(rule, isNew: isNew))
        dismiss()
    }
}

// MARK: - Thermal / warranty warning (C)

/// The explicit thermal/warranty confirmation that gates manual control. The user
/// must read it and click acknowledge before the on-demand commands unlock (and only
/// then, *and* when control is available, can writes occur). Return does nothing
/// here: accepting a hardware risk takes a deliberate click, or focus and Space.
struct FanWarningSheet: View {
    @Environment(\.localization) private var loc
    @Environment(\.dismiss) private var dismiss

    let onAcknowledge: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(spacing: Theme.Space.m) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Theme.Semantic.warn)
                    Text(loc[.fanWarningTitle])
                        .font(Theme.Typo.title)
                        .foregroundStyle(Theme.Ink.primary)
                }

                Text(loc[.fanWarningBody])
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // The way out, next to the risk.
                Text(loc.pick("Quitting Sano, or turning its background item off in System Settings, hands the fans back to the firmware.",
                              "Quitter Sano, ou désactiver son élément d'arrière-plan dans Réglages Système, rend les ventilateurs au firmware."))
                    .font(Theme.Typo.callout)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Theme.Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().overlay(Theme.Stroke.hairline)

            HStack(spacing: Theme.Space.m) {
                Spacer()
                Button(loc[.alertsRuleCancel]) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(loc[.fanWarningAcknowledge], role: .destructive) {
                    onAcknowledge()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Semantic.warn)
            }
            .padding(Theme.Space.l)
        }
        // Sized to its text, so the longer French copy is never clipped.
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.Backdrop.canvas)
    }
}

// MARK: - Rule formatting

/// Human one-line summary for a cooling rule row, reusing the Alerts metric label
/// + unit helpers so units flip with the language exactly as elsewhere.
/// "Temperature ≥ 90 °C → 100% · hold 5 s".
@MainActor
enum FanRuleFormat {
    static func condition(_ rule: CoolingRule, _ loc: Localization) -> String {
        let metric = AlertFormat.metricLabel(rule.metric, loc)
        let threshold = AnalyticsMetricFormat.string(rule.tempThreshold, for: rule.metric, language: loc.language)
        let target: String
        if let rpm = rule.fanTargetRPM {
            target = loc.string(.fanRPMUnit, Int(rpm.rounded()))
        } else {
            target = PaneFormat.percent(rule.fanTargetPercent)
        }
        var parts = ["\(metric) ≥ \(threshold) → \(target)"]
        if rule.hysteresisSeconds > 0 {
            parts.append("\(loc.pick("hold", "maintien")) \(loc.string(.alertsDurationSeconds, Int(rule.hysteresisSeconds.rounded())))")
        }
        return parts.joined(separator: " · ")
    }

    /// The speed a duty maps to: "3,440 RPM" when every fan agrees, "3,440–3,610 RPM"
    /// otherwise. `nil` with no fan whose envelope the SMC reported (such a fan maps
    /// every duty to its floor, which would read as a speed nobody measured).
    static func rpm(forPercent percent: Double, fans: [FanInfo], _ loc: Localization) -> String? {
        let speeds = fans.filter { $0.maxRPM > $0.effectiveFloor }
            .map { Int($0.rpm(forPercent: percent).rounded()) }
        guard let low = speeds.min(), let high = speeds.max() else { return nil }
        let highText = loc.string(.fanRPMUnit, high)
        return low == high ? highText : "\(low.formatted(.number.locale(loc.locale)))–\(highText)"
    }
}
