import SwiftUI
import SanoCore

/// Which metrics move together over the shared range. The ranked list of pairs is the
/// answer and leads; the N×N Pearson matrix is the reference beside or below it.
///
/// Real data only: one `dashboard.series` call per range, each metric reduced with
/// the shared reducer (hottest sensor, fastest fan, interfaces summed), aligned on
/// shared timestamps, and r computed once per reload. A pair with fewer than two
/// overlapping samples or a flat series is undefined ("—"), never a fabricated number.
struct CorrelationHeatmapView: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    let range: ClosedRange<Date>
    let metrics: PaneMetrics
    /// Opens the pair in Timeline.
    let onOpenPair: (MetricKey, MetricKey) -> Void

    /// Matrix axis order. All are keys a real provider emits.
    private static let keys: [MetricKey] = [
        .cpuTotalLoad, .gpuUtilization, .sensorTemperature, .sensorFanRPM, .netDownBytesPerSec, .memUsed,
    ]

    /// `matrix[i][j]`, nil when undefined; nil as a whole until the first load lands.
    @State private var matrix: [[Double?]]?

    var body: some View {
        Group {
            if let matrix, Self.pairs(matrix).contains(where: { $0.r != nil }) {
                PaneSplit(metrics, secondaryWidth: 500, minPrimary: 380) {
                    linksCard(matrix)
                } secondary: {
                    matrixCard(matrix)
                }
            } else {
                GroupBox {
                    CollectingState(title: loc[.correlationEmptyTitle], message: loc[.correlationEmptyBody],
                                    systemImage: "square.grid.3x3.middle.filled") {
                        CorrelationLiveStrip(keys: Self.keys)
                    }
                    .frame(minHeight: 240)
                }
            }
        }
        .task(id: range) {
            let series = await dashboard.series(Self.keys, range: range)
            guard !Task.isCancelled else { return }
            let aligned = Self.keys.map { key in
                Dictionary(uniqueKeysWithValues: AnalyticsMetricFormat.reduce(series[key] ?? [], for: key)
                    .map { ($0.timestamp, $0.avg) })
            }
            matrix = aligned.indices.map { i in
                aligned.indices.map { j in i == j ? 1 : Self.pearson(aligned[i], aligned[j]) }
            }
        }
    }

    // MARK: - Strongest links

    private func linksCard(_ matrix: [[Double?]]) -> some View {
        let pairs = Self.pairs(matrix)
        let defined = pairs.filter { $0.r != nil }.sorted { abs($0.r!) > abs($1.r!) }
        let undefined = pairs.count - defined.count
        return GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(defined, id: \.id) { pair in
                    linkRow(pair.a, pair.b, r: pair.r!)
                }
                if undefined > 0 {
                    Text(undefined == 1
                         ? loc.pick("1 pair has too little overlapping data.", "1 paire a trop peu de données communes.")
                         : loc.pick("\(undefined) pairs have too little overlapping data.",
                                    "\(undefined) paires ont trop peu de données communes."))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .padding(.top, Theme.Space.s)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            SectionHeader(title: loc.pick("Strongest links", "Liens les plus forts"))
        }
    }

    private func linkRow(_ a: MetricKey, _ b: MetricKey, r: Double) -> some View {
        let name = "\(label(a)) ↔ \(label(b))"
        let open = { onOpenPair(a, b) }
        return Button(action: open) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(name)
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Ink.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: Theme.Space.s)
                    Text(Self.signed(r))
                        .font(Theme.Typo.callout)
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.primary)
                    Text(strength(r))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                        .frame(width: 64, alignment: .leading)
                }
                CorrelationBar(r: r)
                    .frame(height: 6)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(VerreRowButtonStyle())
        .contextMenu { Button(loc.pick("Show in Timeline", "Afficher dans la chronologie"), action: open) }
        .accessibilityLabel(loc.pick("\(label(a)) and \(label(b))", "\(label(a)) et \(label(b))"))
        .accessibilityValue("\(Self.signed(r)), \(strength(r)), "
            + (r >= 0 ? loc.pick("move together", "évoluent ensemble")
                      : loc.pick("move in opposite directions", "évoluent en sens inverse")))
        .accessibilityHint(loc.pick("Shows both in Timeline", "Affiche les deux dans la chronologie"))
    }

    private func strength(_ r: Double) -> String {
        switch abs(r) {
        case 0.7...: loc.pick("Strong", "Fort")
        case 0.4...: loc.pick("Moderate", "Modéré")
        default:     loc.pick("Weak", "Faible")
        }
    }

    // MARK: - Matrix

    private func matrixCard(_ matrix: [[Double?]]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                // Below a 500 pt content width the fixed grid scrolls inside its card.
                if metrics.width < 500 {
                    ScrollView(.horizontal) { grid(matrix) }
                } else {
                    grid(matrix)
                }
                legend
            }
        } label: {
            SectionHeader(title: loc[.correlationTitle])
        }
        // A stacked PaneSplit stretches the secondary to full width; the card hugs the
        // grid instead of floating it (500 = the side-by-side column).
        .frame(maxWidth: 500, alignment: .leading)
    }

    private func grid(_ matrix: [[Double?]]) -> some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            GridRow {
                Color.clear.frame(width: Self.labelWidth, height: Self.headerHeight)
                ForEach(Self.keys, id: \.self) { key in
                    Text(label(key))
                        .font(Theme.Typo.caption2)
                        .foregroundStyle(Theme.Ink.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(width: Self.cellSize, height: Self.headerHeight)
                        .help(label(key))
                }
            }
            ForEach(Self.keys.indices, id: \.self) { row in
                GridRow {
                    HStack(spacing: Theme.Space.xs) {
                        Circle().fill(Theme.metricColor(Self.keys[row])).frame(width: 6, height: 6)
                        Text(label(Self.keys[row]))
                            .font(Theme.Typo.caption2)
                            .foregroundStyle(Theme.Ink.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(width: Self.labelWidth, height: Self.cellSize, alignment: .leading)
                    ForEach(Self.keys.indices, id: \.self) { col in
                        cell(row: row, col: col, r: matrix[row][col])
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(loc[.correlationTitle])
    }

    @ViewBuilder
    private func cell(row: Int, col: Int, r: Double?) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.RadiusX.bar)
        if row == col {
            // A metric against itself says nothing: neutral, empty, silent.
            shape.fill(Theme.Surface.well)
                .frame(width: Self.cellSize, height: Self.cellSize)
                .accessibilityHidden(true)
        } else {
            shape.fill(r.map(correlationHeat) ?? Theme.Surface.well)
                .overlay {
                    // The opaque pill is what keeps the number legible on any heat.
                    Text(Self.cellText(r))
                        .font(Theme.Typo.caption2)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.primary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Theme.Surface.overlay.opacity(0.88), in: .capsule)
                }
                .overlay { shape.strokeBorder(Theme.Stroke.hairline, lineWidth: 0.5) }
                .frame(width: Self.cellSize, height: Self.cellSize)
                .accessibilityElement()
                .accessibilityLabel(loc.string(.correlationCell, label(Self.keys[row]), label(Self.keys[col]),
                                               Self.cellText(r)))
        }
    }

    private var legend: some View {
        HStack(spacing: Theme.Space.s) {
            Text(loc[.correlationLegendNeg])
            LinearGradient(colors: stride(from: -1.0, through: 1.0, by: 0.2).map(correlationHeat),
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 8)
                .clipShape(Capsule())
                .overlay { Capsule().strokeBorder(Theme.Stroke.hairline, lineWidth: 0.5) }
            Text(loc[.correlationLegendPos])
        }
        .font(Theme.Typo.caption2)
        .monospacedDigit()
        .foregroundStyle(Theme.Ink.tertiary)
        .frame(maxWidth: 280, alignment: .leading)
        .overlay(alignment: .center) {
            Text(loc[.correlationLegendZero])
                .font(Theme.Typo.caption2)
                .foregroundStyle(Theme.Ink.tertiary)
                .padding(.top, 14)
        }
    }

    private func label(_ key: MetricKey) -> String { AnalyticsMetricFormat.label(key, loc.language) }
}

// MARK: - Pieces

/// Diverging bar: a track with a centre line, filled from the centre to r.
private struct CorrelationBar: View {
    let r: Double

    var body: some View {
        Capsule()
            .fill(Theme.Surface.well)
            .overlay { CorrelationBarFill(r: r).fill(correlationHeat(r)) }
            .overlay { Rectangle().fill(Theme.Stroke.strong).frame(width: 1) }
    }
}

private struct CorrelationBarFill: Shape {
    let r: Double

    func path(in rect: CGRect) -> Path {
        let half = rect.width / 2 * CGFloat(min(max(abs(r), 0), 1))
        let x = r >= 0 ? rect.midX : rect.midX - half
        return Path(roundedRect: CGRect(x: x, y: rect.minY, width: half, height: rect.height),
                    cornerRadius: rect.height / 2)
    }
}

/// Real live readings while history is too thin to correlate, reduced the same way.
/// Its own view so only it follows the telemetry tick.
private struct CorrelationLiveStrip: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    let keys: [MetricKey]

    var body: some View {
        HStack(spacing: Theme.Space.l) {
            ForEach(keys, id: \.self) { key in
                if let value = AnalyticsMetricFormat.reduce(dashboard.samples(key).map(\.value), for: key) {
                    VStack(spacing: Theme.Space.xs) {
                        Text(AnalyticsMetricFormat.label(key, loc.language))
                            .font(Theme.Typo.caption2)
                            .foregroundStyle(Theme.Ink.tertiary)
                        Text(AnalyticsMetricFormat.string(value, for: key, language: loc.language))
                            .font(Theme.Typo.callout)
                            .monospacedDigit()
                            .foregroundStyle(Theme.Ink.primary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// MARK: - Maths

private extension CorrelationHeatmapView {
    static let cellSize: CGFloat = 56
    static let labelWidth: CGFloat = 104
    static let headerHeight: CGFloat = 30

    struct Pair {
        let a: MetricKey
        let b: MetricKey
        let r: Double?
        var id: String { "\(a.rawValue)-\(b.rawValue)" }
    }

    /// The unordered pairs of the matrix (15 for six metrics).
    static func pairs(_ matrix: [[Double?]]) -> [Pair] {
        keys.indices.flatMap { i in
            ((i + 1)..<keys.count).map { j in Pair(a: keys[i], b: keys[j], r: matrix[i][j]) }
        }
    }

    /// Pearson r over the timestamps both series share. nil with fewer than two
    /// paired points or a zero-variance side: an undefined coefficient is not drawn.
    static func pearson(_ a: [Date: Double], _ b: [Date: Double]) -> Double? {
        let (small, large) = a.count <= b.count ? (a, b) : (b, a)
        var xs: [Double] = []
        var ys: [Double] = []
        for (ts, xv) in small {
            if let yv = large[ts] {
                xs.append(xv)
                ys.append(yv)
            }
        }
        let n = xs.count
        guard n >= 2 else { return nil }
        let meanX = xs.reduce(0, +) / Double(n)
        let meanY = ys.reduce(0, +) / Double(n)
        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in 0..<n {
            let dx = xs[i] - meanX
            let dy = ys[i] - meanY
            sxy += dx * dy
            sxx += dx * dx
            syy += dy * dy
        }
        let denom = (sxx * syy).squareRoot()
        guard denom > 1e-12 else { return nil }
        return min(max(sxy / denom, -1), 1)
    }

    /// "0.42" / "−0.31" / "—": a typographic minus, two decimals.
    static func cellText(_ r: Double?) -> String {
        guard let r else { return "—" }
        let magnitude = abs(r).formatted(.number.precision(.fractionLength(2)).grouping(.never))
        return r < 0 ? "−\(magnitude)" : magnitude
    }

    /// "+0.91" / "−0.31": the sign always written.
    static func signed(_ r: Double) -> String {
        r < 0 ? cellText(r) : "+\(cellText(r))"
    }
}
