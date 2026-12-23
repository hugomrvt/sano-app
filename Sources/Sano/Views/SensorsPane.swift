import SwiftUI
import SanoCore

struct SensorsPane: View {
    @Environment(\.localization) private var loc
    private let model = SensorPaneModel.shared
    @SceneStorage("sensors.kind") private var kind = SensorKind.temperature
    @State private var zoneFilter: ThermalZone?
    @State private var query = ""
    @State private var selection: String?
    @State private var selectedInNarrowLayout = false
    @State private var otherExpanded = false

    var body: some View {
        let source = model.rows(kind)
        let visible = source.filter { row in
            (kind != .temperature || zoneFilter == nil || zoneFilter == row.zone)
                && (query.isEmpty || row.id.localizedStandardContains(query)
                    || row.identity.name?.label(loc).localizedStandardContains(query) == true
                    || (kind == .temperature && loc[row.zone.localizedKey].localizedStandardContains(query)))
        }
        let selected = visible.first { $0.id == selection }
        PaneScaffold { metrics in
            let columns = metrics.width >= 700 ? 4 : 2
            let wide = metrics.fitsSecondary()
            let tableHeight = max(320, metrics.height - 155)
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                SensorSummary(model: model, columns: columns)
                if model.session.tick == 0 {
                    CollectingState(title: loc[.collectingTitle],
                                    message: loc.pick("Waiting for the first SMC readings.",
                                                      "En attente des premiers relevés SMC."),
                                    systemImage: "thermometer.medium")
                } else if model.hasReadings {
                    SensorZoneGrid(model: model, columns: columns, selected: kind == .temperature ? zoneFilter : nil) { zone in
                        zoneFilter = kind == .temperature && zoneFilter == zone ? nil : zone
                        kind = .temperature
                        if zoneFilter == .other { otherExpanded = true }
                    }
                    controls(count: visible.count, oneLine: metrics.width >= 780)
                    HStack(alignment: .top, spacing: Theme.Layout.gap) {
                        GroupBox {
                            SensorTable(kind: kind, rows: visible, now: model.session.now,
                                        selection: Binding(get: { selection }, set: { id in
                                            selection = id
                                            selectedInNarrowLayout = !wide
                                        }), otherExpanded: $otherExpanded)
                                .overlay { if visible.isEmpty { emptyRows(hasSource: !source.isEmpty) } }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: tableHeight)
                        if wide, let selected {
                            ScrollView { inspector(selected, source: source) }
                                .scrollBounceBehavior(.basedOnSize)
                                .frame(width: Theme.Layout.secondaryColumn, height: tableHeight)
                        }
                    }
                } else {
                    ContentUnavailableView(
                        loc.pick("No SMC readings", "Aucun relevé SMC"), systemImage: "thermometer.medium.slash",
                        description: Text(loc.pick("The SMC isn’t reporting any sensors on this Mac.",
                                                   "Le SMC ne renvoie aucun capteur sur ce Mac.")))
                }
            }
            .onChange(of: wide) { _, isWide in
                selectedInNarrowLayout = false
                if !isWide { selection = nil }
            }
            .sheet(isPresented: Binding(get: { !wide && selectedInNarrowLayout && selected != nil }, set: { shown in
                if !shown && !wide { selection = nil }
            })) {
                if let selected {
                    ScrollView { inspector(selected, source: source) }
                        .frame(minWidth: 340, idealWidth: 390, minHeight: 420, idealHeight: 520)
                }
            }
        }
        .background { SensorSnapshotFeed(model: model) }
        .onChange(of: kind) { _, _ in selection = nil }
        .onChange(of: selected?.id) { _, id in if id == nil { selection = nil } }
        .onChange(of: query) { _, text in if !text.isEmpty { otherExpanded = true } }
    }

    private func inspector(_ row: SensorRow, source: [SensorRow]) -> some View {
        let peers = source.filter { $0.zone == row.zone && $0.id != row.id }.sorted { $0.id < $1.id }
        return SensorInspector(row: row, kind: kind, now: model.session.now, peers: peers) { selection = nil }
    }

    private func controls(count: Int, oneLine: Bool) -> some View {
        let layout = oneLine ? AnyLayout(HStackLayout(spacing: Theme.Space.m))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s))
        return layout {
            kindPicker.fixedSize(horizontal: oneLine, vertical: false)
            filters(count: count)
        }
    }

    private var kindPicker: some View {
        Picker(loc.pick("Reading type", "Type de mesure"), selection: $kind) {
            ForEach(SensorKind.allCases, id: \.self) { Text(loc[$0.title]).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func filters(count: Int) -> some View {
        HStack(spacing: Theme.Space.s) {
            Text(loc.pick("\(count) sensors", "\(count) capteurs"))
                .font(Theme.Typo.caption).foregroundStyle(Theme.Ink.secondary)
            if kind == .temperature, let zoneFilter {
                Button { self.zoneFilter = nil } label: {
                    Label(loc[zoneFilter.localizedKey], systemImage: "xmark.circle")
                }
                .help(loc.pick("Clear zone filter", "Effacer le filtre de zone"))
            }
            Spacer(minLength: 0)
            PaneFilterField(text: $query, prompt: loc.pick("Filter sensors", "Filtrer les capteurs"),
                            help: loc.pick("Filter by key, name or zone (⌘F)", "Filtrer par clé, nom ou zone (⌘F)"))
        }
    }

    @ViewBuilder
    private func emptyRows(hasSource: Bool) -> some View {
        if hasSource {
            ContentUnavailableView(loc.pick("No matching sensors", "Aucun capteur correspondant"),
                                   systemImage: "magnifyingglass")
        } else if kind != .temperature && model.session.tick < 6 {
            CollectingState(title: loc[.collectingTitle],
                            message: loc.pick("Power rails are sampled less often than temperatures.",
                                              "Les rails sont relevés moins souvent que les températures."),
                            systemImage: "bolt")
        } else {
            let text = switch kind {
            case .temperature: loc.pick("No temperatures reported", "Aucune température relevée")
            case .voltage: loc[.sensorsVoltageEmpty]
            case .current: loc[.sensorsCurrentEmpty]
            case .power: loc[.sensorsPowerEmpty]
            }
            ContentUnavailableView(text, systemImage: "sensor")
        }
    }
}

/// Keep unrelated dashboard ticks out of the charts. DetailHost removes this
/// observer when navigating away, and a hidden dashboard stops feeding the session.
private struct SensorSnapshotFeed: View {
    @Environment(DashboardModel.self) private var dashboard
    let model: SensorPaneModel

    var body: some View {
        let onScreen = dashboard.isOnScreen
        let snapshot = onScreen ? dashboard.snapshot(.sensors) : nil
        Color.clear
            .onChange(of: onScreen, initial: true) { _, visible in
                if visible { update(snapshot) } else { model.pause() }
            }
            .onChange(of: snapshot?.timestamp) { _, _ in
                if onScreen { update(snapshot) }
            }
            .onDisappear { model.pause() }
    }

    private func update(_ snapshot: ModuleSnapshot?) {
        guard dashboard.dashboardWindowVisible?() != false else { model.pause(); return }
        guard let snapshot else { return }
        let lifetime = SensorSession.railLifetime
        let recent = model.session.tick == 0
            ? dashboard.recent(.sensors, within: lifetime, maxGap: lifetime, through: snapshot.timestamp)
            : []
        model.record(snapshot, seedingFrom: recent)
    }
}
