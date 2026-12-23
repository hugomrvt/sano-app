import Foundation

/// One control point: from `tempC` degrees up, ask for `dutyPercent` (0…100).
public struct FanCurvePoint: Identifiable, Hashable, Sendable, Codable {
    public let id: UUID
    public internal(set) var tempC: Double
    /// 0 % is the fan's safe floor, not stopped; 100 % its maximum.
    public internal(set) var dutyPercent: Double

    public init(id: UUID = UUID(), tempC: Double, dutyPercent: Double) {
        self.id = id
        self.tempC = tempC
        self.dutyPercent = dutyPercent
    }
}

/// A temperature → duty staircase. Invariants every mutation keeps:
/// - points stay sorted by `tempC`, at least one degree apart;
/// - duty never decreases with temperature (a hotter point can never ask for less
///   air than a cooler one: a safety affordance, not a cosmetic one).
public struct FanCurve: Hashable, Sendable, Codable {
    public private(set) var points: [FanCurvePoint]

    init(points: [FanCurvePoint]) {
        self.points = points.sorted { $0.tempC < $1.tempC }
    }

    /// Name prefix marking a `CoolingRule` as generated from the curve, so a re-apply
    /// replaces the previous steps without touching hand-written rules.
    public static let ruleNamePrefix = "Curve @ "
    /// Each point becomes one rule.
    public static let maxPoints = 8
    /// How long a step's condition must hold before it engages or lets go.
    public static let holdSeconds: Double = 10

    /// One rule per point. The engine drives the highest duty among engaged rules, so
    /// the active duty steps up as the temperature passes each point.
    public func asCoolingRules(fanID: Int? = nil) -> [CoolingRule] {
        points.map { point in
            CoolingRule(name: Self.ruleNamePrefix + "\(Int(point.tempC.rounded())) °C",
                        metric: .sensorTemperature,
                        tempThreshold: point.tempC,
                        fanTargetPercent: min(max(point.dutyPercent, 0), 100),
                        fanID: fanID,
                        hysteresisSeconds: Self.holdSeconds,
                        enabled: true)
        }
    }

    /// The band Apple-Silicon sensors realistically report: where points may sit.
    public static let temperatureDomain: ClosedRange<Double> = 30...100

    /// The curve a set of rules draws: one point per rule. `nil` when those rules break
    /// an invariant (fewer than two, closer than a degree, duty falling, out of the
    /// domain), as after a step was deleted or edited by hand: the editor never loads
    /// a curve it could not have produced.
    public init?(rules: [CoolingRule]) {
        let points = rules.map { FanCurvePoint(tempC: $0.tempThreshold, dutyPercent: $0.fanTargetPercent) }
            .sorted { $0.tempC < $1.tempC }
        guard points.count >= 2, points.allSatisfy({ Self.temperatureDomain.contains($0.tempC) }),
              zip(points, points.dropFirst()).allSatisfy({ $1.tempC - $0.tempC >= 1 && $1.dutyPercent >= $0.dutyPercent })
        else { return nil }
        self.init(points: points)
    }

    public static func defaultRamp() -> FanCurve {
        FanCurve(points: [
            FanCurvePoint(tempC: 40, dutyPercent: 25),
            FanCurvePoint(tempC: 60, dutyPercent: 45),
            FanCurvePoint(tempC: 75, dutyPercent: 70),
            FanCurvePoint(tempC: 90, dutyPercent: 100),
        ])
    }

    /// Duty of the hottest point at or below `tempC`; `nil` below the first point,
    /// where no step applies and the firmware stays in charge.
    public func stepDuty(at tempC: Double) -> Double? {
        points.last { $0.tempC <= tempC }?.dutyPercent
    }

    /// Same points, whatever their ids.
    public func sameShape(as other: FanCurve?) -> Bool {
        guard let other, other.points.count == points.count else { return false }
        return zip(points, other.points).allSatisfy { $0.tempC == $1.tempC && $0.dutyPercent == $1.dutyPercent }
    }

    /// Where a point may sit: inside `domain`, one degree clear of its neighbours.
    public func temperatureBounds(of id: UUID, in domain: ClosedRange<Double>) -> ClosedRange<Double> {
        guard let index = points.firstIndex(where: { $0.id == id }) else { return domain }
        let lower = index > 0 ? points[index - 1].tempC + 1 : domain.lowerBound
        let upper = index < points.count - 1 ? points[index + 1].tempC - 1 : domain.upperBound
        return lower...max(lower, upper)
    }

    /// `self` with one point moved (`nil` leaves that axis alone): fenced by its
    /// neighbours, clamped to 0…100, and pushing the others so duty stays monotonic.
    public func moving(_ id: UUID, tempC: Double?, dutyPercent: Double?, in domain: ClosedRange<Double>) -> FanCurve {
        guard let index = points.firstIndex(where: { $0.id == id }) else { return self }
        var pts = points
        let bounds = temperatureBounds(of: id, in: domain)
        pts[index].tempC = min(max(tempC ?? pts[index].tempC, bounds.lowerBound), bounds.upperBound)
        let duty = min(max(dutyPercent ?? pts[index].dutyPercent, 0), 100)
        pts[index].dutyPercent = duty
        for i in pts.indices where (i < index && pts[i].dutyPercent > duty) || (i > index && pts[i].dutyPercent < duty) {
            pts[i].dutyPercent = duty
        }
        return FanCurve(points: pts)
    }

    /// Whole degrees and whole percent: what a drag settles on.
    public func rounded() -> FanCurve {
        FanCurve(points: points.map {
            FanCurvePoint(id: $0.id, tempC: $0.tempC.rounded(), dutyPercent: $0.dutyPercent.rounded())
        })
    }

    /// `self` with a new point near `tempC`, its duty held between its neighbours'.
    /// `nil` at `maxPoints`, or when there is no whole degree free on that side.
    public func inserting(tempC: Double, dutyPercent: Double, in domain: ClosedRange<Double>) -> (curve: FanCurve, id: UUID)? {
        guard points.count < Self.maxPoints else { return nil }
        let cooler = points.last { $0.tempC < tempC }
        let hotter = points.first { $0.tempC >= tempC }
        let lower = cooler.map { $0.tempC + 1 } ?? domain.lowerBound
        let upper = hotter.map { $0.tempC - 1 } ?? domain.upperBound
        guard lower <= upper else { return nil }
        let point = FanCurvePoint(
            tempC: min(max(tempC.rounded(), lower), upper),
            dutyPercent: min(max(dutyPercent.rounded(), cooler?.dutyPercent ?? 0), hotter?.dutyPercent ?? 100))
        return (FanCurve(points: points + [point]), point.id)
    }

    /// `self` without that point; `nil` when only two are left.
    public func removing(_ id: UUID) -> FanCurve? {
        guard points.count > 2, points.contains(where: { $0.id == id }) else { return nil }
        return FanCurve(points: points.filter { $0.id != id })
    }
}
