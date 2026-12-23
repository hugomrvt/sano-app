import XCTest
@testable import SanoCore

final class ProcessListTests: XCTestCase {
    func testProcessFilterAndRollingCPUHistory() {
        for query in ["", "AFÉ", "23", "EXAMPLE.app"] {
            XCTAssertTrue(processMatches(query, name: "Café", pid: 1234, bundleID: "com.example.App"))
        }
        XCTAssertFalse(processMatches("example", name: "Café", pid: 1234, bundleID: nil))

        var history = ProcessCPUHistory()
        for sample in 0..<62 {
            history.record([12: ("First", Double(sample)), 23: ("Other", 0)])
        }
        XCTAssertEqual(history[12], (32..<62).map(Double.init))
        XCTAssertEqual(history[23], Array(repeating: 0, count: 30))
        history.record([12: ("First", 102)])
        XCTAssertEqual(history[12].last, 102)
        XCTAssertTrue(history[23].isEmpty)
        history.record([12: ("Replacement", 2)])
        XCTAssertEqual(history[12], [2])
        history.record([23: ("Other", 5)])
        XCTAssertEqual(history[23], [5])
        XCTAssertTrue(history[12].isEmpty)
    }

    func testReusedPIDStartsWithANewCPUBaseline() {
        func snapshot(_ executable: String, _ cpuNanos: UInt64) -> ProcessSnapshot {
            ProcessSnapshot(pid: 12, executable: executable, cpuNanos: cpuNanos,
                            residentBytes: 0, diskReadBytes: 0, diskWriteBytes: 0)
        }
        let first = snapshot("First", 0)
        let replacement = snapshot("Replacement", 1_000_000_000)
        XCTAssertEqual(replacement.cpuPercent(since: first, elapsed: 1), 0)
        XCTAssertEqual(snapshot("Replacement", 1_500_000_000).cpuPercent(since: replacement, elapsed: 1), 50)
    }

    func testProcessCaptureReturnsFullListAndKeepsLastPublishedTopTwelveOnCancellation() async {
        struct Stub: MetricProvider {
            let moduleID: ModuleID = .process
            let preferredInterval: Duration = .seconds(2)
            let samples: [MetricSample]
            func sample() async -> [MetricSample] { Task.isCancelled ? [] : samples }
        }
        let metrics: [MetricKey] = [.procCPU, .procResidentBytes, .procDiskReadBytes, .procDiskWriteBytes]
        let ranked = (1...15).reversed().flatMap { pid in
            metrics.map { MetricSample(metric: $0, value: Double(pid), labels: ["pid": String(pid)]) }
        }
        let monitor = SystemMonitor()
        await monitor.register(Stub(samples: ranked))
        let full = await monitor.sampleOnDemand(.process)
        XCTAssertEqual(full, ranked)
        let published = await monitor.latest(.process)
        XCTAssertEqual(published?.samples, ranked.filter { $0.value >= 4 })

        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = await monitor.sampleOnDemand(.process)
        }.value
        let latest = await monitor.latest(.process)
        XCTAssertEqual(latest?.samples, published?.samples)
        XCTAssertEqual(latest?.timestamp, published?.timestamp)
    }
}
