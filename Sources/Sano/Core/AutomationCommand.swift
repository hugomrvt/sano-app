import Foundation

public enum AutomationCommand: Equatable, Sendable {
    case help
    case now(json: Bool)
    case history(MetricKey, HistoryRange, json: Bool)
    case open(URL)

    public enum HistoryRange: String, Sendable {
        case hour = "1h", day = "24h", week = "7d", month = "30d"

        public var seconds: TimeInterval {
            switch self {
            case .hour: 3600
            case .day: 86_400
            case .week: 7 * 86_400
            case .month: 30 * 86_400
            }
        }
    }

    public static let usage = """
    Usage:
      sano now [--json]
      sano history <metric> [--range 1h|24h|7d|30d] [--json]
      sano open <pane>
      sano --help | -h | help
      sano <command> --help

    History defaults to 1h. Metric names are case-sensitive (e.g. cpuTotalLoad, memUsed).
    Panes: \(DetailRoute.allCases.map(\.id).joined(separator: ", "))
    """

    public init?(_ arguments: [String]) {
        if let command = arguments.first, ["now", "history", "open"].contains(command),
           arguments.dropFirst().contains(where: { $0 == "--help" || $0 == "-h" }) {
            self = .help
            return
        }
        var args = arguments.makeIterator()
        switch args.next() {
        case "--help", "-h", "help":
            guard args.next() == nil else { return nil }
            self = .help
        case "now":
            let flag = args.next()
            guard flag == nil || flag == "--json", args.next() == nil else { return nil }
            self = .now(json: flag != nil)
        case "open":
            guard let id = args.next(), let url = DeepLink.paneURL(id: id), args.next() == nil else { return nil }
            self = .open(url)
        case "history":
            guard let name = args.next(),
                  let metric = MetricKey.allCases.first(where: { String(describing: $0) == name }) else { return nil }
            var json = false
            var range: HistoryRange?
            while let flag = args.next() {
                switch flag {
                case "--json" where !json: json = true
                case "--range" where range == nil:
                    guard let value = args.next(), let parsed = HistoryRange(rawValue: value) else { return nil }
                    range = parsed
                default: return nil
                }
            }
            self = .history(metric, range ?? .hour, json: json)
        default: return nil
        }
    }
}

/// The versioned JSON contract for `sano now`. Encoding optionals explicitly
/// keeps unavailable readings present as null.
public struct NowOutput: Encodable {
    public init(snapshot: GlanceSnapshot) { self.snapshot = snapshot }
    private let snapshot: GlanceSnapshot

    private enum CodingKeys: String, CodingKey {
        case schema, timestamp, cpuLoad, memoryUsedBytes, gpuUtilization, topTemperatureC, hottestSensor
        case netUpBytesPerSec, netDownBytesPerSec, topProcesses, processesSampledAt
        case hasBattery, batteryPercent, isCharging, batteryHealthPercent, batteryCycles
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(1, forKey: .schema)
        try fields.encode(snapshot.timestamp, forKey: .timestamp)
        try fields.encode(snapshot.cpuLoad, forKey: .cpuLoad)
        try fields.encode(snapshot.memoryUsedBytes, forKey: .memoryUsedBytes)
        try fields.encode(snapshot.gpuUtilization, forKey: .gpuUtilization)
        try fields.encode(snapshot.topTemperatureC, forKey: .topTemperatureC)
        try fields.encode(snapshot.hottestSensor, forKey: .hottestSensor)
        try fields.encode(snapshot.netUpBytesPerSec, forKey: .netUpBytesPerSec)
        try fields.encode(snapshot.netDownBytesPerSec, forKey: .netDownBytesPerSec)
        try fields.encode(snapshot.topProcesses, forKey: .topProcesses)
        try fields.encode(snapshot.processesSampledAt, forKey: .processesSampledAt)
        try fields.encode(snapshot.hasBattery, forKey: .hasBattery)
        try fields.encode(snapshot.batteryPercent, forKey: .batteryPercent)
        try fields.encode(snapshot.isCharging, forKey: .isCharging)
        try fields.encode(snapshot.batteryHealthPercent, forKey: .batteryHealthPercent)
        try fields.encode(snapshot.batteryCycles, forKey: .batteryCycles)
    }
}

extension DeepLink {
    public static func paneURL(id: String) -> URL? {
        guard DetailRoute.allCases.contains(where: { $0.id == id }) else { return nil }
        return URL(string: "sano://pane/\(id)")
    }
}

extension GlanceSnapshot {
    public var commandLineText: String {
        func reading(_ value: Double?, _ unit: String, divisor: Double = 1, digits: Int = 0) -> String {
            guard let value else { return "—" }
            let number = (value / divisor).formatted(.number.grouping(.never).precision(.fractionLength(digits))
                .locale(Locale(identifier: "en_US_POSIX")))
            return "\(number) \(unit)"
        }
        let battery = hasBattery == false ? "No battery" : "Battery \(reading(batteryPercent, "%"))"
        return """
        CPU \(reading(cpuLoad, "%"))
        Memory used \(reading(memoryUsedBytes, "GiB", divisor: 1_073_741_824, digits: 1))
        GPU \(reading(gpuUtilization, "%"))
        Hottest temperature \(reading(topTemperatureC, "°C", digits: 1))
        Network down \(reading(netDownBytesPerSec, "B/s"))  up \(reading(netUpBytesPerSec, "B/s"))
        \(battery)
        """
    }
}
