import SwiftUI
import Charts

/// One real sample of a two-direction byte rate.
struct MirrorRatePoint: Identifiable, Equatable, Sendable {
    let timestamp: Date
    let above: Double          // bytes/s drawn above zero: received, read
    let below: Double          // bytes/s drawn below zero: sent, written
    var id: Date { timestamp }
}

/// Live mirror chart: one rate above the zero baseline, the other mirrored below it,
/// on a fixed time window ending at the newest sample. Callers apply `.equatable()`
/// so a tick of another module does not rebuild the chart.
///
/// Never animated on append: a chart that re-interpolates on every sample would
/// break the CPU budget. The hover readout lives in the footer, not over the plot.
struct MirrorRateChart: View, Equatable {
    @Environment(\.localization) private var loc
    /// Private to the chart, so a pointer move re-evaluates the chart only. Seconds
    /// before the newest sample, not a date: the X domain slides with every sample,
    /// and an age stays under a resting pointer where a date would drift left.
    @State private var cursorAge: TimeInterval?

    let points: [MirrorRatePoint]      // real samples only, oldest first
    let window: TimeInterval           // fixed X span ending at the newest point
    let aboveLabel: String             // "Received", "Read"
    let belowLabel: String             // "Sent", "Write"
    let aboveColor: Color
    let belowColor: Color
    let accessibilityTitle: String     // "Throughput, last 90 seconds"
    var floor: Double = 64_000         // smallest half-scale, so idle noise looks idle
    var height: CGFloat = 220          // of the plot; the footer line sits under it

    /// Everything but the two colours: the labels are compared so a language change
    /// is never skipped.
    nonisolated static func == (lhs: MirrorRateChart, rhs: MirrorRateChart) -> Bool {
        lhs.points == rhs.points && lhs.window == rhs.window
            && lhs.aboveLabel == rhs.aboveLabel && lhs.belowLabel == rhs.belowLabel
            && lhs.accessibilityTitle == rhs.accessibilityTitle
            && lhs.floor == rhs.floor && lhs.height == rhs.height
    }

    var body: some View {
        let hovered = hoveredPoint
        VStack(spacing: Theme.Space.xs) {
            Group {
                if points.count < 2 {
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
            LiveChartFooter(window: window, readout: hovered.map(readout))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(summary)
    }

    private func chart(hovered: MirrorRatePoint?) -> some View {
        let end = points.last?.timestamp ?? .now
        let scale = max(points.map(\.above).max() ?? 0, points.map(\.below).max() ?? 0, floor)

        return Chart {
            ForEach(points) { point in
                AreaMark(x: .value("Time", point.timestamp), y: .value("Rate", point.above),
                         series: .value("Series", "above"))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(areaGradient(aboveColor))
                LineMark(x: .value("Time", point.timestamp), y: .value("Rate", point.above),
                         series: .value("Series", "above"))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(aboveColor)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                AreaMark(x: .value("Time", point.timestamp), y: .value("Rate", -point.below),
                         series: .value("Series", "below"))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(areaGradient(belowColor))
                LineMark(x: .value("Time", point.timestamp), y: .value("Rate", -point.below),
                         series: .value("Series", "below"))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(belowColor)
                    .lineStyle(StrokeStyle(lineWidth: 2))
            }

            RuleMark(y: .value("Baseline", 0))
                .foregroundStyle(Theme.Stroke.regular)
                .lineStyle(StrokeStyle(lineWidth: 1))

            if let hovered {
                RuleMark(x: .value("Time", hovered.timestamp))
                    .foregroundStyle(Theme.Stroke.strong)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Time", hovered.timestamp), y: .value("Rate", hovered.above))
                    .foregroundStyle(aboveColor)
                    .symbolSize(34)
                PointMark(x: .value("Time", hovered.timestamp), y: .value("Rate", -hovered.below))
                    .foregroundStyle(belowColor)
                    .symbolSize(34)
            }
        }
        .chartYScale(domain: -scale...scale)
        // A constant time scale: a young trace grows from the right edge.
        .chartXScale(domain: end.addingTimeInterval(-window)...end)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading) { value in
                AxisGridLine(stroke: Theme.Chart.gridStroke).foregroundStyle(Theme.Stroke.hairline)
                AxisValueLabel {
                    if let rate = value.as(Double.self) {
                        // The arrow carries the direction, so it does not rest on colour.
                        Text(rate == 0 ? "0" : "\(rate > 0 ? "↓" : "↑") \(PaneFormat.rate(abs(rate)))")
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
    /// Nil without a chart (fewer than two points), so the footer never shows a readout
    /// under the collecting text.
    private var hoveredPoint: MirrorRatePoint? {
        guard points.count > 1, let end = points.last?.timestamp, let cursorAge else { return nil }
        let date = end.addingTimeInterval(-cursorAge)
        return points.min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
    }

    private func readout(_ point: MirrorRatePoint) -> String {
        "\(PaneFormat.clock(point.timestamp, seconds: true)) · ↓ \(PaneFormat.rate(point.above)) · ↑ \(PaneFormat.rate(point.below))"
    }

    private var summary: String {
        guard let above = points.map(\.above).max(), let below = points.map(\.below).max() else {
            return loc[.collectingTitle]
        }
        return loc.pick(
            "\(aboveLabel): peak \(PaneFormat.rate(above)). \(belowLabel): peak \(PaneFormat.rate(below)).",
            "\(aboveLabel) : pic \(PaneFormat.rate(above)). \(belowLabel) : pic \(PaneFormat.rate(below)).")
    }
}

/// The line under a live chart: its span when idle, the hovered sample's readout otherwise.
struct LiveChartFooter: View {
    @Environment(\.localization) private var loc

    let window: TimeInterval
    /// nil: "2 min ago … Now". Non-nil: this text, centred, in place.
    var readout: String? = nil

    var body: some View {
        HStack {
            if let readout {
                Text(readout)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                    .frame(maxWidth: .infinity)
            } else {
                Text(ago)
                Spacer()
                Text(loc.pick("Now", "Maintenant"))
            }
        }
        // One line in both states, so the footer keeps its height while hovering.
        .font(Theme.Typo.caption2)
        .foregroundStyle(Theme.Ink.tertiary)
        .lineLimit(1)
    }

    /// Seconds under two minutes ("90 s ago"), whole minutes from there.
    private var ago: String {
        let seconds = Int(window.rounded())
        return seconds < 120
            ? loc.pick("\(seconds) s ago", "il y a \(seconds) s")
            : loc.pick("\(seconds / 60) min ago", "il y a \(seconds / 60) min")
    }
}
