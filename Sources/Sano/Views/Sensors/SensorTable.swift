import SwiftUI
import SanoCore

struct SensorTable: View {
    @Environment(\.localization) private var loc
    let kind: SensorKind
    let rows: [SensorRow]
    let now: Date
    @Binding var selection: String?
    @Binding var otherExpanded: Bool
    @State private var sortOrder = [KeyPathComparator(\SensorRow.value, order: .reverse)]

    var body: some View {
        let sorted = rows.sorted(using: sortOrder + [KeyPathComparator(\SensorRow.id)])
        let groups = Dictionary(grouping: sorted, by: \.zone)
        Table(of: SensorRow.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(loc.pick("Sensor", "Capteur"), value: \.id) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.id).font(Theme.Typo.body.monospaced())
                    if let name = row.identity.name {
                        Text(name.label(loc)).font(Theme.Typo.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .width(min: 68, ideal: 135)

            TableColumn(loc.pick("Last 60 s", "60 dernières s")) { row in
                let cutoff = now.addingTimeInterval(-60)
                let points = row.history.reversed().prefix { $0.time >= cutoff }.reversed()
                if points.count >= 2 {
                    Sparkline(points: points, color: kind.tint(row.value),
                              cadence: SensorsProvider.interval(for: kind.metric, key: row.id))
                        .frame(height: 20).clipped()
                } else {
                    Text("—").foregroundStyle(.secondary)
                }
            }
            .width(min: 42, ideal: 90, max: 125)

            TableColumn(loc.pick("Reading", "Valeur"), value: \.value) { row in
                Text(kind.reading(row.value))
                    .foregroundStyle(kind.tint(row.value))
                    .monospacedDigit()
                    .help(PaneFormat.clock(row.readAt, seconds: true))
            }
            .width(min: 65, ideal: 82, max: 110)
            .alignment(.numeric)

            TableColumn(loc.pick("Min–max", "Min–max")) { row in
                if let stats = row.history.statistics {
                    Text("\(kind.number(stats.minimum))–\(kind.reading(stats.maximum))")
                        .font(Theme.Typo.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .width(min: 100, ideal: 126, max: 160)
            .alignment(.numeric)

            TableColumn(loc.pick("Trend", "Tendance")) { row in
                let trend = row.history.trend(at: now, resolution: kind.precision == 2 ? 0.01 : 0.1)
                let (symbol, word) = switch trend {
                case .rising: ("arrow.up.right", loc.pick("Rising", "En hausse"))
                case .falling: ("arrow.down.right", loc.pick("Falling", "En baisse"))
                case .steady: ("arrow.right", loc.pick("Steady", "Stable"))
                case nil: ("minus", loc.pick("Waiting for readings", "En attente de relevés"))
                }
                Image(systemName: symbol).foregroundStyle(.secondary)
                    .accessibilityLabel(word).help(loc.pick("\(word) · Last 30 s", "\(word) · 30 dernières s"))
            }
            .width(min: 42, ideal: 52, max: 72)
        } rows: {
            if kind == .temperature {
                ForEach(ThermalZone.allCases, id: \.self) { zone in
                    if let members = groups[zone] {
                        if zone == .other {
                            Section(loc[zone.localizedKey], isExpanded: $otherExpanded) {
                                ForEach(members) { TableRow($0) }
                            }
                        } else {
                            Section(loc[zone.localizedKey]) { ForEach(members) { TableRow($0) } }
                        }
                    }
                }
            } else {
                Section(loc[kind.title]) { ForEach(sorted) { TableRow($0) } }
            }
        }
        .verreTable()
        .accessibilityLabel(loc[kind.title])
        .contextMenu(forSelectionType: String.self) { ids in
            if let row = rows.first(where: { ids.contains($0.id) }) {
                Button(loc.pick("Copy", "Copier")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copyText(row), forType: .string)
                }
            }
        }
        .copyable(rows.filter { $0.id == selection }.map(copyText))
    }

    private func copyText(_ row: SensorRow) -> String { "\(row.id)\t\(kind.reading(row.value))" }
}
