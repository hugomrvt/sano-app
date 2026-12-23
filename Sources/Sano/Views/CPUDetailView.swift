import SwiftUI
import Charts
import SanoCore

/// Processor pane. One hero tile answers "how busy, and with what": the total load,
/// its user / system / idle split and a two-minute stacked chart. Below it, one meter
/// per core by cluster, and the load averages.
///
/// Real readings only: an element whose reading is missing is not built, and nothing
/// is drawn as zero. Every change on screen is caused by a new provider sample or by
/// the pointer, never by a clock.
struct CPUDetailView: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @Environment(\.sanoNavigate) private var navigate

    /// The pane's one hue: series are told apart by strength, not by colour.
    private var accent: Color { Theme.Module.onChart(.cpu) }
    private var systemTint: Color { accent.opacity(0.45) }
    private var niceTint: Color { accent.opacity(0.25) }

    private enum Phase { case collecting, unavailable, live }

    private var phase: Phase {
        if dashboard.hasLiveData(.cpu) { return .live }
        return dashboard.snapshot(.cpu) == nil ? .collecting : .unavailable
    }

    var body: some View {
        let phase = phase
        PaneScaffold { metrics in
            if phase == .live {
                content(metrics)
                    .transition(.opacity)
            } else {
                placeholder(phase)
                    // The scaffold scrolls: without the viewport height the state sits at the top.
                    .frame(maxWidth: .infinity, minHeight: max(0, metrics.height - 2 * Theme.Layout.margin))
                    .transition(.opacity)
            }
        }
        .sanoAnimation(Theme.Motion.outQuick, value: phase)
    }

    @ViewBuilder private func placeholder(_ phase: Phase) -> some View {
        if phase == .collecting {
            CollectingState(title: loc[.collectingTitle], message: loc[.cpuCollecting])
        } else {
            // Present tense: also true for a single failed read, which shows until the next sample.
            ContentUnavailableView(
                loc.pick("No processor statistics", "Aucune statistique processeur"),
                systemImage: "questionmark.square.dashed",
                description: Text(loc.pick(
                    "This Mac isn't reporting processor load right now. The rest of Sano is unaffected.",
                    "Ce Mac ne communique pas la charge du processeur pour le moment. Le reste de Sano n'est pas affecté.")))
        }
    }

    private func content(_ metrics: PaneMetrics) -> some View {
        let cores = dashboard.samples(.cpuCoreLoad)
        let averages = loadAverages
        let uptime = dashboard.value(.cpuUptime)
        let hasLoadAverageCard = averages != nil || uptime != nil
        return VStack(spacing: Theme.Layout.gap) {
            loadCard(metrics.widthClass)
            if !cores.isEmpty, hasLoadAverageCard {
                PaneSplit(metrics) {
                    coresCard(cores, wide: metrics.widthClass == .wide)
                } secondary: {
                    loadAverageCard(averages, uptime: uptime, coreCount: cores.count)
                }
                // With the `maxHeight` frame inside each card: the two tiles end on one line.
                .fixedSize(horizontal: false, vertical: true)
            } else if !cores.isEmpty {
                coresCard(cores, wide: metrics.widthClass == .wide)
            } else if hasLoadAverageCard {
                loadAverageCard(averages, uptime: uptime, coreCount: 0)
            }
            HistoryRangeChart(title: loc.pick("CPU load history", "Historique de la charge CPU"),
                              metrics: [.cpuTotalLoad], formatValue: { PaneFormat.percent($0) })
                .chartYScale(domain: 0...100)
                .chartForegroundStyleScale(range: [accent])
        }
    }

    // MARK: Load hero

    /// One point per real provider sample, system under user under nice. Their sum is
    /// how the provider computes `.cpuTotalLoad`, so the chart's top line is the real total.
    private var loadSamples: [LiveLoadSample] {
        dashboard.recent(.cpu, within: LiveLoadChart.window).compactMap { snapshot in
            guard let system = snapshot.value(.cpuSystemLoad),
                  let user = snapshot.value(.cpuUserLoad),
                  let nice = snapshot.value(.cpuNiceLoad) else { return nil }
            return LiveLoadSample(id: snapshot.timestamp, parts: [system, user, nice])
        }
    }

    @ViewBuilder private func loadCard(_ widthClass: PaneWidth) -> some View {
        let total = dashboard.value(.cpuTotalLoad)
        let user = dashboard.value(.cpuUserLoad)
        let system = dashboard.value(.cpuSystemLoad)
        let nice = dashboard.value(.cpuNiceLoad)
        let idle = dashboard.value(.cpuIdleLoad)

        if total != nil || user != nil || system != nil || idle != nil {
            ChartCard(title: loc[.cpuCardLoad], accent: accent) {
                processesButton
            } content: {
                LiveLoadHero(
                    compact: widthClass == .compact,
                    chart: LiveLoadChart(
                        samples: loadSamples,
                        series: [.init(label: loc[.cpuSplitSystem], color: systemTint),
                                 .init(label: loc[.cpuSplitUser], color: accent.opacity(0.9)),
                                 .init(label: loc[.cpuSplitNice], color: niceTint)],
                        lineColor: accent,
                        accessibilityTitle: loc.pick("Processor load, last 2 minutes",
                                                     "Charge du processeur, 2 dernières minutes"),
                        height: widthClass.value(compact: 160, regular: 220, wide: 260))
                ) {
                    if let total {
                        StatBlock(value: PaneFormat.decimal(total, fraction: 0), unit: "%")
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(loc[.cpuCardLoad])
                            .accessibilityValue(PaneFormat.percent(total))
                    }
                } rows: {
                    // Markers differ in shape as well as strength; the label names the series.
                    VStack(spacing: Theme.Space.s) {
                        if let user {
                            ValueRow(loc[.cpuSplitUser], value: PaneFormat.percent(user, fraction: 1),
                                     symbol: "circle.fill", symbolTint: accent)
                        }
                        if let system {
                            ValueRow(loc[.cpuSplitSystem], value: PaneFormat.percent(system, fraction: 1),
                                     symbol: "square.fill", symbolTint: systemTint)
                        }
                        if let nice, nice > 0.05 {
                            ValueRow(loc[.cpuSplitNice], value: PaneFormat.percent(nice, fraction: 1),
                                     symbol: "diamond.fill", symbolTint: niceTint)
                        }
                        if let idle {
                            ValueRow(loc[.cpuSplitIdle], value: PaneFormat.percent(idle, fraction: 1),
                                     symbol: "circle")
                        }
                    }
                }
            }
        }
    }

    /// The follow-up question, "what is using it?". Not built outside the dashboard window.
    @ViewBuilder private var processesButton: some View {
        if let navigate {
            Button {
                navigate(.module(.process))
            } label: {
                Label(loc[.moduleProcess], systemImage: "list.bullet.rectangle")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help(loc.pick("See which processes are using the processor",
                           "Voir quels processus utilisent le processeur"))
        }
    }

    // MARK: Cores

    /// Mean frequency per cluster, "E" / "P" → MHz. Empty on Macs without the DVFS
    /// reader: the cluster readout then shows the average load only.
    private var clusterFrequencies: [String: Double] {
        var groups: [String: [Double]] = [:]
        for sample in dashboard.samples(.cpuFrequency) {
            guard let key = sample.labels["cluster"]?.uppercased().first.map(String.init),
                  key == "E" || key == "P" else { continue }
            groups[key, default: []].append(sample.value)
        }
        return groups.mapValues { $0.reduce(0, +) / Double($0.count) }
    }

    private func coresCard(_ cores: [MetricSample], wide: Bool) -> some View {
        ChartCard(title: loc[.cpuCardCores]) {
            Text(loc.string(cores.count == 1 ? .cpuCoresCountOne : .cpuCoresCountOther, cores.count))
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
        } content: {
            CPUCoreLoadGrid(samples: cores, frequencyMHz: clusterFrequencies, clustersSideBySide: wide)
                .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    // MARK: Load average

    /// 1, 5 and 15 minutes, or nil unless the three are present.
    private var loadAverages: [(minutes: Int, value: Double)]? {
        guard let one = dashboard.value(.cpuLoadAvg1),
              let five = dashboard.value(.cpuLoadAvg5),
              let fifteen = dashboard.value(.cpuLoadAvg15) else { return nil }
        return [(1, one), (5, five), (15, fifteen)]
    }

    private func loadAverageCard(_ averages: [(minutes: Int, value: Double)]?, uptime: Double?,
                                 coreCount: Int) -> some View {
        ChartCard(title: loc.pick("Load average", "Charge moyenne")) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let averages {
                    HStack(alignment: .top, spacing: Theme.Space.l) {
                        ForEach(averages, id: \.minutes) { average in
                            loadAverageFigure(average.value, minutes: average.minutes)
                        }
                    }
                    .help(loadAverageHelp(coreCount: coreCount))
                }
                if averages != nil, uptime != nil { Divider() }
                if let uptime {
                    ValueRow(loc[.cpuUptime], value: PaneFormat.uptime(uptime))
                        .textSelection(.enabled)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func loadAverageFigure(_ value: Double, minutes: Int) -> some View {
        // "minute(s)" and "min" read the same in both languages.
        let span = minutes == 1 ? "1 minute" : "\(minutes) minutes"
        return VStack(alignment: .leading, spacing: 2) {
            Text(PaneFormat.decimal(value))
                .font(Theme.Typo.metric)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.primary)
                .textSelection(.enabled)
            Text(verbatim: "\(minutes) min")
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.pick("Load average, \(span)", "Charge moyenne, \(span)"))
        .accessibilityValue(PaneFormat.decimal(value))
    }

    /// The comparison with the core count is only made when the count is a real reading.
    private func loadAverageHelp(coreCount: Int) -> String {
        let meaning = loc.pick("Average number of threads running or waiting to run.",
                               "Nombre moyen de threads en cours d'exécution ou en attente.")
        guard coreCount > 0 else { return meaning }
        return meaning + " " + loc.pick(
            "Above \(coreCount), this Mac's core count, work is queueing.",
            "Au-delà de \(coreCount), le nombre de cœurs de ce Mac, le travail s'accumule.")
    }
}

// MARK: - Hero anatomy shared by Processor and Graphics

/// A readout column (the figure, then labelled rows) glued to a live chart; in
/// `compact`, figure and rows side by side above a full-width chart. The same views
/// sit in an `AnyLayout`, so the chart keeps its hover state across a class switch.
struct LiveLoadHero<Figure: View, Rows: View>: View {
    let compact: Bool
    let chart: LiveLoadChart
    @ViewBuilder let figure: Figure
    @ViewBuilder let rows: Rows

    var body: some View {
        let outer = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.l))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.xl))
        let readout = compact
            ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.xl))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.m))
        outer {
            readout {
                figure
                rows.frame(maxWidth: LiveLoadChart.readoutWidth)
            }
            .frame(width: compact ? nil : LiveLoadChart.readoutWidth, alignment: .leading)
            // A tick of another module re-evaluates the pane; it must not rebuild the chart.
            chart.equatable()
        }
    }
}

// MARK: - Live load chart

/// One real provider sample of a 0…100 % load, as stacked parts.
// ponytail: `parts.count` is not checked against the chart's `series`; the two panes
// build both side by side. Add a precondition in `LiveLoadChart` if a third caller appears.
struct LiveLoadSample: Identifiable, Equatable, Sendable {
    let id: Date              // timestamp of the provider snapshot
    let parts: [Double]       // percent, bottom → top, in the order of the chart's `series`
    var total: Double { parts.reduce(0, +) }
}

/// Live chart of a load: stacked layers of one hue with a line on their total, on a
/// fixed two-minute window ending at the newest sample, 0 to 100 %.
///
/// Never animated on append. The hover readout lives in the footer, and its state is
/// private to the chart, so a pointer move re-evaluates the chart only.
struct LiveLoadChart: View, Equatable {
    struct Series: Sendable {
        let label: String
        let color: Color
    }

    static let window: TimeInterval = 120
    /// Width of the readout column beside a live chart. Shared with the Graphics
    /// memory tile, so the two tiles of a pane split on the same vertical edge.
    static let readoutWidth: CGFloat = 240

    @Environment(\.localization) private var loc
    @Environment(\.colorSchemeContrast) private var contrast
    /// Seconds before the newest sample, not a date: the X domain slides with every
    /// sample, and an age stays under a resting pointer where a date would drift left.
    @State private var cursorAge: TimeInterval?

    let samples: [LiveLoadSample]      // real samples only, oldest first
    let series: [Series]               // bottom → top
    let lineColor: Color
    let accessibilityTitle: String
    var height: CGFloat = 220          // of the plot; the footer line sits under it

    /// Everything but the colours: the labels are compared so a language change is never skipped.
    nonisolated static func == (lhs: LiveLoadChart, rhs: LiveLoadChart) -> Bool {
        lhs.samples == rhs.samples && lhs.series.map(\.label) == rhs.series.map(\.label)
            && lhs.accessibilityTitle == rhs.accessibilityTitle && lhs.height == rhs.height
    }

    var body: some View {
        let hovered = hoveredSample
        VStack(spacing: Theme.Space.xs) {
            Group {
                if samples.count < 2 {
                    // Same frame as the chart: no layout change when data arrives.
                    Text(loc[.collectingTitle])
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    chart(hovered: hovered)
                        // Nothing clears the selection once the chart is gone: without this,
                        // a pointer that left meanwhile would leave a rule on the next chart.
                        .onDisappear { cursorAge = nil }
                }
            }
            .frame(height: height)
            LiveChartFooter(window: Self.window, readout: hovered.map(readout))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(summary)
    }

    private func chart(hovered: LiveLoadSample?) -> some View {
        let end = samples.last?.id ?? .now
        // A layer that stayed at zero for the whole window (nice, most of the time) is not built.
        let layers = series.indices.filter { i in samples.contains { $0.parts[i] > 0 } }

        return Chart {
            // Explicit bounds: the stacking order never depends on Swift Charts' own rules.
            ForEach(layers, id: \.self) { i in
                ForEach(samples) { sample in
                    let base = sample.parts[..<i].reduce(0, +)
                    AreaMark(x: .value("Time", sample.id),
                             yStart: .value("Load", base),
                             yEnd: .value("Load", base + sample.parts[i]),
                             series: .value("Series", series[i].label))
                        .interpolationMethod(.monotone)
                        .foregroundStyle(series.count == 1
                            ? AnyShapeStyle(areaGradient(series[i].color))
                            : AnyShapeStyle(series[i].color))
                    // Two strengths of one hue can merge under Increase Contrast: draw the boundary.
                    if contrast == .increased, i > 0 {
                        LineMark(x: .value("Time", sample.id), y: .value("Load", base),
                                 series: .value("Series", "boundary \(i)"))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(Theme.Stroke.strong)
                            .lineStyle(StrokeStyle(lineWidth: 1))
                    }
                }
            }
            ForEach(samples) { sample in
                LineMark(x: .value("Time", sample.id), y: .value("Load", sample.total),
                         series: .value("Series", "total"))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(lineColor)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }
            if let hovered {
                RuleMark(x: .value("Time", hovered.id))
                    .foregroundStyle(Theme.Stroke.strong)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Time", hovered.id), y: .value("Load", hovered.total))
                    .foregroundStyle(lineColor)
                    .symbolSize(34)
            }
        }
        .chartYScale(domain: 0...100)
        // A constant time scale: a young trace grows from the right edge.
        .chartXScale(domain: end.addingTimeInterval(-Self.window)...end)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0.0, 50.0, 100.0]) { value in
                AxisGridLine(stroke: Theme.Chart.gridStroke).foregroundStyle(Theme.Stroke.hairline)
                AxisValueLabel {
                    if let percent = value.as(Double.self) {
                        Text(PaneFormat.percent(percent))
                            .font(Theme.Typo.caption2)
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { $0.border(Color.clear) }
        .chartXSelection(value: Binding(
            get: { cursorAge.map { end.addingTimeInterval(-$0) } },
            set: { cursorAge = $0.map { end.timeIntervalSince($0) } }))
    }

    /// The real sample closest to the pointer: the rule snaps, it never interpolates.
    /// Nil without a chart (fewer than two samples), so the footer never shows a
    /// readout under the collecting text.
    private var hoveredSample: LiveLoadSample? {
        guard samples.count > 1, let end = samples.last?.id, let cursorAge else { return nil }
        let date = end.addingTimeInterval(-cursorAge)
        // More than the slowest live cadence (8 s) from every sample: the pointer is over
        // the part of a young window where nothing was observed, so there is no rule.
        guard let nearest = samples.min(by: { abs($0.id.timeIntervalSince(date)) < abs($1.id.timeIntervalSince(date)) }),
              abs(nearest.id.timeIntervalSince(date)) <= 8 else { return nil }
        return nearest
    }

    /// "14:32:05 · 41%", then with several series each part, top layer first.
    private func readout(_ sample: LiveLoadSample) -> String {
        var text = "\(PaneFormat.clock(sample.id, seconds: true)) · \(PaneFormat.percent(sample.total))"
        guard series.count > 1 else { return text }
        for i in series.indices.reversed() where sample.parts[i] > 0.05 {
            text += " · \(series[i].label) \(PaneFormat.percent(sample.parts[i], fraction: 1))"
        }
        return text
    }

    private var summary: String {
        let totals = samples.map(\.total)
        guard let now = totals.last, let low = totals.min(), let high = totals.max() else {
            return loc[.collectingTitle]
        }
        return loc.pick(
            "Now \(PaneFormat.percent(now)). Range \(PaneFormat.percent(low)) to \(PaneFormat.percent(high)).",
            "Actuellement \(PaneFormat.percent(now)). Plage de \(PaneFormat.percent(low)) à \(PaneFormat.percent(high)).")
    }
}
