import XCTest
@testable import SanoCore

final class FanCurveTests: XCTestCase {
    func testStepBoundariesAndEdits() throws {
        let curve = FanCurve.defaultRamp()
        XCTAssertNil(curve.stepDuty(at: 35))
        XCTAssertEqual(curve.stepDuty(at: 59.9), 25)
        XCTAssertEqual(curve.stepDuty(at: 60), 45)
        XCTAssertEqual(curve.stepDuty(at: 120), 100)

        let point = curve.points[1].id
        let raised = curve.moving(point, tempC: nil, dutyPercent: 100, in: 30...100)
        XCTAssertEqual(raised.points[2].dutyPercent, 100)
        XCTAssertEqual(raised.points[0].dutyPercent, 25)
        let fenced = curve.moving(point, tempC: 10, dutyPercent: nil, in: 30...100)
        XCTAssertEqual(fenced.points[1].tempC, 41)
        XCTAssertTrue(curve.moving(point, tempC: 59.6, dutyPercent: 44.5, in: 30...100).rounded().sameShape(as: curve))

        XCTAssertEqual(curve.removing(curve.points[0].id)?.points.count, 3)
        XCTAssertNil(FanCurve(points: Array(curve.points.prefix(2))).removing(curve.points[0].id))
        let added = try XCTUnwrap(curve.inserting(tempC: 50.4, dutyPercent: 90, in: 30...100))
        XCTAssertEqual(added.curve.points[1].tempC, 50)
        XCTAssertEqual(added.curve.points[1].dutyPercent, 45)
        let adjacent = FanCurve(points: [FanCurvePoint(tempC: 40, dutyPercent: 10), FanCurvePoint(tempC: 41, dutyPercent: 20)])
        XCTAssertNil(adjacent.inserting(tempC: 40.5, dutyPercent: 15, in: 30...100))
    }

    func testCoolingRulesRoundTripAndInvalidSteps() throws {
        let curve = FanCurve.defaultRamp()
        let rules = curve.asCoolingRules()
        XCTAssertTrue(try XCTUnwrap(FanCurve(rules: rules)).sameShape(as: curve))
        XCTAssertNil(FanCurve(rules: [rules[0]]))
        XCTAssertNil(FanCurve(rules: [rules[0], rules[0]]))
        var falling = rules[3]
        falling.fanTargetPercent = 10
        XCTAssertNil(FanCurve(rules: [rules[0], falling]))
    }
}
