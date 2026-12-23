import SwiftUI
import SanoCore
import Charts

/// Battery history: one metric over a selectable range, with a readout line that
/// states the unit and follows the pointer.
///
/// PERF: `BatteryMonitor` is not gated like `DashboardModel`, so the pane re-renders
/// on every 5 s tick, even off screen. This card only reads `monitor.history` (one new
/// sample a minute) and plain values; the `Chart` is not built off screen, a data
/// refresh never interpolates frames, and the only motion is one cross-fade when the
/// user switches the range or the metric.
struct BatteryHistoryCard: View {
    @Environment(\.localization) private var loc
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(DashboardModel.self) private var dashboard

    /// Owned by the pane: its one- and two-column layouts are different views, and
    /// the selection must survive a resize across the threshold.
    @Binding var metric: ChartMetric
    @Binding var window: HistoryWindow
    let plotHeight: CGFloat

    @State private var confirmsClear = false
    @State private var clearError: String?

    private var accent: Color { Theme.Module.onChart(.battery) }

    /// At most 601 points, and the stride that produced them.
    // ponytail: naive stride keeps real readings; switch to min/max buckets if spikes get lost.
    private var plotted: (points: [HistoryPoint], step: Int) {
        // Built here rather than by `monitor.points`: the core stores a missing voltage
        // as 0 and derives power from it, so those samples are dropped, not drawn as
        // zeros (the same rule as the Charge card's rows).
        let cutoff = window.seconds.map { Date.now.addingTimeInterval(-$0) }
        let all = monitor.history.compactMap { snap -> HistoryPoint? in
            if let cutoff, snap.timestamp < cutoff { return nil }
            if snap.voltage <= 0, metric == .voltage || (metric == .power && snap.powerWatts == 0) { return nil }
            return metric.value(from: snap).map { HistoryPoint(timestamp: snap.timestamp, value: $0) }
        }
        guard all.count > 600 else { return (all, 1) }
        let step = Int((Double(all.count) / 600).rounded(.up))
        var out = stride(from: 0, to: all.count, by: step).map { all[$0] }
        if (all.count - 1) % step != 0 { out.append(all[all.count - 1]) }   // always keep the latest reading
        return (out, step)
    }

    var body: some View {
        let plotted = self.plotted
        let selection = "\(window.rawValue)#\(metric.rawValue)"

        ChartCard(title: loc[.batteryHistory], accent: accent) {
            rangePicker
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                metricPicker

                ZStack {
                    HistoryPlot(
                        points: plotted.points,
                        // One sample a minute: more than two missing strides is a gap, not a slope.
                        maxGap: 150 * Double(plotted.step),
                        metric: metric,
                        metricName: metric.label(in: loc.language),
                        // From the data, not the range: a few hours under "All" still need clock times.
                        dated: (plotted.points.last?.timestamp)
                            .map { $0.timeIntervalSince(plotted.points[0].timestamp) > 86_400 } ?? false,
                        color: accent,
                        height: plotHeight,
                        isOnScreen: dashboard.isOnScreen
                    )
                    // A new identity per selection: the hover state resets and the plot
                    // cross-fades once. New samples never change it, so they never fade.
                    .id(selection)
                    .transition(.opacity)
                }
                .sanoAnimation(Theme.Motion.outQuick, value: selection)

                footnote
            }
        }
        .confirmationDialog(
            loc[.batteryClearHistory],
            isPresented: $confirmsClear,
            titleVisibility: .visible
        ) {
            Button(loc[.batteryClearHistory], role: .destructive) {
                Task {
                    guard await monitor.clearHistory() else {
                        clearError = loc.language == .fr
                            ? "L’historique n’a pas pu être supprimé. Réessayez ou vérifiez les autorisations du disque."
                            : "History couldn’t be deleted. Try again or check disk permissions."
                        return
                    }
                }
            }
            Button(loc.language == .fr ? "Annuler" : "Cancel", role: .cancel) {}
        } message: {
            Text(loc.language == .fr
                 ? "Cette action supprime définitivement l’historique local de la batterie."
                 : "This permanently deletes the local battery history.")
        }
        .alert(
            loc.language == .fr ? "Suppression impossible" : "Couldn’t delete history",
            isPresented: Binding(
                get: { clearError != nil },
                set: { if !$0 { clearError = nil } }
            )
        ) {
            Button("OK") { clearError = nil }
        } message: {
            Text(clearError ?? "")
        }
    }

    // MARK: Pickers

    private var rangePicker: some View {
        Picker(loc[.batteryPeriod], selection: $window) {
            ForEach(HistoryWindow.allCases) { w in
                Text(w.label(in: loc.language)).tag(w)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 280)
    }

    private var metricPicker: some View {
        Picker(loc[.batteryMetric], selection: $metric) {
            ForEach(ChartMetric.allCases) { m in
                Text(m.label(in: loc.language)).tag(m)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    // MARK: Footnote and Clear history

    private var footnote: some View {
        let isEmpty = monitor.history.isEmpty

        return HStack(spacing: Theme.Space.m) {
            Text(loc[.batteryHistoryFootnote])
                .font(Theme.Typo.caption2)
                .foregroundStyle(Theme.Ink.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: Theme.Space.s)

            // The ellipsis says a confirmation follows.
            Button(role: .destructive) {
                confirmsClear = true
            } label: {
                Label(loc[.batteryClearHistory] + "…", systemImage: "trash")
            }
            .buttonStyle(.borderless)
            .font(Theme.Typo.callout)
            // The one text in a status colour: the label of a destructive action.
            .foregroundStyle(isEmpty ? Theme.Ink.tertiary : Theme.Semantic.danger)
            .disabled(isEmpty)
            .help(loc.pick("Delete the battery history stored on this Mac.",
                           "Supprimer l'historique de batterie stocké sur ce Mac."))
        }
    }

}

// MARK: - Plot

/// The readout line and the chart under it. The hover state is private to this view,
/// so a pointer move re-evaluates the plot only.
private struct HistoryPlot: View {
    @Environment(\.localization) private var loc
    @State private var cursor: Date?

    let points: [HistoryPoint]
    /// A longer silence between two points breaks the line.
    let maxGap: TimeInterval
    let metric: ChartMetric
    let metricName: String
    /// Data spanning more than a day: dates on the axis and in the readout, where a clock time alone is ambiguous.
    let dated: Bool
    let color: Color
    let height: CGFloat
    /// `BatteryMonitor` keeps ticking off screen: the `Chart`, the most expensive node,
    /// is not built there. The data stays in the monitor, so it is back at once.
    let isOnScreen: Bool

    var body: some View {
        let drawable = isOnScreen && points.count >= 2
        let hovered = drawable ? hoveredPoint : nil

        VStack(alignment: .leading, spacing: Theme.Space.s) {
            readout(drawable ? (hovered ?? points.last) : nil, isHovering: hovered != nil)

            Group {
                if !isOnScreen {
                    Color.clear
                } else if points.count < 2 {
                    // In the chart's final frame: no layout change when data arrives.
                    Text("\(loc[.batteryHistoryFillingTitle])\n\(loc[.batteryHistoryFillingBody])")
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    chart(hovered: hovered)
                        // Nothing clears the selection once the chart is gone.
                        .onDisappear { cursor = nil }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
        }
    }

    // MARK: Readout

    /// The real sample closest to the pointer: the rule snaps, it never interpolates.
    private var hoveredPoint: HistoryPoint? {
        guard let cursor else { return nil }
        return points.min { abs($0.timestamp.timeIntervalSince(cursor)) < abs($1.timestamp.timeIntervalSince(cursor)) }
    }

    /// Always one line, so hovering and the first samples never move the layout.
    /// This is where the plotted unit is stated; the Y axis keeps bare numbers.
    private func readout(_ shown: HistoryPoint?, isHovering: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Text(shown.map { valueText($0.value) } ?? " ")
                .font(Theme.Typo.title)
                .foregroundStyle(Theme.Ink.primary)
            Text(shown.map { isHovering ? stampText($0.timestamp) : rangeText } ?? "")
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
            Spacer(minLength: 0)
        }
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(shown == nil)
    }

    private var rangeText: String {
        guard let low = points.map(\.value).min(), let high = points.map(\.value).max() else { return "" }
        return loc.pick("Latest · min \(valueText(low)) · max \(valueText(high))",
                        "Dernière mesure · min \(valueText(low)) · max \(valueText(high))")
    }

    private func valueText(_ value: Double) -> String {
        switch metric {
        case .percent:     PaneFormat.percent(value)
        case .power:       powerSigned(value, fraction: 1, unit: "W")
        case .amperage:    powerSigned(value, fraction: 2, unit: "A")
        case .voltage:     PaneFormat.unit(PaneFormat.decimal(value, fraction: 2), "V")
        case .temperature: PaneFormat.celsius(value)
        }
    }

    private func dayText(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).locale(loc.locale))
    }

    private func stampText(_ date: Date) -> String {
        dated ? "\(dayText(date)) · \(PaneFormat.clock(date))" : PaneFormat.clock(date)
    }

    // MARK: Chart

    private func chart(hovered: HistoryPoint?) -> some View {
        let timeName = loc[.batteryChartHour]
        let runName = loc.pick("Run", "Série")
        let runs = Array(zip(points, powerTimelineRuns(points.map(\.timestamp), maxGap: maxGap)))

        // ponytail: a sample alone between two gaps draws nothing; add a PointMark for
        // single-point runs if isolated samples turn out to matter.
        return Chart {
            ForEach(runs, id: \.0.timestamp) { point, run in
                AreaMark(x: .value(timeName, point.timestamp), y: .value(metricName, point.value),
                         series: .value(runName, run), stacking: .unstacked)
                    .interpolationMethod(.monotone)
                    .foregroundStyle(areaGradient(color))
                LineMark(x: .value(timeName, point.timestamp), y: .value(metricName, point.value),
                         series: .value(runName, run))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(color)
            }

            if let hovered {
                RuleMark(x: .value(timeName, hovered.timestamp))
                    .foregroundStyle(Theme.Stroke.strong)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value(timeName, hovered.timestamp), y: .value(metricName, hovered.value))
                    .foregroundStyle(color)
                    .symbolSize(42)
            }
        }
        .chartYScale(domain: yDomain)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisGridLine(stroke: Theme.Chart.gridStroke).foregroundStyle(Theme.Stroke.hairline)
                AxisTick().foregroundStyle(Theme.Ink.tertiary)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(dated ? dayText(date) : PaneFormat.clock(date))
                            .font(Theme.Typo.caption2)
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine(stroke: Theme.Chart.gridStroke).foregroundStyle(Theme.Stroke.hairline)
                AxisTick().foregroundStyle(Theme.Ink.tertiary)
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text(number.formatted(.number.locale(loc.locale)))
                            .font(Theme.Typo.caption2)
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
                }
            }
        }
        .chartPlotStyle { $0.border(Color.clear) }
        .chartXSelection(value: $cursor)
        // Charts clears the selection when the pointer leaves; this makes it certain.
        .onHover { if !$0 { cursor = nil } }
        // A data refresh never interpolates frames.
        .animation(nil, value: points.count)
        .accessibilityLabel(loc.pick("\(metricName) history", "Historique : \(metricName)"))
    }

    /// Charge is always the true 0 to 100 band so a flat curve stays honest; every
    /// other metric is its own range with a 10 % margin.
    private var yDomain: ClosedRange<Double> {
        if metric == .percent { return 0...100 }
        let values = points.map(\.value)
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        if lo == hi { return (lo - 1)...(hi + 1) }
        let pad = (hi - lo) * 0.1
        return (lo - pad)...(hi + pad)
    }
}
