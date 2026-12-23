import SwiftUI
import Accessibility
import SanoCore

/// When is this Mac busy, warm or drained? One row per day, one column per hour, so
/// time reads left to right like every other chart in Analytics, and a "typical day"
/// row under it. The metric and the span are picked in the pane's filter row.
///
/// The fetch is keyed on (metric, span, load instant) and bucketing happens once in
/// that task; the cells are one static `Canvas` redrawn only when the grid or its
/// size changes. On too-thin history it shows the collecting state, never invented cells.
struct ActivityHeatmapView: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var metric: MetricKey
    @Binding var span: ActivitySpan
    /// The pane's load instant: the grid ends on this day.
    let asOf: Date
    var compact = false

    @State private var grid = ActivityGrid.empty
    @State private var hovered: ActivityCell?

    var body: some View {
        GroupBox {
            if grid.isPlottable {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    if let headline { Text(headline).font(Theme.Typo.body).foregroundStyle(Theme.Ink.primary) }
                    heatGrid
                    legend
                }
            } else {
                CollectingState(title: loc[.activityEmptyTitle], message: loc[.activityEmptyBody],
                                systemImage: "calendar")
                    .frame(minHeight: 280)
            }
        }
        .task(id: ReloadKey(metric: metric, span: span, asOf: asOf)) {
            let points = await dashboard.series(metric, range: span.range(endingAt: asOf))
            guard !Task.isCancelled else { return }
            hovered = nil
            grid = ActivityGrid.build(from: AnalyticsMetricFormat.reduce(points, for: metric),
                                      span: span, now: asOf)
        }
    }

    // MARK: - Grid

    private var heatGrid: some View {
        let style = ActivityStyle(color: Theme.metricColor(metric), percent: metric.unit == .percent,
                                  floor: contrast == .increased ? 0.3 : 0.18,
                                  stroke: contrast == .increased ? Theme.Stroke.strong : Theme.Stroke.hairline)
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: ActivityCanvas.gap) {
                Color.clear.frame(height: 14)
                ForEach(grid.days.indices, id: \.self) { day in
                    Text(dayLabel(day, full: false))
                        .frame(height: ActivityCanvas.cell, alignment: .leading)
                }
                Text(loc.pick("Typical day", "Journée type"))
                    .frame(height: ActivityCanvas.typicalHeight, alignment: .bottomLeading)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(Theme.Typo.caption2)
            .monospacedDigit()
            .foregroundStyle(Theme.Ink.tertiary)
            .frame(width: 64, alignment: .leading)

            VStack(spacing: ActivityCanvas.gap) {
                HStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { hour in
                        Text(hour % 3 == 0 ? String(format: "%02d", hour) : "")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(Theme.Typo.caption2)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.tertiary)
                .frame(height: 14)

                ActivityCanvas(grid: grid, style: style)
                    .equatable()
                    .frame(height: CGFloat(grid.days.count) * (ActivityCanvas.cell + ActivityCanvas.gap))
                    .overlay { hoverLayer }
                ActivityTypicalDay(means: grid.hourMeans, style: style)
                    .equatable()
                    .frame(height: ActivityCanvas.typicalHeight)
            }
        }
        // The canvas is one picture to the tree; VoiceOver reads the chart descriptor.
        .accessibilityElement(children: .ignore)
        .accessibilityChartDescriptor(
            ActivityHeatmapAccessibilityDescriptor(grid: grid, metric: metric, span: span,
                                                   title: loc[.activityTitle], language: loc.language)
        )
    }

    /// Maps the pointer to (day, hour) and outlines that cell; nothing animates.
    private var hoverLayer: some View {
        GeometryReader { geometry in
            let column = geometry.size.width / 24
            let row = ActivityCanvas.cell + ActivityCanvas.gap
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        var cell: ActivityCell?
                        if case .active(let point) = phase, column > 0 {
                            let hour = Int(point.x / column), day = Int(point.y / row)
                            if (0..<24).contains(hour), grid.days.indices.contains(day) {
                                cell = ActivityCell(day: day, hour: hour)
                            }
                        }
                        if hovered != cell { hovered = cell }
                    }
                if let hovered {
                    RoundedRectangle(cornerRadius: ActivityCanvas.radius, style: .continuous)
                        .strokeBorder(Theme.Ink.primary, lineWidth: 1.5)
                        .frame(width: column - ActivityCanvas.gap, height: ActivityCanvas.cell)
                        .offset(x: CGFloat(hovered.hour) * column, y: CGFloat(hovered.day) * row)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: - Words

    /// Highest and lowest hour of the typical day; nil under two hours with data.
    private var headline: String? {
        let means = grid.hourMeans.enumerated().compactMap { hour, mean in mean.map { (hour, $0) } }
        guard means.count >= 2,
              let high = means.max(by: { $0.1 < $1.1 }),
              let low = means.min(by: { $0.1 < $1.1 }) else { return nil }
        let hi = hourText(high.0), lo = hourText(low.0)
        let hv = value(high.1), lv = value(low.1)
        return loc.pick("Highest around \(hi) (avg \(hv)). Lowest around \(lo) (avg \(lv)).",
                        "Maximum vers \(hi) (moy. \(hv)). Minimum vers \(lo) (moy. \(lv)).")
    }

    private var legend: some View {
        HStack(spacing: Theme.Space.s) {
            Text(loc[.activityLegendLow])
            HStack(spacing: 2) {
                ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { t in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.metricColor(metric).opacity((contrast == .increased ? 0.3 : 0.18) + 0.82 * t))
                        .frame(width: 14, height: 10)
                }
            }
            .accessibilityHidden(true)
            Text(loc[.activityLegendHigh])
            HStack(spacing: Theme.Space.xs) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(contrast == .increased ? Theme.Stroke.strong : Theme.Stroke.hairline)
                    .frame(width: 14, height: 10)
                    .accessibilityHidden(true)
                Text(loc.pick("No data", "Aucune donnée"))
            }
            .padding(.leading, Theme.Space.s)
            if let lo = grid.observedMin, let hi = grid.observedMax {
                Text("\(value(lo)) – \(value(hi))").monospacedDigit().padding(.leading, Theme.Space.s)
            }
            Spacer(minLength: Theme.Space.m)
            if let hovered {
                Text(readout(hovered))
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                    .lineLimit(1)
            }
        }
        .font(Theme.Typo.caption2)
        .foregroundStyle(Theme.Ink.tertiary)
    }

    private func readout(_ cell: ActivityCell) -> String {
        let reading = grid.value(col: cell.day, hour: cell.hour).map(value) ?? "—"
        return "\(dayLabel(cell.day, full: !compact)), \(hourText(cell.hour)) · \(reading)"
    }

    private func dayLabel(_ day: Int, full: Bool) -> String {
        ActivityGrid.dayLabel(grid.days[day], full: full, locale: loc.locale)
    }

    private func hourText(_ hour: Int) -> String {
        PaneFormat.clock(Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: asOf) ?? asOf)
    }

    private func value(_ v: Double) -> String {
        AnalyticsMetricFormat.string(v, for: metric, language: loc.language)
    }

    private struct ReloadKey: Hashable {
        let metric: MetricKey
        let span: ActivitySpan
        let asOf: Date
    }
}

private struct ActivityCell: Equatable {
    let day: Int
    let hour: Int
}

/// How a value becomes a fill: one hue, stronger with the value.
private struct ActivityStyle: Equatable {
    let color: Color
    /// Percent metrics sit on their true 0–100, so an idle week looks pale.
    let percent: Bool
    let floor: Double
    let stroke: Color

    func fill(_ value: Double, in grid: ActivityGrid) -> Color {
        let t = percent ? min(max(value / 100, 0), 1) : grid.normalize(value)
        return color.opacity(floor + (1 - floor) * t)
    }
}

/// The cells, drawn once per grid; "no reading" is an outline, never a pale fill.
private struct ActivityCanvas: View, Equatable {
    static let cell: CGFloat = 18
    static let gap: CGFloat = 2
    static let radius: CGFloat = 3
    static let typicalHeight: CGFloat = 28

    let grid: ActivityGrid
    let style: ActivityStyle

    var body: some View {
        Canvas { context, size in
            let column = size.width / 24
            for day in grid.days.indices {
                for hour in 0..<24 {
                    let rect = CGRect(x: CGFloat(hour) * column, y: CGFloat(day) * (Self.cell + Self.gap),
                                      width: max(column - Self.gap, 1), height: Self.cell)
                    let path = Path(roundedRect: rect, cornerRadius: Self.radius, style: .continuous)
                    if let value = grid.value(col: day, hour: hour) {
                        context.fill(path, with: .color(style.fill(value, in: grid)))
                    } else {
                        context.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: Self.radius,
                                            style: .continuous),
                                       with: .color(style.stroke), lineWidth: 1)
                    }
                }
            }
        }
    }
}

/// 24 bars under the grid: each hour's mean across the days shown, against the
/// largest hour mean. Hours without data draw nothing.
private struct ActivityTypicalDay: View, Equatable {
    let means: [Double?]
    let style: ActivityStyle

    var body: some View {
        Canvas { context, size in
            let column = size.width / 24
            let values = means.compactMap { $0 }
            guard let top = values.max(), top > 0 else { return }
            for (hour, mean) in means.enumerated() {
                guard let mean, mean > 0 else { continue }
                let height = size.height * CGFloat(mean / top)
                let rect = CGRect(x: CGFloat(hour) * column, y: size.height - height,
                                  width: max(column - ActivityCanvas.gap, 1), height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 2, style: .continuous), with: .color(style.color))
            }
        }
    }
}

// MARK: - VoiceOver / Audio Graph

/// The day × hour pattern as 24 hourly series across the visible dates, so every
/// populated bucket is explorable without 720 square elements in the tree.
private struct ActivityHeatmapAccessibilityDescriptor: AXChartDescriptorRepresentable {
    let grid: ActivityGrid
    let metric: MetricKey
    let span: ActivitySpan
    let title: String
    let language: AppLanguage

    func makeChartDescriptor() -> AXChartDescriptor {
        let dateStyle = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: language.locale)
        let firstDay = grid.days.first ?? .now
        let lastDay = grid.days.last ?? firstDay.addingTimeInterval(86_400)
        let upperDay = lastDay > firstDay ? lastDay : firstDay.addingTimeInterval(86_400)
        let xAxis = AXNumericDataAxisDescriptor(
            title: language == .fr ? "Jour" : "Day",
            range: firstDay.timeIntervalSinceReferenceDate...upperDay.timeIntervalSinceReferenceDate,
            gridlinePositions: []
        ) { Date(timeIntervalSinceReferenceDate: $0).formatted(dateStyle) }

        let observedMin = grid.observedMin ?? 0
        let observedMax = grid.observedMax ?? 1
        let axisPad = observedMin == observedMax ? max(abs(observedMin) * 0.05, 1) : 0.0
        let yAxis = AXNumericDataAxisDescriptor(
            title: AnalyticsMetricFormat.label(metric, language),
            range: (observedMin - axisPad)...(observedMax + axisPad),
            gridlinePositions: []
        ) { AnalyticsMetricFormat.string($0, for: metric, language: language) }

        let series = (0..<24).compactMap { hour -> AXDataSeriesDescriptor? in
            let points = grid.days.indices.compactMap { column -> AXDataPoint? in
                guard let value = grid.value(col: column, hour: hour) else { return nil }
                let day = ActivityGrid.dayLabel(grid.days[column], full: true, locale: language.locale)
                let formatted = AnalyticsMetricFormat.string(value, for: metric, language: language)
                return AXDataPoint(x: grid.days[column].timeIntervalSinceReferenceDate, y: value,
                                   label: "\(day), \(String(format: "%02d:00", hour)): \(formatted)")
            }
            guard !points.isEmpty else { return nil }
            let name = language == .fr
                ? "Créneau \(String(format: "%02d", hour)) h"
                : "\(String(format: "%02d:00", hour)) hour slot"
            return AXDataSeriesDescriptor(name: name, isContinuous: false, dataPoints: points)
        }

        let metricName = AnalyticsMetricFormat.label(metric, language)
        let low = AnalyticsMetricFormat.string(observedMin, for: metric, language: language)
        let high = AnalyticsMetricFormat.string(observedMax, for: metric, language: language)
        let summary = language == .fr
            ? "\(metricName), de \(low) à \(high), sur \(span.label(language)). Chaque série représente une heure de la journée à travers les dates. Les créneaux sans mesure sont omis."
            : "\(metricName), \(low) to \(high), over \(span.label(language)). Each series represents one hour of the day across dates. Slots without a reading are omitted."

        return AXChartDescriptor(title: title, summary: summary, xAxis: xAxis, yAxis: yAxis, series: series)
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let updated = makeChartDescriptor()
        descriptor.title = updated.title
        descriptor.summary = updated.summary
        descriptor.xAxis = updated.xAxis
        descriptor.yAxis = updated.yAxis
        descriptor.additionalAxes = updated.additionalAxes
        descriptor.series = updated.series
    }
}

// MARK: - Span presets

/// How many trailing days the activity grid covers (= row count).
enum ActivitySpan: Int, CaseIterable, Identifiable, Hashable {
    case week = 7
    case fortnight = 14
    case month = 30

    var id: Int { rawValue }
    var days: Int { rawValue }

    /// Whole days, today included: `startOfDay(end − (days−1)) … end`.
    func range(endingAt end: Date) -> ClosedRange<Date> {
        Calendar.current.startOfDay(for: end.addingTimeInterval(-Double(days - 1) * 86_400))...end
    }

    func label(_ language: AppLanguage) -> String {
        "\(rawValue) \(language == .fr ? "j" : "d")"
    }
}

// MARK: - Grid model

/// Pure value model: a sparse (day × hour) → mean map, the observed range and the
/// typical day. Built once per reload off the render path; the view only reads it.
struct ActivityGrid: Sendable, Equatable {
    /// One calendar day per row, oldest first (start-of-day instants).
    let days: [Date]
    /// `cells[day * 24 + hour]` = mean value for that bucket, or `nil` if no sample.
    private let cells: [Double?]
    let observedMin: Double?
    let observedMax: Double?
    /// Mean of each hour across the days that have it; nil for an hour with no data.
    let hourMeans: [Double?]

    static let empty = ActivityGrid(days: [], cells: [], observedMin: nil, observedMax: nil,
                                    hourMeans: Array(repeating: nil, count: 24))

    /// Plottable once a handful of buckets carry real data.
    var isPlottable: Bool {
        observedMin != nil && cells.lazy.compactMap { $0 }.count >= 3
    }

    func value(col: Int, hour: Int) -> Double? {
        let idx = col * 24 + hour
        guard idx >= 0, idx < cells.count else { return nil }
        return cells[idx]
    }

    /// 0…1 across the observed range; a flat window maps to mid-intensity.
    func normalize(_ value: Double) -> Double {
        guard let lo = observedMin, let hi = observedMax else { return 0 }
        let span = hi - lo
        guard span > 0 else { return 0.5 }
        return min(max((value - lo) / span, 0), 1)
    }

    /// "Mon 9" for a row, "Mon 9 Nov" for a readout.
    static func dayLabel(_ day: Date, full: Bool, locale: Locale) -> String {
        full
            ? day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(locale))
            : day.formatted(.dateTime.weekday(.abbreviated).day().locale(locale))
    }

    /// Bucket reduced history (one point per timestamp) into (day × hour) means.
    static func build(from points: [AggregatedPoint], span: ActivitySpan, now: Date) -> ActivityGrid {
        let cal = Calendar.current
        let dayCount = span.days
        let firstDay = span.range(endingAt: now).lowerBound
        let days: [Date] = (0..<dayCount).map { cal.date(byAdding: .day, value: $0, to: firstDay) ?? firstDay }

        var sums = [Double](repeating: 0, count: dayCount * 24)
        var counts = [Int](repeating: 0, count: dayCount * 24)
        for point in points {
            let dayOffset = cal.dateComponents([.day], from: firstDay, to: cal.startOfDay(for: point.timestamp)).day ?? -1
            guard dayOffset >= 0, dayOffset < dayCount else { continue }
            let idx = dayOffset * 24 + cal.component(.hour, from: point.timestamp)
            sums[idx] += point.avg
            counts[idx] += 1
        }

        let cells: [Double?] = cells(sums, counts)
        let values = cells.compactMap { $0 }
        let hourMeans: [Double?] = (0..<24).map { hour in
            let column = (0..<dayCount).compactMap { cells[$0 * 24 + hour] }
            return column.isEmpty ? nil : column.reduce(0, +) / Double(column.count)
        }
        return ActivityGrid(days: days, cells: cells, observedMin: values.min(), observedMax: values.max(),
                            hourMeans: hourMeans)
    }

    private static func cells(_ sums: [Double], _ counts: [Int]) -> [Double?] {
        zip(sums, counts).map { $1 > 0 ? $0 / Double($1) : nil }
    }
}
