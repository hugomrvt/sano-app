//
//  TimelineAnnotationTests.swift
//  SanoCoreTests
//
//  Round-trip tests for the manual timeline notes (R-ANNOT) persisted in the
//  HistoryStore SQLite database: add, range query, replace-by-id, delete.
//

import XCTest
@testable import SanoCore

final class TimelineAnnotationTests: XCTestCase {

    private var url: URL!

    override func setUp() {
        super.setUp()
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("annot-\(UUID().uuidString).sqlite")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func testAddQueryDeleteRoundTrip() async throws {
        let store = try HistoryStore(url: url)
        let note = TimelineAnnotation(date: t0, text: "macOS upgrade")
        await store.addAnnotation(note)
        await store.addAnnotation(TimelineAnnotation(date: t0.addingTimeInterval(7200), text: "big render"))

        // Range covering only the first note.
        let firstOnly = await store.annotations(in: t0.addingTimeInterval(-60)...t0.addingTimeInterval(60))
        XCTAssertEqual(firstOnly, [note])

        // Range covering both, oldest first.
        let both = await store.annotations(in: t0...t0.addingTimeInterval(7200))
        XCTAssertEqual(both.map(\.text), ["macOS upgrade", "big render"])

        await store.deleteAnnotation(id: note.id)
        let afterDelete = await store.annotations(in: t0...t0.addingTimeInterval(7200))
        XCTAssertEqual(afterDelete.map(\.text), ["big render"])
    }

    func testAddWithSameIdReplaces() async throws {
        let store = try HistoryStore(url: url)
        let id = UUID()
        await store.addAnnotation(TimelineAnnotation(id: id, date: t0, text: "draft"))
        await store.addAnnotation(TimelineAnnotation(id: id, date: t0, text: "final"))

        let notes = await store.annotations(in: t0...t0)
        XCTAssertEqual(notes.count, 1)
        XCTAssertEqual(notes.first?.text, "final")
    }

    func testEmptyRangeReturnsNothing() async throws {
        let store = try HistoryStore(url: url)
        await store.addAnnotation(TimelineAnnotation(date: t0, text: "note"))
        let none = await store.annotations(in: t0.addingTimeInterval(60)...t0.addingTimeInterval(120))
        XCTAssertTrue(none.isEmpty)
    }
}
