import SwiftUI
import SanoCore

/// A compact trend drawn in a single pass, including gaps between sensor readings.
struct Sparkline: View {
    @Environment(\.localization) private var loc

    let values: [Double]
    var color: Color = Theme.Semantic.brand
    var yDomain: ClosedRange<Double>? = nil
    var showTerminalDot: Bool = true
    private(set) var timeline: [(time: Date, run: Int)]?

    private func x(at index: Int) -> Double {
        guard let timeline, let first = timeline.first else { return Double(index) }
        return timeline[index].time.timeIntervalSince(first.time)
    }

    private var domain: ClosedRange<Double> {
        if let yDomain { return yDomain }
        guard let lo = values.min(), let hi = values.max(), lo != hi else {
            let base = values.first ?? 0
            return (base - 1)...(base + 1)
        }
        let pad = (hi - lo) * 0.15
        return (lo - pad)...(hi + pad)
    }

    var body: some View {
        Canvas { context, size in
            guard values.count >= 2 else { return }
            let bounds = domain
            let span = bounds.upperBound - bounds.lowerBound
            let width = x(at: values.count - 1)
            guard width > 0, span > 0 else { return }
            let lineWidth: CGFloat = 2
            let dotRadius: CGFloat = 3
            let inset = min(size.height / 2, showTerminalDot ? dotRadius : lineWidth / 2)
            let height = size.height - 2 * inset
            let baseline = inset + min(1, max(0, bounds.upperBound / span)) * height
            var line = Path()
            var area = Path()
            for index in values.indices {
                let point = CGPoint(x: x(at: index) / width * (size.width - (showTerminalDot ? dotRadius : 0)),
                                    y: inset + (bounds.upperBound - values[index]) / span * height)
                let foot = CGPoint(x: point.x, y: baseline)
                if index == 0 || timeline?[index].run != timeline?[index - 1].run {
                    line.move(to: point)
                    area.move(to: foot)
                } else {
                    line.addLine(to: point)
                }
                area.addLine(to: point)
                if index == values.count - 1 || timeline?[index].run != timeline?[index + 1].run {
                    area.addLine(to: foot)
                    area.closeSubpath()
                }
            }
            context.fill(area, with: .style(areaGradient(color)))
            context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineJoin: .round))
            if showTerminalDot, let end = line.currentPoint {
                let dot = CGRect(origin: end, size: .zero).insetBy(dx: -dotRadius, dy: -dotRadius)
                context.fill(Path(ellipseIn: dot), with: .color(color))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.language == .fr ? "Tendance" : "Trend")
        .accessibilityValue(accessibilityTrend)
    }

    private var accessibilityTrend: String {
        guard
            let first = values.first,
            let last = values.last,
            let low = values.min(),
            let high = values.max()
        else { return loc.language == .fr ? "Aucune donnée" : "No data" }

        let delta = last - first
        let noiseFloor = max((high - low) * 0.08, abs(first) * 0.01, 0.000_1)
        let direction: String
        if delta > noiseFloor {
            direction = loc.language == .fr ? "En hausse" : "Rising"
        } else if delta < -noiseFloor {
            direction = loc.language == .fr ? "En baisse" : "Falling"
        } else {
            direction = loc.language == .fr ? "Stable" : "Steady"
        }

        let lowText = formatted(low)
        let highText = formatted(high)
        let count = values.count
        if loc.language == .fr {
            return "\(direction) sur \(count) relevés. Plage de \(lowText) à \(highText)."
        }
        return "\(direction) over \(count) readings. Range \(lowText) to \(highText)."
    }

    private func formatted(_ value: Double) -> String {
        value.formatted(
            .number
                .locale(loc.locale)
                .precision(.fractionLength(0...2))
        )
    }
}

extension Sparkline {
    init(points: some Collection<SensorHistory.Point>, color: Color, cadence: TimeInterval) {
        self.init(values: points.map(\.value), color: color, showTerminalDot: false)
        let times = points.map(\.time)
        timeline = Array(zip(times, powerTimelineRuns(times, maxGap: 2 * cadence)))
    }
}
