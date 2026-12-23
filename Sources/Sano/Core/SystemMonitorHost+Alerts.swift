import Foundation

/// Alerts wiring for `SystemMonitorHost`: the incident-store factory, the
/// snapshot-capture closure handed to the `AlertEngine`, and the public app-facing
/// surface (rules CRUD + incident listing / replay + the fired-incident stream)
/// that `DashboardModel` / the Alerts pane reach across the module boundary.
extension SystemMonitorHost {

    /// JSON incident journal under Application Support, beside `metrics.sqlite`.
    /// Falls back to the temporary directory if Application Support is unavailable,
    /// so the journal is always writable rather than silently dropped.
    static func makeIncidentStore() -> IncidentStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appending(path: "Sano/incidents.json")
        return IncidentStore(url: url)
    }

    /// Network-event audit journal (C1), beside the incident journal.
    static func networkEventJournalURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: "Sano/network-events.json")
    }

    /// Build the snapshot-capture closure the engine calls when a rule fires. It
    /// forces an on-demand `.process` sample (top processes) and reads the freshest
    /// sensor / CPU / temperature snapshots from the monitor, projecting both into
    /// the `Codable` `CapturedSnapshot`. `@Sendable` and capturing only the
    /// `Sendable` `SystemMonitor` actor, so it is safe to hand to the engine actor.
    static func makeCapture(monitor: SystemMonitor) -> AlertEngine.SnapshotCapture {
        { firedAt in
            // Top processes: force the on-demand sample even though the periodic
            // loop skips the expensive ProcessProvider.
            let processSamples = await monitor.sampleOnDemand(.process)
            let processes = Array(Self.captureProcesses(from: processSamples).prefix(12))

            // Key readings: freshest CPU + sensors + GPU/battery temps.
            let all = await monitor.latestAll()
            let readings = Self.captureReadings(from: all)

            return CapturedSnapshot(timestamp: firedAt, processes: processes, readings: readings)
        }
    }

    /// Project the on-demand process samples (one `procCPU` + `procResidentBytes`
    /// pair per PID, labelled `pid`/`name`) into ranked `CapturedProcess` rows.
    nonisolated static func captureProcesses(from samples: [MetricSample]) -> [CapturedProcess] {
        // Group by pid label, pulling cpu% and resident bytes for each.
        var byPID: [Int32: (name: String, cpu: Double, mem: Double)] = [:]
        for sample in samples {
            guard let pidStr = sample.labels["pid"], let pid = Int32(pidStr) else { continue }
            let name = sample.labels["name"] ?? "pid \(pid)"
            var row = byPID[pid] ?? (name: name, cpu: 0, mem: 0)
            row.name = name
            switch sample.metric {
            case .procCPU:           row.cpu = sample.value
            case .procResidentBytes: row.mem = sample.value
            default: break
            }
            byPID[pid] = row
        }
        return byPID
            .map { CapturedProcess(pid: $0.key, name: $0.value.name,
                                   cpuPercent: $0.value.cpu, residentBytes: $0.value.mem) }
            .sorted { $0.cpuPercent > $1.cpuPercent }
    }

    /// Project the freshest per-module snapshots into the key `CapturedReading`s:
    /// CPU total load, every SMC temperature sensor + fan, GPU/battery temps, and
    /// memory pressure. Multi-series metrics carry their disambiguating label.
    nonisolated static func captureReadings(from all: [ModuleID: ModuleSnapshot]) -> [CapturedReading] {
        var out: [CapturedReading] = []

        if let cpu = all[.cpu]?.value(.cpuTotalLoad) {
            out.append(CapturedReading(metric: .cpuTotalLoad, value: cpu))
        }
        if let mem = all[.memory]?.value(.memPressure) {
            out.append(CapturedReading(metric: .memPressure, value: mem))
        }
        if let sensors = all[.sensors] {
            for s in sensors.values(.sensorTemperature) {
                out.append(CapturedReading(metric: .sensorTemperature, value: s.value,
                                           label: s.labels["key"] ?? ""))
            }
            for s in sensors.values(.sensorFanRPM) {
                out.append(CapturedReading(metric: .sensorFanRPM, value: s.value,
                                           label: s.labels["key"] ?? ""))
            }
        }
        if let gpuTemp = all[.gpu]?.value(.gpuTemperature) {
            out.append(CapturedReading(metric: .gpuTemperature, value: gpuTemp))
        }
        if let batTemp = all[.battery]?.value(.batTemperature) {
            out.append(CapturedReading(metric: .batTemperature, value: batTemp))
        }
        if let batPct = all[.battery]?.value(.batPercent) {
            out.append(CapturedReading(metric: .batPercent, value: batPct))
        }
        return out
    }

    // MARK: - App-facing rules CRUD (forwards to the engine actor)

    /// The current rule set, or `[]` before bootstrap.
    public func alertRules() async -> [AlertRule] {
        guard let alertEngine else { return [] }
        return await alertEngine.allRules()
    }

    public func addAlertRule(_ rule: AlertRule) async {
        await alertEngine?.add(rule)
    }

    public func updateAlertRule(_ rule: AlertRule) async {
        await alertEngine?.update(rule)
    }

    public func deleteAlertRule(id: UUID) async {
        await alertEngine?.delete(id: id)
    }

    public func setAlertRuleEnabled(_ enabled: Bool, id: UUID) async {
        await alertEngine?.setEnabled(enabled, id: id)
    }

    /// Restore the seeded default rules (replacing the current set).
    public func restoreDefaultAlertRules() async {
        await alertEngine?.replaceAll(AlertRule.defaults())
    }

    // MARK: - App-facing incident access

    /// The most recent incidents, newest-first. Empty before bootstrap.
    public func recentIncidents(limit: Int = 100) async -> [Incident] {
        guard let incidentStore else { return [] }
        return await incidentStore.recent(limit: limit)
    }

    /// Fetch one incident by id (for replay).
    public func incident(id: UUID) async -> Incident? {
        guard let incidentStore else { return nil }
        return await incidentStore.incident(id: id)
    }

    public func deleteIncident(id: UUID) async {
        await incidentStore?.delete(id: id)
    }

    public func clearIncidents() async -> Bool {
        guard let incidentStore else { return false }
        return await incidentStore.clear()
    }

    /// Subscribe to fired incidents so the app can post a notification + append to
    /// the journal. Returns an empty, immediately-finished stream before bootstrap.
    public func incidentStream() async -> AsyncStream<Incident> {
        if let launchIncidentStream {
            // Only the first subscriber owns the launch buffer. Later subscribers get independent live streams.
            assert(!didClaimLaunchIncidentStream, "The launch incident stream has a single consumer")
            didClaimLaunchIncidentStream = true
            self.launchIncidentStream = nil
            return launchIncidentStream
        }
        guard let alertEngine else {
            return AsyncStream { $0.finish() }
        }
        return await alertEngine.incidentStream()
    }
}
