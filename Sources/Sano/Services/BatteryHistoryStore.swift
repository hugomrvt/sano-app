import Foundation

/// Persists battery snapshots to disk so history survives relaunches.
///
/// Stored as JSON Lines under Application Support. We keep a rolling window
/// (default 30 days) and append in memory, flushing periodically.
actor BatteryHistoryStore {
    private let fileURL: URL
    private let maxAge: TimeInterval
    private var buffer: [BatterySnapshot] = []

    init(maxAgeDays: Int = 30) {
        self.maxAge = TimeInterval(maxAgeDays) * 86_400
        let base = URL.applicationSupportDirectory.appending(path: "Sano", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        self.fileURL = base.appending(path: "history.json")
    }

    var storageURL: URL { fileURL }

    /// Load persisted history into memory. Call once at startup.
    func load() -> [BatterySnapshot] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode([BatterySnapshot].self, from: data) else { return [] }
        buffer = prune(decoded)
        return buffer
    }

    /// Append a snapshot and flush to disk.
    func append(_ snapshot: BatterySnapshot) -> [BatterySnapshot] {
        buffer.append(snapshot)
        buffer = prune(buffer)
        flush()
        return buffer
    }

    func all() -> [BatterySnapshot] { buffer }

    /// Delete persisted history before mutating the live buffer so a failed disk
    /// operation cannot make the UI claim data is gone only for it to reappear.
    @discardableResult
    func clear() -> Bool {
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
            buffer.removeAll()
            return true
        } catch {
            Diagnostics.shared.report(.history, "battery history clear failed", error: error)
            return false
        }
    }

    private func prune(_ snapshots: [BatterySnapshot]) -> [BatterySnapshot] {
        let cutoff = Date.now.addingTimeInterval(-maxAge)
        return snapshots.filter { $0.timestamp >= cutoff }
    }

    private func flush() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(buffer) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
