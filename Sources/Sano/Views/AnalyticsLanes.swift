import SwiftUI
import SanoCore

/// One lane per metric, each on its own stated scale, all sharing one time axis and
/// one crosshair (the Instruments pattern). Timeline, Compare and Replay are this
/// view with different inputs.
///
/// Hover reads, click pins. The pointer's time lives in `LaneHover`, read only by the
/// gutters, the crosshair layers and the time chip, so a pointer move rebuilds no
/// `Chart`; the plots are `Equatable` and redraw on a reload only.
struct AnalyticsLanes: View {
    @Environment(\.localization) private var loc
    @Environment(\.colorSchemeContrast) private var contrast

    let keys: [MetricKey]                                   // already ordered
    let data: [MetricKey: [AggregatedPoint]]                // reduced: one point per timestamp
    let domain: ClosedRange<Date>                           // x-domain, resolved once per reload
    /// Compare: Period B, already shifted onto `domain`; nil outside Compare.
    var reference: [MetricKey: [AggregatedPoint]]? = nil
    /// A.lowerBound − B.lowerBound, to state B's real time to VoiceOver.
    var referenceOffset: TimeInterval = 0
    /// Compare: what the solid and the dashed line stand for.
    var legend: (a: String, b: String)? = nil
    var annotations: [TimelineAnnotation] = []
    var trigger: Date? = nil                                // replay
    var threshold: (key: MetricKey, value: Double)? = nil   // replay, threshold rules only
    /// The window ends now, so an empty lane is still filling: it shows the live
    /// reading. False for a past window (replay, custom ranges), where it would lie.
    var live = true
    var compact = false
    /// Esc clears the pin. Off in replay, where Esc leaves the replay.
    var clearsPinOnEscape = true
    @Binding var pinned: Date?
    var onHide: ((MetricKey) -> Void)? = nil

    @State private var hover = LaneHover()
    @FocusState private var focused: Bool

    var body: some View {
        let gutter: CGFloat = compact ? 124 : 148
        let height: CGFloat = keys.count <= 3 ? 128 : 96
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        let escape: (() -> Void)? = clearsPinOnEscape ? { pinned = nil } : nil
        VStack(alignment: .leading, spacing: 0) {
            header(span: span)
                .padding(.leading, gutter + Theme.Space.m)
            ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                let label = AlertFormat.metricLabel(key, loc)
                VStack(spacing: 0) {
                    if index > 0 {
                        Divider().overlay(contrast == .increased ? Theme.Stroke.strong : .clear)
                    }
                    HStack(alignment: .top, spacing: Theme.Space.m) {
                        LaneGutter(hover: hover, key: key, label: label,
                                   series: LaneSeries(data[key] ?? []),
                                   reference: reference.map { LaneSeries($0[key] ?? []) },
                                   span: span, live: live)
                            .frame(width: gutter, alignment: .leading)
                        LanePlot(key: key, label: label,
                                 series: LaneSeries(data[key] ?? []),
                                 reference: LaneSeries(reference?[key] ?? []),
                                 referenceOffset: referenceOffset,
                                 domain: domain,
                                 notes: annotations,
                                 showsNoteText: index == 0,
                                 showsTimeLabels: index == keys.count - 1,
                                 trigger: trigger,
                                 threshold: threshold?.key == key ? threshold?.value : nil,
                                 height: height,
                                 live: live,
                                 language: loc.language,
                                 hover: hover,
                                 onPin: { pinned = $0; focused = true })
                            .equatable()
                    }
                    .padding(.vertical, Theme.Space.s)
                }
                .accessibilityElement(children: .contain)
                .contextMenu {
                    if let onHide {
                        Button(loc.pick("Hide \(label)", "Masquer \(label)")) { onHide(key) }
                            .disabled(keys.count == 1)
                    }
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .focusable()
        .focused($focused)
        .onKeyPress(.leftArrow) { movePin(-1); return .handled }
        .onKeyPress(.rightArrow) { movePin(1); return .handled }
        .onExitCommand(perform: escape)
        // The crosshair layers sit inside the equatable plots, which a pin change must
        // not rebuild: they read the pin from the same holder as the hover.
        .onChange(of: pinned, initial: true) { hover.pinned = pinned }
        .sanoAnimation(Theme.Motion.value, value: keys)
    }

    /// Clock time inside a day-long window, date and time beyond: what "at …" reads
    /// in the gutter, the time chip and the note prompt.
    @MainActor
    static func stamp(_ date: Date, span: TimeInterval, _ loc: Localization) -> String {
        span <= 86_400
            ? PaneFormat.clock(date)
            : date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(loc.locale))
    }

    // MARK: - Header strip

    /// Fixed 18 pt strip above the first lane: legend or trigger label on the left,
    /// the hovered or pinned time on the right, so none of them shifts the lanes.
    private func header(span: TimeInterval) -> some View {
        HStack(spacing: Theme.Space.m) {
            if let legend {
                legendKey(legend.a, dash: [])
                legendKey(legend.b, dash: [5, 4])
            } else if trigger != nil {
                HStack(spacing: Theme.Space.xs) {
                    // Glyph and word: the trigger is not told by its red rule alone.
                    Image(systemName: "bell.fill").foregroundStyle(Theme.Semantic.danger)
                    Text(loc.pick("Trigger", "Déclenchement")).foregroundStyle(Theme.Ink.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            LaneTimeChip(hover: hover, span: span)
        }
        .font(Theme.Typo.caption)
        .frame(height: 18)
    }

    private func legendKey(_ text: String, dash: [CGFloat]) -> some View {
        HStack(spacing: Theme.Space.xs) {
            LaneKeyLine()
                .stroke(dash.isEmpty ? Theme.Ink.secondary : Theme.Ink.tertiary,
                        style: StrokeStyle(lineWidth: dash.isEmpty ? 2 : 1.5, dash: dash))
                .frame(width: 18, height: 3)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    // MARK: - Keyboard

    /// ← / → move the pin one sample along the first lane that has data; the first
    /// press pins the latest sample.
    private func movePin(_ delta: Int) {
        guard let points = keys.lazy.compactMap({ data[$0] }).first(where: { !$0.isEmpty }) else { return }
        guard let pinned,
              let index = points.indices.min(by: {
                  abs(points[$0].timestamp.timeIntervalSince(pinned)) < abs(points[$1].timestamp.timeIntervalSince(pinned))
              })
        else {
            self.pinned = points.last?.timestamp
            return
        }
        self.pinned = points[min(max(index + delta, 0), points.count - 1)].timestamp
    }
}

// MARK: - Shared state and data

/// Where the pointer is and where the pin sits. Observation re-evaluates only the
/// views that read a property, which is what keeps the plots still under the pointer.
@MainActor @Observable
final class LaneHover {
    var date: Date?
    var pinned: Date?
}

/// One lane's samples, oldest first, with the bucket size they came in.
struct LaneSeries: Equatable, Sendable {
    let points: [AggregatedPoint]
    /// Smallest gap between neighbours: the bucket of the tier the store answered from.
    let step: TimeInterval

    init(_ points: [AggregatedPoint]) {
        self.points = points
        step = zip(points, points.dropFirst())
            .map { $1.timestamp.timeIntervalSince($0.timestamp) }
            .min() ?? 0
    }

    var isPlottable: Bool { points.count >= 2 }
    var mean: Double? { points.isEmpty ? nil : points.reduce(0) { $0 + $1.avg } / Double(points.count) }
    var peak: Double? { points.map(\.avg).max() }
    var low: Double? { points.map(\.avg).min() }

    /// The sample the pointer snaps to.
    // ponytail: linear scan per pointer move; a query returns at most a few thousand
    // points. Binary search if a tier ever returns far more.
    func snapped(to date: Date) -> AggregatedPoint? {
        points.min { abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date)) }
    }

    /// The reading at `date`, or nil when nothing was sampled within a bucket and a
    /// half of it: a value from further away would be shown under the wrong time.
    func reading(at date: Date) -> AggregatedPoint? {
        guard let point = snapped(to: date),
              abs(point.timestamp.timeIntervalSince(date)) <= step * 1.5 else { return nil }
        return point
    }

    /// Runs of samples with no gap longer than two buckets: nothing is drawn across
    /// time that was not observed (the Mac slept, the app was closed).
    var runs: [[AggregatedPoint]] {
        var runs: [[AggregatedPoint]] = []
        for point in points {
            if let last = runs.last?.last, point.timestamp.timeIntervalSince(last.timestamp) <= step * 2.5 {
                runs[runs.count - 1].append(point)
            } else {
                runs.append([point])
            }
        }
        return runs
    }

    /// Not the arrays: the ends are enough to tell one fetch from the next.
    static func == (lhs: LaneSeries, rhs: LaneSeries) -> Bool {
        lhs.points.count == rhs.points.count && lhs.points.first == rhs.points.first && lhs.points.last == rhs.points.last
    }
}

private struct LaneKeyLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

// MARK: - Header time chip

private struct LaneTimeChip: View {
    @Environment(\.localization) private var loc
    let hover: LaneHover
    let span: TimeInterval

    var body: some View {
        Group {
            if let date = hover.date {
                Text(AnalyticsLanes.stamp(date, span: span, loc))
            } else if let pinned = hover.pinned {
                Label(AnalyticsLanes.stamp(pinned, span: span, loc), systemImage: "pin.fill")
            }
        }
        .monospacedDigit()
        .foregroundStyle(Theme.Ink.secondary)
        // The gutters state the same time, in words.
        .accessibilityHidden(true)
    }
}

// MARK: - Gutter

/// The lane's name and its readout slot: the hovered sample, else the pinned one,
/// else the latest (Timeline) or the period mean (Compare).
private struct LaneGutter: View {
    @Environment(\.localization) private var loc
    let hover: LaneHover
    let key: MetricKey
    let label: String
    let series: LaneSeries
    /// Period B, or nil outside Compare.
    let reference: LaneSeries?
    let span: TimeInterval
    let live: Bool

    var body: some View {
        let note = AnalyticsMetricFormat.reducerNote(key, loc.language)
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs + 2) {
                Capsule()
                    .fill(Theme.metricColor(key))
                    .frame(width: 10, height: 3)
                    .accessibilityHidden(true)
                Text(label)
                    .font(Theme.Typo.callout)
                    .foregroundStyle(Theme.Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityLabel(note.map { "\(label), \($0)" } ?? label)
            }
            .help(note ?? label)

            if series.isPlottable || reference?.isPlottable == true {
                readout
            } else if live {
                LaneLiveFigure(key: key)
            } else {
                figure(nil)
            }
        }
        // One element per lane: name, figure, then what the figure is.
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var readout: some View {
        let at = hover.date ?? hover.pinned
        if let at {
            figure(series.reading(at: at)?.avg)
            caption(loc.pick("at \(stamp(at))", "à \(stamp(at))"))
        } else if reference != nil {
            figure(series.mean)
            caption(loc.pick("average", "moyenne"))
        } else {
            figure(series.points.last?.avg)
            caption(loc.pick("latest", "dernière mesure"))
        }

        if let reference {
            let b = at.map { reference.reading(at: $0)?.avg } ?? reference.mean
            caption("B \(b.map(text) ?? "—")")
            if let trend {
                TrendBadge(trend: trend)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(trendWords(trend))
            }
        } else if let mean = series.mean {
            // The peak is drawn on the plot; VoiceOver gets it here.
            let peak = series.peak.map(text) ?? "—"
            caption(loc.pick("avg \(text(mean))", "moy. \(text(mean))"))
                .accessibilityLabel(loc.pick("average \(text(mean)), peak \(peak)", "moyenne \(text(mean)), maximum \(peak)"))
        }
    }

    /// A − B of the two period means: "+" is higher than the baseline. Only when both
    /// periods have data; flat under half a percent of the larger mean.
    private var trend: Trend? {
        guard let reference, series.isPlottable, reference.isPlottable,
              let a = series.mean, let b = reference.mean else { return nil }
        let delta = a - b
        if abs(delta) < max(abs(a), abs(b)) * 0.005 { return .flat }
        return delta > 0 ? .up("+\(text(delta))") : .down("−\(text(-delta))")
    }

    private func trendWords(_ trend: Trend) -> String {
        switch trend {
        case .up(let delta):   loc.pick("up \(delta.dropFirst())", "en hausse de \(delta.dropFirst())")
        case .down(let delta): loc.pick("down \(delta.dropFirst())", "en baisse de \(delta.dropFirst())")
        case .flat:            loc.pick("unchanged", "inchangé")
        }
    }

    private func text(_ value: Double) -> String {
        AnalyticsMetricFormat.string(value, for: key, language: loc.language)
    }

    private func stamp(_ date: Date) -> String { AnalyticsLanes.stamp(date, span: span, loc) }

    private func figure(_ value: Double?) -> some View {
        LaneFigure(text: value.map(text))
            // A pin moved from the keyboard or a note rolls the digits; a pointer does not.
            .contentTransition(.numericText())
            .sanoAnimation(Theme.Motion.value, value: hover.pinned)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typo.caption)
            .monospacedDigit()
            .foregroundStyle(Theme.Ink.tertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// A gutter figure; a dash in a receding ink when there is no reading.
private struct LaneFigure: View {
    let text: String?

    var body: some View {
        Text(text ?? "—")
            .font(Theme.Typo.metric)
            .monospacedDigit()
            .foregroundStyle(text == nil ? Theme.Ink.tertiary : Theme.Ink.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// The live reading of a lane that has no history yet. The only part of Analytics
/// that follows the telemetry tick, and only while its lane is collecting.
private struct LaneLiveFigure: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    let key: MetricKey

    var body: some View {
        let value = AnalyticsMetricFormat.reduce(dashboard.samples(key).map(\.value), for: key)
        LaneFigure(text: value.map { AnalyticsMetricFormat.string($0, for: key, language: loc.language) })
        if value != nil {
            Text(loc.pick("now", "maintenant"))
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.tertiary)
        }
    }
}
