import Foundation

/// A time-bounded ring, capped at ten minutes of 1 Hz readings even during bursts.
public struct SensorHistory: RandomAccessCollection, Sendable {
    /// A 600-second window sampled once per second includes 601 points counting both endpoints.
    private static let maximumCount = 601
    public struct Point: Sendable {
        public let time: Date
        public let value: Double
    }

    private var storage: [Point] = []
    private var head = 0
    public private(set) var endIndex = 0
    public var startIndex: Int { 0 }
    public let duration: TimeInterval

    public init(duration: TimeInterval = 600) { self.duration = duration }

    public subscript(index: Int) -> Point {
        precondition(indices.contains(index))
        return storage[(head + index) % storage.count]
    }

    public mutating func expire(at now: Date) {
        let cutoff = now.addingTimeInterval(-duration)
        while let first, first.time < cutoff {
            head = (head + 1) % storage.count
            endIndex -= 1
        }
    }

    public mutating func append(_ value: Double, at time: Date) {
        guard value.isFinite, last.map({ $0.time < time }) ?? true else { return }
        expire(at: time)
        if endIndex == Self.maximumCount {
            head = (head + 1) % storage.count
            endIndex -= 1
        }
        let point = Point(time: time, value: value)
        if endIndex == storage.count {
            if head != 0 {
                storage = Array(self)
                head = 0
            }
            storage.append(point)
        } else {
            storage[(head + endIndex) % storage.count] = point
        }
        endIndex += 1
    }

    public var statistics: (minimum: Double, maximum: Double, average: Double)? {
        guard let first else { return nil }
        var minimum = first.value, maximum = first.value, sum = 0.0
        for point in self {
            minimum = Swift.min(minimum, point.value)
            maximum = Swift.max(maximum, point.value)
            sum += point.value
        }
        return (minimum, maximum, sum / Double(count))
    }

    /// The fitted change across the observed part of the last 30 seconds. Ignore
    /// movement smaller than one display increment in the sensor's own unit.
    public func trend(at now: Date, resolution: Double) -> SensorTrend? {
        let cutoff = now.addingTimeInterval(-30)
        let points = reversed().drop { $0.time > now }.prefix { $0.time >= cutoff }
        guard let newest = points.first, let oldest = points.last, newest.time > oldest.time else { return nil }
        var x = 0.0, y = 0.0, xx = 0.0, xy = 0.0
        for point in points {
            let t = point.time.timeIntervalSince(oldest.time)
            x += t
            y += point.value
            xx += t * t
            xy += t * point.value
        }
        let count = Double(points.count)
        let slope = (xy - x * y / count) / (xx - x * x / count)
        let change = slope * newest.time.timeIntervalSince(oldest.time)
        if change > resolution { return .rising }
        if change < -resolution { return .falling }
        return .steady
    }
}

public enum SensorTrend: Sendable { case rising, falling, steady }

public struct SensorZoneStatistics: Sendable {
    public let hottestKey: String
    public let hottest: Double
    public let median: Double
    /// One position per sensor, clamped to the ends of the 20–110 °C strip.
    public let distribution: [Double]

    public init?(_ readings: [(key: String, value: Double)]) {
        let sorted = readings.filter { $0.value.isFinite }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        guard let top = sorted.last else { return nil }
        hottestKey = top.key
        hottest = top.value
        let middle = sorted.count / 2
        median = (sorted[(sorted.count - 1) / 2].value + sorted[middle].value) / 2
        distribution = sorted.map { min(1, max(0, ($0.value - 20) / 90)) }
    }
}

/// The pane owns one session. Only actual samples go into the per-key rings,
/// even on ticks where the most recent slow-rail value is still on display.
public struct SensorSession: Sendable {
    /// One slow-rail sweep plus scheduling slack.
    public static let railLifetime = SensorsProvider.slowInterval + 5

    public struct Series: Identifiable, Sendable {
        public let id: String
        public let metric: MetricKey
        public fileprivate(set) var history = SensorHistory()
        fileprivate var lastSnapshot: Date?
    }

    private var series: [String: Series] = [:]
    private var lastSnapshot: Date?
    public private(set) var tick = 0
    public private(set) var now = Date.distantPast

    public init() {}

    @discardableResult
    public mutating func record(_ snapshot: ModuleSnapshot, seedingFrom recent: [ModuleSnapshot] = [],
                                at receivedAt: Date? = nil) -> Bool {
        guard snapshot.module == .sensors, lastSnapshot.map({ $0 < snapshot.timestamp }) ?? true else { return false }
        for prior in recent where prior.module == .sensors && prior.timestamp < snapshot.timestamp {
            append(prior)
        }
        lastSnapshot = snapshot.timestamp
        let lastRead = snapshot.samples.lazy.map(\.timestamp).max() ?? snapshot.timestamp
        now = max(snapshot.timestamp, lastRead, receivedAt ?? snapshot.timestamp)
        append(snapshot)
        for key in series.keys {
            series[key]?.history.expire(at: now)
            if series[key]?.history.isEmpty == true { series.removeValue(forKey: key) }
        }
        return true
    }

    private mutating func append(_ snapshot: ModuleSnapshot) {
        tick += 1
        for sample in snapshot.samples {
            guard let key = sample.labels["key"], !key.isEmpty, sample.value.isFinite else { continue }
            series[key, default: Series(id: key, metric: sample.metric)].history.append(sample.value, at: sample.timestamp)
            series[key]?.lastSnapshot = snapshot.timestamp
        }
    }

    public mutating func pause() {
        tick = 0
        lastSnapshot = nil
    }

    public func readings(_ metric: MetricKey) -> [Series] {
        guard let lastSnapshot else { return [] }
        return series.values.filter { series in
            guard series.metric == metric, let point = series.history.last,
                  now.timeIntervalSince(point.time) < Self.railLifetime else { return false }
            switch metric {
            case .sensorVoltage, .sensorCurrent, .sensorPower: return true
            default: return series.lastSnapshot == lastSnapshot
            }
        }
    }
}

public extension FanInfo {
    /// Position of a measured RPM in the hardware envelope, including stopped fans.
    func rangePercent(at rpm: Double) -> Double? {
        guard rpm.isFinite, minRPM.isFinite, maxRPM.isFinite, minRPM >= 0, maxRPM > minRPM else { return nil }
        return min(100, max(0, (rpm - minRPM) / (maxRPM - minRPM) * 100))
    }
}
