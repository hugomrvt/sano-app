import Foundation

/// The numbers behind the Insights pane. Sano computes these itself from its own
/// history; a writer (fixed sentences or the on-device model) only puts them into
/// words. Pure: no UI, no I/O, no model.
public enum InsightFact: Sendable, Equatable {
    case loadEpisode(LoadEpisode)
    case thermalLag(ThermalLag)
    case batteryDrain(BatteryDrain)
    case correlation(TopCorrelation)
}

/// A stretch where the CPU stayed busy.
public struct LoadEpisode: Sendable, Equatable {
    public let start: Date
    public let end: Date
    public let averageLoad: Double        // % over the episode
    public let peakTemperature: Double?   // °C, hottest sensor, episode + heat tail
    public let peakFanRPM: Double?        // fastest fan, same window
    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// How far temperature trails CPU load.
public struct ThermalLag: Sendable, Equatable {
    public let seconds: TimeInterval
    public let correlation: Double
}

/// Discharge pace over the trailing on-battery stretch.
public struct BatteryDrain: Sendable, Equatable {
    public let since: Date
    public let percentNow: Double
    public let percentPerHour: Double
    public var hoursRemaining: Double { percentNow / percentPerHour }
}

/// The two metrics that moved together the most.
public struct TopCorrelation: Sendable, Equatable {
    public let a: MetricKey
    public let b: MetricKey
    public let r: Double
}

public enum InsightRules {
    /// CPU % above which the Mac counts as busy (prototype: 40).
    public static let highLoadPercent = 40.0
    /// Shorter busy stretches are noise, not episodes (prototype: 15 s).
    public static let minEpisodeSeconds: TimeInterval = 15
    /// Heat keeps rising after load stops; peak temperature is read this long past the episode.
    public static let heatTailSeconds: TimeInterval = 40
    /// Longest lag searched between load and temperature.
    public static let maxLagSeconds: TimeInterval = 300
    /// Below this, a lag is not worth stating.
    public static let minLagCorrelation = 0.3
    /// A discharge must span this long and drop at least this much before we extrapolate it.
    public static let minDrainSeconds: TimeInterval = 600
    public static let minDrainPercent = 1.0
    /// Correlation worth mentioning, and the overlap it needs.
    public static let minCorrelation = 0.5
    public static let minCorrelationPoints = 10
    /// Metrics compared for the top correlation (same set as the Analytics heatmap, minus network).
    public static let correlationKeys: Set<MetricKey> = [.cpuTotalLoad, .sensorTemperature, .sensorFanRPM, .gpuUtilization, .memUsed]
    /// Everything `facts(from:)` reads; query these.
    public static let inputKeys: [MetricKey] = [.cpuTotalLoad, .sensorTemperature, .sensorFanRPM, .gpuUtilization, .memUsed, .batPercent]

    /// Every fact the history supports, in display order. `series` comes straight
    /// from `HistoryStore.queryMany`: labelled metrics (per-sensor temperatures,
    /// per-fan RPM) are collapsed to their hottest / fastest value per timestamp.
    public static func facts(from series: [MetricKey: [AggregatedPoint]]) -> [InsightFact] {
        var flat: [MetricKey: [AggregatedPoint]] = [:]
        for (key, points) in series {
            flat[key] = collapse(points, takeMax: key == .sensorTemperature || key == .sensorFanRPM)
        }
        let load = flat[.cpuTotalLoad] ?? []
        let temp = flat[.sensorTemperature] ?? []
        var out: [InsightFact] = []
        if let e = loadEpisodes(load: load, temperature: temp, fanRPM: flat[.sensorFanRPM] ?? []).last {
            out.append(.loadEpisode(e))
        }
        if let lag = thermalLag(load: load, temperature: temp) { out.append(.thermalLag(lag)) }
        if let drain = batteryDrain(percent: flat[.batPercent] ?? []) { out.append(.batteryDrain(drain)) }
        if let c = topCorrelation(flat.filter { correlationKeys.contains($0.key) }) { out.append(.correlation(c)) }
        return out
    }

    /// One point per timestamp, sorted. Max for hot-spot style metrics, mean otherwise.
    public static func collapse(_ points: [AggregatedPoint], takeMax: Bool,
                                value: KeyPath<AggregatedPoint, Double> = \.avg) -> [AggregatedPoint] {
        Dictionary(grouping: points, by: \.timestamp).map { ts, bucket in
            let values = bucket.map { $0[keyPath: value] }
            let v = takeMax ? (values.max() ?? 0) : values.reduce(0, +) / Double(values.count)
            return AggregatedPoint(timestamp: ts, avg: v, min: v, max: v)
        }
        .sorted { $0.timestamp < $1.timestamp }
    }

    /// Busy stretches, oldest first. A stretch starts at the first sample above
    /// `highLoadPercent` (the ramp-up below it is skipped, so it neither stretches the
    /// duration nor drags the average down) and lasts while the load stays above it.
    public static func loadEpisodes(load: [AggregatedPoint],
                                    temperature: [AggregatedPoint] = [],
                                    fanRPM: [AggregatedPoint] = []) -> [LoadEpisode] {
        guard let step = typicalStep(load) else { return [] }
        var out: [LoadEpisode] = []
        var i = 0
        while i < load.count {
            guard load[i].avg > highLoadPercent else { i += 1; continue }
            var j = i
            while j + 1 < load.count, load[j + 1].avg > highLoadPercent { j += 1 }
            let start = load[i].timestamp
            let end = j + 1 < load.count ? load[j + 1].timestamp : load[j].timestamp.addingTimeInterval(step)
            if end.timeIntervalSince(start) >= minEpisodeSeconds {
                let window = start...end.addingTimeInterval(heatTailSeconds)
                let avg = load[i...j].map(\.avg).reduce(0, +) / Double(j - i + 1)
                out.append(LoadEpisode(
                    start: start, end: end, averageLoad: avg,
                    peakTemperature: temperature.filter { window.contains($0.timestamp) }.map(\.avg).max(),
                    peakFanRPM: fanRPM.filter { window.contains($0.timestamp) }.map(\.avg).max()))
            }
            i = j + 1
        }
        return out
    }

    /// The shift (in sample steps, up to `maxLagSeconds`) at which load best predicts
    /// temperature. Ties keep the shortest lag. `nil` when the link is weak.
    public static func thermalLag(load: [AggregatedPoint], temperature: [AggregatedPoint]) -> ThermalLag? {
        guard let step = typicalStep(load), step > 0 else { return nil }
        let temp = Dictionary(temperature.map { ($0.timestamp, $0.avg) }, uniquingKeysWith: max)
        var best: (lag: TimeInterval, r: Double)?
        for k in 0...Int(maxLagSeconds / step) {
            let lag = Double(k) * step
            let shifted = Dictionary(load.map { ($0.timestamp.addingTimeInterval(lag), $0.avg) },
                                     uniquingKeysWith: max)
            guard let r = PearsonCorrelation.correlate(shifted, temp) else { continue }
            if r > (best?.r ?? -2) { best = (lag, r) }
        }
        guard let best, best.r >= minLagCorrelation else { return nil }
        return ThermalLag(seconds: best.lag, correlation: best.r)
    }

    /// Pace of the trailing discharge (percent never rising), or `nil` when on power
    /// or the stretch is too short to extrapolate.
    public static func batteryDrain(percent: [AggregatedPoint]) -> BatteryDrain? {
        guard let last = percent.last else { return nil }
        var i = percent.count - 1
        while i > 0, percent[i - 1].avg >= percent[i].avg { i -= 1 }
        // Start at the first drop, not at the flat stretch before it: hours plugged in
        // at 100 % are not part of the discharge and would stretch the estimate.
        while i < percent.count - 1, percent[i + 1].avg == percent[i].avg { i += 1 }
        let first = percent[i]
        let span = last.timestamp.timeIntervalSince(first.timestamp)
        let drop = first.avg - last.avg
        guard span >= minDrainSeconds, drop >= minDrainPercent else { return nil }
        return BatteryDrain(since: first.timestamp, percentNow: last.avg, percentPerHour: drop / (span / 3600))
    }

    /// Strongest |r| among all pairs, on shared timestamps.
    public static func topCorrelation(_ series: [MetricKey: [AggregatedPoint]]) -> TopCorrelation? {
        let keys = series.keys.sorted { $0.rawValue < $1.rawValue }
        let maps = series.mapValues { Dictionary($0.map { ($0.timestamp, $0.avg) }, uniquingKeysWith: max) }
        var best: TopCorrelation?
        for (n, a) in keys.enumerated() {
            for b in keys[(n + 1)...] {
                guard let ma = maps[a], let mb = maps[b],
                      Set(ma.keys).intersection(mb.keys).count >= minCorrelationPoints,
                      let r = PearsonCorrelation.correlate(ma, mb),
                      abs(r) >= minCorrelation, abs(r) > abs(best?.r ?? 0) else { continue }
                best = TopCorrelation(a: a, b: b, r: r)
            }
        }
        return best
    }

    /// Guard for model-written text: true when every number in `output` has the same
    /// value as a number in `source` ("4,200" = "4200", French "1,00" = "1,0"; "0.8"
    /// for "0.82" is rejected, and so is "0.62" for "-0.62"). Separators follow the app
    /// language.
    // ponytail: digits only, checked as a set. A number spelled out in words slips
    // through, and so does a real number reused for another quantity. The prompt
    // forbids both; add a word list / unit check if it shows up in practice.
    public static func numbersAreGrounded(_ output: String, in source: String, frenchSeparators: Bool) -> Bool {
        let allowed = Set(numbers(source, frenchSeparators))
        return numbers(output, frenchSeparators).allSatisfy(allowed.contains)
    }

    static func numbers(_ s: String, _ fr: Bool) -> [Double] {
        let grouping: Set<Character> = fr ? [" ", "\u{00A0}", "\u{202F}"] : [","]
        let decimal: Character = fr ? "," : "."
        let isDigit: (Character) -> Bool = { ("0"..."9").contains($0) }
        let chars = Array(s) + [" "]
        var out: [Double] = []
        var current = ""
        for (i, c) in chars.enumerated() {
            if isDigit(c) {
                // A minus right before the first digit signs the number, unless it
                // follows a digit ("6-8" is a range, not 6 and −8).
                if current.isEmpty, i > 0, chars[i - 1] == "-" || chars[i - 1] == "\u{2212}",
                   !(i > 1 && isDigit(chars[i - 2])) { current = "-" }
                current.append(c)
                continue
            }
            let digitFollows = i + 1 < chars.count && isDigit(chars[i + 1])
            if current.contains(where: isDigit), digitFollows, grouping.contains(c) { continue }
            if current.contains(where: isDigit), digitFollows, c == decimal, !current.contains(".") { current.append("."); continue }
            if let v = Double(current) { out.append(v) }
            current = ""
        }
        return out
    }

    /// Median spacing between samples.
    static func typicalStep(_ points: [AggregatedPoint]) -> TimeInterval? {
        guard points.count >= 2 else { return nil }
        let gaps = zip(points.dropFirst(), points).map { $0.timestamp.timeIntervalSince($1.timestamp) }.sorted()
        return gaps[gaps.count / 2]
    }
}
