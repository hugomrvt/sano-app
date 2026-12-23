import Charts
import SwiftUI
import SanoCore

/// Recorded averages with a min/max envelope, or the peak across sensors in each bucket.
struct HistoryRangeChart: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @State private var range: AnalyticsRange = .h1
    @State private var plot: Plot?

    let title: String
    let metrics: [MetricKey]
    var labels: [String: String] = [:]
    let formatValue: (Double) -> String
    var peakAcrossLabels = false
    var formatAxis: ((Double) -> String)?
    var height: CGFloat = 220
    /// Optional context shown behind the readings, e.g. elevated memory pressure.
    var highlight: HighlightSource? = nil

    struct HighlightSource {
        let metric: MetricKey
        let legend: String
        let describe: (Double) -> (label: String, color: Color)?
    }

    private struct Run: Equatable {
        let name: String
        let points: [AggregatedPoint]
    }

    private struct Highlight: Identifiable, Equatable {
        let id: Date
        let label: String
        let color: Color
    }

    private struct Plot: Equatable {
        let domain: ClosedRange<Date>
        let step: TimeInterval
        let runs: [Run]
        let highlights: [Highlight]
    }

    private struct Request: Equatable {
        let range: AnalyticsRange
        let metrics: [MetricKey]
        let labels: [String: String]
        let peakAcrossLabels: Bool
        let highlight: MetricKey?
        let language: AppLanguage
        let onScreen: Bool
    }

    var body: some View {
        ChartCard(title: title) {
            Picker(loc[.batteryPeriod], selection: $range) {
                ForEach([AnalyticsRange.h1, .h24, .d7, .d30]) { preset in
                    Text(preset.label(loc.language)).tag(preset)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        } content: {
            Group {
                if let plot, !plot.runs.isEmpty {
                    PlotView(plot: plot, title: title, legend: highlight?.legend,
                             formatValue: formatValue, formatAxis: formatAxis ?? formatValue)
                        .equatable()
                        .id(range)
                } else if plot != nil {
                    CollectingState(title: loc[.collectingTitle],
                                    message: loc.pick("Readings will appear here as Sano records them.",
                                                      "Les mesures apparaîtront ici à mesure que Sano les enregistre."))
                } else {
                    Color.clear
                }
            }
            .frame(height: height)
        }
        .task(id: Request(range: range, metrics: metrics, labels: labels, peakAcrossLabels: peakAcrossLabels,
                          highlight: highlight?.metric, language: loc.language, onScreen: dashboard.isOnScreen)) {
            guard dashboard.isOnScreen else { return }
            // History is persisted once a minute. Live sample ticks needn't redraw the chart.
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func load() async {
        let window = range.range(endingAt: .now)
        // About 720 buckets fit across a pane. Use finer detail for shorter windows.
        guard let tier = RetentionPolicy.default.tiers.first(where: { range.span <= Double($0.bucketSeconds) * 720 })
        else { return }
        let step = Double(tier.bucketSeconds)
        let start = floor(window.lowerBound.timeIntervalSince1970 / step) * step
        let domain = Date(timeIntervalSince1970: start)...window.upperBound
        var keys = metrics
        if let key = highlight?.metric, !keys.contains(key) { keys.append(key) }
        let data = await dashboard.series(keys, range: domain, resolution: tier.resolution, peakAcrossLabels: peakAcrossLabels)
        guard !Task.isCancelled else { return }

        var runs: [Run] = []
        for metric in metrics {
            let name = switch metric {
            case .packagePowerTotal: loc[.powerPackageTotal]
            case .cpuPackagePower: loc[.powerCPUWatts]
            case .gpuPackagePower: loc[.powerGPUWatts]
            case .anePackagePower: loc[.powerANEWatts]
            default: AlertFormat.metricLabel(metric, loc)
            }
            let readings = data[metric] ?? []
            for points in AggregatedPoint.runs(readings, matching: labels, bucketSeconds: step) {
                guard let first = points.first else { continue }
                // An address change starts a new run, but the interface keeps its legend and color.
                let source = first.labels["iface"] ?? first.labels["bsd"] ?? first.labels["device"] ?? first.labels["key"]
                let tags = source.map { [$0] }
                    ?? first.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                runs.append(Run(name: ([name] + tags).joined(separator: " · "), points: points))
            }
        }
        var highlights: [Highlight] = []
        if let highlight {
            let points = (data[highlight.metric] ?? []).filter { point in
                labels.allSatisfy { point.labels[$0.key] == $0.value }
            }
            for (time, bucket) in Dictionary(grouping: points, by: \.timestamp) {
                if let peak = bucket.map(\.max).max(), let style = highlight.describe(peak) {
                    highlights.append(Highlight(id: time, label: style.label, color: style.color))
                }
            }
            highlights.sort { $0.id < $1.id }
        }
        plot = Plot(domain: domain, step: step, runs: runs, highlights: highlights)
    }

    private struct PlotView: View, Equatable {
        @Environment(\.localization) private var loc
        @State private var cursor: Date?
        let plot: Plot
        let title: String
        let legend: String?
        let formatValue: (Double) -> String
        let formatAxis: (Double) -> String

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.plot == rhs.plot && lhs.title == rhs.title && lhs.legend == rhs.legend
        }

        var body: some View {
            let time = loc.pick("Time", "Heure")
            let series = loc.pick("Series", "Série")
            let stamp = cursor.map { date in
                Date(timeIntervalSince1970: (date.timeIntervalSince1970 / plot.step).rounded() * plot.step)
            }
            let selected = plot.runs.compactMap { run -> (name: String, value: Double)? in
                guard let stamp, let point = run.points.first(where: { $0.timestamp == stamp }) else { return nil }
                return (run.name, point.avg)
            }
            return VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Chart {
                    ForEach(plot.highlights) { mark in
                        RectangleMark(xStart: .value(time, mark.id),
                                      xEnd: .value(time, min(mark.id.addingTimeInterval(plot.step), plot.domain.upperBound)))
                            .foregroundStyle(mark.color.opacity(0.14))
                            .accessibilityLabel(mark.label)
                    }
                    ForEach(plot.runs.indices, id: \.self) { i in
                        let run = plot.runs[i]
                        ForEach(run.points) { point in
                            AreaMark(x: .value(time, point.timestamp), yStart: .value("Min", point.min),
                                     yEnd: .value("Max", point.max), series: .value("Run", i))
                                .foregroundStyle(by: .value(series, run.name))
                                .opacity(0.2)
                                .accessibilityHidden(true)
                            LineMark(x: .value(time, point.timestamp), y: .value(run.name, point.avg),
                                     series: .value("Run", i))
                                .foregroundStyle(by: .value(series, run.name))
                                .accessibilityLabel(run.name)
                                .accessibilityValue("\(formatValue(point.avg)), min \(formatValue(point.min)), max \(formatValue(point.max))")
                            if run.points.count == 1 || point.timestamp == stamp {
                                PointMark(x: .value(time, point.timestamp), y: .value(run.name, point.avg))
                                    .foregroundStyle(by: .value(series, run.name))
                                    .symbolSize(18)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    if let stamp, !selected.isEmpty {
                        RuleMark(x: .value(time, stamp)).foregroundStyle(Theme.Stroke.strong).accessibilityHidden(true)
                    }
                }
                .chartXScale(domain: plot.domain)
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let y = value.as(Double.self) { Text(formatAxis(y)) }
                        }
                    }
                }
                .chartLegend(Set(plot.runs.map(\.name)).count > 1 ? .visible : .hidden)
                .chartXSelection(value: $cursor)
                .accessibilityLabel(title)

                HStack(spacing: Theme.Space.xs) {
                    if let stamp, !selected.isEmpty {
                        let span = plot.domain.upperBound.timeIntervalSince(plot.domain.lowerBound)
                        Text(AnalyticsLanes.stamp(stamp, span: span, loc))
                        ForEach(selected.indices, id: \.self) { i in
                            Text("\(selected[i].name) \(formatValue(selected[i].value))")
                        }
                        if let mark = plot.highlights.first(where: { $0.id == stamp }) {
                            Label(mark.label, systemImage: "square.fill").foregroundStyle(mark.color)
                        }
                    } else if !plot.highlights.isEmpty, let legend {
                        Text(legend)
                    }
                    Text(verbatim: " ")
                }
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .monospacedDigit()
                .lineLimit(1)
            }
        }
    }
}
