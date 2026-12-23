import SwiftUI
import SanoCore

struct CombinedMenuBarPanel: View {
    @Environment(\.localization) private var loc

    let settings: AppSettings
    let slot: Int?
    let onDismiss: () -> Void
    private var initialModule: ModuleID? { slot.flatMap(settings.menuBar.separateModule) }
    @State private var processes: [MetricSample]?
    @FocusState private var focusedModule: ModuleID?
    private let dashboard = AppServices.shared.dashboard

    var body: some View {
        let history = dashboard.menuBarHistory
        let glance = history.samples.last?.glance
        let readings = settings.menuBar.visible.compactMap { module -> MenuBarReading? in
            let reading = MenuBarReading(module, history: history, battery: dashboard.menuBarBattery,
                                         loc: loc, includeTrend: true)
            return settings.menuBar.showsReading(hasValue: reading.hasValue) ? reading : nil
        }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(verbatim: "Sano").font(.headline)
                Spacer()
                TelemetryStatusView(lastTick: glance?.timestamp, compact: true)
            }
            Divider().padding(.vertical, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(readings) { reading in
                            metricRow(reading, glance: glance)
                                .focused($focusedModule, equals: reading.id)
                                .id(reading.id)
                        }
                        Divider().padding(.vertical, 6)
                        processSection
                        Divider().padding(.vertical, 6)
                        alertRow
                    }
                    .padding(.horizontal, Theme.Space.s)
                }
                .frame(height: min(335, 195 + CGFloat(readings.count) * 34))
                .onChange(of: initialModule, initial: true) { _, module in
                    focusedModule = module
                    if let module { proxy.scrollTo(module, anchor: .top) }
                }
            }

            Divider().padding(.vertical, 8)
            HStack {
                command(loc.pick("Open Sano", "Ouvrir Sano"), key: "o", glyph: "⌘O") { MenuActions.shared.openMainWindow() }
                Menu(loc.pick("Go", "Aller")) { GoMenuItems(shortcuts: false, onDismiss: onDismiss) }
                    .fixedSize()
            }
            command(loc.pick("Settings…", "Réglages…"), key: ",", glyph: "⌘,") { MenuActions.shared.openSettings?() }
            command(loc.pick("Quit Sano", "Quitter Sano"), key: "q", glyph: "⌘Q") { NSApp.terminate(nil) }
        }
        .padding(12)
        .frame(width: 340)
        .environment(\.locale, loc.locale)
        .preferredColorScheme(settings.appearance.preferredColorScheme)
        .task {
            await dashboard.startAlerts()
            while !Task.isCancelled {
                let samples = await dashboard.sampleOnDemand(.process)
                guard !Task.isCancelled else { return }
                // ProcessProvider emits four metrics per process in descending CPU order.
                processes = Array(samples.lazy.filter { $0.metric == .procCPU }.prefix(5))
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func metricRow(_ reading: MenuBarReading, glance: GlanceSnapshot?) -> some View {
        let detail = reading.secondValue ?? (reading.id == .battery ? glance.flatMap(batteryDetail) : nil)
        return Button(action: door(.module(reading.id))) {
            HStack {
                Image(systemName: reading.symbol).frame(width: 20)
                Text(reading.title)
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(reading.value).monospacedDigit()
                    if let detail { Text(detail).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                }
                MenuBarTrends(reading: reading).frame(width: 48, height: 23)
            }
        }
        .buttonStyle(VerreRowButtonStyle())
        .accessibilityLabel(reading.title)
        .accessibilityValue(reading.id == .battery ? [reading.value, detail].compactMap { $0 }.joined(separator: ", ") : reading.spoken)
        .accessibilityHint(loc.pick("Open details", "Ouvrir le détail"))
    }

    private var processSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(loc.pick("Top processes", "Processus les plus actifs")).font(.headline)
            if let processes, !processes.isEmpty {
                ForEach(processes, id: \.labels) { sample in
                    HStack {
                        Text(sample.labels["name"] ?? sample.labels["pid"] ?? "—").lineLimit(1)
                        Spacer()
                        Text(PaneFormat.percent(sample.value, fraction: 1)).monospacedDigit()
                    }
                }
            } else {
                Text(processes == nil ? loc[.processSampling] : loc.pick("No process data", "Aucune donnée de processus"))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    private var alertRow: some View {
        let count = dashboard.recentIncidentCount
        return Button(action: door(.alerts)) {
            HStack {
                Label(loc.pick("Alerts", "Alertes"), systemImage: "bell.badge")
                Spacer()
                Text(loc.pick("\(count) in the last 24 hours", "\(count) ces dernières 24 heures")).monospacedDigit()
            }
        }
        .buttonStyle(VerreRowButtonStyle())
    }

    private func batteryDetail(_ glance: GlanceSnapshot) -> String? {
        guard let snapshot = dashboard.menuBarBattery else {
            return glance.isCharging ? loc.pick("Charging", "En charge") : nil
        }
        let minutes = snapshot.timeRemainingMinutes.flatMap { $0 > 0 ? $0 : nil }
        let left = minutes.map {
            Duration.seconds($0 * 60)
                .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated).locale(loc.locale))
        }
        switch snapshot.status {
        case .charging:
            let status = loc.pick("Charging", "En charge")
            return left.map { loc.pick("\(status) · \($0) until full", "\(status) · \($0) avant charge complète") } ?? status
        case .onBattery:
            let status = loc.pick("On battery", "Sur batterie")
            return left.map { loc.pick("\(status) · \($0) remaining", "\(status) · \($0) restantes") } ?? status
        case .full: return loc.pick("Full", "Pleine")
        case .pluggedNotCharging: return loc.pick("Plugged in", "Sur secteur")
        }
    }

    // MARK: Navigation and commands

    /// Opens the dashboard on `route`: an open dashboard switches now, a closed one
    /// picks the route up when it appears.
    private func door(_ route: DetailRoute) -> () -> Void {
        {
            onDismiss()
            MenuActions.shared.open(.pane(route))
        }
    }

    private func command(_ title: String, key: KeyEquivalent, glyph: String,
                         action: @escaping () -> Void) -> some View {
        Button {
            onDismiss()
            action()
        } label: {
            HStack {
                Text(title)
                Spacer()
                Text(verbatim: glyph)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)   // VoiceOver announces the shortcut itself
            }
        }
        .buttonStyle(VerreRowButtonStyle())
        .keyboardShortcut(key, modifiers: .command)
    }
}
