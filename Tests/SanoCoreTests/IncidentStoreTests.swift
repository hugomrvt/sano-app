//
//  IncidentStoreTests.swift
//  SanoCoreTests
//
//  Tests for the incident journal actor: record / recent / all / lookup /
//  delete / clear, the 500-entry retention cap, newest-first ordering (both
//  by insertion and re-sorted on reopen), persistence across reopen, and the
//  corrupt-journal degradation to an empty store.
//

import XCTest
@testable import SanoCore

final class IncidentStoreTests: XCTestCase {

    private var url: URL!

    override func setUp() {
        super.setUp()
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("incidents-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func makeIncident(name: String, offset: TimeInterval) -> Incident {
        let firedAt = t0.addingTimeInterval(offset)
        return Incident(ruleId: UUID(),
                        ruleName: name,
                        metric: .cpuTotalLoad,
                        op: .greaterThan,
                        threshold: 90,
                        firedAt: firedAt,
                        triggeringValue: 97.5,
                        capturedSnapshot: CapturedSnapshot(timestamp: firedAt,
                                                           processes: [],
                                                           readings: []))
    }

    func testRecordRecentNewestFirstAndPersistence() async {
        let store = IncidentStore(url: url)
        await store.record(makeIncident(name: "first", offset: 0))
        await store.record(makeIncident(name: "second", offset: 60))

        let recent = await store.recent(limit: 10)
        XCTAssertEqual(recent.map(\.ruleName), ["second", "first"], "newest first")

        // Reopen from disk: the journal must survive the process.
        let reopened = IncidentStore(url: url)
        let persisted = await reopened.all()
        XCTAssertEqual(persisted.map(\.ruleName), ["second", "first"])
        XCTAssertEqual(persisted.first?.firedAt, t0.addingTimeInterval(60))
    }

    func testRecentHonorsLimitAndClampsNegative() async {
        let store = IncidentStore(url: url)
        for i in 0..<5 {
            await store.record(makeIncident(name: "r\(i)", offset: Double(i)))
        }
        let two = await store.recent(limit: 2)
        XCTAssertEqual(two.map(\.ruleName), ["r4", "r3"])
        let none = await store.recent(limit: -1)
        XCTAssertTrue(none.isEmpty)
    }

    func testIncidentLookupAndDeleteById() async {
        let store = IncidentStore(url: url)
        let keep = makeIncident(name: "keep", offset: 0)
        let drop = makeIncident(name: "drop", offset: 60)
        await store.record(keep)
        await store.record(drop)

        let found = await store.incident(id: drop.id)
        XCTAssertEqual(found?.ruleName, "drop")

        await store.delete(id: drop.id)
        let missing = await store.incident(id: drop.id)
        XCTAssertNil(missing)
        let remaining = await store.all()
        XCTAssertEqual(remaining.map(\.id), [keep.id])

        // The delete must be flushed, not just in-memory.
        let reopened = IncidentStore(url: url)
        let persisted = await reopened.all()
        XCTAssertEqual(persisted.map(\.id), [keep.id])
    }

    func testClearEmptiesJournalAndDisk() async {
        let store = IncidentStore(url: url)
        await store.record(makeIncident(name: "gone", offset: 0))
        await store.clear()
        let live = await store.all()
        XCTAssertTrue(live.isEmpty)

        let reopened = IncidentStore(url: url)
        let persisted = await reopened.all()
        XCTAssertTrue(persisted.isEmpty)
    }

    func testCapDropsOldest() async {
        let store = IncidentStore(url: url)
        let overflow = 10
        for i in 0..<(IncidentStore.maxRetained + overflow) {
            await store.record(makeIncident(name: "i\(i)", offset: Double(i)))
        }
        let all = await store.all()
        XCTAssertEqual(all.count, IncidentStore.maxRetained)
        // The newest survive; the oldest `overflow` were dropped.
        XCTAssertEqual(all.first?.ruleName, "i\(IncidentStore.maxRetained + overflow - 1)")
        XCTAssertEqual(all.last?.ruleName, "i\(overflow)")
    }

    func testReopenSortsByFiredAtDescending() async {
        // Record out of chronological order: on-disk order is insertion order,
        // but a reopen must re-sort newest-first by firedAt.
        let store = IncidentStore(url: url)
        await store.record(makeIncident(name: "newest", offset: 120))
        await store.record(makeIncident(name: "oldest", offset: 0))
        await store.record(makeIncident(name: "middle", offset: 60))

        let reopened = IncidentStore(url: url)
        let persisted = await reopened.all()
        XCTAssertEqual(persisted.map(\.ruleName), ["newest", "middle", "oldest"])
    }

    func testCorruptJournalDegradesToEmptyStore() async {
        try? Data("this is not incident JSON".utf8).write(to: url)
        let store = IncidentStore(url: url)
        let all = await store.all()
        XCTAssertTrue(all.isEmpty, "a corrupt journal must never block monitoring")

        // And the store must still be usable afterwards.
        await store.record(makeIncident(name: "fresh", offset: 0))
        let recent = await store.recent(limit: 1)
        XCTAssertEqual(recent.map(\.ruleName), ["fresh"])
    }
}
