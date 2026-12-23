import Foundation
import Observation
import SanoCore

/// Availability of a module's data source. `.live` modules have a real provider
/// feeding the pipeline; `.comingSoon` modules have a sidebar entry but no
/// provider yet — their UI must read "À venir", never fabricated values.
public enum ModuleAvailability: Sendable {
    case live, comingSoon
}

/// SwiftUI façade over the `SanoCore` telemetry engine.
///
/// `SystemMonitorHost` stays the engine owner (it builds the store, registers the
/// providers, and runs the capture loop). `DashboardModel` is the @Observable view
/// model the SwiftUI graph binds to: it subscribes to `SystemMonitor`'s live
/// snapshot stream — a second, independent subscriber alongside the host's own
/// glance consumer — keeps the latest `ModuleSnapshot` per module for synchronous
/// reads, and passes history queries / exports through to the `HistoryStore`.
///
/// All mutable state is `@MainActor`-isolated, so SwiftUI reads it without data
/// races. The background stream consumption hops back to the main actor via
/// `await self`, which `@MainActor` guarantees.
@MainActor
@Observable
public final class DashboardModel {

    /// Latest live snapshot per module, refreshed every capture tick.
    public private(set) var snapshots: [ModuleID: ModuleSnapshot] = [:]

    /// Timestamp of the most recent snapshot received from the stream.
    public private(set) var lastTick: Date?

    /// `true` once `start()` has seeded state and begun consuming the stream.
    public private(set) var isRunning = false

    /// The alert journal: persisted incidents, newest-first. Seeded from the store
    /// on `startAlerts()` and prepended live as rules fire, so the Alerts pane binds
    /// to it directly. Empty until alerts start (or when no incidents exist yet).
    public private(set) var incidents: [Incident] = []

    private let host: SystemMonitorHost
    private var streamTask: Task<Void, Never>?

    /// When `false`, live stream elements are folded into a non-observed shadow
    /// buffer WITHOUT touching the `@Observable` `snapshots`/`lastTick` — so the
    /// (eagerly-instantiated, off-screen) dashboard view tree and the closed menu-bar
    /// panel are not invalidated/re-laid-out on every tick. The app delegate flips
    /// this to `true` only while a dashboard surface is actually on screen; on resume
    /// `setLive(true)` seeds the observable state once from the shadow. This is the
    /// main lever for window-closed CPU: SwiftUI keeps the Window scene's content
    /// alive off-screen, and without this gate its charts re-render every tick.
    private var live = false

    /// Observable mirror of `live` for views that bind to `BatteryMonitor` (which is
    /// NOT gated like this model) and therefore re-render off-screen every tick. The
    /// battery pane reads this to drop its value-driven animations and short-circuit
    /// its history `Chart` while no dashboard window is on screen, so a navigate-then-
    /// close never re-introduces the off-screen chart-relayout cost. Tracks `live`
    /// exactly; flipped only inside `setLive`.
    public private(set) var isOnScreen = false
    /// Non-observed mirror of the latest snapshots, kept current even while paused so
    /// a resume can seed the UI with the freshest data in one shot.
    private var shadowSnapshots: [ModuleID: ModuleSnapshot] = [:]
    private var shadowLastTick: Date?

    /// Rolling live snapshots behind `recent(_:)`, oldest first. Not observed: it fills
    /// while the window is not key, and appending must not invalidate any view.
    @ObservationIgnored private var recentSnapshots: [ModuleID: [ModuleSnapshot]] = [:]
    private static let recentModules: Set<ModuleID> = [.cpu, .gpu, .memory, .disk, .network, .power, .sensors]
    private static let recentRetention: TimeInterval = 300

    private(set) var menuBarHistory = MenuBarHistory()
    @ObservationIgnored private(set) var menuBarBattery: BatterySnapshot?

    func updateMenuBar(_ glance: GlanceSnapshot, snapshots: [ModuleID: ModuleSnapshot], battery: BatterySnapshot?) {
        var history = menuBarHistory
        guard history.record(glance, memory: snapshots[.memory].flatMap(ModuleHeadline.raw),
                             gpu: snapshots[.gpu]?.value(.gpuUtilization), disk: snapshots[.disk]) else { return }
        menuBarBattery = battery
        menuBarHistory = history
    }

    /// Re-derive `live` from whether a dashboard window is currently on screen.
    /// Called when a transient surface (the menu-bar dropdown) closes: it must not
    /// force `false` if the main window is still up. Foundation-only at the call site,
    /// so the window check is injected by the caller via `dashboardWindowVisible`.
    public func refreshLiveFromWindows() {
        setLive(dashboardWindowVisible?() ?? false)
    }

    /// Injected predicate that reports whether a real dashboard window is on screen.
    /// Set once by the app delegate so `refreshLiveFromWindows` can consult AppKit
    /// without this Core-facing type importing it directly.
    public var dashboardWindowVisible: (@MainActor () -> Bool)?

    /// Toggle live UI updates. Called by the window-visibility observer: `true` when a
    /// dashboard window is on screen, `false` when none is. Idempotent.
    public func setLive(_ newValue: Bool) {
        guard newValue != live else { return }
        live = newValue
        isOnScreen = newValue
        if newValue {
            // Seed the observable state once from the shadow so the UI shows the
            // freshest data the instant it becomes visible.
            snapshots = shadowSnapshots
            lastTick = shadowLastTick
        }
    }

    /// Posts macOS notifications for fired incidents. App-target only (wraps
    /// `UNUserNotificationCenter`); the engine in Core never touches it.
    private let notifier: AlertNotifier
    /// Live subscription to the engine's fired-incident stream; nil until
    /// `startAlerts()` runs. Cancelled in `stop()`.
    private var incidentTask: Task<Void, Never>?
    /// Guards `startAlerts()` so the stream is consumed by exactly one task.
    private var isObservingAlerts = false

    public init(host: SystemMonitorHost, notifier: AlertNotifier = AlertNotifier()) {
        self.host = host
        self.notifier = notifier
    }

    // MARK: Lifecycle

    /// Idempotent: ensures the engine is bootstrapped, seeds the current snapshots
    /// from `latestAll()`, then consumes a fresh `stream()` subscription, updating
    /// `snapshots`/`lastTick` on each element. Safe to call from multiple `.task`
    /// modifiers — only the first call starts the consumer.
    public func start() async {
        guard !isRunning else { return }
        isRunning = true

        await host.bootstrap()
        guard let monitor = host.monitor else {
            isRunning = false
            return
        }

        // Seed synchronously so the first frame already shows whatever the host has
        // captured before this view appeared. Mirror into the shadow; only publish to
        // the observable state when live (a visible surface seeds via `setLive`).
        let seed = await monitor.latestAll()
        shadowSnapshots = seed
        shadowLastTick = seed.values.map(\.timestamp).max()
        seed.values.forEach(remember)
        if live {
            snapshots = seed
            lastTick = shadowLastTick
        }

        let stream = await monitor.stream()
        // Task created in this @MainActor method inherits main-actor isolation, so
        // `ingest` is called synchronously on the main actor (no await / hop).
        streamTask = Task { [weak self] in
            for await snapshot in stream {
                guard let self else { break }
                self.ingest(snapshot)
            }
        }
    }

    /// Force one immediate capture of `module` through the engine's on-demand path,
    /// returning the fresh samples. Used by the `.process` pane: its provider is
    /// `isExpensive` so the periodic loop never schedules it — the pane drives every
    /// sample (on appear + manual Refresh). The host's `sampleOnDemand` also
    /// `publish(...)`es the result into the live stream this model consumes, so after
    /// the await returns `snapshot(module)` is current and the table reads it
    /// synchronously. Returns `[]` until the engine is bootstrapped.
    public func sampleOnDemand(_ module: ModuleID) async -> [MetricSample] {
        await host.sampleOnDemand(module)
    }

    /// Run one on-demand, EXPENSIVE network-inspection pass. Passthrough to the
    /// host's standalone `NetworkInspector` (NOT in the periodic loop): the
    /// Connections pane calls this on appear + manual Refresh, and should gate the
    /// call on `isOnScreen` so a closed/off-screen window does no socket work.
    ///
    /// - Parameters:
    ///   - resolveDNS: Local reverse-DNS (default ON; no extra permissions).
    ///   - geo: Opt-in geo/ASN enrichment (default OFF per R-PRIV).
    public func inspectNetwork(resolveDNS: Bool = true,
                               geo: Bool = false) async -> NetworkInspectionSnapshot {
        await host.inspectNetwork(resolveDNS: resolveDNS, geo: geo)
    }

    /// Stops consuming the live stream. The engine itself keeps running (other
    /// surfaces depend on it); only this view model's subscription ends.
    public func stop() {
        streamTask?.cancel()
        streamTask = nil
        incidentTask?.cancel()
        incidentTask = nil
        isObservingAlerts = false
        isRunning = false
    }

    // MARK: Alerts (notification + journal observer)

    /// Request macOS notification authorization from the alert-focused UI. Best-effort and
    /// non-throwing: denial / unsigned builds degrade to journal-only. Bootstraps
    /// the engine first so authorization and the journal come up together. Safe to
    /// call from multiple call sites — the underlying request is idempotent.
    public func requestNotificationAuthorization() async {
        await host.bootstrap()
        await notifier.requestAuthorization()
    }

    /// Begin observing the engine's fired-incident stream: seed the journal from the
    /// store, then for each new incident post a notification and prepend it to
    /// `incidents`. Idempotent — only the first call subscribes. The engine fires
    /// regardless of whether anyone observes; this only drives the UI + notifications.
    public func startAlerts() async {
        guard !isObservingAlerts else { return }
        isObservingAlerts = true

        await host.bootstrap()
        await notifier.refreshAuthorizationStatus()

        // Seed the journal from the persisted store so the pane shows history on open.
        incidents = await host.recentIncidents()

        let stream = await host.incidentStream()
        // Created in this @MainActor method → main-actor isolated, so `ingest` runs
        // on the main actor without a hop.
        incidentTask = Task { [weak self] in
            for await incident in stream {
                guard let self else { break }
                self.ingest(incident)
            }
        }
    }

    private func ingest(_ incident: Incident) {
        // Prepend (newest-first) unless we already have it (defensive against any
        // double-delivery), then notify.
        if !incidents.contains(where: { $0.id == incident.id }) {
            incidents.insert(incident, at: 0)
        }
        notifier.post(for: incident)
    }

    /// Re-read the journal from the store — e.g. after a clear / delete made through
    /// the host wrappers — so `incidents` reflects the persisted truth.
    public func refreshIncidents() async {
        incidents = await host.recentIncidents()
    }

    /// Fetch one incident by id for replay (R-REPLAY). Passthrough to the host.
    public func incident(id: UUID) async -> Incident? {
        await host.incident(id: id)
    }

    /// Delete one incident from the store, then refresh the journal.
    public func deleteIncident(id: UUID) async {
        await host.deleteIncident(id: id)
        await refreshIncidents()
    }

    /// Clear the whole journal, then refresh (to the now-empty state).
    public func clearIncidents() async -> Bool {
        let didClear = await host.clearIncidents()
        await refreshIncidents()
        return didClear
    }

    // MARK: Alert rules (async passthrough to the engine via the host)

    /// Current rule set, or `[]` before bootstrap.
    public func alertRules() async -> [AlertRule] {
        await host.alertRules()
    }

    public func addAlertRule(_ rule: AlertRule) async {
        await host.addAlertRule(rule)
    }

    public func updateAlertRule(_ rule: AlertRule) async {
        await host.updateAlertRule(rule)
    }

    public func deleteAlertRule(id: UUID) async {
        await host.deleteAlertRule(id: id)
    }

    public func setAlertRuleEnabled(_ enabled: Bool, id: UUID) async {
        await host.setAlertRuleEnabled(enabled, id: id)
    }

    public func restoreDefaultAlertRules() async {
        await host.restoreDefaultAlertRules()
    }

    // MARK: Network-watch rules (async passthrough to the engine via the host)

    /// Current network-watch rule set (one per `NetworkWatchKind` by default), or
    /// `[]` before bootstrap. Fetched on demand by the Alerts pane — these rules are
    /// not part of the observable stream, so the pane re-fetches after each mutation.
    public func networkRules() async -> [NetworkWatchRule] {
        await host.networkRules()
    }

    public func addNetworkRule(_ rule: NetworkWatchRule) async {
        await host.addNetworkRule(rule)
    }

    public func updateNetworkRule(_ rule: NetworkWatchRule) async {
        await host.updateNetworkRule(rule)
    }

    public func deleteNetworkRule(id: UUID) async {
        await host.deleteNetworkRule(id: id)
    }

    public func setNetworkRuleEnabled(_ enabled: Bool, id: UUID) async {
        await host.setNetworkRuleEnabled(enabled, id: id)
    }

    public func restoreDefaultNetworkRules() async {
        await host.restoreDefaultNetworkRules()
    }

    private func ingest(_ snapshot: ModuleSnapshot) {
        // Always keep the non-observed shadow current so a resume seeds fresh data.
        shadowSnapshots[snapshot.module] = snapshot
        shadowLastTick = snapshot.timestamp
        // Before the gate: the buffer keeps filling in the background, so a chart is
        // full the moment its pane appears.
        remember(snapshot)
        // Only touch @Observable state — and thus trigger SwiftUI relayout — while a
        // dashboard surface is actually visible.
        guard live else { return }
        snapshots[snapshot.module] = snapshot
        lastTick = snapshot.timestamp
    }

    /// Appends to the `recent(_:)` buffer: kept modules only, real readings only,
    /// strictly newer than the last one kept, trimmed to the retention. While the UI is
    /// frozen the run it still shows is kept as well (see `recentExpired`), so the buffer
    /// holds at most twice the retention.
    private func remember(_ snapshot: ModuleSnapshot) {
        guard Self.recentModules.contains(snapshot.module), !snapshot.samples.isEmpty,
              snapshot.timestamp > recentSnapshots[snapshot.module]?.last?.timestamp ?? .distantPast
        else { return }
        let shown = snapshots[snapshot.module]?.timestamp ?? snapshot.timestamp
        let retention = snapshot.module == .sensors ? SensorSession.railLifetime : Self.recentRetention
        recentSnapshots[snapshot.module, default: []].append(snapshot)
        recentSnapshots[snapshot.module]?.removeAll {
            recentExpired($0.timestamp, newest: snapshot.timestamp, shown: shown, retention: retention)
        }
    }

    // MARK: Synchronous live reads

    /// Latest snapshot for `module`, or `nil` if none has arrived yet.
    public func snapshot(_ module: ModuleID) -> ModuleSnapshot? { snapshots[module] }

    /// First live value for `key` from its module's latest snapshot.
    public func value(_ key: MetricKey) -> Double? { snapshots[key.module]?.value(key) }

    /// All live samples for `key` (labeled series: per-core, per-iface, per-sensor).
    public func samples(_ key: MetricKey) -> [MetricSample] {
        snapshots[key.module]?.values(key) ?? []
    }

    /// Whether `module` has produced at least one non-empty live snapshot.
    public func hasLiveData(_ module: ModuleID) -> Bool {
        guard let snapshot = snapshots[module] else { return false }
        return !snapshot.samples.isEmpty
    }

    // MARK: History (async passthrough to HistoryStore)

    /// Aggregated history for one metric over `range`. Empty when the store is
    /// unavailable (in-memory-only mode) or has no rows yet.
    public func series(_ metric: MetricKey,
                       range: ClosedRange<Date>,
                       resolution: Resolution? = nil) async -> [AggregatedPoint] {
        guard let store = host.store else { return [] }
        let res = resolution ?? Resolution.best(for: range)
        return await store.query(metric: metric, range: range, resolution: res)
    }

    /// Aggregated history for several metrics over `range` — for the multi-metric
    /// Analytics overlay. Empty dict when the store is unavailable.
    public func series(_ metrics: [MetricKey],
                       range: ClosedRange<Date>,
                       resolution: Resolution? = nil,
                       peakAcrossLabels: Bool = false) async -> [MetricKey: [AggregatedPoint]] {
        guard let store = host.store else { return [:] }
        return await store.queryMany(metrics, range: range, resolution: resolution, peakAcrossLabels: peakAcrossLabels)
    }

    // MARK: Network watcher journal + baseline (C1 / C4)

    /// Recent background-watcher events (every new listener / outbound host,
    /// alerting or not), newest first.
    public func recentNetworkEvents(limit: Int = 200) async -> [NetworkEvent] {
        await host.recentNetworkEvents(limit: limit)
    }

    public func clearNetworkEvents() async -> Bool {
        await host.clearNetworkEvents()
    }

    /// The watcher's current baseline, or `nil` before its first scan.
    public func exportNetworkBaseline() async -> NetworkBaseline? {
        await host.exportNetworkBaseline()
    }

    public func importNetworkBaseline(_ baseline: NetworkBaseline) async {
        await host.importNetworkBaseline(baseline)
    }

    // MARK: Process termination (C2)

    /// Send SIGTERM to `pid` (same-user only — no privilege escalation). Returns
    /// whether the signal was delivered; `false` typically means the process is
    /// gone already or owned by another user.
    public func terminateProcess(pid: Int32) -> Bool {
        kill(pid, SIGTERM) == 0
    }

    // MARK: Annotations (async passthrough to HistoryStore, R-ANNOT)

    /// Manual timeline notes inside `range`, oldest first. Empty when the store
    /// is unavailable.
    public func annotations(in range: ClosedRange<Date>) async -> [TimelineAnnotation] {
        guard let store = host.store else { return [] }
        return await store.annotations(in: range)
    }

    public func addAnnotation(_ annotation: TimelineAnnotation) async {
        guard let store = host.store else { return }
        await store.addAnnotation(annotation)
    }

    public func deleteAnnotation(id: UUID) async {
        guard let store = host.store else { return }
        await store.deleteAnnotation(id: id)
    }

    /// Export the given metrics over `range` to a temp file. Throws
    /// `HistoryStore.StoreError.export` when no store is available.
    public func export(metrics: [MetricKey],
                       range: ClosedRange<Date>,
                       format: ExportFormat) async throws -> URL {
        guard let store = host.store else { throw HistoryStore.StoreError.export }
        return try await store.export(metrics: metrics, range: range, format: format)
    }

    // MARK: Availability

    /// Whether a real provider feeds this module. Drives "À venir" sidebar state
    /// for modules with no provider, so the UI never fabricates their data.
    public func availability(_ module: ModuleID) -> ModuleAvailability {
        switch module {
        case .cpu, .memory, .network, .sensors, .battery, .gpu, .disk, .process: .live
        // `.power` is fed by PowerProvider (IOReport, fail-closed) and `.system` by
        // ThermalProvider + the static SystemInfo pane, so both are now selectable.
        // When IOReport is absent on this Mac the Power pane self-reports its
        // "unavailable" empty state — it never fabricates data — so `.live` here only
        // means "the surface is navigable", not "data is guaranteed".
        case .power, .system: .live
        }
    }
}

// MARK: - Recent live readings

extension DashboardModel {
    /// Recent live snapshots of `module`, oldest first: the latest unbroken run of readings
    /// no older than `seconds`, ending at the snapshot the UI currently shows
    /// (`snapshot(module)`). A run ends at a gap longer than `maxGap` (the Mac slept, the
    /// engine was paused), so a caller never joins two moments that are far apart.
    /// An explicit end reads past the frozen frame and clips readings to that time window.
    public func recent(_ module: ModuleID, within seconds: TimeInterval = 120,
                       maxGap: TimeInterval = 15, through end: Date? = nil) -> [ModuleSnapshot] {
        // This read registers the observation, like `snapshot(_:)`. The clip keeps a
        // chart consistent with the figures beside it: both freeze while the window is
        // not key, although the buffer keeps filling.
        guard let shown = end ?? snapshots[module]?.timestamp else { return [] }
        let kept = (recentSnapshots[module] ?? []).prefix { $0.timestamp <= shown }
        let start = recentTailStart(kept.map(\.timestamp), within: seconds, maxGap: maxGap)
        let tail = kept.dropFirst(start)
        guard let end else { return Array(tail) }
        return tail.filter { end.timeIntervalSince($0.timestamp) <= seconds }
    }
}
