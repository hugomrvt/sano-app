import Foundation

/// Pure Pearson product-moment correlation over two timestamp-aligned series.
///
/// This is the canonical extraction of the correlation math the
/// `CorrelationHeatmapView` runs off the frame loop. The view keeps a `private`
/// copy bound to its SwiftUI scope (and lives in the app target, out of reach of
/// the engine test suite); this `enum` reproduces the **exact same algorithm** —
/// pair on shared timestamps, require ≥ 2 overlapping points, reject a
/// zero-variance (flat) series as undefined, and clamp the result to `[-1, 1]` —
/// so the coefficient computation is unit-testable from `SanoCore`.
enum PearsonCorrelation {

    /// Correlate two `timestamp → value` maps over the timestamps they share.
    ///
    /// - Returns: `r ∈ [-1, 1]`, or `nil` when there are fewer than two shared
    ///   timestamps or either paired series has (near-)zero variance — an
    ///   undefined correlation the UI renders as "—" rather than a fake number.
    static func correlate(_ a: [Date: Double], _ b: [Date: Double]) -> Double? {
        // Iterate the smaller map; pair only on shared timestamps.
        let (small, large) = a.count <= b.count ? (a, b) : (b, a)
        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(small.count)
        ys.reserveCapacity(small.count)
        for (ts, xv) in small {
            if let yv = large[ts] {
                xs.append(xv)
                ys.append(yv)
            }
        }
        let n = xs.count
        guard n >= 2 else { return nil }

        let dn = Double(n)
        let meanX = xs.reduce(0, +) / dn
        let meanY = ys.reduce(0, +) / dn

        var sxy = 0.0, sxx = 0.0, syy = 0.0
        for i in 0..<n {
            let dx = xs[i] - meanX
            let dy = ys[i] - meanY
            sxy += dx * dy
            sxx += dx * dx
            syy += dy * dy
        }
        let denom = (sxx * syy).squareRoot()
        guard denom > 1e-12 else { return nil }   // zero-variance → undefined

        return min(max(sxy / denom, -1), 1)
    }
}
