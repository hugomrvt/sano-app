import SwiftUI
import Charts
import Accessibility
import SanoCore

/// What an empty plot says: still filling, or nothing to show.
private struct LaneEmptyNote: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    let key: MetricKey
    let live: Bool

    var body: some View {
        // Short-circuit: a past window never reads the live snapshot.
        Text(live && !dashboard.samples(key).isEmpty
             ? loc[.collectingTitle]
             : loc.pick("No readings in this range.", "Aucune mesure sur cette période."))
            .font(Theme.Typo.caption)
            .foregroundStyle(Theme.Ink.tertiary)
    }
}

// MARK: - Plot

struct LanePlot: View, Equatable {
    @Environment(\.colorSchemeContrast) private var contrast

    let key: MetricKey
    let label: String
    let series: LaneSeries
    let reference: LaneSeries
    let referenceOffset: TimeInterval
    let domain: ClosedRange<Date>
    let notes: [TimelineAnnotation]
    let showsNoteText: Bool
    let showsTimeLabels: Bool
    let trigger: Date?
    let threshold: Double?
    let height: CGFloat
    let live: Bool
    let language: AppLanguage
    let hover: LaneHover
    let onPin: (Date?) -> Void

    /// Everything that changes what is drawn; the pin and the pointer are not here
    /// (the crosshair layer reads them from `hover`).
    nonisolated static func == (lhs: LanePlot, rhs: LanePlot) -> Bool {
        lhs.key == rhs.key && lhs.label == rhs.label
            && lhs.series == rhs.series && lhs.reference == rhs.reference
            && lhs.referenceOffset == rhs.referenceOffset && lhs.domain == rhs.domain
            && lhs.notes == rhs.notes && lhs.showsNoteText == rhs.showsNoteText
            && lhs.showsTimeLabels == rhs.showsTimeLabels
            && lhs.trigger == rhs.trigger && lhs.threshold == rhs.threshold
            && lhs.height == rhs.height && lhs.live == rhs.live && lhs.language == rhs.language
    }

    var body: some View {
        let strong = contrast == .increased
        let rule = strong ? Theme.Stroke.strong : Theme.Stroke.hairline
        let color = Theme.metricColor(key)
        let yDomain = Self.yDomain(unit: key.unit,
                                   values: series.points.map(\.avg) + reference.points.map(\.avg) + (threshold.map { [$0] } ?? []))
        // An area claims a zero baseline; a Celsius lane has none.
        let filled = key.unit != .celsius
        let dashed = StrokeStyle(lineWidth: 1, dash: [4, 3])
        let fit = AnnotationOverflowResolution(x: .fit(to: .chart), y: .fit(to: .chart))

        Chart {
            ForEach(Array(series.runs.enumerated()), id: \.offset) { run, points in
                ForEach(points) { point in
                    if filled {
                        AreaMark(x: .value("Time", point.timestamp),
                                 yStart: .value("Base", max(yDomain.lowerBound, 0)),
                                 yEnd: .value(label, point.avg),
                                 series: .value("Run", "A\(run)"))
                            .foregroundStyle(areaGradient(color))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Time", point.timestamp),
                             y: .value(label, point.avg),
                             series: .value("Run", "A\(run)"))
                        .foregroundStyle(color)
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: strong ? 2.5 : 2, lineCap: .round))
                    // A one-point run draws no line or area; a lone real sample still shows.
                    if points.count == 1 {
                        PointMark(x: .value("Time", point.timestamp), y: .value(label, point.avg))
                            .foregroundStyle(color)
                            .symbolSize(16)
                    }
                }
            }

            // The baseline recedes: grey and dashed, told from A by shape and legend.
            ForEach(Array(reference.runs.enumerated()), id: \.offset) { run, points in
                ForEach(points) { point in
                    LineMark(x: .value("Time", point.timestamp),
                             y: .value(label, point.avg),
                             series: .value("Run", "B\(run)"))
                        .foregroundStyle(strong ? Theme.Ink.secondary : Theme.Ink.tertiary)
                        .interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    if points.count == 1 {
                        PointMark(x: .value("Time", point.timestamp), y: .value(label, point.avg))
                            .foregroundStyle(strong ? Theme.Ink.secondary : Theme.Ink.tertiary)
                            .symbolSize(12)
                    }
                }
            }

            if series.isPlottable, let peak = series.peak {
                RuleMark(y: .value("Peak", peak))
                    .foregroundStyle(rule)
                    .lineStyle(dashed)
                    .annotation(position: .top, alignment: .leading, spacing: 1, overflowResolution: fit) {
                        ruleLabel(pick("Peak \(text(peak))", "Max. \(text(peak))"))
                    }
                // Both ends of a scale that does not start at zero are stated.
                if key.unit == .celsius, let low = series.low, low < peak {
                    RuleMark(y: .value("Low", low))
                        .foregroundStyle(rule)
                        .lineStyle(dashed)
                        .annotation(position: .bottom, alignment: .leading, spacing: 1, overflowResolution: fit) {
                            ruleLabel(pick("Low \(text(low))", "Min. \(text(low))"))
                        }
                }
            }

            if let threshold {
                RuleMark(y: .value("Threshold", threshold))
                    .foregroundStyle(strong ? Theme.Stroke.strong : Theme.Ink.tertiary)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [6, 3]))
                    .annotation(position: .top, alignment: .trailing, spacing: 1, overflowResolution: fit) {
                        ruleLabel(pick("Threshold \(text(threshold))", "Seuil \(text(threshold))"))
                    }
            }

            ForEach(notes) { note in
                if showsNoteText {
                    noteRule(note)
                        .annotation(position: .top, alignment: .leading, spacing: 1, overflowResolution: fit) {
                            ruleLabel(note.text).frame(maxWidth: 140, alignment: .leading)
                        }
                } else {
                    noteRule(note)
                }
            }

            if let trigger {
                RuleMark(x: .value("Trigger", trigger))
                    .foregroundStyle(Theme.Semantic.danger)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
        .chartYScale(domain: yDomain)
        // Axis labels would give every lane a different plot width and break the
        // shared time axis: the scale is stated by the rules instead.
        .chartYAxis(.hidden)
        .chartXScale(domain: domain)
        .chartXAxis {
            AxisMarks(preset: .aligned) { _ in
                AxisGridLine(stroke: Theme.Chart.gridStroke).foregroundStyle(rule)
                if showsTimeLabels {
                    // No explicit format: Swift Charts picks hours, days or months from
                    // the span, in the locale the app injects.
                    AxisValueLabel()
                        .font(Theme.Typo.caption2)
                        .foregroundStyle(Theme.Ink.tertiary)
                }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { plot in
            plot.frame(height: height)
                .overlay {
                    // Same frame as a drawn lane: no layout change when data arrives.
                    if !series.isPlottable && !reference.isPlottable {
                        LaneEmptyNote(key: key, live: live)
                    }
                }
        }
        .chartOverlay { proxy in
            LaneCrosshair(hover: hover, proxy: proxy, series: series, reference: reference,
                          color: color, onPin: onPin)
        }
        // Once per reload (range, metric, refresh), never per appended sample.
        .sanoAnimation(Theme.Motion.outQuick, value: drawToken)
        .accessibilityChartDescriptor(
            LaneAccessibilityDescriptor(key: key, title: label, series: series.points,
                                        reference: reference.points, referenceOffset: referenceOffset,
                                        notes: notes, domain: domain, yDomain: yDomain, language: language)
        )
    }

    /// The lane's stated scale. Percent: the true 0–100. Celsius: the observed band,
    /// padded (zero is not an origin for a temperature, and a zero-based lane would
    /// flatten the trace into its top third). Everything else: zero-based with headroom.
    static func yDomain(unit: MetricUnit, values: [Double]) -> ClosedRange<Double> {
        let peak = values.max(), low = values.min()
        switch unit {
        case .percent:
            return 0...max(100, peak ?? 100)
        case .celsius:
            guard let peak, let low else { return 0...1 }
            let pad = max(0.25 * (peak - low), 2)
            return (low - pad)...(peak + pad)
        default:
            // Signed readings (battery power) get headroom on both sides of zero.
            let lower = min(0, (low ?? 0) * 1.25), upper = max(0, (peak ?? 0) * 1.25)
            return lower < upper ? lower...upper : 0...1
        }
    }

    private var drawToken: Int {
        var hasher = Hasher()
        hasher.combine(domain)
        hasher.combine(series.points.count)
        hasher.combine(series.points.last)
        hasher.combine(reference.points.count)
        hasher.combine(reference.points.last)
        return hasher.finalize()
    }

    private func noteRule(_ note: TimelineAnnotation) -> some ChartContent {
        RuleMark(x: .value("Note", note.date))
            .foregroundStyle(Theme.Ink.tertiary)
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
    }

    private func ruleLabel(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typo.caption2)
            .monospacedDigit()
            .foregroundStyle(contrast == .increased ? Theme.Ink.secondary : Theme.Ink.tertiary)
            .lineLimit(1)
    }

    private func text(_ value: Double) -> String {
        AnalyticsMetricFormat.string(value, for: key, language: language)
    }

    private func pick(_ en: String, _ fr: String) -> String { language == .fr ? fr : en }
}

// MARK: - Crosshair

/// The hover rule, the pin rule and their dots, drawn over the plot instead of as
/// chart marks, plus the pointer handling. Nothing here is animated: it tracks 1:1.
private struct LaneCrosshair: View {
    let hover: LaneHover
    let proxy: ChartProxy
    let series: LaneSeries
    let reference: LaneSeries
    let color: Color
    let onPin: (Date?) -> Void

    var body: some View {
        GeometryReader { geometry in
            if let anchor = proxy.plotFrame {
                let frame = geometry[anchor]
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            let date: Date? = if case .active(let point) = phase { snap(point.x) } else { nil }
                            // An equal write would still invalidate every reader.
                            if hover.date != date { hover.date = date }
                        }
                        .gesture(SpatialTapGesture().onEnded { tap in
                            if let pinned = hover.pinned, let x = proxy.position(forX: pinned),
                               abs(x - tap.location.x) <= 6 {
                                onPin(nil)
                            } else {
                                onPin(snap(tap.location.x))
                            }
                        })
                    if let pinned = hover.pinned {
                        mark(at: pinned, rule: Theme.Ink.secondary, in: frame.size)
                    }
                    if let date = hover.date {
                        mark(at: date, rule: Theme.Stroke.strong, in: frame.size)
                    }
                }
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
            }
        }
        // The gutter says the value; the chart descriptor carries the series.
        .accessibilityHidden(true)
    }

    /// The time under `x`, snapped to this lane's nearest sample; the raw time when
    /// the lane has none, so an empty Timeline can still be pinned for a note.
    private func snap(_ x: CGFloat) -> Date? {
        guard let date = proxy.value(atX: x, as: Date.self) else { return nil }
        return ((series.points.isEmpty ? reference : series).snapped(to: date)?.timestamp) ?? date
    }

    @ViewBuilder
    private func mark(at date: Date, rule: Color, in size: CGSize) -> some View {
        if let x = proxy.position(forX: date), x >= 0, x <= size.width {
            Group {
                Rectangle()
                    .fill(rule)
                    .frame(width: 1, height: size.height)
                    .position(x: x, y: size.height / 2)
                dot(series.reading(at: date), fill: color)
                dot(reference.reading(at: date), fill: Theme.Ink.secondary)
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func dot(_ point: AggregatedPoint?, fill: Color) -> some View {
        if let point, let x = proxy.position(forX: point.timestamp), let y = proxy.position(forY: point.avg) {
            Circle()
                .fill(fill)
                .frame(width: 7, height: 7)
                .overlay { Circle().strokeBorder(Theme.Surface.overlay, lineWidth: 1) }
                .position(x: x, y: y)
        }
    }
}

// MARK: - VoiceOver / Audio Graph

/// One descriptor per lane, with real dates and real values in the metric's unit.
/// Compare adds B as a second series whose points say B's own time.
private struct LaneAccessibilityDescriptor: AXChartDescriptorRepresentable {
    let key: MetricKey
    let title: String
    let series: [AggregatedPoint]
    let reference: [AggregatedPoint]
    let referenceOffset: TimeInterval
    let notes: [TimelineAnnotation]
    let domain: ClosedRange<Date>
    let yDomain: ClosedRange<Double>
    let language: AppLanguage

    func makeChartDescriptor() -> AXChartDescriptor {
        let fr = language == .fr
        let dateStyle = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: language.locale)
        func value(_ v: Double) -> String { AnalyticsMetricFormat.string(v, for: key, language: language) }
        func x(_ date: Date) -> Double { date.timeIntervalSinceReferenceDate }

        let xAxis = AXNumericDataAxisDescriptor(
            title: fr ? "Date et heure" : "Date and time",
            range: x(domain.lowerBound)...x(domain.upperBound),
            gridlinePositions: []
        ) { Date(timeIntervalSinceReferenceDate: $0).formatted(dateStyle) }
        let yAxis = AXNumericDataAxisDescriptor(title: title, range: yDomain, gridlinePositions: []) { value($0) }

        var all = [AXDataSeriesDescriptor(
            name: reference.isEmpty ? title : "A",
            isContinuous: true,
            dataPoints: series.map { AXDataPoint(x: x($0.timestamp), y: $0.avg, label: value($0.avg)) }
        )]
        if !reference.isEmpty {
            all.append(AXDataSeriesDescriptor(
                name: "B",
                isContinuous: true,
                dataPoints: reference.map {
                    let real = $0.timestamp.addingTimeInterval(-referenceOffset).formatted(dateStyle)
                    return AXDataPoint(x: x($0.timestamp), y: $0.avg, label: "\(real): \(value($0.avg))")
                }
            ))
        }
        if !notes.isEmpty {
            all.append(AXDataSeriesDescriptor(
                name: fr ? "Notes de chronologie" : "Timeline notes",
                isContinuous: false,
                dataPoints: notes.sorted { $0.date < $1.date }.map {
                    AXDataPoint(x: x($0.date), y: yDomain.upperBound,
                                label: "\($0.date.formatted(dateStyle)): \($0.text)")
                }
            ))
        }
        return AXChartDescriptor(title: title, summary: nil, xAxis: xAxis, yAxis: yAxis, series: all)
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let updated = makeChartDescriptor()
        descriptor.title = updated.title
        descriptor.xAxis = updated.xAxis
        descriptor.yAxis = updated.yAxis
        descriptor.series = updated.series
    }
}
