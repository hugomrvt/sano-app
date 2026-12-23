import Foundation
import Observation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// App-level owner of the generalized `SystemMonitor` pipeline.
///
/// This is purely *additive* alongside the existing `BatteryMonitor`: it builds
/// the SQLite-backed `HistoryStore`, registers every `MetricProvider`, and drives
/// them on `SystemMonitor`'s adaptive cadence. The battery menu-bar / dashboard UI
/// keeps using `BatteryMonitor` untouched, so there is no regression surface here.
///
/// `@MainActor @Observable` so SwiftUI can later observe `monitor` for multi-module
/// views without re-plumbing. Bootstrapping is idempotent — both the `Window` and
/// the `MenuBarExtra` scenes call it, but only the first call does any work.
@MainActor
@Observable
public final class SystemMonitorHost {

    /// The running monitor, available once `bootstrap()` has completed. Future
    /// multi-module dashboards read live snapshots via `latest`/`stream` here.
    /// Public so the SanoApp-target `DashboardModel` (a separate module) can
    /// subscribe to the live snapshot stream and pull `latestAll()`.
    public private(set) var monitor: SystemMonitor?

    /// The SQLite-backed history store, retained once `bootstrap()` builds it.
    /// Public so `DashboardModel` can run async history queries / exports for the
    /// Analytics surface. `nil` when persistence could not be opened (graceful
    /// degradation — live monitoring still works in-memory).
    public private(set) var store: HistoryStore?

    /// The threshold rule engine, available once `bootstrap()` has completed.
    /// Public so the SanoApp-target `DashboardModel` / Alerts pane can reach the
    /// rules CRUD and the fired-incident stream across the module boundary.
    public private(set) var alertEngine: AlertEngine?

    /// The persisted incident journal, retained once `bootstrap()` builds it.
    /// Public so the app layer can list recent incidents and fetch one for replay.
    public private(set) var incidentStore: IncidentStore?

    /// Complete audit journal of background watcher events (C1) — every new
    /// listener / new outbound host, whether or not an alert rule matched.
    /// Public so the Connections pane can browse it across the module boundary.
    public private(set) var networkEventStore: NetworkEventStore?

    /// The cooling rule engine, available once `bootstrap()` has completed. Public
    /// so the SanoApp-target `DashboardModel` / Fan pane can reach the cooling
    /// rules CRUD, the live fan state, and the on-demand boost commands across the
    /// module boundary. Driven by the default `DisabledFanBackend` (no real SMC
    /// writes) until a signed privileged helper is installed.
    public private(set) var coolingEngine: CoolingRuleEngine?

    /// The active fan controller backend. The default `DisabledFanBackend` reports
    /// `controlAvailable == false`: it reads live fan state but no-ops every write,
    /// so the UI surfaces the "requires a signed build" banner and keeps manual
    /// control gated. Public so the Fan pane can read `controlAvailable` directly.
    public private(set) var fanController: (any FanController)?

    /// On-demand, defensive network inspector (active sockets, listening ports,
    /// remote endpoints, top talkers, posture signals). EXPENSIVE: it is owned here
    /// but deliberately NOT registered as a periodic provider — it is reached only
    /// through `inspectNetwork(...)` on pane appear + manual Refresh. Eagerly built
    /// (it owns no resources until `inspect` runs) so the passthrough never needs a
    /// bootstrap gate.
    private let networkInspector = NetworkInspector()

    /// Continuous, lightweight background network watcher. UNLIKE `networkInspector`,
    /// this is the ONE network scan allowed to run with the window closed (NOT
    /// on-screen gated): `SystemMonitor` drives it on a slow ~45 s tier so a process
    /// that starts listening or an outbound connection to a new public host raises an
    /// alert even when the user is not looking. Cheap (a single socket enumeration per
    /// interval) and does NO network egress. Built eagerly; wired into the monitor +
    /// alert engine during `bootstrap()`.
    private let networkWatcher = NetworkWatcher()

    /// The watcher's persisted enable flag + interval, mirrored from `AppSettings` by
    /// the app via `setNetworkWatch(...)`. Defaults match `AppSettings` (ENABLED,
    /// 45 s) so the watcher is live from bootstrap even before the app pushes settings.
    private var networkWatchEnabled = true
    private var networkWatchIntervalSeconds: Double = 45

    private var startup: Task<Void, Never>?
    // Buffer launch-time fires while the app restores notification authorization.
    var launchIncidentStream: AsyncStream<Incident>?
    var didClaimLaunchIncidentStream = false

    /// The most recent compact glance, recomputed each cadence tick. Observable so
    /// SwiftUI surfaces (e.g. a combined menu-bar icon) can react. `nil` until the
    /// first sample lands.
    public private(set) var latestGlance: GlanceSnapshot?
    @ObservationIgnored public var onGlance: ((GlanceSnapshot, [ModuleID: ModuleSnapshot]) -> Void)?

    /// Power context to apply to the monitor. Stored so a `ScenePhase` change that
    /// arrives before `bootstrap()` completes is not lost — it is replayed once the
    /// monitor exists.
    ///
    /// Defaults to `.background`: a menu-bar agent launches with NO dashboard window,
    /// and a `MenuBarExtra` keeps the app `.active`, so the Window scene's
    /// `scenePhase` never delivers `.background` to throttle us. Defaulting low means
    /// the window-closed common case samples on the cheap background floor; the
    /// dashboard explicitly raises this to `.foreground` while it is visible.
    private var desiredContext: SystemMonitor.PowerContext = .background

    /// Throttles for the two glance side effects: the cheap App Group file write
    /// (≈ every cadence tick) and the budgeted WidgetKit timeline reload.
    private var lastBridgeWrite: Date = .distantPast
    private var lastWidgetReload: GlanceSnapshot?
    private var widgetCPUHistory: [MetricSample] = []

    /// Long-lived task that mirrors the latest glance snapshot into the App Group
    /// container for the WidgetKit appex. Retained so it is not cancelled the
    /// instant `bootstrap()` returns.
    private var glanceTask: Task<Void, Never>?

    public init() {}

    /// Build the store, register all providers, and start the periodic loop.
    /// Safe to call repeatedly; only the first invocation has any effect.
    public func bootstrap() async {
        if let startup { return await startup.value }
        let task = Task { await startMonitoring() }
        startup = task
        await task.value
    }

    private func startMonitoring() async {
        let store = Self.makeStore()
        self.store = store
        let monitor = SystemMonitor(historyStore: store)

        // All in-module providers. Heterogeneous types => inferred [any MetricProvider].
        // BatteryProvider stays in the periodic loop (cheap); GPU + Disk are normal
        // periodic providers. ProcessProvider is registered too, but it declares
        // `isExpensive == true`, so SystemMonitor.captureTick excludes it from the
        // periodic loop — it samples only via the on-demand path (the Process pane).
        let sensors = SensorsProvider()
        let providers: [any MetricProvider] = [
            BatteryProvider(),
            // R-BT: connected Bluetooth accessory battery (AirPods, mouse, trackpad,
            // keyboard) on the `.battery` module. Cheap + slow tier (60 s), returns
            // nothing when no accessory reports a level.
            BluetoothBatteryProvider(),
            CPUProvider(),
            MemoryProvider(),
            NetworkProvider(),
            sensors,
            GPUProvider(sensors: sensors),
            DiskProvider(),
            ProcessProvider(),
            // PowerProvider drives the `.power` module via the private IOReport
            // framework (flag-gated, fail-closed): on Macs/macOS where IOReport is
            // unavailable it simply emits nothing and the Power pane shows its
            // "unavailable" state — never a fabricated watt. ThermalProvider feeds
            // the time-varying thermal-pressure metric of the `.system` module.
            PowerProvider(),
            ThermalProvider(),
            // R-PERF self-measurement: Sano measures its OWN process footprint
            // (CPU % of one core + resident bytes) on the `.system` module every ~2 s.
            // isExpensive == false (a single own-PID libproc read), so it rides the
            // periodic loop and feeds the in-app "Performance" transparency card.
            SelfMetricsProvider(),
        ]
        await monitor.register(providers)
        await monitor.setPowerContext(desiredContext)

        self.monitor = monitor

        // Bridge live telemetry to the menu bar and the WidgetKit appex. Each stream
        // element drives one `onGlanceTick()`, which internally throttles the cheap
        // App Group file write and budgeted WidgetKit timeline reload separately.
        glanceTask = Task { [weak self] in
            let stream = await monitor.stream()
            for await _ in stream {
                await self?.onGlanceTick()
            }
        }

        // Alerts: build the incident journal + rule engine, then feed the engine a
        // dedicated live snapshot subscription. The snapshot-capture closure pulls
        // the on-demand process sample + the freshest sensor/CPU/temp readings —
        // see `SystemMonitorHost+Alerts.makeCapture`. All three pieces degrade
        // gracefully: a `nil` store still gives an in-memory-only journal this run.
        let incidentStore = Self.makeIncidentStore()
        self.incidentStore = incidentStore
        let engine = AlertEngine(store: incidentStore,
                                 capture: Self.makeCapture(monitor: monitor),
                                 networkCapture: Self.makeNetworkCapture())
        launchIncidentStream = await engine.incidentStream()
        await engine.start(feeding: monitor.stream())
        self.alertEngine = engine

        // Background network watcher: the ONE scan allowed window-closed. Drive it on
        // SystemMonitor's slow tier (NOT on-screen gated), forwarding each scan's
        // events straight into the engine's `ingest`. Defaults are ENABLED / 45 s so it
        // runs from launch; the app mirrors AppSettings into it via setNetworkWatch.
        let eventStore = NetworkEventStore(url: Self.networkEventJournalURL())
        self.networkEventStore = eventStore
        await monitor.configureNetworkWatch(
            watcher: networkWatcher,
            enabled: networkWatchEnabled,
            interval: .seconds(networkWatchIntervalSeconds),
            sink: { [weak engine, weak eventStore] events in
                // Journal EVERY event (C1) before rule matching decides whether
                // any of them also becomes an alert incident.
                await eventStore?.record(events)
                await engine?.ingest(events)
            }
        )

        // Cooling: the SAFE default backend (no signed helper ⇒ controlAvailable
        // == false, every write a no-op). The engine still evaluates rules against
        // the live snapshot stream and computes desired fan targets so the Fan pane
        // shows real state + the "engine wants" overlay; the disabled backend just
        // refuses the actual SMC write. Swap to `PrivilegedFanBackend` only in a
        // signed build where `SMAppService` registration succeeds.
        #if SANO_SIGNED_HELPER
        let fanController: any FanController = PrivilegedFanBackend()
        #else
        let fanController: any FanController = DisabledFanBackend()
        #endif
        self.fanController = fanController
        let coolingEngine = CoolingRuleEngine(controller: fanController)
        await coolingEngine.start(feeding: monitor.stream())
        self.coolingEngine = coolingEngine
        await monitor.start()
    }

    /// Apply a new power context to the running monitor (driven by `ScenePhase`).
    /// Stores the value so it survives a call made before `bootstrap()` finishes.
    public func setPowerContext(_ context: SystemMonitor.PowerContext) async {
        desiredContext = context
        await monitor?.setPowerContext(context)
    }

    /// Mirror the user's network-watch preferences (`AppSettings`) into the running
    /// monitor's slow tier. Persists the values so a call made before `bootstrap()`
    /// completes is honored once the monitor exists. Resets the watcher's baseline on
    /// a 0→1 enable so re-enabling re-establishes silently (no "everything is new").
    public func setNetworkWatch(enabled: Bool, intervalSeconds: Double) async {
        let wasEnabled = networkWatchEnabled
        networkWatchEnabled = enabled
        networkWatchIntervalSeconds = intervalSeconds
        if enabled && !wasEnabled {
            await networkWatcher.reset()
        }
        await monitor?.setNetworkWatch(enabled: enabled, interval: .seconds(intervalSeconds))
    }

    // MARK: Network baseline export / import (C4)

    /// The watcher's current baseline, or `nil` before its first scan.
    public func exportNetworkBaseline() async -> NetworkBaseline? {
        await networkWatcher.exportBaseline()
    }

    /// Replace the watcher's baseline with an imported document; the next scan
    /// diffs against it.
    public func importNetworkBaseline(_ baseline: NetworkBaseline) async {
        await networkWatcher.importBaseline(baseline)
    }

    /// Recent background-watcher events from the audit journal (C1), newest first.
    public func recentNetworkEvents(limit: Int = 200) async -> [NetworkEvent] {
        await networkEventStore?.recent(limit: limit) ?? []
    }

    /// Clear the network-event audit journal.
    public func clearNetworkEvents() async -> Bool {
        guard let networkEventStore else { return false }
        return await networkEventStore.clear()
    }

    /// Recompute the glance from the freshest per-module snapshots and fan it out:
    /// publish to observers + the App Group bridge each cadence tick (throttled to
    /// ≈ 1 s so per-provider stream churn does not thrash the file), and ask
    /// WidgetKit to reload every five minutes or on a meaningful change.
    func onGlanceTick() async {
        guard let monitor else { return }
        let now = Date.now
        guard now.timeIntervalSince(lastBridgeWrite) >= 1.0 else { return }
        lastBridgeWrite = now

        let all = await monitor.latestAll()
        var glance = Self.glance(from: all)
        glance.languageCode = UserDefaults.standard.string(forKey: "sano.language")
        let cpu = all[.cpu]?.samples.first { $0.metric == .cpuTotalLoad }
        glance.cpuHistory = updateWidgetCPUHistory(with: cpu, now: glance.timestamp)
        latestGlance = glance
        onGlance?(glance, all)
        if SnapshotBridge.write(glance), glance.shouldReloadWidget(since: lastWidgetReload) {
            lastWidgetReload = glance
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: SnapshotBridge.widgetKind)
            #endif
        }
    }

    /// Twenty seconds between samples caps this ten-minute window at 30 points.
    func updateWidgetCPUHistory(with sample: MetricSample?, now: Date) -> [Double] {
        let cutoff = now.addingTimeInterval(-10 * 60)
        widgetCPUHistory.removeAll { $0.timestamp <= cutoff }
        if let sample, sample.timestamp > cutoff, sample.timestamp <= now,
           sample.timestamp.timeIntervalSince(widgetCPUHistory.last?.timestamp ?? .distantPast) >= 20 {
            widgetCPUHistory.append(sample)
        }
        return widgetCPUHistory.map(\.value)
    }

    /// On-demand convenience: force an immediate capture of one module, including
    /// any `isExpensive` provider the periodic loop skips. Returns `[]` until the
    /// monitor is bootstrapped. Public so the SanoApp-target `DashboardModel`
    /// (a separate module) can drive the on-demand `.process` pane.
    public func sampleOnDemand(_ module: ModuleID) async -> [MetricSample] {
        guard let monitor else { return [] }
        return await monitor.sampleOnDemand(module)
    }

    /// On-demand, EXPENSIVE network inspection. Mirrors `sampleOnDemand` but for the
    /// standalone `NetworkInspector` (not a periodic provider): the Connections pane
    /// drives every pass (on appear + manual Refresh), gated by the dashboard's
    /// on-screen flag so it never runs off-screen. Never call this from the periodic
    /// loop. Public so the SanoApp-target `DashboardModel` can reach it across the
    /// module boundary.
    ///
    /// - Parameters:
    ///   - resolveDNS: Local reverse-DNS (default ON in the UI; no extra perms).
    ///   - geo: Opt-in geo/ASN enrichment (default OFF per R-PRIV).
    public func inspectNetwork(resolveDNS: Bool, geo: Bool) async -> NetworkInspectionSnapshot {
        await networkInspector.inspect(resolveDNS: resolveDNS, geo: geo)
    }

    /// SQLite metrics store under Application Support, distinct from the battery
    /// `history.json` file so the existing battery store is never touched. Returns
    /// `nil` (in-memory-only monitoring, no persistence) if the directory or DB
    /// cannot be opened — graceful degradation, never a launch failure.
    private static func makeStore() -> HistoryStore? {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        let url = base.appending(path: "Sano/metrics.sqlite")
        return try? HistoryStore(url: url)
    }
}
