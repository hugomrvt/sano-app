import SwiftUI
import SanoCore

/// Power pane: how many watts the Mac draws right now, and which part is responsible.
///
/// Live figures are synchronous reads of the `.power` snapshot (IOReport, best effort);
/// the timeline is read from the history store, so the pane keeps no buffer of its own
/// and the chart is not empty on a visit. A watt that was not measured is never shown:
/// with no total and no rail the package card is omitted, and when IOReport reports
/// nothing the pane falls back to the one reading it still has, the battery flow.
struct PowerPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @State private var historySource: MetricKey?

    private var accent: Color { Theme.color(for: .power) }

    var body: some View {
        PaneScaffold { metrics in
            VStack(spacing: Theme.Layout.gap) {
                content(metrics)
                switch historySource {
                case .packagePowerTotal:
                    HistoryRangeChart(title: loc.pick("Package power history", "Historique de la puissance du package"),
                                      metrics: [.packagePowerTotal] + rails.map(\.key), formatValue: { PaneFormat.watts($0) })
                case .sensorPower:
                    HistoryRangeChart(title: loc.pick("Whole-Mac power history", "Historique de la puissance du Mac"),
                                      metrics: [.sensorPower], labels: ["key": "PSTR"], formatValue: { PaneFormat.watts($0) })
                case .batPowerWatts:
                    HistoryRangeChart(title: loc.pick("Battery power flow history", "Historique de la puissance batterie"),
                                      metrics: [.batPowerWatts], formatValue: { powerSigned($0, fraction: 1, unit: "W") })
                default: EmptyView()
                }
            }
        }
        .onChange(of: historySource ?? availableHistorySource, initial: true) { _, source in
            historySource = source
        }
    }

    // MARK: States

    private var availableHistorySource: MetricKey? {
        if liveTotal != nil { return .packagePowerTotal }
        guard dashboard.snapshot(.power) != nil else { return nil }
        if systemWatts != nil { return .sensorPower }
        guard dashboard.snapshot(.sensors) != nil, dashboard.value(.batPowerWatts) != nil else { return nil }
        return .batPowerWatts
    }

    @ViewBuilder
    private func content(_ metrics: PaneMetrics) -> some View {
        let total = liveTotal
        let clusters = clusterReadings
        let flow = dashboard.value(.batPowerWatts)

        if dashboard.snapshot(.power) == nil {
            // The engine publishes a `.power` snapshot on every provider sample, empty when
            // IOReport yields nothing: no snapshot means the provider has not been sampled yet.
            emptyState(metrics, title: loc[.powerEmptyTitle], message: loc[.powerEmptyBody], symbol: "bolt")
        } else if total != nil || systemWatts != nil || !clusters.isEmpty {
            live(metrics, total: total, clusters: clusters, flow: flow)
        } else if let flow {
            let layout = PowerPaneLayout(metrics)
            PaneSplit(metrics, secondaryWidth: layout.secondaryWidth, minPrimary: PowerPaneLayout.minPrimary) {
                BatteryFlowCard(watts: flow, accent: accent)
            } secondary: {
                noticeCard
            }
        } else {
            emptyState(metrics, title: loc[.powerUnavailableTitle], message: loc[.powerUnavailableBody],
                       symbol: "bolt.slash")
        }
    }

    @ViewBuilder
    private func live(_ metrics: PaneMetrics, total: Double?, clusters: [ClusterReading], flow: Double?) -> some View {
        // Frequency moves up to the primary region when no power rail is reported.
        let frequencyIsSecondary = (total != nil || systemWatts != nil) && !clusters.isEmpty
        let layout = PowerPaneLayout(metrics, hasSecondary: frequencyIsSecondary || flow != nil)

        if frequencyIsSecondary || flow != nil {
            PaneSplit(metrics, secondaryWidth: layout.secondaryWidth, minPrimary: PowerPaneLayout.minPrimary) {
                primaryCard(total: total, clusters: clusters, layout: layout)
            } secondary: {
                VStack(spacing: Theme.Layout.gap) {
                    if frequencyIsSecondary { frequencyCard(clusters) }
                    if let flow { BatteryFlowCard(watts: flow, accent: accent) }
                }
            }
        } else {
            primaryCard(total: total, clusters: clusters, layout: layout)
        }
    }

    @ViewBuilder
    private func primaryCard(total: Double?, clusters: [ClusterReading], layout: PowerPaneLayout) -> some View {
        if let total {
            packageCard(total: total, layout: layout)
        } else if let system = systemWatts {
            systemCard(system)
        } else {
            frequencyCard(clusters)
        }
    }

    // MARK: Whole-Mac power (SMC)

    /// One SMC power key from the Sensors module's `sensorPower` rails. `PSTR` is
    /// the whole-system draw and `PDTR` the DC input, as the SMC reports them.
    private func smcWatts(_ key: String) -> Double? {
        dashboard.samples(.sensorPower).first { $0.labels["key"] == key }?.value
    }

    private var systemWatts: Double? { smcWatts("PSTR") }

    /// Shown when IOReport gives no CPU rail (macOS 27 blanks it): the SMC's own
    /// whole-Mac figure, with the GPU rail IOReport still reports.
    private func systemCard(_ system: Double) -> some View {
        ChartCard(title: loc.pick("Whole Mac", "Mac entier"), accent: accent) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                StatBlock(value: PaneFormat.decimal(system, fraction: 1), unit: "W",
                          caption: loc.pick("System power (SMC)", "Puissance système (SMC)"))
                if let dcIn = smcWatts("PDTR") {
                    ValueRow(loc.pick("Adapter input", "Entrée adaptateur"), value: PaneFormat.watts(dcIn))
                }
                if let gpu = dashboard.value(.gpuPackagePower) {
                    ValueRow(loc[.powerGPUWatts], value: PaneFormat.watts(gpu))
                }
                if let ane = dashboard.value(.anePackagePower) {
                    ValueRow(loc[.powerANEWatts], value: PaneFormat.watts(ane))
                }
                Text(loc.pick("This macOS does not report CPU package power, so there is no CPU/GPU split.",
                              "Ce macOS ne publie pas la puissance du CPU : pas de répartition CPU/GPU."))
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func emptyState(_ metrics: PaneMetrics, title: String, message: String, symbol: String) -> some View {
        CollectingState(title: title, message: message, systemImage: symbol)
            // Fills the viewport so the message sits in its centre.
            .frame(maxWidth: .infinity, minHeight: max(260, metrics.height - 2 * Theme.Layout.margin))
    }

    /// Says what is missing beside the one reading that exists.
    private var noticeCard: some View {
        GroupBox {
            Text(loc[.powerUnavailableBody])
                .font(Theme.Typo.callout)
                .foregroundStyle(Theme.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label(loc[.powerUnavailableTitle], systemImage: "bolt.slash")
                .font(Theme.Typo.headline)
        }
    }

    // MARK: Package power

    private struct Rail {
        let key: MetricKey
        let label: String
        let color: Color
    }

    /// Each rail bar shows its share of the same package total.
    private var rails: [Rail] {
        [Rail(key: .cpuPackagePower, label: loc[.powerCPUWatts], color: accent.opacity(0.85)),
         Rail(key: .gpuPackagePower, label: loc[.powerGPUWatts], color: accent.opacity(0.5)),
         Rail(key: .anePackagePower, label: loc[.powerANEWatts], color: accent.opacity(0.25))]
    }

    /// Whole-SoC draw, or the sum of the rails when the total is not reported on its
    /// own. Nil without the CPU rail (GPU + ANE alone is not the package) or when
    /// nothing exists: the card is then omitted, never "0.0 W".
    private var liveTotal: Double? {
        if let total = dashboard.value(.packagePowerTotal) { return total }
        guard dashboard.value(.cpuPackagePower) != nil else { return nil }
        return rails.compactMap { dashboard.value($0.key) }.reduce(0, +)
    }

    private func packageCard(total: Double, layout: PowerPaneLayout) -> some View {
        ChartCard(title: loc[.powerPackageHeader], accent: accent) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                StatBlock(value: PaneFormat.decimal(total, fraction: 1), unit: "W", caption: loc[.powerPackageTotal])
                railBars(total: total, roomy: layout.roomy)
            }
        }
    }

    /// One bar per rail present in the live snapshot, as its share of the total.
    @ViewBuilder
    private func railBars(total: Double, roomy: Bool) -> some View {
        let present = rails.compactMap { rail in dashboard.value(rail.key).map { (rail: rail, watts: $0) } }
        if !present.isEmpty {
            let layout = roomy
                ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.xl))
                : AnyLayout(VStackLayout(spacing: Theme.Space.m))
            // A share of nothing is not a number: below 0.05 W the bar and the percent go.
            let hasShare = total >= 0.05
            layout {
                ForEach(present, id: \.rail.key) { entry in
                    PowerBar(
                        label: entry.rail.label,
                        valueText: hasShare
                            ? "\(PaneFormat.watts(entry.watts)) · \(PaneFormat.percent(entry.watts / total * 100))"
                            : PaneFormat.watts(entry.watts),
                        fraction: hasShare ? entry.watts / total : nil,
                        tint: entry.rail.color)
                }
            }
        }
    }

    // MARK: Frequencies

    /// Per-cluster clocks: CPU efficiency, CPU performance, any other CPU cluster, then GPU.
    private var clusterReadings: [ClusterReading] {
        let cpu = dashboard.samples(.cpuClusterFrequency)
            .map { sample -> (rank: Int, cluster: String, mhz: Double) in
                let cluster = sample.labels["cluster"] ?? ""
                return (["E": 0, "P": 1][cluster] ?? 2, cluster, sample.value)
            }
            .sorted { ($0.rank, $0.cluster) < ($1.rank, $1.cluster) }
            .map { entry -> ClusterReading in
                let name = switch entry.cluster {
                case "E": loc[.powerClusterE]
                case "P": loc[.powerClusterP]
                default: entry.cluster
                }
                return ClusterReading(id: "cpu.\(entry.cluster)",
                                      label: name.isEmpty ? loc[.powerCPUWatts] : "\(loc[.powerCPUWatts]) · \(name)",
                                      mhz: entry.mhz)
            }
        let gpu = dashboard.samples(.gpuClusterFrequency).map { sample -> ClusterReading in
            let cluster = sample.labels["cluster"] ?? ""
            return ClusterReading(id: "gpu.\(cluster)",
                                  label: cluster.isEmpty || cluster == "GPU"
                                      ? loc[.powerGPUFrequency] : "\(loc[.powerGPUFrequency]) · \(cluster)",
                                  mhz: sample.value)
        }
        return cpu + gpu
    }

    private func frequencyCard(_ clusters: [ClusterReading]) -> some View {
        // No dot: the tile holds no series.
        ChartCard(title: loc[.powerFrequencyHeader]) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                ForEach(clusters) { reading in
                    ValueRow(reading.label, value: megahertzText(reading.mhz))
                }
            }
        }
    }

    /// GHz from 1000 MHz up (two decimals), MHz below.
    private func megahertzText(_ mhz: Double) -> String {
        mhz >= 1000 ? PaneFormat.gigahertz(mhz) : PaneFormat.unit(PaneFormat.decimal(mhz, fraction: 0), "MHz")
    }
}

// MARK: - Layout shared with the Battery pane

/// What the Power and Battery panes derive from the scaffold's metrics.
struct PowerPaneLayout {
    /// Narrowest primary region beside the secondary column: a ring with its state
    /// block, or a chart with five axis labels.
    static let minPrimary: CGFloat = 480

    let secondaryWidth: CGFloat
    let twoColumns: Bool
    /// The primary region has room for rows beside the charge ring and three rails abreast.
    let roomy: Bool
    let chartHeight: CGFloat

    init(_ metrics: PaneMetrics, hasSecondary: Bool = true) {
        secondaryWidth = metrics.widthClass == .wide ? 400 : Theme.Layout.secondaryColumn
        twoColumns = hasSecondary && metrics.fitsSecondary(secondaryWidth, minPrimary: Self.minPrimary)
        roomy = (twoColumns ? metrics.width - Theme.Layout.gap - secondaryWidth : metrics.width) >= 700
        chartHeight = roomy ? 300 : (twoColumns ? 240 : 200)
    }
}

// MARK: - Cluster value type

private struct ClusterReading: Identifiable {
    let id: String
    let label: String
    let mhz: Double
}

// MARK: - Battery power flow card

/// Charge or discharge wattage from the battery module's `batPowerWatts` (positive
/// into the cell). The direction is a glyph and a word; the figure is in ink.
private struct BatteryFlowCard: View {
    @Environment(\.localization) private var loc
    let watts: Double
    let accent: Color
    private enum Direction { case idle, charging, discharging }

    private var direction: Direction {
        abs(watts) < 0.05 ? .idle : (watts > 0 ? .charging : .discharging)
    }

    var body: some View {
        ChartCard(title: loc[.powerBatteryFlowHeader]) {
            HStack(spacing: Theme.Space.m) {
                directionLabel(Theme.Ink.primary)
                    .font(Theme.Typo.headline)
                Spacer(minLength: Theme.Space.m)
                Text(PaneFormat.watts(abs(watts)))
                    .font(Theme.Typo.metric)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.primary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func directionLabel(_ ink: Color) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: glyph)
                .foregroundStyle(glyphTint)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(word)
                .foregroundStyle(ink)
        }
        .sanoAnimation(Theme.Motion.outQuick, value: direction)
    }

    private var glyph: String {
        switch direction {
        case .idle: "pause.fill"
        case .charging: "arrow.down.to.line"
        case .discharging: "arrow.up.from.line"
        }
    }

    private var glyphTint: Color {
        switch direction {
        case .idle: Theme.Ink.tertiary
        case .charging: Theme.Semantic.ok
        case .discharging: accent
        }
    }

    private var word: String {
        switch direction {
        case .idle: loc.pick("Idle", "Au repos")
        case .charging: loc.pick("Charging", "En charge")
        case .discharging: loc.pick("Discharging", "Décharge")
        }
    }
}

// MARK: - Rail row

/// One power rail: swatch (the rail's band in the chart), name, watts and share, over
/// a bar filled to that share. `fraction` nil hides the bar.
private struct PowerBar: View {
    let label: String
    let valueText: String
    let fraction: Double?
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Space.s) {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                Text(label)
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.Ink.secondary)
                Spacer(minLength: Theme.Space.m)
                Text(valueText)
                    .font(Theme.Typo.body)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.primary)
            }
            if let fraction {
                ThresholdBar(fraction: fraction, tint: tint, height: 6)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Formatting shared with the Battery pane

/// A signed reading: "+18.4 W", "−9.1 W" (U+2212), and no sign when it rounds to zero
/// at the displayed precision.
@MainActor func powerSigned(_ value: Double, fraction: Int, unit: String) -> String {
    let roundsToZero = abs(value) < 0.5 * pow(10, -Double(fraction))
    let sign = roundsToZero ? "" : (value > 0 ? "+" : "\u{2212}")
    return PaneFormat.unit(sign + PaneFormat.decimal(abs(value), fraction: fraction), unit)
}
