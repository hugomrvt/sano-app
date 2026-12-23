import Foundation
import SwiftUI
import SanoCore

// MARK: - Rule editor

/// What the editor sheet is editing.
enum RuleEditorTarget: Identifiable {
    case new
    case edit(AlertRule)

    var id: String {
        switch self {
        case .new: "new"
        case .edit(let rule): rule.id.uuidString
        }
    }
}

/// The outcome the editor hands back to the pane.
enum RuleEditorResult {
    case save(AlertRule, isNew: Bool)
    case delete(id: UUID)
}

/// Modal rule editor: metric (grouped by module), operator, threshold (with the
/// metric's unit), hysteresis hold, cooldown, and an enable toggle. Validates a
/// non-empty name and a finite threshold before allowing save.
struct RuleEditorSheet: View {
    @Environment(\.localization) private var loc
    @Environment(\.dismiss) private var dismiss

    let target: RuleEditorTarget
    let onCommit: (RuleEditorResult) -> Void

    @State private var name: String
    @State private var metric: MetricKey
    @State private var op: AlertOperator
    @State private var thresholdText: String
    @State private var duration: Double
    @State private var cooldown: Double
    @State private var enabled: Bool
    @State private var kind: AlertRuleKind
    @State private var secondaryMetric: MetricKey
    @State private var windowSeconds: Double
    /// Action-on-fire (R-SCRIPT). `nil` selection = no side effect.
    @State private var actionKind: AlertAction.Kind?
    @State private var actionTarget: String
    /// The stored rule awaiting a delete confirmation.
    @State private var deleteTarget: AlertRule?

    private let isNew: Bool
    private let ruleId: UUID

    init(target: RuleEditorTarget, onCommit: @escaping (RuleEditorResult) -> Void) {
        self.target = target
        self.onCommit = onCommit
        switch target {
        case .new:
            let seed = MetricKey.cpuTotalLoad
            isNew = true
            ruleId = UUID()
            _name = State(initialValue: "")
            _metric = State(initialValue: seed)
            _op = State(initialValue: .greaterThan)
            _thresholdText = State(initialValue: "")
            _duration = State(initialValue: 30)
            _cooldown = State(initialValue: 300)
            _enabled = State(initialValue: true)
            _kind = State(initialValue: .threshold)
            _secondaryMetric = State(initialValue: .sensorTemperature)
            _windowSeconds = State(initialValue: 300)
            _actionKind = State(initialValue: nil)
            _actionTarget = State(initialValue: "")
        case .edit(let rule):
            isNew = false
            ruleId = rule.id
            _name = State(initialValue: rule.name)
            _metric = State(initialValue: rule.metric)
            _op = State(initialValue: rule.op)
            _thresholdText = State(initialValue: rule.kind == .threshold
                ? AlertFormat.thresholdEntry(rule.threshold, rule.metric)
                : String(rule.threshold))
            _duration = State(initialValue: rule.durationSeconds)
            _cooldown = State(initialValue: rule.cooldownSeconds)
            _enabled = State(initialValue: rule.enabled)
            _kind = State(initialValue: rule.kind)
            _secondaryMetric = State(initialValue: rule.secondaryMetric ?? .sensorTemperature)
            _windowSeconds = State(initialValue: rule.windowSeconds)
            _actionKind = State(initialValue: rule.action?.kind)
            _actionTarget = State(initialValue: rule.action?.target ?? "")
        }
    }

    /// Inline bilingual helper for the advanced-kind strings (same pattern as
    /// SettingsView): the rest of the sheet reads from the LocKey deck.
    private func s(_ en: String, _ fr: String) -> String {
        loc.language == .fr ? fr : en
    }

    private func kindLabel(_ kind: AlertRuleKind) -> String {
        switch kind {
        case .threshold:   s("Threshold", "Seuil")
        case .derivative:  s("Rate of change", "Vitesse de variation")
        case .anomaly:     s("Anomaly (z-score)", "Anomalie (z-score)")
        case .correlation: s("Correlation", "Corrélation")
        }
    }

    private var kindFooter: String {
        switch kind {
        case .threshold:
            s("Fires when the live value crosses the threshold.",
              "Se déclenche quand la valeur instantanée franchit le seuil.")
        case .derivative:
            s("Fires on the rate of change per minute over the window — catches a climb long before an absolute cap.",
              "Se déclenche sur la vitesse de variation par minute sur la fenêtre — détecte une dérive bien avant un plafond absolu.")
        case .anomaly:
            s("Fires when the value deviates from its own rolling baseline by more than the threshold, in standard deviations (a threshold of 3 is a good start).",
              "Se déclenche quand la valeur s’écarte de sa propre base glissante de plus du seuil, en écarts-types (un seuil de 3 est un bon départ).")
        case .correlation:
            s("Fires on the Pearson correlation (−1…1) between the two metrics over the window.",
              "Se déclenche sur la corrélation de Pearson (−1…1) entre les deux métriques sur la fenêtre.")
        }
    }

    /// Unit shown next to the threshold field, adapted to what the kind tests.
    private var thresholdUnit: String {
        switch kind {
        case .threshold:   AlertFormat.unitLabel(metric, loc)
        case .derivative:  AlertFormat.unitLabel(metric, loc) + "/min"
        case .anomaly:     "σ"
        case .correlation: "r"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().overlay(Theme.Stroke.hairline)

            Form {
                Section {
                    TextField(loc[.alertsRuleName], text: $name)
                    metricPicker
                }

                Section {
                    Picker(s("Condition type", "Type de condition"), selection: $kind) {
                        ForEach(AlertRuleKind.allCases, id: \.self) { candidate in
                            Text(kindLabel(candidate)).tag(candidate)
                        }
                    }
                    if kind == .correlation {
                        Picker(s("Second metric", "Seconde métrique"), selection: $secondaryMetric) {
                            ForEach(AlertFormat.metricGroups, id: \.module) { group in
                                Section(AlertFormat.moduleName(group.module, loc)) {
                                    ForEach(group.keys, id: \.self) { key in
                                        Text(AlertFormat.metricLabel(key, loc)).tag(key)
                                    }
                                }
                            }
                        }
                    }
                    if kind != .threshold {
                        durationStepper(s("Window", "Fenêtre"), value: $windowSeconds,
                                        zeroLabel: loc[.alertsImmediate])
                    }
                } footer: {
                    Text(kindFooter)
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                }

                Section {
                    // ponytail: a segmented control may not expose these per-segment
                    // labels to VoiceOver; if it reads only the symbols, switch to a menu
                    // picker whose items are titled "> Greater than".
                    Picker(s("Comparison", "Comparaison"), selection: $op) {
                        ForEach(AlertOperator.allCases, id: \.self) { candidate in
                            Text(candidate.rawValue)
                                .accessibilityLabel(AlertFormat.operatorSpoken(candidate, loc))
                                .tag(candidate)
                        }
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .trailing, spacing: Theme.Space.xs) {
                        HStack {
                            Text(loc[.alertsRuleThreshold])
                            Spacer()
                            TextField("", text: $thresholdText)
                                .accessibilityLabel(loc[.alertsRuleThreshold])
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(maxWidth: 140)
                            Text(thresholdUnit)
                                .foregroundStyle(Theme.Ink.secondary)
                                .font(Theme.Typo.callout)
                        }
                        // What the threshold is compared with, so it is not set blind.
                        if kind == .threshold {
                            RuleLiveReading(metric: metric, op: op)
                        }
                        if let thresholdProblem {
                            validationMessage(thresholdProblem)
                        }
                    }
                }

                Section {
                    durationStepper(loc[.alertsRuleDuration], value: $duration, zeroLabel: loc[.alertsImmediate])
                    durationStepper(loc[.alertsRuleCooldown], value: $cooldown, zeroLabel: loc[.alertsNoCooldown])
                    Toggle(loc[.alertsRuleEnabled], isOn: $enabled)
                        .tint(Theme.Semantic.brand)
                }

                Section {
                    Picker(s("Action on fire", "Action au déclenchement"), selection: $actionKind) {
                        Text(s("None", "Aucune")).tag(AlertAction.Kind?.none)
                        Text("Webhook").tag(AlertAction.Kind?.some(.webhook))
                        Text("Script").tag(AlertAction.Kind?.some(.script))
                    }
                    if let selectedAction = actionKind {
                        TextField(
                            selectedAction == .webhook
                                ? s("https://…", "https://…")
                                : s("/absolute/path/to/script", "/chemin/absolu/du/script"),
                            text: $actionTarget
                        )
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                        .accessibilityLabel(selectedAction == .webhook
                            ? s("Webhook URL", "URL du webhook")
                            : s("Script path", "Chemin du script"))
                        if !actionTargetIsValid {
                            validationMessage(selectedAction == .webhook
                                ? s("Enter a valid http:// or https:// URL with a host.",
                                    "Saisissez une URL http:// ou https:// valide avec un hôte.")
                                : s("Enter an absolute path starting with /.",
                                    "Saisissez un chemin absolu commençant par /.")
                            )
                        }
                    }
                } footer: {
                    if actionKind != nil {
                        // What leaves the Mac and with which rights: stated, not implied.
                        Text(actionKind == .webhook
                             ? s("The incident is POSTed as JSON, including the readings and process names captured when it fired. 10 s timeout.",
                                 "L’incident est envoyé en JSON (POST), avec les mesures et les noms de processus capturés au déclenchement. Délai 10 s.")
                             : s("The script runs with the same permissions as Sano. It receives the incident JSON on stdin and the rule name as $1, and is killed after 10 s.",
                                 "Le script s’exécute avec les mêmes autorisations que Sano. Il reçoit l’incident en JSON sur stdin et le nom de la règle en $1, et il est tué après 10 s."))
                            .font(.caption)
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            Divider().overlay(Theme.Stroke.hairline)
            actionBar
        }
        .frame(width: 460, height: 520)
        .background(Theme.Surface.base)
        .alertRuleDeleteConfirmation($deleteTarget) { rule in
            onCommit(.delete(id: rule.id))
            dismiss()
        }
    }

    private var titleBar: some View {
        HStack {
            Text(isNew ? loc[.alertsRuleNew] : loc[.alertsRuleEdit])
                .font(Theme.Typo.title)
                .foregroundStyle(Theme.Ink.primary)
            Spacer()
        }
        .padding(Theme.Space.l)
    }

    private var metricPicker: some View {
        Picker(loc[.alertsRuleMetric], selection: $metric) {
            ForEach(AlertFormat.metricGroups, id: \.module) { group in
                Section(AlertFormat.moduleName(group.module, loc)) {
                    ForEach(group.keys, id: \.self) { key in
                        Text(AlertFormat.metricLabel(key, loc)).tag(key)
                    }
                }
            }
        }
    }

    private func durationStepper(_ title: String, value: Binding<Double>, zeroLabel: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value.wrappedValue <= 0 ? zeroLabel : AlertFormat.compactSeconds(value.wrappedValue, loc))
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
                .frame(minWidth: 80, alignment: .trailing)
            Stepper(title, value: value, in: 0...3600, step: stepSize(for: value.wrappedValue))
                .labelsHidden()
        }
    }

    /// Coarser steps as the value grows so the stepper stays usable across 0–3600 s.
    private func stepSize(for value: Double) -> Double {
        switch value {
        case ..<60: 5
        case ..<300: 30
        default: 60
        }
    }

    private var actionBar: some View {
        HStack(spacing: Theme.Space.m) {
            if case .edit(let rule) = target {
                Button(loc[.alertsRuleDelete], role: .destructive) { deleteTarget = rule }
                    .tint(Theme.Semantic.danger)
            }
            // Says why Save is off when no inline message already does.
            if !isValid, thresholdProblem == nil, actionTargetIsValid {
                Text(s("Add a name and a threshold to save.", "Ajoutez un nom et un seuil pour enregistrer."))
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
        switch kind {
        case .threshold:
            // Unit-aware parsing (GB → bytes, °C, %…) only applies to live values.
            AlertFormat.parseThreshold(thresholdText, for: metric, locale: loc.locale)
        case .derivative, .anomaly, .correlation:
            // Rates / z-scores / r are plain numbers in the field's displayed unit.
            Double(thresholdText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        }
    }

    private var actionTargetIsValid: Bool {
        guard let actionKind else { return true }
        let target = actionTarget.trimmingCharacters(in: .whitespaces)
        switch actionKind {
        case .webhook:
            guard let components = URLComponents(string: target),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = components.host,
                  !host.isEmpty else { return false }
            return true
        case .script:
            return !target.isEmpty && NSString(string: target).isAbsolutePath
        }
    }

    /// Why the threshold field cannot be saved, or nil when it is empty or fine.
    private var thresholdProblem: String? {
        guard !thresholdText.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let value = parsedThreshold, value.isFinite else {
            return s("Enter a number, for example 75.", "Saisissez un nombre, par exemple 75.")
        }
        // A Pearson r outside −1…1 can never be reached: the rule would never fire.
        if kind == .correlation, abs(value) > 1 {
            return s("r must be between −1 and 1.", "r doit être compris entre −1 et 1.")
        }
        return nil
    }

    /// The glyph carries the colour; the text stays in ink.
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
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && (parsedThreshold?.isFinite ?? false)
            && thresholdProblem == nil
            && actionTargetIsValid
    }

    private func commit() {
        guard let threshold = parsedThreshold, isValid else { return }
        let rule = AlertRule(
            id: ruleId,
            name: name.trimmingCharacters(in: .whitespaces),
            metric: metric,
            op: op,
            threshold: threshold,
            durationSeconds: max(0, duration),
            cooldownSeconds: max(0, cooldown),
            enabled: enabled,
            kind: kind,
            secondaryMetric: kind == .correlation ? secondaryMetric : nil,
            windowSeconds: max(60, windowSeconds),
            action: actionKind.flatMap { kind in
                let target = actionTarget.trimmingCharacters(in: .whitespaces)
                return target.isEmpty ? nil : AlertAction(kind: kind, target: target)
            }
        )
        onCommit(.save(rule, isNew: isNew))
        dismiss()
    }
}

/// "Now: 62.4 °C" under the threshold field: the reading the engine would test.
/// A leaf, so only this line follows the telemetry. Nothing without a sample.
private struct RuleLiveReading: View {
    // Optional: the sheet must not trap if a presenter forgets to pass the model.
    @Environment(DashboardModel.self) private var dashboard: DashboardModel?
    @Environment(\.localization) private var loc

    let metric: MetricKey
    let op: AlertOperator

    var body: some View {
        if let dashboard,
           let value = AlertFormat.liveValue(dashboard.samples(metric).map(\.value), op: op) {
            let reading = AnalyticsMetricFormat.string(value, for: metric, language: loc.language)
            Text(loc.pick("Now: \(reading)", "Actuellement : \(reading)"))
                .font(Theme.Typo.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
        }
    }
}

// MARK: - Delete confirmation

extension View {
    /// The one "delete this rule" confirmation, for the editor and the row context
    /// menu: deleting is immediate and cannot be undone, like its three confirmed
    /// neighbours (clear journal, the two restores).
    func alertRuleDeleteConfirmation(_ target: Binding<AlertRule?>,
                                     onConfirm: @escaping (AlertRule) -> Void) -> some View {
        modifier(AlertRuleDeleteConfirmation(target: target, onConfirm: onConfirm))
    }
}

private struct AlertRuleDeleteConfirmation: ViewModifier {
    @Environment(\.localization) private var loc
    @Binding var target: AlertRule?
    let onConfirm: (AlertRule) -> Void

    func body(content: Content) -> some View {
        let name = target?.name ?? ""
        content.confirmationDialog(
            loc.pick("Delete “\(name)”?", "Supprimer « \(name) » ?"),
            isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
            titleVisibility: .visible,
            presenting: target
        ) { rule in
            Button(loc[.alertsRuleDelete], role: .destructive) { onConfirm(rule) }
            Button(loc[.alertsRuleCancel], role: .cancel) {}
        } message: { _ in
            Text(loc.pick(
                "The rule stops watching immediately and can’t be restored. Incidents it already recorded stay in the journal.",
                "La règle cesse immédiatement de surveiller et ne peut pas être restaurée. Les incidents déjà consignés restent dans le journal."))
        }
    }
}
