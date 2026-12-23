import SwiftUI
import SanoCore

/// The at-a-glance home pane (route `.overview`): a verdict in words with the readings
/// it is computed from, then a widget grid — ring + sparkline for the ratios
/// (processor, memory, graphics), the thermal schematic, and a figure + sparkline tile
/// for the flows (disks, network, battery, power). Every tile and evidence item opens
/// the pane that explains it.
///
/// Real data only: every value comes from the live `DashboardModel` snapshots. A tile
/// keeps its place while its module has not reported (so the grid does not reflow in
/// the first seconds) and goes once the module has reported without the reading.
struct OverviewPane: View {
    @Environment(DashboardModel.self) private var model
    @Environment(\.localization) private var loc
    @Bindable private var settings = AppServices.shared.settings
    @State private var isEditing = false

    /// Wired by the shell to switch the window route.
    var onNavigate: (DetailRoute) -> Void

    /// Processor load at or above this reads as "busy" in the verdict.
    private let busyCPU = 80.0
    /// Span of a sparkline. 60 s keeps the 1 s modules near 60 points per chart: six
    /// charts are redrawn as readings arrive, and this is what the CPU budget pays for.
    private static let sparkWindow: TimeInterval = 60

    /// Whether `module` has a tile. Not every Mac has a GPU reading, a battery,
    /// IOReport or SMC access: no reading, no tile.
    private func shows(_ module: ModuleID) -> Bool {
        guard model.availability(module) == .live else { return false }
        let pending = model.snapshot(module) == nil
        switch module {
        case .gpu, .battery, .power:
            return pending || headline(module) != nil
        case .sensors:
            return pending || !model.samples(.sensorTemperature).isEmpty || !model.samples(.sensorFanRPM).isEmpty
        default:
            return true
        }
    }

    var body: some View {
        Group {
            if isEditing {
                tileEditor
            } else {
                overview
            }
        }
        .toolbar {
            Button(isEditing ? loc.pick("Done", "Terminé") : loc.pick("Edit", "Modifier")) {
                isEditing.toggle()
            }
            .help(loc.pick("Customize Overview tiles", "Personnaliser les tuiles de la vue d’ensemble"))
        }
    }

    private var tileEditor: some View {
        let order = settings.overviewTiles.order
        let hidden = settings.overviewTiles.hidden
        let hiddenCount = order.filter(hidden.contains).count
        let visible = order.filter { !hidden.contains($0) && shows($0) }
        return List {
            Section(loc.pick("Drag tiles to reorder. Select the tiles to show.",
                             "Faites glisser les tuiles pour les réordonner. Cochez celles à afficher.")) {
                ForEach(Array(order.enumerated()), id: \.element) { index, module in
                    HStack {
                        Toggle(loc[module.nameKey], isOn: Binding(
                            get: { !settings.overviewTiles.hidden.contains(module) },
                            set: { visible in
                                if visible { settings.overviewTiles.hidden.remove(module) }
                                else { settings.overviewTiles.hidden.insert(module) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(visible == [module] || (!hidden.contains(module) && hiddenCount == order.count - 1))
                        .accessibilityActions {
                            if index > 0 {
                                Button(loc.pick("Move up", "Monter")) { settings.overviewTiles.order.swapAt(index, index - 1) }
                            }
                            if index + 1 < settings.overviewTiles.order.count {
                                Button(loc.pick("Move down", "Descendre")) { settings.overviewTiles.order.swapAt(index, index + 1) }
                            }
                        }
                        Spacer()
                        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .onMove { from, to in settings.overviewTiles.order.move(fromOffsets: from, toOffset: to) }
            }
            Button(loc.pick("Reset layout", "Réinitialiser la disposition")) { settings.overviewTiles.reset() }
                .disabled(!settings.overviewTiles.isCustomized)
        }
    }

    private var overview: some View {
        PaneScaffold { metrics in
            let hasData = model.snapshots.values.contains { model.availability($0.module) == .live && !$0.samples.isEmpty }
            Group {
                if hasData {
                    VStack(alignment: .leading, spacing: Theme.Space.xl) {
                        header(metrics)
                        grid(metrics)
                    }
                    .transition(.opacity)
                } else {
                    CollectingState(
                        title: loc[.overviewEmptyTitle],
                        message: loc[.overviewEmptyBody],
                        systemImage: "square.grid.2x2"
                    )
                    .frame(maxWidth: .infinity, minHeight: 320)
                    .transition(.opacity)
                }
            }
            .sanoAnimation(Theme.Motion.value, value: hasData)
        }
    }

    // MARK: Header

    /// One reading the verdict is computed from (or a place that explains it), as a
    /// button to the pane behind it.
    private struct Evidence: Identifiable {
        let id: String
        let symbol: String
        /// What is measured, in secondary ink before the state. nil when the state says it all.
        var name: String? = nil
        let state: String
        let spoken: String
        let help: String
        let route: DetailRoute
        var isWarning = false
    }

    private func header(_ metrics: PaneMetrics) -> some View {
        // Heat comes from macOS's own thermal state, not from a raw sensor maximum:
        // a single SMC key reading high does not mean the machine is throttling.
        let thermal = ThermalLevel(ProcessInfo.processInfo.thermalState)
        let pressure = model.value(.memPressure).map { Int($0) }
        let title = verdict(thermal: thermal, pressure: pressure)
        let items = evidence(thermal: thermal, pressure: pressure)
        return VStack(alignment: .leading, spacing: 6) {
            Text(freshness)
                .font(Theme.Typo.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
            // A display line: the one place tight tracking belongs.
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.8)
                .foregroundStyle(Theme.Ink.primary)
                .contentTransition(.opacity)
                .sanoAnimation(Theme.Motion.value, value: title)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                // One line from `regular`; two per row below it, where the widest French
                // pair still fits the narrowest content width.
                ForEach(items.rows(of: metrics.widthClass == .compact ? 2 : items.count), id: \.first?.id) { row in
                    HStack(spacing: Theme.Space.s) {
                        ForEach(row) { evidenceButton($0) }
                    }
                }
            }
            .padding(.top, Theme.Space.xs)
        }
    }

    /// "Right now", or when the frozen values were read while the window is not key.
    private var freshness: String {
        guard !model.isOnScreen, let tick = model.lastTick else { return loc.pick("Right now", "En ce moment") }
        let time = PaneFormat.clock(tick)
        return loc.pick("Paused · as of \(time)", "En pause · relevé de \(time)")
    }

    /// First match wins.
    private func verdict(thermal: ThermalLevel, pressure: Int?) -> String {
        let memory = loc.pick("Memory under pressure", "Mémoire sous pression")
        if thermal == .serious || thermal == .critical { return loc.pick("Running hot", "Ça chauffe") }
        if pressure == 4 { return memory }
        if let cpu = headline(.cpu)?.raw, cpu >= busyCPU { return loc.pick("Working hard", "En plein effort") }
        if thermal == .fair { return loc.pick("Warming up", "Ça monte en température") }
        if pressure == 2 { return memory }
        return loc.pick("All calm", "Tout est calme")
    }

    /// Only the readings that exist; Insights always, last.
    private func evidence(thermal: ThermalLevel, pressure: Int?) -> [Evidence] {
        func open(_ route: DetailRoute) -> String {
            let title = route.title(using: loc)
            return loc.pick("Open \(title)", "Ouvrir \(title)")
        }
        func reading(id: String, symbol: String, name: String, state: String,
                     route: DetailRoute, isWarning: Bool) -> Evidence {
            Evidence(id: id, symbol: symbol, name: name, state: state,
                     spoken: loc.pick("\(name): \(state)", "\(name) : \(state)"),
                     help: open(route), route: route, isWarning: isWarning)
        }

        var items: [Evidence] = []
        if thermal != .unknown {
            items.append(reading(id: "thermal", symbol: "thermometer.medium",
                                 name: loc.pick("Thermal state", "État thermique"), state: thermal.label(loc),
                                 route: .module(.system), isWarning: thermal != .nominal))
        }
        // 1 / 2 / 4 are the kernel's normal / warning / critical; anything else is unknown.
        let pressureWord: String? = switch pressure {
        case 1: loc[.memoryPressureNormal]
        case 2: loc[.memoryPressureWarning]
        case 4: loc[.memoryPressureCritical]
        default: nil
        }
        if let pressureWord {
            items.append(reading(id: "pressure", symbol: "memorychip",
                                 name: loc.pick("Memory pressure", "Pression mémoire"), state: pressureWord,
                                 route: .module(.memory), isWarning: pressure != 1))
        }
        // Only a non-zero count: the journal is seeded asynchronously, so "no alerts"
        // cannot be asserted in the first moments.
        let alerts = model.recentIncidentCount
        if alerts > 0 {
            items.append(Evidence(
                id: "alerts", symbol: "bell",
                state: alerts == 1 ? loc.pick("1 alert in 24 h", "1 alerte en 24 h")
                                   : loc.pick("\(alerts) alerts in 24 h", "\(alerts) alertes en 24 h"),
                spoken: alerts == 1 ? loc.pick("1 alert in the last 24 hours", "1 alerte ces dernières 24 heures")
                                    : loc.pick("\(alerts) alerts in the last 24 hours",
                                               "\(alerts) alertes ces dernières 24 heures"),
                help: open(.alerts), route: .alerts))
        }
        let insights = DetailRoute.insights.title(using: loc)
        items.append(Evidence(id: "insights", symbol: "sparkles", state: insights, spoken: insights,
                              help: loc.pick("A plain-language summary of recent history",
                                             "Un résumé en langage clair de l’historique récent"),
                              route: .insights))
        return items
    }

    /// A system bordered button: hover, press, focus ring and Increase Contrast are the
    /// system's. A state that is not normal changes glyph and weight, never colour alone.
    private func evidenceButton(_ item: Evidence) -> some View {
        Button { onNavigate(item.route) } label: {
            Label {
                HStack(spacing: Theme.Space.xs) {
                    if let name = item.name {
                        Text(name).foregroundStyle(Theme.Ink.secondary)
                    }
                    Text(item.state).fontWeight(item.isWarning ? .semibold : nil)
                }
                .lineLimit(1)
            } icon: {
                Image(systemName: item.isWarning ? "exclamationmark.triangle.fill" : item.symbol)
                    .foregroundStyle(item.isWarning ? Theme.Semantic.warn : Theme.Ink.secondary)
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .accessibilityLabel(item.spoken)
        .help(item.help)
    }

    // MARK: Grid

    @ViewBuilder
    private func grid(_ metrics: PaneMetrics) -> some View {
        if let visible = settings.overviewTiles.customTiles(showing: shows) {
            tileRows(visible, columns: metrics.widthClass.value(compact: 1, regular: 2, wide: 3))
        } else {
            defaultGrid(metrics)
        }
    }

    @ViewBuilder
    private func defaultGrid(_ metrics: PaneMetrics) -> some View {
        let gap = Theme.Layout.gap
        let vitals = [ModuleID.cpu, .memory, .gpu].filter(shows)
        let flows = OverviewTilePreferences.modules.filter { $0 != .sensors && !vitals.contains($0) && shows($0) }
        let schematicWidth = min(max(metrics.width * 0.42, 480), 680)
        if shows(.sensors), metrics.fitsSecondary(schematicWidth, minPrimary: 328) {
            VStack(spacing: gap) {
                // Vitals share the schematic tile's height, so both columns end on one line.
                HStack(alignment: .top, spacing: gap) {
                    VStack(spacing: gap) {
                        ForEach(vitals, id: \.self) { vitalTile($0) }
                    }
                    thermalTile.frame(width: schematicWidth)
                }
                .fixedSize(horizontal: false, vertical: true)
                tileRows(flows, columns: 4)
            }
        } else {
            VStack(spacing: gap) {
                if let first = vitals.first { vitalTile(first) }
                if vitals.count > 1 {
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(vitals.dropFirst(), id: \.self) { vitalTile($0) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                tileRows(flows, columns: metrics.widthClass == .compact ? 2 : 4)
                // Last: the tallest and least urgent tile must not push the flows under the fold.
                if shows(.sensors) { thermalTile }
            }
        }
    }

    private func tileRows(_ modules: [ModuleID], columns: Int) -> some View {
        VStack(spacing: Theme.Layout.gap) {
            ForEach(OverviewTilePreferences.rows(for: modules, columns: columns), id: \.first) { row in
                HStack(alignment: .top, spacing: Theme.Layout.gap) {
                    ForEach(row, id: \.self) { module in
                        switch module {
                        case .sensors: thermalTile
                        case .cpu, .memory, .gpu: vitalTile(module)
                        default: flowTile(module)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Tiles

    /// Ring (now) on the leading edge; name, sparkline (recent readings) and one line of detail beside it.
    private func vitalTile(_ module: ModuleID) -> some View {
        let reading = headline(module)
        let line = vitalLine(module)
        return readingTile(module, line: line) {
            HStack(spacing: Theme.Space.l) {
                if reportedWithout(module) {
                    Color.clear.frame(width: 84, height: 84)
                } else {
                    RadialGauge(
                        value: reading?.raw ?? 0,
                        range: 0...100,
                        centerLabel: reading?.number ?? "—",
                        tint: Theme.Module.onChart(module),
                        size: 84,
                        caption: reading == nil ? nil : "%",
                        animatesValue: false
                    )
                }
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    eyebrow(module)
                    // The ring sets the tile's natural height; the chart takes what the row adds.
                    spark(module).frame(minHeight: 36, idealHeight: 36, maxHeight: .infinity)
                    subline(line)
                }
            }
        }
    }

    private func vitalLine(_ module: ModuleID) -> String? {
        switch module {
        case .cpu:
            guard let user = model.value(.cpuUserLoad), let system = model.value(.cpuSystemLoad) else { return nil }
            return loc.pick("User \(PaneFormat.percent(user)) · System \(PaneFormat.percent(system))",
                            "Utilisateur \(PaneFormat.percent(user)) · Système \(PaneFormat.percent(system))")
        case .memory:
            guard let used = model.value(.memUsed), let available = model.value(.memAvailable) else { return nil }
            let total = PaneFormat.memoryParts(used + available, fraction: 0)
            let usedParts = PaneFormat.memoryParts(used)
            // "64.4 of 96 GB" while both share a unit; each with its own otherwise.
            let usedText = usedParts.unit == total.unit ? usedParts.value : PaneFormat.memory(used)
            let totalText = PaneFormat.memory(used + available, fraction: 0)
            return loc.pick("\(usedText) of \(totalText)", "\(usedText) sur \(totalText)")
        case .gpu:
            return model.value(.gpuTemperature).map { PaneFormat.celsius($0, fraction: 0) }
        default:
            return nil
        }
    }

    /// Name with the direction of its figure, figure, sparkline or bar, one line.
    private func flowTile(_ module: ModuleID) -> some View {
        let line = flowLine(module)
        return readingTile(module, line: line) {
            VStack(alignment: .leading, spacing: 10) {
                eyebrow(module, qualifier: flowQualifier(module))
                figure(module)
                // A container, so the slot keeps its height when it is empty: an unknown
                // charge draws no bar, not an empty one.
                ZStack {
                    if module != .battery {
                        spark(module)
                    } else if let percent = headline(.battery)?.raw {
                        ThresholdBar(fraction: percent / 100, tint: Theme.Module.onChart(.battery))
                    }
                }
                .frame(height: 38)
                subline(line)
            }
        }
    }

    /// The direction the figure measures, said next to the name it labels.
    private func flowQualifier(_ module: ModuleID) -> String? {
        switch module {
        case .disk:    loc.pick("Write", "Écriture")
        case .network: loc.pick("Download", "Réception")
        default:       nil
        }
    }

    private func flowLine(_ module: ModuleID) -> String? {
        func total(_ key: MetricKey) -> Double? {
            let samples = model.samples(key)
            return samples.isEmpty ? nil : samples.reduce(0) { $0 + $1.value }
        }
        switch module {
        case .disk:
            return total(.diskReadBytesPerSec).map { PaneFormat.rate($0) }
                .map { loc.pick("Read \($0)", "Lecture \($0)") }
        case .network:
            return total(.netUpBytesPerSec).map { PaneFormat.rate($0) }
                .map { loc.pick("Upload \($0)", "Envoi \($0)") }
        case .battery:
            // The same reading is time-to-full while charging: without the flow its
            // direction is unknown, so no line.
            if let seconds = model.value(.batTimeRemaining), seconds > 0,
               let watts = model.value(.batPowerWatts) {
                let left = Duration.seconds(seconds)
                    .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(loc.locale))
                return watts > 0
                    ? loc.pick("\(left) until full", "\(left) avant charge complète")
                    : loc.pick("\(left) remaining", "\(left) restantes")
            }
            // Signed battery flow: positive charges, negative drains.
            guard let watts = model.value(.batPowerWatts), abs(watts) >= 0.05 else { return nil }
            let magnitude = PaneFormat.watts(abs(watts))
            return watts > 0 ? loc.pick("Charging · \(magnitude)", "En charge · \(magnitude)")
                             : loc.pick("Discharging · \(magnitude)", "Décharge · \(magnitude)")
        case .power:
            guard let cpu = model.value(.cpuPackagePower), let gpu = model.value(.gpuPackagePower) else { return nil }
            return "CPU \(PaneFormat.watts(cpu)) · GPU \(PaneFormat.watts(gpu))"
        default:
            return nil
        }
    }

    private var thermalTile: some View {
        tileButton(.sensors) {
            VStack(alignment: .leading, spacing: 10) {
                eyebrow(.sensors)
                LiveChassisSchematic()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(minHeight: 150)
            }
        }
        // No label of its own: the button keeps the schematic's summary (zones, fans).
        .accessibilityElement(children: .combine)
    }

    // MARK: Tile building blocks

    private func tileButton<Content: View>(_ module: ModuleID, @ViewBuilder content: () -> Content) -> some View {
        let name = loc[module.nameKey]
        return Button { onNavigate(.module(module)) } label: {
            content()
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(VerreTileButtonStyle())
        .accessibilityHint(loc.pick("Open details", "Ouvrir le détail"))
        .help(loc.pick("Open \(name)", "Ouvrir \(name)"))
    }

    /// A tile with a headline: VoiceOver reads its name, then what the figure measures,
    /// the figure and the tile's line.
    private func readingTile<Content: View>(_ module: ModuleID, line: String?,
                                            @ViewBuilder content: () -> Content) -> some View {
        let value = headline(module).map { reading in
            [module.headlineCaption(loc), reading.formatted, line].compactMap { $0 }.joined(separator: ", ")
        }
        return tileButton(module, content: content)
            .accessibilityLabel(loc[module.nameKey])
            .accessibilityValue(value ?? (reportedWithout(module) ? "" : loc[.collectingTitle]))
    }

    private func eyebrow(_ module: ModuleID, qualifier: String? = nil) -> some View {
        HStack(spacing: 6) {
            Image(systemName: module.symbol)
                .font(Theme.Typo.eyebrow)
                // A legend key for the tile's ring and sparkline. The schematic has no
                // single series, and a permanent red glyph would read as an alarm.
                .foregroundStyle(module == .sensors ? Theme.Ink.secondary : Theme.color(for: module))
                .accessibilityHidden(true)
            Text([loc[module.nameKey], qualifier].compactMap { $0 }.joined(separator: " · "))
                .font(Theme.Typo.eyebrow)
                .tracking(Theme.Tracking.eyebrow)
                .textCase(.uppercase)
                .foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private func figure(_ module: ModuleID) -> some View {
        let reading = headline(module)
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(reading?.number ?? "—")
                .font(Theme.Typo.metric)
                .monospacedDigit()
                .foregroundStyle(reading == nil ? Theme.Ink.tertiary : Theme.Ink.primary)
                // Kept, invisible, for its height when the module reported without it.
                .opacity(reportedWithout(module) ? 0 : 1)
            if let reading {
                Text(reading.unit)
                    .font(Theme.Typo.callout.weight(.medium))
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    /// The module's recent headline readings. Fewer than two points: one line of text
    /// in the chart's frame, so nothing moves when data arrives.
    @ViewBuilder
    private func spark(_ module: ModuleID) -> some View {
        let values = model.recent(module, within: Self.sparkWindow).compactMap(ModuleHeadline.raw(in:))
        if values.count >= 2 {
            OverviewSpark(values: values, color: Theme.Module.onChart(module),
                          domain: Self.sparkDomain(module, peak: values.max() ?? 0))
                .equatable()
        } else if !reportedWithout(module) {
            Text(loc[.collectingTitle])
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }

    /// Ratios on their full scale. Open-ended metrics are anchored at zero with a floor
    /// on the top of the scale, so idle noise looks idle instead of filling the tile.
    private static func sparkDomain(_ module: ModuleID, peak: Double) -> ClosedRange<Double> {
        switch module {
        case .disk, .network: 0...max(peak, 64_000)   // bytes/s, the floor of the Disks and Network charts
        case .power:          0...max(peak, 1)        // W
        default:              0...100
        }
    }

    @ViewBuilder
    private func subline(_ text: String?) -> some View {
        if let text {
            Text(text)
                .font(Theme.Typo.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private func headline(_ module: ModuleID) -> ModuleHeadline? { model.headline(module) }

    /// The module has reported, but without its headline reading: that element is not
    /// drawn (its place is kept so the tile does not move) and nothing says "collecting".
    private func reportedWithout(_ module: ModuleID) -> Bool {
        model.snapshot(module) != nil && headline(module) == nil
    }
}

private extension Array {
    /// Consecutive rows of at most `size` elements.
    func rows(of size: Int) -> [ArraySlice<Element>] {
        stride(from: 0, to: count, by: Swift.max(size, 1)).map { self[$0..<Swift.min($0 + size, count)] }
    }
}
