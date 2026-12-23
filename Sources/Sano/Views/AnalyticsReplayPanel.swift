import SwiftUI
import SanoCore

/// Captured-state card for incident replay: the readings and top processes the
/// engine snapshotted when the rule fired, as stored, with no re-query. The rule,
/// value and threshold are in the replay banner above. The caller omits the card
/// when the snapshot holds neither readings nor processes (network incidents).
struct AnalyticsReplayPanel: View {
    @Environment(\.localization) private var loc
    let incident: Incident

    private var snapshot: CapturedSnapshot { incident.capturedSnapshot }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if !snapshot.readings.isEmpty {
                    section(loc[.alertsSnapshotReadings]) {
                        ForEach(snapshot.readings) { reading in
                            ValueRow(readingLabel(reading),
                                     value: AnalyticsMetricFormat.string(reading.value, for: reading.metric,
                                                                         language: loc.language),
                                     symbol: "circle.fill", symbolTint: Theme.metricColor(reading.metric))
                        }
                    }
                }
                if !snapshot.processes.isEmpty {
                    section(loc[.alertsSnapshotProcesses]) { processGrid }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            SectionHeader(title: loc[.replayCapturedState])
        }
    }

    private var processGrid: some View {
        Grid(alignment: .leading, horizontalSpacing: Theme.Space.m, verticalSpacing: Theme.Space.xs) {
            GridRow {
                Text(loc.pick("Name", "Nom"))
                Text("CPU").gridColumnAlignment(.trailing)
                Text(loc.pick("Memory", "Mémoire")).gridColumnAlignment(.trailing)
            }
            .font(Theme.Typo.caption)
            .foregroundStyle(Theme.Ink.tertiary)
            .accessibilityHidden(true)

            ForEach(snapshot.processes.prefix(6)) { proc in
                let cpu = AnalyticsMetricFormat.string(proc.cpuPercent, unit: .percent, language: loc.language)
                let memory = AnalyticsMetricFormat.string(proc.residentBytes, unit: .bytes, binary: true,
                                                          language: loc.language)
                GridRow {
                    Text(proc.name)
                        .foregroundStyle(Theme.Ink.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(cpu)
                    Text(memory)
                }
                .font(Theme.Typo.callout)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.primary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(proc.name)
                .accessibilityValue("CPU \(cpu), \(loc.pick("memory", "mémoire")) \(memory)")
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(title)
                .font(Theme.Typo.eyebrow)
                .textCase(.uppercase)
                .tracking(Theme.Tracking.eyebrow)
                .foregroundStyle(Theme.Ink.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    /// A reading's sensor label if it has one, otherwise the metric's name.
    private func readingLabel(_ reading: CapturedReading) -> String {
        reading.label.isEmpty ? AlertFormat.metricLabel(reading.metric, loc) : reading.label
    }
}

struct AnalyticsReplayBanner: View {
    @Environment(\.localization) private var loc
    let incident: Incident
    let compact: Bool
    let exitReplay: () -> Void

    var body: some View {
        let text = HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(Theme.Ink.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(replayTitle(incident))
                    .font(Theme.Typo.headline)
                    .foregroundStyle(Theme.Ink.primary)
                Text(replayDetail(incident))
                    .font(Theme.Typo.callout)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        let exit = Button(loc[.replayExit]) { exitReplay() }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
        return GroupBox {
            Group {
                if compact {
                    VStack(alignment: .leading, spacing: Theme.Space.m) { text; exit }
                } else {
                    HStack(alignment: .center, spacing: Theme.Space.l) { text; Spacer(minLength: 0); exit }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func replayTitle(_ incident: Incident) -> String {
        guard let context = incident.capturedSnapshot.networkContext else { return incident.ruleName }
        return context.kind == .newListener ? loc[.networkIncidentNewListener] : loc[.networkIncidentNewOutbound]
    }

    /// Fired time, then value and threshold in the unit the rule kind tested. A
    /// network incident's value and threshold are inert, so it states the time only.
    private func replayDetail(_ incident: Incident) -> String {
        let fired = loc.string(.alertsIncidentFiredAt, incident.firedAt.formatted(
            Date.FormatStyle(date: .abbreviated, time: .standard).locale(loc.locale)))
        guard incident.capturedSnapshot.networkContext == nil else { return fired }
        let value = AnalyticsMetricFormat.incidentValue(incident.triggeringValue, incident: incident, language: loc.language)
        let threshold = AnalyticsMetricFormat.incidentValue(incident.threshold, incident: incident, language: loc.language)
        return [fired,
                loc.string(.alertsIncidentValue, value),
                loc.string(.alertsIncidentThreshold, incident.kind == .correlation
                    ? "r \(incident.op.rawValue) " + AnalyticsMetricFormat.decimal(incident.threshold, fraction: 2, locale: loc.locale)
                    : "\(incident.op.rawValue) \(threshold)")].joined(separator: " · ")
    }
}
