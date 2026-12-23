import SwiftUI
import SanoCore

struct SensorSummary: View {
    @Environment(\.localization) private var loc
    @State private var pressure = ThermalLevel(ProcessInfo.processInfo.thermalState)
    @State private var limits: [FanInfo]?
    let model: SensorPaneModel
    let columns: Int

    var body: some View {
        let die = model.temperatureRows.filter(\.identity.isCPUDie).max { ($0.value, $0.id) < ($1.value, $1.id) }
        let air = model.zones[.airflow]
        let palm = model.zones[.palmRest]
        let fans = model.session.readings(.sensorFanRPM).sorted { $0.id < $1.id }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.m), count: columns),
                  spacing: Theme.Space.m) {
            tile(loc[.thermalPressureHeader]) {
                StatusLabel(pressure.label(loc), systemImage: pressure.symbol, tint: pressure.color, style: .chip)
                    .help(pressure.caption(loc))
                Text(loc.pick("Reported by macOS", "Indiquée par macOS")).font(Theme.Typo.caption)
            }
            tile(loc.pick("Hottest CPU die", "Puce CPU la plus chaude")) {
                temperature(die?.value)
                Text(die?.id ?? "—").monospaced()
            }
            tile(loc.pick("Warmest air", "Air le plus chaud")) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                    temperature(air?.hottest)
                    if let air { Text(air.hottestKey).monospaced() }
                }
                let value = palm.map { PaneFormat.celsius($0.hottest) } ?? "—"
                Text(loc.pick("Palm rest · \(value)", "Repose-poignets · \(value)"))
            }
            tile(loc[.sensorsFanHeader]) {
                if fans.isEmpty {
                    Text("—").font(Theme.Typo.figure)
                    Text(model.session.tick == 0 ? loc[.collectingTitle] : loc.pick("No fan detected", "Aucun ventilateur détecté"))
                }
                ForEach(fans) { fan in
                    if let rpm = fan.history.last?.value {
                        let unit = loc.pick("rpm", "tr/min")
                        let range = limits?.first { "F\($0.id)Ac" == fan.id }
                        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                            Text(fan.id).monospaced()
                            Text(PaneFormat.unit(PaneFormat.decimal(rpm, fraction: 0), unit))
                                .font(Theme.Typo.callout.weight(.semibold))
                                .foregroundStyle(Theme.Ink.primary)
                            if let percent = range?.rangePercent(at: rpm) {
                                Text(PaneFormat.percent(percent))
                            } else {
                                Text("—").accessibilityLabel(loc.pick("RPM range unavailable", "Plage de vitesse indisponible"))
                            }
                        }
                        .monospacedDigit()
                        .help(loc.pick("Fan speed and percentage of its minimum–maximum range",
                                       "Vitesse et pourcentage de la plage minimale–maximale du ventilateur"))
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            pressure = ThermalLevel(ProcessInfo.processInfo.thermalState)
        }
        .task(id: fans.isEmpty) {
            guard !fans.isEmpty, limits == nil else { return }
            let reported = await AppServices.shared.system.fans()
            if !Task.isCancelled { limits = reported }
        }
        .onDisappear { limits = nil }
    }

    private func temperature(_ value: Double?) -> some View {
        StatBlock(value: value.map { PaneFormat.decimal($0, fraction: 1) } ?? "—",
                  unit: value == nil ? nil : "°C", valueColor: value.map { tempHeat($0) } ?? Theme.Ink.secondary,
                  animatesValue: false, size: .figure)
    }

    private func tile(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title).font(Theme.Typo.eyebrow).foregroundStyle(Theme.Ink.secondary)
            content()
        }
        .font(Theme.Typo.caption)
        .foregroundStyle(Theme.Ink.secondary)
        .padding(Theme.Space.m)
        .frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity, alignment: .topLeading)
        .verreTile(radius: Theme.Radius.card)
        .accessibilityElement(children: .combine)
    }
}

struct SensorZoneGrid: View {
    @Environment(\.localization) private var loc
    let model: SensorPaneModel
    let columns: Int
    let selected: ThermalZone?
    let select: (ThermalZone) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionHeader(title: loc.pick("Thermal zones", "Zones thermiques")) {
                Text(loc.pick("60 s maximum · Distribution 20–110 °C", "Maximum sur 60 s · Répartition 20–110 °C"))
                    .font(Theme.Typo.caption).foregroundStyle(Theme.Ink.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.m), count: columns),
                      spacing: Theme.Space.m) {
                ForEach(ThermalZone.allCases, id: \.self) { zone in
                    card(zone)
                }
            }
        }
    }

    private func card(_ zone: ThermalZone) -> some View {
        let stats = model.zones[zone]
        let color = stats.map { tempHeat($0.hottest) } ?? Theme.Ink.tertiary
        let median = stats.map { PaneFormat.celsius($0.median) } ?? "—"
        return Button { select(zone) } label: {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack {
                    Text(loc[zone.localizedKey]).font(Theme.Typo.headline)
                    Spacer(minLength: 0)
                    if zone == selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                }
                HStack {
                    Text(stats.map { PaneFormat.celsius($0.hottest) } ?? "—")
                        .font(Theme.Typo.metric).monospacedDigit().foregroundStyle(color)
                    Spacer(minLength: Theme.Space.xs)
                    if let trend = model.zoneHistory[zone], trend.count >= 2 {
                        Sparkline(points: trend, color: color, cadence: SensorsProvider.fastInterval)
                            .frame(maxWidth: 112).frame(height: 22).clipped()
                    }
                }
                Text(stats?.hottestKey ?? loc.pick("No reading", "Aucun relevé"))
                    .font(Theme.Typo.caption.monospaced())
                distribution(stats?.distribution ?? [])
                Text(loc.pick("Median \(median)", "Médiane \(median)"))
                    .font(Theme.Typo.caption).monospacedDigit()
            }
            .foregroundStyle(Theme.Ink.secondary)
            .padding(Theme.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(VerreTileButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(zone == selected ? [.isSelected] : [])
        .accessibilityHint(loc.pick("Toggle the zone filter", "Activer ou désactiver le filtre de zone"))
    }

    private func distribution(_ positions: [Double]) -> some View {
        Canvas { context, size in
            let track = CGRect(x: 0, y: size.height / 2 - 1, width: size.width, height: 2)
            context.fill(Path(roundedRect: track, cornerRadius: 1), with: .color(Theme.Stroke.strong))
            // Stack ticks at the same pixel so identical readings remain visible.
            let columns = Dictionary(grouping: positions) { ($0 * (size.width - 2)).rounded() }
            for (x, readings) in columns {
                let step = (size.height - 2) / CGFloat(readings.count)
                for (index, position) in readings.enumerated() {
                    let tick = CGRect(x: x, y: 1 + CGFloat(index) * step, width: 2, height: step * 0.8)
                    context.fill(Path(tick), with: .color(tempHeat(20 + 90 * position)))
                }
            }
        }
        .frame(height: 10)
        .accessibilityLabel(loc.pick("\(positions.count) sensors on a scale of 20 to 110 °C",
                                     "\(positions.count) capteurs sur une échelle de 20 à 110 °C"))
    }
}
