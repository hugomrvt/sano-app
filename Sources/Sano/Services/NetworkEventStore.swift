import Foundation

/// Persistent journal of EVERY `NetworkEvent` the background watcher emits —
/// including ones no alert rule matched (C1). The alert path only records
/// incidents for enabled rules; this store is the complete audit trail the
/// Connections pane exposes, so "what changed on this machine last week?" has
/// an answer even when alerting was off.
///
/// Same shape as `IncidentStore`: a single JSON document under Application
/// Support, newest-first, hard-capped. Events are tiny and low-volume (bursts
/// are already rare; scans are 45 s apart), so a compact file beats a second
/// SQLite schema.
public actor NetworkEventStore {
    /// Hard cap on retained events; oldest dropped on overflow.
    public static let maxRetained = 1000

    private let url: URL
    private var events: [NetworkEvent]
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(url: URL) {
        self.url = url
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        if let data = try? Data(contentsOf: url) {
            if let loaded = try? decoder.decode([NetworkEvent].self, from: data) {
                self.events = loaded.sorted { $0.firstSeen > $1.firstSeen }
            } else {
                Diagnostics.shared.report(.incidents, "network journal decode failed — starting empty (\(data.count) bytes)")
                self.events = []
            }
        } else {
            // Missing file is the normal first-run state.
            self.events = []
        }
    }

    /// Append a batch (newest-first insert order preserved within the batch),
    /// enforce the cap, flush once.
    public func record(_ batch: [NetworkEvent]) {
        guard !batch.isEmpty else { return }
        events.insert(contentsOf: batch.sorted { $0.firstSeen > $1.firstSeen }, at: 0)
        if events.count > Self.maxRetained {
            events.removeLast(events.count - Self.maxRetained)
        }
        flush()
    }

    /// Most recent events, newest-first.
    public func recent(limit: Int = 200) -> [NetworkEvent] {
        Array(events.prefix(max(0, limit)))
    }

    public func all() -> [NetworkEvent] { events }

    /// Clear the journal only after the empty document has been durably written.
    /// Returning `false` lets the UI keep the existing rows visible and explain
    /// the failure instead of pretending a deletion succeeded.
    @discardableResult
    public func clear() -> Bool {
        guard persist([]) else { return false }
        events.removeAll()
        return true
    }

    private func flush() {
        _ = persist(events)
    }

    private func persist(_ events: [NetworkEvent]) -> Bool {
        guard let data = try? encoder.encode(events) else {
            Diagnostics.shared.report(.incidents, "network journal encode failed — events not flushed")
            return false
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            Diagnostics.shared.report(.incidents, "network journal write failed", error: error)
            return false
        }
    }
}
