import SwiftUI
import Charts
import SanoCore

struct SensorInspector: View {
    @Environment(\.localization) private var loc
    let row: SensorRow
    let kind: SensorKind
    let now: Date
    let peers: [SensorRow]
    let close: () -> Void

    var body: some View {
        let color = kind.tint(row.value)
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            SectionHeader(title: loc.pick("Sensor inspector", "Inspecteur de capteur")) {
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(loc.pick("Close inspector", "Fermer l’inspecteur"))
            }
            HStack {
                Text(row.id).font(Theme.Typo.title.monospaced())
                Spacer()
                let confidence = row.identity.confidence
                let icon = switch confidence {
                case .known: "checkmark.seal"
                case .likely: "questionmark.circle"
                case .undocumented: "doc"
                }
                StatusLabel(confidence.label(loc), systemImage: icon, style: .chip)
            }
            if let name = row.identity.name { Text(name.label(loc)).foregroundStyle(Theme.Ink.secondary) }
            Text(loc.pick("Last 10 minutes · \(kind.unit)", "10 dernières minutes · \(kind.unit)"))
                .font(Theme.Typo.caption).foregroundStyle(Theme.Ink.secondary)
            let cadence = SensorsProvider.interval(for: kind.metric, key: row.id)
            let runs = powerTimelineRuns(row.history.map(\.time), maxGap: 2 * cadence)
            Chart {
                ForEach(Array(zip(row.history, runs)), id: \.0.time) { point, run in
                    LineMark(x: .value(loc.pick("Time", "Heure"), point.time),
                             y: .value(kind.unit, point.value), series: .value("Run", run))
                        .foregroundStyle(color)
                }
                PointMark(x: .value(loc.pick("Time", "Heure"), row.readAt),
                          y: .value(kind.unit, row.value))
                    .foregroundStyle(color).symbolSize(22)
            }
            .chartXScale(domain: now.addingTimeInterval(-row.history.duration)...now)
            .chartYScale(domain: .automatic(includesZero: false))
            .sanoChartChrome()
            .frame(height: 144)
            VStack(spacing: Theme.Space.s) {
                reading(loc.pick("Now", "Actuel"), row.value,
                        detail: PaneFormat.clock(row.readAt, seconds: true))
                if let stats = row.history.statistics {
                    reading(loc.pick("Average", "Moyenne"), stats.average)
                    reading(loc.pick("Minimum", "Minimum"), stats.minimum)
                    reading(loc.pick("Maximum", "Maximum"), stats.maximum)
                }
            }
            Divider()
            let heading = kind == .temperature
                ? loc.pick("Other sensors · \(loc[row.zone.localizedKey])", "Autres capteurs · \(loc[row.zone.localizedKey])")
                : loc[kind.title]
            Text(heading).font(Theme.Typo.headline).accessibilityAddTraits(.isHeader)
            if peers.isEmpty {
                Text(loc.pick("No other readings", "Aucun autre relevé"))
                    .font(Theme.Typo.caption).foregroundStyle(Theme.Ink.secondary)
            }
            ForEach(peers) { peer in
                reading(peer.id, peer.value)
            }
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .verreTile(radius: Theme.Radius.card)
    }

    private func reading(_ label: String, _ value: Double, detail: String? = nil) -> some View {
        ValueRow(label, value: kind.reading(value), detail: detail,
                 symbol: kind == .temperature ? "circle.fill" : nil, symbolTint: kind.tint(value))
    }
}
