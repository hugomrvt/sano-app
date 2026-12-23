import XCTest
@testable import SanoCore

final class TimelineRunTests: XCTestCase {
    func testGapsStartNewRuns() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let stamps = [0, 60, 120, 400, 460].map { start.addingTimeInterval($0) }
        XCTAssertEqual(powerTimelineRuns(stamps, maxGap: 150), [0, 0, 0, 1, 1])
        XCTAssertEqual(powerTimelineRuns([start], maxGap: 150), [0])
        XCTAssertEqual(powerTimelineRuns([], maxGap: 150), [])
    }

    func testLatestContiguousTail() {
        let t = Date(timeIntervalSinceReferenceDate: 1_000)
        let stamps = [-100.0, -40, -20, -10, 0].map { t.addingTimeInterval($0) }
        XCTAssertEqual(recentTailStart(stamps, within: 120, maxGap: 15), 2)
        XCTAssertEqual(recentTailStart(stamps, within: 15, maxGap: 15), 3)
        XCTAssertEqual(recentTailStart(stamps, within: 120, maxGap: 60), 0)
        XCTAssertEqual(recentTailStart([t], within: 120, maxGap: 15), 0)
        XCTAssertEqual(recentTailStart([], within: 120, maxGap: 15), 0)
    }

    func testRetentionPreservesTheFrozenWindow() {
        let t = Date(timeIntervalSinceReferenceDate: 1_000)
        func expired(_ offset: TimeInterval, shown: TimeInterval = -400) -> Bool {
            recentExpired(t.addingTimeInterval(offset), newest: t, shown: t.addingTimeInterval(shown), retention: 300)
        }
        XCTAssertFalse(expired(-100))
        XCTAssertTrue(expired(-350))
        XCTAssertFalse(expired(-400))
        XCTAssertFalse(expired(-600))
        XCTAssertTrue(expired(-701))
        XCTAssertTrue(expired(-301, shown: 0))
        XCTAssertFalse(expired(-299, shown: 0))
    }
}
