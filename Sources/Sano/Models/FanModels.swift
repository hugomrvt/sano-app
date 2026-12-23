import Foundation

/// How a single fan is currently being driven.
///
/// `auto`  — firmware/SMC owns the fan curve (the safe default, and the only
///            mode reachable while control is unavailable).
/// `manual` — a fixed user target (RPM) is being commanded.
/// `curve`  — a `CoolingRule` curve is driving the fan from a live temperature.
///
/// Raw `String` so it persists stably in JSON and renders trivially in the UI.
public enum FanMode: String, Sendable, Codable, Hashable, CaseIterable {
    case auto
    case manual
    case curve
}

/// A live snapshot of one physical fan, projected from the SMC `F{n}*` key family.
///
/// All speeds are RPM. `minRPM`/`maxRPM` are the SMC-reported envelope (`F{n}Mn`/
/// `F{n}Mx`); `safeRPM` is the firmware safe minimum (`F{n}Sf`) below which a fan
/// must never be commanded — the warranty/thermal floor. `targetRPM` is the
/// commanded target (`F{n}Tg`) when readable, else `nil`. `mode` reflects the
/// `FS!` manual/auto bitmask for this fan index.
///
/// `Codable` + `Sendable` so it crosses the `CoolingRuleEngine` actor and the
/// SanoCore → SanoApp module boundary as an immutable value.
public struct FanInfo: Sendable, Codable, Hashable, Identifiable {
    /// Zero-based fan index (the `n` in the SMC `F{n}*` keys).
    public let id: Int
    public let currentRPM: Double
    public let minRPM: Double
    public let maxRPM: Double
    /// Firmware safe minimum (`F{n}Sf`). The hard floor for any commanded target.
    public let safeRPM: Double
    /// The commanded target (`F{n}Tg`), or `nil` when not readable.
    public let targetRPM: Double?
    public let mode: FanMode

    public init(id: Int,
                currentRPM: Double,
                minRPM: Double,
                maxRPM: Double,
                safeRPM: Double,
                targetRPM: Double? = nil,
                mode: FanMode = .auto) {
        self.id = id
        self.currentRPM = currentRPM
        self.minRPM = minRPM
        self.maxRPM = maxRPM
        self.safeRPM = safeRPM
        self.targetRPM = targetRPM
        self.mode = mode
    }

    /// The lowest RPM it is ever safe to command this fan to: the larger of the
    /// reported minimum and the firmware safe floor. Targets clamp to
    /// `[effectiveFloor, maxRPM]`.
    public var effectiveFloor: Double { max(minRPM, safeRPM) }

    /// Clamp an arbitrary requested RPM into this fan's safe operating band
    /// `[effectiveFloor, maxRPM]`. NaN/inf and an inverted band degrade to the
    /// floor so a bogus request can never drive a fan dangerously.
    public func clamp(_ requestedRPM: Double) -> Double {
        let lo = effectiveFloor
        let hi = maxRPM
        guard requestedRPM.isFinite, hi.isFinite, lo.isFinite, hi >= lo else { return lo }
        return Swift.min(Swift.max(requestedRPM, lo), hi)
    }

    /// Convert a 0…100 % duty into an RPM target within `[effectiveFloor, maxRPM]`,
    /// then clamp. 0 % maps to the safe floor (never below), 100 % to the maximum.
    public func rpm(forPercent percent: Double) -> Double {
        let p = Swift.min(Swift.max(percent, 0), 100) / 100.0
        let lo = effectiveFloor
        let hi = maxRPM
        guard hi > lo else { return lo }
        return clamp(lo + (hi - lo) * p)
    }
}

/// A resolved fan command: which fan, and the RPM (already clamped to the fan's
/// safe band by the caller). A pure value passed to `FanController.setTarget`.
public struct FanTarget: Sendable, Codable, Hashable, Identifiable {
    /// The fan index this target applies to (matches `FanInfo.id`).
    public let id: Int
    /// The commanded RPM. Callers MUST pass an already-clamped value
    /// (`FanInfo.clamp`); the controller clamps again defensively regardless.
    public let rpm: Double

    public init(id: Int, rpm: Double) {
        self.id = id
        self.rpm = rpm
    }
}

/// A user-defined cooling rule: drive a fan from a live metric.
///
/// When the metric (`metric`, optionally narrowed to one SMC series via
/// `sensorKey`) crosses `tempThreshold`, the engine wants the fan at
/// `fanTargetPercent` (a 0…100 duty, mapped into the fan's safe band). The rule
/// must hold for `hysteresisSeconds` before it engages, and once engaged it stays
/// engaged until the metric drops back below the threshold (with the same
/// hold) — debouncing thermal noise, mirroring the alert engine's hysteresis.
///
/// `Codable` + `Sendable`: the `CoolingRuleEngine` persists the whole set to JSON
/// and hands immutable copies across the actor / module boundary.
public struct CoolingRule: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var name: String
    /// The driving metric (typically `.sensorTemperature`, `.cpuTotalLoad`, or a
    /// package-power rail).
    public var metric: MetricKey
    /// Optional SMC series key (`labels["key"]`) to narrow a multi-series metric to
    /// one sensor (e.g. a specific `T*` die-temp). `nil` ⇒ use the worst series.
    public var sensorKey: String?
    /// Threshold in the metric's unit (°C for temperatures). At/above this the rule
    /// engages.
    public var tempThreshold: Double
    /// Desired fan duty 0…100 % while engaged, mapped into `[safe, max]` per fan.
    public var fanTargetPercent: Double
    /// Optional explicit RPM target; when set it overrides `fanTargetPercent`
    /// (still clamped to the fan's safe band). `nil` ⇒ use the percentage.
    public var fanTargetRPM: Double?
    /// Which fan this rule drives. `nil` ⇒ apply to every fan.
    public var fanID: Int?
    /// Seconds the condition must hold before the rule engages / disengages.
    public var hysteresisSeconds: Double
    public var enabled: Bool

    public init(id: UUID = UUID(),
                name: String,
                metric: MetricKey = .sensorTemperature,
                sensorKey: String? = nil,
                tempThreshold: Double,
                fanTargetPercent: Double = 100,
                fanTargetRPM: Double? = nil,
                fanID: Int? = nil,
                hysteresisSeconds: Double = 5,
                enabled: Bool = true) {
        self.id = id
        self.name = name
        self.metric = metric
        self.sensorKey = sensorKey
        self.tempThreshold = tempThreshold
        self.fanTargetPercent = fanTargetPercent
        self.fanTargetRPM = fanTargetRPM
        self.fanID = fanID
        self.hysteresisSeconds = hysteresisSeconds
        self.enabled = enabled
    }
}

public extension CoolingRule {
    /// The default cooling rules seeded on first run (a sane, conservative curve).
    /// They are inert while control is unavailable — the engine still evaluates
    /// them and computes desired targets, but the `DisabledFanBackend` no-ops the
    /// writes, so seeding them is safe and lets the UI render a realistic curve.
    static func defaults() -> [CoolingRule] {
        [
            CoolingRule(name: "Warm — ramp up",
                        metric: .sensorTemperature, tempThreshold: 75,
                        fanTargetPercent: 60, hysteresisSeconds: 10, enabled: true),
            CoolingRule(name: "Hot — full cooling",
                        metric: .sensorTemperature, tempThreshold: 90,
                        fanTargetPercent: 100, hysteresisSeconds: 5, enabled: true),
        ]
    }
}
