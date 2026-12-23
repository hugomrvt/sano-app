import Foundation

/// Persists fired `Incident`s to a single JSON file under Application Support and
/// serves recent-first queries. Incidents are low-volume (one per rule fire,
/// gated by hysteresis + cooldown), so a compact JSON document — loaded once,
/// appended atomically — is robust, fully offline, and avoids a second SQLite
/// schema alongside `HistoryStore`.
///
/// An `actor`: the in-memory list and the file handle are confined here, so
/// concurrent `record` / `recent` calls from the engine and the app layer are
/// serialized without locks.
public actor IncidentStore {
    /// Hard cap on retained incidents. Oldest are dropped on overflow so the file
    /// stays small and the journal stays responsive.
    public static let maxRetained = 500

    private let url: URL
    private var incidents: [Incident]
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    /// Open (or create) the store at `url`. Decode failures and a missing file
    /// both degrade to an empty store rather than throwing — a corrupt journal
    /// must never block monitoring.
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
            if let loaded = try? decoder.decode([Incident].self, from: data) {
                // Keep newest-first on disk order regardless of how it was written.
                self.incidents = loaded.sorted { $0.firedAt > $1.firedAt }
            } else {
                Diagnostics.shared.report(.incidents, "journal decode failed — starting empty (\(data.count) bytes)")
                self.incidents = []
            }
        } else {
            // Missing file is the normal first-run state, not a failure.
            self.incidents = []
        }
    }

    /// Persist a freshly-fired incident (newest-first), enforcing the retention
    /// cap, and flush to disk. Best-effort write — a failed flush leaves the
    /// in-memory list intact so the live journal is still correct this session.
    public func record(_ incident: Incident) {
        incidents.insert(incident, at: 0)
        if incidents.count > Self.maxRetained {
            incidents.removeLast(incidents.count - Self.maxRetained)
        }
        flush()
    }

    /// The most recent incidents, newest-first, capped at `limit`.
    public func recent(limit: Int = 100) -> [Incident] {
        Array(incidents.prefix(max(0, limit)))
    }

    /// All retained incidents, newest-first.
    public func all() -> [Incident] { incidents }

    /// Fetch a single incident by id (e.g. when a journal row is tapped for replay).
    public func incident(id: UUID) -> Incident? {
        incidents.first { $0.id == id }
    }

    /// Delete one incident by id and flush.
    public func delete(id: UUID) {
        incidents.removeAll { $0.id == id }
        flush()
    }

    /// Clear the journal only after the empty document has been durably written.
    /// On failure the in-memory journal remains intact, matching what will load
    /// again at the next launch.
    @discardableResult
    public func clear() -> Bool {
        guard persist([]) else { return false }
        incidents.removeAll()
        return true
    }

    // MARK: Private

    private func flush() {
        _ = persist(incidents)
    }

    private func persist(_ incidents: [Incident]) -> Bool {
        guard let data = try? encoder.encode(incidents) else {
            Diagnostics.shared.report(.incidents, "journal encode failed — incidents not flushed")
            return false
        }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            Diagnostics.shared.report(.incidents, "journal write failed", error: error)
            return false
        }
    }
}
