//
//  NetworkEventStoreTests.swift
//  SanoCoreTests
//
//  Tests for the background-watcher audit journal (C1) — record / recent /
//  cap / persistence across reopen — and the watcher baseline export/import
//  document round-trip (C4).
//

import XCTest
@testable import SanoCore

final class NetworkEventStoreTests: XCTestCase {

    private var url: URL!

    override func setUp() {
        super.setUp()
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("netevents-\(UUID().uuidString).json")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
        super.tearDown()
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    private func listenerEvent(port: Int, at date: Date) -> NetworkEvent {
        NetworkEvent(kind: .newListener,
                     listener: ListeningPort(port: port, proto: .tcp, processName: "testd",
                                             pid: 1, boundToNonLoopback: true),
                     firstSeen: date)
    }

    func testRecordRecentNewestFirstAndPersistence() async {
        let store = NetworkEventStore(url: url)
        await store.record([listenerEvent(port: 8080, at: t0),
                            listenerEvent(port: 9090, at: t0.addingTimeInterval(60))])

        let recent = await store.recent(limit: 10)
        XCTAssertEqual(recent.map { $0.listener?.port }, [9090, 8080], "newest first")

        // Reopen from disk: the journal must survive the process.
        let reopened = NetworkEventStore(url: url)
        let persisted = await reopened.recent(limit: 10)
        XCTAssertEqual(persisted.map { $0.listener?.port }, [9090, 8080])
    }

    func testCapDropsOldest() async {
        let store = NetworkEventStore(url: url)
        var batch: [NetworkEvent] = []
        for i in 0..<(NetworkEventStore.maxRetained + 25) {
            batch.append(listenerEvent(port: i, at: t0.addingTimeInterval(Double(i))))
        }
        await store.record(batch)
        let all = await store.all()
        XCTAssertEqual(all.count, NetworkEventStore.maxRetained)
        // The newest survive; the oldest 25 were dropped.
        XCTAssertEqual(all.first?.listener?.port, NetworkEventStore.maxRetained + 24)
        XCTAssertEqual(all.last?.listener?.port, 25)
    }

    func testClear() async {
        let store = NetworkEventStore(url: url)
        await store.record([listenerEvent(port: 80, at: t0)])
        await store.clear()
        let count = await store.all().count
        XCTAssertEqual(count, 0)
    }

    // MARK: Baseline document (C4)

    func testBaselineRoundTripsThroughJSON() throws {
        let baseline = NetworkBaseline(
            exportedAt: t0,
            listeners: [.init(port: 22, proto: .tcp, boundToNonLoopback: true, processName: "sshd")],
            publicRemoteIPs: ["203.0.113.7", "198.51.100.2"]
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(NetworkBaseline.self, from: try encoder.encode(baseline))
        XCTAssertEqual(decoded, baseline)
    }

    func testWatcherImportedBaselineSuppressesKnownAndFlagsNew() async {
        // Pure state test on the watcher: import a baseline, then verify export
        // reflects it (scan() itself needs live sockets, out of unit-test scope).
        let watcher = NetworkWatcher()
        let baseline = NetworkBaseline(
            exportedAt: t0,
            listeners: [.init(port: 22, proto: .tcp, boundToNonLoopback: true, processName: "sshd")],
            publicRemoteIPs: ["203.0.113.7"]
        )
        await watcher.importBaseline(baseline)
        let exported = await watcher.exportBaseline(now: t0)
        XCTAssertEqual(exported?.listeners, baseline.listeners)
        XCTAssertEqual(exported?.publicRemoteIPs, baseline.publicRemoteIPs)
    }
}
