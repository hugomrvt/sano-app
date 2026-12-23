import Foundation
import SanoCore

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.nonConformingFloatEncodingStrategy = .convertToString(
        positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
    encoder.outputFormatting = [.sortedKeys]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

guard let command = AutomationCommand(Array(CommandLine.arguments.dropFirst())) else {
    fail(AutomationCommand.usage, code: 1)
}
do {
    switch command {
    case .help:
        print(AutomationCommand.usage)
    case .now(let json):
        guard let snapshot = SnapshotBridge.readLive() else {
            fail("No data. Sano has no recent snapshot.", code: 2)
        }
        if json { try printJSON(NowOutput(snapshot: snapshot)) } else { print(snapshot.commandLineText) }
    case .history(let metric, let period, let json):
        let url = URL.applicationSupportDirectory.appending(path: "Sano/metrics.sqlite")
        let now = Date.now
        let range = now.addingTimeInterval(-period.seconds)...now
        let points: [AggregatedPoint]
        do {
            let store = try HistoryStore(url: url, readOnly: true)
            points = await store.query(metric: metric, range: range, resolution: .best(for: range), now: now)
        } catch {
            fail("No data. Cannot open \(url.path) for reading.", code: 2)
        }
        guard !points.isEmpty else { fail("No data for \(metric) in the last \(period.rawValue).", code: 2) }
        if json {
            try printJSON(points)
        } else {
            print("\(metric) (\(metric.unit.rawValue))")
            print("timestamp\tavg\tmin\tmax\tlabels")
            for point in points {
                // Stored ids, not translated text: scripts parse this output.
                let labels = point.labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                print("\(point.timestamp.ISO8601Format())\t\(point.avg)\t\(point.min)\t\(point.max)\t\(labels.joined(separator: ", "))")
            }
        }
    case .open(let url):
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = [url.absoluteString]
        try open.run()
        open.waitUntilExit()
        guard open.terminationStatus == 0 else { fail("Could not open \(url.absoluteString).", code: 2) }
    }
} catch {
    fail(error.localizedDescription, code: 2)
}
