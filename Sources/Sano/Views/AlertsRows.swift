import SwiftUI
import SanoCore

/// A row's text is never wider than this: its time, reading and switch stay next to
/// the text instead of sitting at the far edge of a wide tile.
private let alertRowMeasure: CGFloat = 560

private func networkSymbol(_ kind: NetworkWatchKind) -> String {
    kind == .newListener ? "dot.radiowaves.left.and.right" : "arrow.up.right"
}

/// The leading glyph of a rule or an incident. Identity is the shape, in one neutral
/// ink: a module colour here would read as a status (CPU is green, Sensors is red).
private struct AlertGlyph: View {
    let symbol: String
    var dimmed = false

    var body: some View {
        Image(systemName: symbol)
            .font(Theme.Typo.callout)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(Theme.Ink.secondary)
            .opacity(dimmed ? 0.4 : 1)
            .frame(width: 20)
            .accessibilityHidden(true)
    }
}

// MARK: - Rule rows

/// One threshold rule: glyph, name, condition, its live reading, and the switch.
/// Clicking the text opens the editor; the context menu also deletes.
struct RuleRow: View {
    @Environment(\.localization) private var loc

    let rule: AlertRule
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        AlertRuleRowBody(
            symbol: rule.metric.module.symbol,
            title: rule.name,
            detail: AlertFormat.condition(rule, loc),
            enabled: rule.enabled,
            onToggle: onToggle,
            onEdit: onEdit
        ) {
            RuleLiveValue(rule: rule)
        }
        .contextMenu {
            Button(loc.pick("Edit…", "Modifier…"), action: onEdit)
            Button(loc.pick("Delete…", "Supprimer…"), role: .destructive, action: onDelete)
        }
    }
}

/// One network-watch rule: glyph, kind, summary (cooldown, allowlist size), switch.
/// No live value: the pane does not hold what the watcher tests.
struct NetworkRuleRow: View {
    @Environment(\.localization) private var loc

    let rule: NetworkWatchRule
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void

    var body: some View {
        AlertRuleRowBody(
            symbol: networkSymbol(rule.kind),
            title: NetworkRuleFormat.kindLabel(rule.kind, loc),
            detail: NetworkRuleFormat.summary(rule, loc),
            enabled: rule.enabled,
            onToggle: onToggle,
            onEdit: onEdit
        ) {
            EmptyView()
        }
        .contextMenu {
            Button(loc.pick("Edit…", "Modifier…"), action: onEdit)
        }
    }
}

/// The construction both rule rows share: a clickable label, then what is not part of
/// the click (the live reading, the switch), System Settings style.
private struct AlertRuleRowBody<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    let enabled: Bool
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Button(action: onEdit) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                    AlertGlyph(symbol: symbol, dimmed: !enabled)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(Theme.Typo.body)
                            .fontWeight(.medium)
                            .foregroundStyle(enabled ? Theme.Ink.primary : Theme.Ink.secondary)
                        Text(detail)
                            .font(Theme.Typo.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.Ink.secondary)
                            .lineLimit(3)
                    }
                    .multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(VerreRowButtonStyle())
            .accessibilityLabel("\(title), \(detail)")

            trailing

            // Off is said by the switch; the dimmed glyph and name only repeat it.
            Toggle(title, isOn: Binding(get: { enabled }, set: { onToggle($0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(maxWidth: alertRowMeasure, alignment: .leading)
    }
}

/// The current reading of an enabled threshold rule, with a warning glyph while its
/// condition is met. The only view of the pane that reads live samples, so the pane
/// and its rows are not re-evaluated on every telemetry tick. Other kinds (rate,
/// anomaly, correlation) show nothing: the tested quantity lives inside the engine
/// and is not estimated here.
private struct RuleLiveValue: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    let rule: AlertRule

    var body: some View {
        if rule.kind == .threshold, rule.enabled {
            if let value = AlertFormat.liveValue(dashboard.samples(rule.metric).map(\.value), op: rule.op) {
                let text = AnalyticsMetricFormat.string(value, for: rule.metric, language: loc.language)
                let isMet = rule.op.matches(value, rule.threshold)
                let label = loc.pick("Current reading", "Mesure actuelle")
                let metText = loc.pick("Condition met right now", "Condition remplie en ce moment")
                HStack(spacing: Theme.Space.xs) {
                    if isMet {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.Semantic.warn)
                            .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                    // Plain text on purpose: digits rolling every second down a column
                    // would be constant motion for no information.
                    Text(text)
                        .monospacedDigit()
                        .foregroundStyle(isMet ? Theme.Ink.primary : Theme.Ink.secondary)
                }
                .font(Theme.Typo.callout)
                .sanoAnimation(Theme.Motion.value, value: isMet)
                // The journal may legitimately still be empty while the condition is met.
                .help(isMet
                      ? loc.pick("Condition met right now. The rule fires once it has held for its hold time, and not during its cooldown.",
                                 "Condition remplie en ce moment. La règle se déclenche une fois la durée de maintien écoulée, hors période de pause.")
                      : label)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityValue(isMet ? "\(text), \(metText)" : text)
            } else if dashboard.hasLiveData(rule.metric.module) {
                Text(loc.pick("No reading", "Aucune mesure"))
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .help(loc.pick("This metric isn’t reporting on this Mac right now, so the rule can’t fire.",
                                   "Cette métrique n’est pas mesurée sur ce Mac pour l’instant : la règle ne peut pas se déclencher."))
            }
        }
    }
}

// MARK: - Incident row

/// One fired incident in the journal: the glyph of its rule, the rule name, when it
/// fired, what triggered it, and a peek of the captured top process. Clicking opens
/// the replay in Analytics.
struct IncidentRow: View {
    @Environment(\.localization) private var loc

    let incident: Incident
    let onReplay: () -> Void

    var body: some View {
        Button(action: onReplay) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                AlertGlyph(symbol: network.map { networkSymbol($0.kind) } ?? incident.metric.module.symbol)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                        Text(title)
                            .font(Theme.Typo.body)
                            .fontWeight(.medium)
                            .foregroundStyle(Theme.Ink.primary)
                        Spacer(minLength: Theme.Space.s)
                        let time = AlertFormat.firedAt(incident.firedAt, loc)
                        Text(time)
                            .font(Theme.Typo.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.Ink.secondary)
                            // "Fired" is noise on every visible row; VoiceOver keeps it.
                            .accessibilityLabel(loc.string(.alertsIncidentFiredAt, time))
                        Image(systemName: "clock.arrow.circlepath")
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.Ink.tertiary)
                            .accessibilityHidden(true)
                    }

                    if let context = network {
                        networkDetail(context)
                    } else {
                        thresholdDetail
                    }
                }
            }
            .frame(maxWidth: alertRowMeasure, alignment: .leading)
        }
        .buttonStyle(VerreRowButtonStyle())
        .help(loc[.alertsIncidentReplay])
        .accessibilityHint(loc[.alertsIncidentReplay])
    }

    // MARK: Incident kind

    /// The captured network context, present iff this is a network-watch incident.
    private var network: NetworkIncidentContext? {
        incident.capturedSnapshot.networkContext
    }

    /// A localized heading for network incidents (the stored `ruleName` is the raw
    /// kind token there, not user copy), else the threshold rule's own name.
    private var title: String {
        guard let context = network else { return incident.ruleName }
        return context.kind == .newListener
            ? loc[.networkIncidentNewListener]
            : loc[.networkIncidentNewOutbound]
    }

    // MARK: Detail blocks

    private func kindValue(_ value: Double) -> String {
        AnalyticsMetricFormat.incidentValue(value, incident: incident, language: loc.language)
    }

    /// The threshold with its operator: "> 95 %", or "r > 0.90" for a correlation.
    private var thresholdText: String {
        incident.kind == .correlation
            ? "r \(incident.op.rawValue) " + AnalyticsMetricFormat.decimal(incident.threshold, fraction: 2, locale: loc.locale)
            : "\(incident.op.rawValue) \(kindValue(incident.threshold))"
    }

    @ViewBuilder
    private var thresholdDetail: some View {
        HStack(spacing: Theme.Space.m) {
            Text(loc.string(.alertsIncidentValue, kindValue(incident.triggeringValue)))
                .fontWeight(.medium)
                .foregroundStyle(Theme.Ink.primary)
            Text(loc.string(.alertsIncidentThreshold, thresholdText))
                .foregroundStyle(Theme.Ink.secondary)
        }
        .font(Theme.Typo.caption)
        .monospacedDigit()

        // Nothing when the snapshot captured no process.
        if let top = incident.capturedSnapshot.processes.max(by: { $0.cpuPercent < $1.cpuPercent }) {
            let peek = "\(top.name) · \(PaneFormat.percent(top.cpuPercent))"
            Text(loc.pick("Top process: \(peek)", "Processus principal : \(peek)"))
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1)
        }
    }

    /// The offending process, the local→remote endpoint, and (for outbound) the
    /// capture-time reverse-DNS. A line whose data is absent is not built.
    private func networkDetail(_ context: NetworkIncidentContext) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            contextLine(loc[.networkIncidentProcess], NetworkIncidentFormat.process(context))
            contextLine(context.remoteAddress == nil ? loc[.networkIncidentLocal] : loc[.networkIncidentRemote],
                        NetworkIncidentFormat.endpoint(context))
            if let host = NetworkIncidentFormat.host(context) {
                contextLine(loc[.networkIncidentHost], host)
            }
        }
        .font(Theme.Typo.caption)
        .monospacedDigit()
    }

    private func contextLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
            Text(label)
                .foregroundStyle(Theme.Ink.secondary)
            Text(value)
                .foregroundStyle(Theme.Ink.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// Localized projection of a captured `NetworkIncidentContext` into the journal row's
/// process / endpoint / host lines.
enum NetworkIncidentFormat {
    /// The offending process and its pid, e.g. "nc · PID 1234". Falls back to the pid
    /// alone when the process name was unavailable at capture.
    static func process(_ context: NetworkIncidentContext) -> String {
        let name = context.processName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "PID \(context.pid)" : "\(name) · PID \(context.pid)"
    }

    /// The endpoint: the bound local socket for a pure listener, or "local → remote"
    /// once an outbound peer exists.
    static func endpoint(_ context: NetworkIncidentContext) -> String {
        let local = address(context.localAddress, context.localPort)
        guard let remoteAddr = context.remoteAddress else { return local }
        let remote = address(remoteAddr, context.remotePort)
        return "\(local) → \(remote)"
    }

    /// The capture-time reverse-DNS of the remote endpoint, or `nil` when unresolved /
    /// not applicable (the background watcher does no DNS; this is resolved locally at
    /// capture only).
    static func host(_ context: NetworkIncidentContext) -> String? {
        guard let dns = context.reverseDNS?.trimmingCharacters(in: .whitespaces), !dns.isEmpty else {
            return nil
        }
        return dns
    }

    private static func address(_ addr: String, _ port: Int?) -> String {
        let host = addr.isEmpty ? "—" : addr
        guard let port, port > 0 else { return host }
        return "\(host):\(port)"
    }
}
