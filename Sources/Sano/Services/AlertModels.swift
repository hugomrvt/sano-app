import Foundation

/// Comparison operator a threshold rule applies between a live metric value and
/// its configured `threshold`. Raw `String` so it persists stably in JSON and is
/// trivial to render in the rule editor UI.
public enum AlertOperator: String, Sendable, Codable, Hashable, CaseIterable {
    case greaterThan        = ">"
    case greaterThanOrEqual = ">="
    case lessThan           = "<"
    case lessThanOrEqual    = "<="

    /// Evaluate `value OP threshold`.
    public func matches(_ value: Double, _ threshold: Double) -> Bool {
        switch self {
        case .greaterThan:        value >  threshold
        case .greaterThanOrEqual: value >= threshold
        case .lessThan:           value <  threshold
        case .lessThanOrEqual:    value <= threshold
        }
    }
}

/// What a rule's condition actually tests. `threshold` is the original
/// value-vs-threshold form; the three advanced kinds derive their tested value
/// from a rolling window of recent samples (`AlertRule.windowSeconds`).
public enum AlertRuleKind: String, Sendable, Codable, Hashable, CaseIterable {
    /// The live value itself: `value OP threshold`.
    case threshold
    /// Rate of change per minute over the window: `rate OP threshold`.
    /// Catches "memory climbing 200 MB/min" long before an absolute cap.
    case derivative
    /// Deviation from the rule's own rolling baseline, in standard deviations:
    /// `|z-score| OP threshold`. Catches "unusual for THIS machine" without
    /// hand-tuning an absolute number.
    case anomaly
    /// Pearson correlation with `secondaryMetric` over the window:
    /// `r OP threshold` (r ∈ [-1, 1]). Catches two metrics moving together
    /// (r > 0.9) — or a pairing that should hold breaking down (r < 0.2).
    case correlation
}

/// An opt-in side effect executed when a rule fires (R-SCRIPT): POST the
/// incident as JSON to a webhook, or run a user script with the incident JSON
/// on stdin. Configured per rule; absent by default.
public struct AlertAction: Sendable, Codable, Hashable {
    public enum Kind: String, Sendable, Codable, Hashable, CaseIterable {
        case webhook  // target is an http(s) URL
        case script   // target is an absolute path to an executable
    }
    public var kind: Kind
    public var target: String

    public init(kind: Kind, target: String) {
        self.kind = kind
        self.target = target
    }
}

/// A user-defined rule evaluated against the live metric stream.
///
/// Hysteresis (`durationSeconds`): the condition must hold continuously for at
/// least this many seconds before the rule fires — debouncing momentary spikes.
/// Cooldown (`cooldownSeconds`): once fired, the rule will not fire again until
/// this many seconds have elapsed — anti-noise.
///
/// `Codable` + `Sendable` so the `AlertEngine` can persist the whole rule set to
/// JSON and hand immutable copies across the actor / module boundary. The
/// advanced fields decode with defaults so rule sets persisted before they
/// existed load unchanged as plain threshold rules.
public struct AlertRule: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    public var metric: MetricKey
    public var op: AlertOperator
    public var threshold: Double
    /// Seconds the condition must hold before firing (hysteresis). 0 = fire immediately.
    public var durationSeconds: Double
    /// Minimum seconds between two fires of this rule (anti-noise). 0 = no cooldown.
    public var cooldownSeconds: Double
    public var enabled: Bool
    /// What the condition tests (see `AlertRuleKind`). Defaults to `.threshold`.
    public var kind: AlertRuleKind
    /// The second series of a `.correlation` rule. Ignored by every other kind.
    public var secondaryMetric: MetricKey?
    /// Rolling-window span (seconds) the derivative / anomaly / correlation kinds
    /// compute over. Ignored by `.threshold`.
    public var windowSeconds: Double
    /// Optional side effect on fire (webhook / script). `nil` = notification +
    /// journal only, the pre-existing behaviour.
    public var action: AlertAction?

    public init(id: UUID = UUID(),
                name: String,
                metric: MetricKey,
                op: AlertOperator,
                threshold: Double,
                durationSeconds: Double = 0,
                cooldownSeconds: Double = 0,
                enabled: Bool = true,
                kind: AlertRuleKind = .threshold,
                secondaryMetric: MetricKey? = nil,
                windowSeconds: Double = 300,
                action: AlertAction? = nil) {
        self.id = id
        self.name = name
        self.metric = metric
        self.op = op
        self.threshold = threshold
        self.durationSeconds = durationSeconds
        self.cooldownSeconds = cooldownSeconds
        self.enabled = enabled
        self.kind = kind
        self.secondaryMetric = secondaryMetric
        self.windowSeconds = windowSeconds
        self.action = action
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, metric, op, threshold, durationSeconds, cooldownSeconds,
             enabled, kind, secondaryMetric, windowSeconds, action
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.metric = try c.decode(MetricKey.self, forKey: .metric)
        self.op = try c.decode(AlertOperator.self, forKey: .op)
        self.threshold = try c.decode(Double.self, forKey: .threshold)
        self.durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        self.cooldownSeconds = try c.decode(Double.self, forKey: .cooldownSeconds)
        self.enabled = try c.decode(Bool.self, forKey: .enabled)
        // Pre-existing rule sets carry none of the advanced fields.
        self.kind = try c.decodeIfPresent(AlertRuleKind.self, forKey: .kind) ?? .threshold
        self.secondaryMetric = try c.decodeIfPresent(MetricKey.self, forKey: .secondaryMetric)
        self.windowSeconds = try c.decodeIfPresent(Double.self, forKey: .windowSeconds) ?? 300
        self.action = try c.decodeIfPresent(AlertAction.self, forKey: .action)
    }
}

/// One captured top process at the moment an incident fired. A pure value type
/// snapshotted from the on-demand process sample.
public struct CapturedProcess: Sendable, Codable, Hashable, Identifiable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    /// Instantaneous CPU percent (can exceed 100 on multi-core, matching `top`).
    public let cpuPercent: Double
    /// Resident (physical) memory footprint in bytes.
    public let residentBytes: Double

    public init(pid: Int32, name: String, cpuPercent: Double, residentBytes: Double) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes
    }
}

/// One key sensor / CPU / temperature reading captured alongside an incident, so
/// the journal and replay view can show system state at the trigger instant
/// without a second history round-trip.
public struct CapturedReading: Sendable, Codable, Hashable, Identifiable {
    public var id: String { "\(metric.rawValue)|\(label)" }
    public let metric: MetricKey
    public let value: Double
    /// Disambiguating label for multi-series metrics (e.g. SMC sensor key, core
    /// index). Empty for single-series metrics like `cpuTotalLoad`.
    public let label: String

    public init(metric: MetricKey, value: Double, label: String = "") {
        self.metric = metric
        self.value = value
        self.label = label
    }
}

/// The system state captured at the instant a rule fired: the top processes plus
/// the key sensor / CPU / temperature readings, with the capture timestamp.
public struct CapturedSnapshot: Sendable, Codable, Hashable {
    public let timestamp: Date
    public let processes: [CapturedProcess]
    public let readings: [CapturedReading]
    /// Network context for a network-watch incident: the offending listener or
    /// connection with a capture-time reverse-DNS. `nil` for ordinary threshold
    /// incidents — its presence is what marks an incident as a network alert.
    /// Optional + decoded with `decodeIfPresent`, so older journals (written before
    /// the network watcher existed) still decode cleanly.
    public let networkContext: NetworkIncidentContext?

    public init(timestamp: Date,
                processes: [CapturedProcess],
                readings: [CapturedReading],
                networkContext: NetworkIncidentContext? = nil) {
        self.timestamp = timestamp
        self.processes = processes
        self.readings = readings
        self.networkContext = networkContext
    }

    /// First captured reading for `metric` (optionally matching `label`).
    public func reading(_ metric: MetricKey, label: String? = nil) -> CapturedReading? {
        readings.first { $0.metric == metric && (label == nil || $0.label == label) }
    }
}

/// A persisted record of one rule firing: which rule, when, the value that
/// triggered it, and the `CapturedSnapshot` of system state at that instant.
///
/// Drives both the in-app alert journal and incident replay (the `firedAt`
/// timestamp positions the replay cursor; `capturedSnapshot` shows the
/// process / sensor detail at the trigger).
public struct Incident: Sendable, Codable, Hashable, Identifiable {
    /// Fire-time banner decision for live subscribers, omitted from the journal and action payloads.
    public internal(set) var bannerMuted = false
    public let id: UUID
    public let ruleId: UUID
    public let ruleName: String
    /// The metric the rule watched — kept on the incident so the journal and
    /// replay can render / re-query it without re-resolving the (mutable) rule.
    public let metric: MetricKey
    public let op: AlertOperator
    public let threshold: Double
    public let firedAt: Date
    /// The value that fired the rule. Its meaning follows `kind`: the live metric
    /// value for `.threshold`, a per-minute rate for `.derivative`, a z-score for
    /// `.anomaly`, a Pearson r for `.correlation`.
    public let triggeringValue: Double
    public let capturedSnapshot: CapturedSnapshot
    /// The rule kind at fire time, so the journal can format `triggeringValue`
    /// correctly. Decodes to `.threshold` for journals written before kinds existed.
    public let kind: AlertRuleKind

    public init(id: UUID = UUID(),
                ruleId: UUID,
                ruleName: String,
                metric: MetricKey,
                op: AlertOperator,
                threshold: Double,
                firedAt: Date,
                triggeringValue: Double,
                capturedSnapshot: CapturedSnapshot,
                kind: AlertRuleKind = .threshold) {
        self.id = id
        self.ruleId = ruleId
        self.ruleName = ruleName
        self.metric = metric
        self.op = op
        self.threshold = threshold
        self.firedAt = firedAt
        self.triggeringValue = triggeringValue
        self.capturedSnapshot = capturedSnapshot
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case id, ruleId, ruleName, metric, op, threshold, firedAt,
             triggeringValue, capturedSnapshot, kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.ruleId = try c.decode(UUID.self, forKey: .ruleId)
        self.ruleName = try c.decode(String.self, forKey: .ruleName)
        self.metric = try c.decode(MetricKey.self, forKey: .metric)
        self.op = try c.decode(AlertOperator.self, forKey: .op)
        self.threshold = try c.decode(Double.self, forKey: .threshold)
        self.firedAt = try c.decode(Date.self, forKey: .firedAt)
        self.triggeringValue = try c.decode(Double.self, forKey: .triggeringValue)
        self.capturedSnapshot = try c.decode(CapturedSnapshot.self, forKey: .capturedSnapshot)
        self.kind = try c.decodeIfPresent(AlertRuleKind.self, forKey: .kind) ?? .threshold
    }
}

public extension AlertRule {
    /// The default rules seeded on first run (no persisted rule set yet):
    /// 1. Any temperature sensor above 90 °C held for 30 s.
    /// 2. CPU total load above 95 % held for 60 s.
    /// 3. Disk free space below 10 % — modelled as available bytes; the threshold
    ///    is intentionally generic and editable, defaulting to 10 GiB free, since
    ///    the engine evaluates a raw metric value, not a derived percentage.
    static func defaults() -> [AlertRule] {
        [
            AlertRule(name: "High temperature",
                      metric: .sensorTemperature, op: .greaterThan, threshold: 90,
                      durationSeconds: 30, cooldownSeconds: 300, enabled: true),
            AlertRule(name: "Sustained CPU load",
                      metric: .cpuTotalLoad, op: .greaterThan, threshold: 95,
                      durationSeconds: 60, cooldownSeconds: 300, enabled: true),
            AlertRule(name: "Low disk space",
                      metric: .diskAvailableBytes, op: .lessThan, threshold: 10 * 1024 * 1024 * 1024,
                      durationSeconds: 0, cooldownSeconds: 3600, enabled: true),
        ]
    }
}
