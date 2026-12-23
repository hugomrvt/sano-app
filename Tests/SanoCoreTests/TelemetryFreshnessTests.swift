import XCTest
@testable import SanoCore

final class TelemetryFreshnessTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testMissingTickIsCollecting() {
        XCTAssertEqual(TelemetryFreshness(lastTick: nil, now: now), .collecting)
    }

    func testRecentTickIsLive() {
        XCTAssertEqual(
            TelemetryFreshness(lastTick: now.addingTimeInterval(-9), now: now),
            .live
        )
    }

    func testOldTickIsStale() {
        XCTAssertEqual(
            TelemetryFreshness(lastTick: now.addingTimeInterval(-11), now: now),
            .stale
        )
    }
}
