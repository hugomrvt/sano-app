import SwiftUI
import SanoCore

// =============================================================================
// FanControlPane — the sidebar "Fans" / "Ventilateurs" route.
// =============================================================================
//
// Four regions, each with one job:
//   • Live fans: real SMC reads per fan (speed, who drives it, envelope).
//   • On-demand cooling: Max cool / Boost / Cancel, and the safety gate that
//     locks them (signed helper, macOS approval, thermal-warranty acknowledgement).
//   • Fan curve: the staircase the engine runs, shaped by direct manipulation,
//     saved as cooling rules on "Apply curve".
//   • Cooling rules: the persisted rule set, always editable, enforced only once
//     the gate is unlocked.
//
// SAFETY: this pane never computes or commands an RPM itself. Every write goes
// through `FanControlSurface` to the engine, which writes only when the backend is
// available AND the warning was acknowledged, and re-clamps every target to the
// fan's `[effectiveFloor, maxRPM]` band. The pane's gate is a second, visible lock
// on top of that, never a replacement for it.
//
// Refresh: driven by the sensors snapshot (`FanSensorsTick`), so the pane freezes
// with the rest of the app when the window is not on screen. The root view reads
// no telemetry; three leaf views do.

// MARK: - Pane

/// Where fan control stands. Writes are enabled in `.unlocked` only.
private enum FanGate: Equatable {
    case readOnlyBuild          // no signed helper in this build
    case helperOff              // helper bundled, not enabled
    case awaitingApproval       // enabled from this pane, macOS approval pending
    case needsAcknowledgement   // control available, warning not accepted
    case unlocked               // control available and warning accepted
}

/// A curve waiting for the user's confirmation, with the reading at the press.
private struct FanPendingApply {
    let curve: FanCurve
    let nowTempC: Double?
}

struct FanControlPane: View {
    /// How long Max cool and Boost run. The copy quotes the same constant.
    static let overrideDuration: TimeInterval = 300

    @Environment(\.fanControl) private var control
    @Environment(\.localization) private var loc

    /// `nil` until the first read, so "No fans detected" never flashes.
    @State private var fans: [FanInfo]?
    @State private var desired: [Int: FanTarget] = [:]
    @State private var rules: [CoolingRule] = []

    @State private var controlAvailable = false
    @State private var acknowledged = false
    /// Set when "Enable fan control…" succeeded. Pane-local: the surface does not
    /// expose the real approval status, so a rebuilt pane reads `helperOff` again.
    @State private var enableRequested = false
    @State private var enableError: String?

    @State private var editorTarget: FanRuleEditorTarget?
    @State private var showWarningSheet = false
    @State private var confirmsRestoreRules = false
    @State private var pendingApply: FanPendingApply?
    @State private var curveRulesExpanded = false

    private var gate: FanGate {
        if controlAvailable { return acknowledged ? .unlocked : .needsAcknowledgement }
        guard control.helperBundled else { return .readOnlyBuild }
        return enableRequested ? .awaitingApproval : .helperOff
    }

    private var unlocked: Bool { gate == .unlocked }

    var body: some View {
        PaneScaffold { metrics in
            if let fans {
                if fans.isEmpty {
                    ContentUnavailableView {
                        Label(loc[.fanEmptyTitle], systemImage: "fan.slash")
                    } description: {
                        Text(loc[.fanEmptyBody])
                    }
                    .frame(maxWidth: .infinity, minHeight: 320)
                } else {
                    regions(fans, metrics)
                }
            }
        }
        .background(FanSensorsTick {
            Task {
                await refreshLive()
                // While a helper exists, re-check every tick: approval granted in
                // System Settings unlocks, approval withdrawn re-locks.
                if control.helperBundled { await refreshCapability() }
            }
        })
        .task {
            await refreshCapability()
            await refreshLive()
            await refreshRules()
        }
        .sheet(item: $editorTarget) { target in
            FanRuleEditorSheet(target: target, fans: fans ?? []) { result in
                Task { await apply(result) }
            }
            .environment(\.localization, loc)
        }
        .sheet(isPresented: $showWarningSheet) {
            FanWarningSheet { Task { await confirmAcknowledge() } }
                .environment(\.localization, loc)
        }
        .confirmationDialog(loc[.fanRulesRestore], isPresented: $confirmsRestoreRules, titleVisibility: .visible) {
            Button(loc[.fanRulesRestore], role: .destructive) { Task { await restoreDefaults() } }
            Button(loc.pick("Cancel", "Annuler"), role: .cancel) {}
        } message: {
            Text(loc.pick("Your current cooling rules will be replaced with the defaults.",
                          "Les règles de refroidissement actuelles seront remplacées par les valeurs par défaut."))
        }
        .confirmationDialog(loc.pick("Drive the fans from this curve?", "Piloter les ventilateurs avec cette courbe ?"),
                            isPresented: Binding(get: { pendingApply != nil }, set: { if !$0 { pendingApply = nil } }),
                            titleVisibility: .visible, presenting: pendingApply) { pending in
            Button(loc.pick("Apply curve", "Appliquer la courbe")) {
                Task { await applyCurveAsRules(pending.curve) }
            }
            Button(loc.pick("Cancel", "Annuler"), role: .cancel) {}
        } message: { pending in
            Text(applyMessage(pending))
        }
    }

    // MARK: Layout

    /// One column, two (fans + curve | control + rules), or three (fan rail | curve |
    /// control + rules). Fans come first in reading order at every width.
    @ViewBuilder
    private func regions(_ fans: [FanInfo], _ metrics: PaneMetrics) -> some View {
        let gap = Theme.Layout.gap
        if metrics.width >= 1240 {
            HStack(alignment: .top, spacing: gap) {
                fansSection(fans, rail: true).frame(width: 260)
                curveCard(fans, chartHeight: 400, compactInspector: false)
                VStack(spacing: gap) { controlCard(fans); rulesCard }.frame(width: 400)
            }
        } else if metrics.widthClass != .compact {
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: gap) {
                    fansSection(fans, rail: false)
                    curveCard(fans, chartHeight: 280, compactInspector: true)
                }
                VStack(spacing: gap) { controlCard(fans); rulesCard }.frame(width: 340)
            }
        } else {
            VStack(spacing: gap) {
                fansSection(fans, rail: false)
                controlCard(fans)
                curveCard(fans, chartHeight: 220, compactInspector: true)
                rulesCard
            }
        }
    }

    // MARK: Live fans

    private func fansSection(_ fans: [FanInfo], rail: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionHeader(title: loc[.fanReadoutHeader])
            if rail {
                VStack(spacing: Theme.Layout.gap) {
                    ForEach(fans) { tile($0, horizontal: false) }
                }
            } else if fans.count == 1, let fan = fans.first {
                tile(fan, horizontal: true).frame(maxWidth: 420, alignment: .leading)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: Theme.Layout.gap)],
                          alignment: .leading, spacing: Theme.Layout.gap) {
                    ForEach(fans) { tile($0, horizontal: false) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile(_ fan: FanInfo, horizontal: Bool) -> some View {
        FanGaugeTile(fan: fan, desired: desired[fan.id], locked: !unlocked, horizontal: horizontal)
    }

    // MARK: On-demand cooling (holds the gate)

    private func controlCard(_ fans: [FanInfo]) -> some View {
        let minutes = Int(Self.overrideDuration / 60)
        let canCancel = unlocked && (!desired.isEmpty || fans.contains { $0.mode == .manual })
        return ChartCard(title: loc[.fanBoostHeader]) {
            if unlocked {
                StatusLabel(loc[.fanWarningAcknowledged], systemImage: "checkmark.seal.fill", tint: Theme.Semantic.ok)
            }
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if !unlocked {
                    gateBlock
                        .transition(.opacity)
                    Divider()
                }
                HStack(spacing: Theme.Space.s) {
                    Button { command { await control.maxCool() } } label: {
                        Label(loc[.fanMaxCool], systemImage: "wind").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.Semantic.brand)
                    .help(lockedHelp ?? loc.pick("Runs every fan at full speed for \(minutes) minutes, then hands control back.",
                                                 "Fait tourner tous les ventilateurs à pleine vitesse pendant \(minutes) minutes, puis rend la main."))

                    Button { command { await control.boost(percent: 80) } } label: {
                        Label("\(loc[.fanBoost]) \(PaneFormat.percent(80))", systemImage: "gauge.with.dots.needle.67percent")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .help(lockedHelp ?? loc.pick("Runs every fan at \(PaneFormat.percent(80)) for \(minutes) minutes, then hands control back.",
                                                 "Fait tourner tous les ventilateurs à \(PaneFormat.percent(80)) pendant \(minutes) minutes, puis rend la main."))
                }
                .controlSize(.large)
                .disabled(!unlocked)
                // Tooltips on disabled controls are not guaranteed: the row carries it too.
                .help(lockedHelp ?? "")

                HStack {
                    Spacer()
                    Button(loc.pick("Cancel boost", "Annuler le boost")) { command { await control.clearOverride() } }
                        .buttonStyle(.borderless)
                        .disabled(!canCancel)
                        .help(lockedHelp ?? loc.pick("Stops Max cool or Boost now. Cooling rules take over if any applies; otherwise the firmware does.",
                                                     "Arrête immédiatement le refroidissement max ou le boost. Les règles de refroidissement reprennent la main si l'une s'applique ; sinon le firmware."))
                }

                if unlocked {
                    Text(loc.pick("Each runs for \(minutes) minutes. Quitting Sano hands the fans back to the firmware.",
                                  "Chaque action dure \(minutes) minutes. Quitter Sano rend les ventilateurs au firmware."))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .sanoAnimation(Theme.Motion.outQuick, value: gate)
        }
    }

    /// While locked, every command explains why with the gate's own title.
    private var lockedHelp: String? { unlocked ? nil : gateTitle }

    private var gateTitle: String {
        switch gate {
        case .readOnlyBuild: loc[.fanUnavailableTitle]
        case .helperOff: loc.pick("Fan control is off", "Contrôle des ventilateurs désactivé")
        case .awaitingApproval: loc.pick("Waiting for your approval", "En attente de votre autorisation")
        case .needsAcknowledgement, .unlocked: loc[.fanWarningTitle]
        }
    }

    private var gateBlock: some View {
        let warn = gate == .needsAcknowledgement
        return HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: gate == .awaitingApproval ? "hourglass" : warn ? "exclamationmark.triangle.fill" : "lock.shield")
                .font(.system(size: 18, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(warn ? Theme.Semantic.warn : Theme.Semantic.info)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(gateTitle)
                    .font(Theme.Typo.headline)
                    .foregroundStyle(Theme.Ink.primary)
                Text(gateBody)
                    .font(Theme.Typo.callout)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                gateAction
                    .padding(.top, Theme.Space.xs)
                if let enableError, gate == .helperOff || gate == .awaitingApproval {
                    Label {
                        Text(enableError).foregroundStyle(Theme.Ink.primary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.Semantic.warn)
                    }
                        .font(Theme.Typo.caption)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var gateBody: String {
        switch gate {
        case .readOnlyBuild:
            loc[.fanUnavailableBody]
        case .helperOff:
            loc.pick("Enabling installs Sano's signed helper, which runs as root to write fan speeds. macOS will ask you to allow it in System Settings ▸ General ▸ Login Items & Extensions.",
                     "L'activation installe l'assistant signé de Sano, qui s'exécute en root pour écrire la vitesse des ventilateurs. macOS vous demandera de l'autoriser dans Réglages Système ▸ Général ▸ Ouverture et extensions.")
        case .awaitingApproval:
            loc.pick("Allow Sano in System Settings ▸ General ▸ Login Items & Extensions. This pane unlocks by itself once it is allowed.",
                     "Autorisez Sano dans Réglages Système ▸ Général ▸ Ouverture et extensions. Ce volet se déverrouille de lui-même une fois l'autorisation accordée.")
        case .needsAcknowledgement, .unlocked:
            loc.pick("The helper is installed. Read and accept the thermal warning to unlock the controls.",
                     "L'assistant est installé. Lisez et acceptez l'avertissement thermique pour déverrouiller les commandes.")
        }
    }

    @ViewBuilder
    private var gateAction: some View {
        switch gate {
        case .readOnlyBuild, .unlocked:
            EmptyView()
        case .helperOff:
            Button(loc.pick("Enable fan control…", "Activer le contrôle des ventilateurs…")) { Task { await enable() } }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Semantic.brand)
        case .awaitingApproval:
            // Enabling again re-opens Login Items while the daemon is not approved.
            Button(loc.pick("Open System Settings…", "Ouvrir Réglages Système…")) { Task { await enable() } }
                .buttonStyle(.bordered)
        case .needsAcknowledgement:
            Button(loc.pick("Review warning…", "Lire l'avertissement…")) { showWarningSheet = true }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Semantic.warn)
        }
    }

    // MARK: Fan curve

    private func curveCard(_ fans: [FanInfo], chartHeight: CGFloat, compactInspector: Bool) -> some View {
        FanCurveCard(fans: fans, applied: appliedCurve, hasCurveRules: rules.contains(where: isCurveRule),
                     locked: !unlocked, chartHeight: chartHeight, compactInspector: compactInspector,
                     onApply: { curve, nowTempC in
                         // Rules start driving the fans at once when unlocked: ask first.
                         if unlocked { pendingApply = FanPendingApply(curve: curve, nowTempC: nowTempC) }
                         else { Task { await applyCurveAsRules(curve) } }
                     },
                     onRemoveApplied: { Task { await removeCurveRules() } })
            .equatable()
    }

    private func isCurveRule(_ rule: CoolingRule) -> Bool { rule.name.hasPrefix(FanCurve.ruleNamePrefix) }

    /// The curve the engine runs: the curve rules, when none was disabled or edited by
    /// hand. Otherwise `nil`, so "Applied" is never shown for something not running.
    private var appliedCurve: FanCurve? {
        let steps = rules.filter(isCurveRule)
        let untouched = steps.allSatisfy {
            $0.enabled && $0.fanTargetRPM == nil && $0.fanID == nil && $0.metric == .sensorTemperature
                && $0.sensorKey == nil && $0.hysteresisSeconds == FanCurve.holdSeconds
        }
        return untouched ? FanCurve(rules: steps) : nil
    }

    private func applyMessage(_ pending: FanPendingApply) -> String {
        let count = pending.curve.points.count
        let first = Int((pending.curve.points.first?.tempC ?? 0).rounded())
        var message = loc.pick(
            "Sano will replace the previous curve steps with \(count) new ones and start driving the fans now. Below \(first) °C no curve step applies.",
            "Sano remplacera les paliers de courbe précédents par \(count) nouveaux et commencera à piloter les ventilateurs immédiatement. En dessous de \(first) °C, aucun palier de courbe ne s'applique.")
        if let now = pending.nowTempC {
            let degrees = Int(now.rounded())
            if let duty = pending.curve.stepDuty(at: now) {
                let percent = PaneFormat.percent(duty.rounded())
                let rpm = FanRuleFormat.rpm(forPercent: duty.rounded(), fans: fans ?? [], loc).map { " (\($0))" } ?? ""
                message += " " + loc.pick("Right now, at \(degrees)°, this curve asks for \(percent)\(rpm).",
                                          "En ce moment, à \(degrees)°, cette courbe demande \(percent)\(rpm).")
            } else {
                message += " " + loc.pick("Right now, at \(degrees)°, it leaves the fans to the firmware.",
                                          "En ce moment, à \(degrees)°, elle laisse les ventilateurs au firmware.")
            }
        }
        return message
    }

    // MARK: Cooling rules

    private var rulesCard: some View {
        ChartCard(title: loc[.fanRulesHeader]) {
            Menu {
                Button(loc[.fanRuleAdd], systemImage: "plus") { editorTarget = .new }
                if !rules.isEmpty {
                    Divider()
                    Button(loc[.fanRulesRestore], systemImage: "arrow.counterclockwise") { confirmsRestoreRules = true }
                }
            } label: {
                Label(loc[.fanRuleAdd], systemImage: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        } content: {
            if rules.isEmpty {
                ContentUnavailableView {
                    Label(loc[.fanRulesEmpty], systemImage: "thermometer.snowflake")
                } actions: {
                    Button(loc[.fanRuleAdd]) { editorTarget = .new }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.Semantic.brand)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.m)
            } else {
                let curveSteps = rules.filter(isCurveRule)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    if !unlocked {
                        Text(loc.pick("Rules are saved but not enforced until fan control is unlocked.",
                                      "Les règles sont enregistrées mais ne sont pas appliquées tant que le contrôle des ventilateurs n'est pas déverrouillé."))
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.Ink.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !curveSteps.isEmpty {
                        DisclosureGroup(isExpanded: $curveRulesExpanded) {
                            ForEach(curveSteps) { ruleRow($0) }
                        } label: {
                            Text(curveSteps.count == 1
                                 ? loc.pick("Fan curve · 1 step", "Courbe ventilateur · 1 palier")
                                 : loc.pick("Fan curve · \(curveSteps.count) steps", "Courbe ventilateur · \(curveSteps.count) paliers"))
                                .font(Theme.Typo.body)
                                .fontWeight(.medium)
                                .foregroundStyle(Theme.Ink.primary)
                        }
                    }
                    ForEach(rules.filter { !isCurveRule($0) }) { ruleRow($0) }
                }
            }
        }
    }

    private func ruleRow(_ rule: CoolingRule) -> some View {
        FanRuleRow(rule: rule,
                   onToggle: { enabled in Task { await setEnabled(enabled, rule: rule) } },
                   onEdit: { editorTarget = .edit(rule) },
                   onDelete: { Task { await control.deleteRule(id: rule.id); await refreshRules() } })
    }

    // MARK: Data

    private func refreshCapability() async {
        let available = await control.controlAvailable()
        let accepted = await control.warningAcknowledged()
        if available != controlAvailable { controlAvailable = available }
        // Approval granted: the request is answered, so a later withdrawal reads helperOff.
        if available && enableRequested { enableRequested = false }
        if accepted != acknowledged { acknowledged = accepted }
    }

    private func refreshLive() async {
        let newFans = await control.fans()
        let newDesired = await control.desiredTargets()
        if newFans != fans { fans = newFans }
        if newDesired != desired { desired = newDesired }
    }

    private func refreshRules() async {
        rules = await control.rules().sorted { $0.tempThreshold < $1.tempThreshold }
    }

    private func enable() async {
        enableError = await control.enableControl()
        if enableError == nil { enableRequested = true }
        await refreshCapability()
    }

    /// An on-demand command. Re-checks the gate at the press, then shows the engine's
    /// new wish at once (the mode badge follows on the next SMC read).
    private func command(_ action: @escaping () async -> Void) {
        guard unlocked else { return }
        Task {
            await action()
            await refreshLive()
        }
    }

    /// Replace the previous curve steps with `curve`. Hand-written rules are untouched.
    private func applyCurveAsRules(_ curve: FanCurve) async {
        for rule in rules where isCurveRule(rule) { await control.deleteRule(id: rule.id) }
        for rule in curve.asCoolingRules() { await control.addRule(rule) }
        await refreshRules()
    }

    private func removeCurveRules() async {
        for rule in rules where isCurveRule(rule) { await control.deleteRule(id: rule.id) }
        await refreshRules()
    }

    private func apply(_ result: FanRuleEditorResult) async {
        switch result {
        case .save(let rule, let isNew):
            if isNew { await control.addRule(rule) } else { await control.updateRule(rule) }
        case .delete(let id):
            await control.deleteRule(id: id)
        }
        await refreshRules()
    }

    private func setEnabled(_ enabled: Bool, rule: CoolingRule) async {
        await control.setRuleEnabled(enabled, id: rule.id)
        await refreshRules()
    }

    private func restoreDefaults() async {
        await control.restoreDefaultRules()
        await refreshRules()
    }

    private func confirmAcknowledge() async {
        await control.acknowledgeWarning()
        await refreshCapability()
    }
}

// MARK: - Telemetry leaves

/// Runs `action` once per sensors snapshot. `DashboardModel` publishes only while a
/// dashboard window is on screen, so the pane freezes with the rest of the app.
private struct FanSensorsTick: View {
    @Environment(DashboardModel.self) private var dashboard
    let action: () -> Void

    var body: some View {
        Color.clear.onChange(of: dashboard.snapshot(.sensors)?.timestamp) { _, _ in action() }
    }
}
