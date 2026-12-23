//
//  PearsonCorrelationTests.swift
//  SanoCoreTests
//
//  Unit tests for the Pearson correlation used by the correlation heatmap.
//  Known inputs → known r, plus the edge cases the UI relies on to draw an
//  undefined ("—") cell instead of a fabricated coefficient: constant series,
//  insufficient overlap, and the perfect ±1 / 0 extremes.
//

import XCTest
@testable import SanoCore

final class PearsonCorrelationTests: XCTestCase {

    /// Build a `timestamp → value` map from a value array on a fixed 1-minute grid.
    private func series(_ values: [Double], start: Date = Date(timeIntervalSince1970: 1_000_000)) -> [Date: Double] {
        var out: [Date: Double] = [:]
        for (i, v) in values.enumerated() {
            out[start.addingTimeInterval(Double(i) * 60)] = v
        }
        return out
    }

    // MARK: Perfect correlations

    func testPerfectPositiveCorrelation() {
        let a = series([1, 2, 3, 4, 5])
        let b = series([2, 4, 6, 8, 10])   // y = 2x, strictly increasing
        let r = PearsonCorrelation.correlate(a, b)
        XCTAssertEqual(try XCTUnwrap(r), 1.0, accuracy: 1e-9)
    }

    func testPerfectNegativeCorrelation() {
        let a = series([1, 2, 3, 4, 5])
        let b = series([10, 8, 6, 4, 2])   // y = -2x + c
        let r = PearsonCorrelation.correlate(a, b)
        XCTAssertEqual(try XCTUnwrap(r), -1.0, accuracy: 1e-9)
    }

    func testKnownIntermediateCoefficient() {
        // Worked example: for x=[1,2,3,4,5], y=[2,4,5,4,5] the Pearson coefficient is
        // r = 8 / sqrt(10 * sqrt(... )) = 8/(sqrt(10)*sqrt(6.8)) ≈ 0.774597.
        // (sxy=8, sxx=10, syy=6.8 → r = 8/√68.) The earlier 0.9608 expectation in this
        // test was a transcription error — it belongs to a different dataset — so the
        // assertion is corrected to the true coefficient for THESE inputs.
        let a = series([1, 2, 3, 4, 5])
        let b = series([2, 4, 5, 4, 5])
        let r = PearsonCorrelation.correlate(a, b)
        XCTAssertEqual(try XCTUnwrap(r), 0.774597, accuracy: 1e-3)
    }

    func testUncorrelatedSymmetricDataIsNearZero() {
        // Symmetric V-shape against a linear ramp → covariance cancels to 0.
        let a = series([1, 2, 3, 4, 5])
        let b = series([2, 1, 0, 1, 2])
        let r = PearsonCorrelation.correlate(a, b)
        XCTAssertEqual(try XCTUnwrap(r), 0.0, accuracy: 1e-9)
    }

    // MARK: Symmetry & self-correlation

    func testCorrelationIsSymmetric() {
        let a = series([3, 1, 4, 1, 5, 9, 2, 6])
        let b = series([2, 7, 1, 8, 2, 8, 1, 8])
        let rab = PearsonCorrelation.correlate(a, b)
        let rba = PearsonCorrelation.correlate(b, a)
        XCTAssertEqual(try XCTUnwrap(rab), try XCTUnwrap(rba), accuracy: 1e-12)
    }

    func testSelfCorrelationIsOne() {
        let a = series([5, 3, 9, 1, 7])
        let r = PearsonCorrelation.correlate(a, a)
        XCTAssertEqual(try XCTUnwrap(r), 1.0, accuracy: 1e-9)
    }

    // MARK: Undefined cases → nil

    func testConstantSeriesIsUndefined() {
        // Zero variance on one side → correlation undefined (nil), not 0 or NaN.
        let constant = series([7, 7, 7, 7, 7])
        let varying = series([1, 2, 3, 4, 5])
        XCTAssertNil(PearsonCorrelation.correlate(constant, varying))
        XCTAssertNil(PearsonCorrelation.correlate(varying, constant))
    }

    func testBothConstantIsUndefined() {
        XCTAssertNil(PearsonCorrelation.correlate(series([3, 3, 3]), series([9, 9, 9])))
    }

    func testSingleOverlapIsUndefined() {
        // Only one shared timestamp → fewer than two paired points.
        let base = Date(timeIntervalSince1970: 2_000_000)
        let a: [Date: Double] = [base: 1, base.addingTimeInterval(60): 2]
        let b: [Date: Double] = [base: 5]   // shares only `base`
        XCTAssertNil(PearsonCorrelation.correlate(a, b))
    }

    func testNoOverlapIsUndefined() {
        let a = series([1, 2, 3], start: Date(timeIntervalSince1970: 1000))
        let b = series([4, 5, 6], start: Date(timeIntervalSince1970: 9999))  // disjoint grid
        XCTAssertNil(PearsonCorrelation.correlate(a, b))
    }

    func testEmptyInputsAreUndefined() {
        XCTAssertNil(PearsonCorrelation.correlate([:], [:]))
        XCTAssertNil(PearsonCorrelation.correlate(series([1, 2, 3]), [:]))
    }

    // MARK: Alignment — only shared timestamps are paired

    func testOnlySharedTimestampsAreCorrelated() {
        // `a` carries an extra trailing sample with no partner in `b`; it must be
        // dropped, leaving a clean y=2x relationship over the shared grid (r = 1).
        let start = Date(timeIntervalSince1970: 500_000)
        let a = series([1, 2, 3, 99], start: start)         // 4 points
        let b = series([2, 4, 6], start: start)             // 3 points, shares first 3
        let r = PearsonCorrelation.correlate(a, b)
        XCTAssertEqual(try XCTUnwrap(r), 1.0, accuracy: 1e-9)
    }

    // MARK: Output is always clamped to [-1, 1]

    func testResultStaysWithinUnitRange() throws {
        let a = series([0.1, 0.2, 0.30000001, 0.4, 0.5])
        let b = series([1e9, 2e9, 3e9, 4e9, 5e9])
        let r = try XCTUnwrap(PearsonCorrelation.correlate(a, b))
        XCTAssertLessThanOrEqual(r, 1.0)
        XCTAssertGreaterThanOrEqual(r, -1.0)
    }
}
