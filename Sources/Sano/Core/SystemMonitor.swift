import Foundation

/// Orchestrates all registered `MetricProvider`s: an adaptive periodic capture
/// loop, live snapshot fan-out via `AsyncStream`, and coalesced persistence to
/// the generalized `HistoryStore`.
public actor SystemMonitor {
    public enum PowerContext: Sendable {
        case foreground, background, lowPower, suspended

        /// The minimum live capture interval for this context.
        /// `nil` => not scheduled (.suspended). Never use `.seconds(.max)` (Duration overflow trap).
        public var liveFloor: Duration? {
            switch self {
            case .foreground: .seconds(1)
            case .background: .seconds(3)
            case .lowPower:   .seconds(8)
            case .suspended:  nil
            }
        }
    }

    // MARK: Stored state
    private let historyStore: HistoryStore?
    private let persistInterval: Duration
    /// Several providers may feed one module (battery + Bluetooth accessories,
    /// thermal pressure + self-metrics), so they are kept in a list and tracked by
    /// their index — keying by module made the last one registered replace the others.
    private var providers: [any MetricProvider] = []
    /// Latest samples of each provider: a module's snapshot is the union of its providers'.
    private var latestByProvider: [Int: [MetricSample]] = [:]
    private var latestSnapshots: [ModuleID: ModuleSnapshot] = [:]
    private var continuations: [UUID: AsyncStream<ModuleSnapshot>.Continuation] = [:]
    // Default to the cheap background floor. A menu-bar agent launches with no
    // window, and nothing lowers a `.foreground` default until a dashboard surface
    // appears — so starting low keeps the window-closed common case cheap. The
    // dashboard raises it to `.foreground` via the host while it is visible.
    private var context: PowerContext = .background
    private var runTask: Task<Void, Never>?
    private var warmed: Set<Int> = []
    private var lastSampled: [Int: Date] = [:]
    private var lastPersist: Date = .distantPast
    private var lastCompact: Date = .distantPast
    private var persistBuffer: [MetricSample] = []

    // MARK: Network-watch background tier
    /// The continuous, lightweight network watcher driven on a SLOW tier in the loop.
    /// Unlike the expensive on-demand `NetworkInspector`, this is intentionally NOT
    /// gated by the dashboard's on-screen flag and runs even with the window closed —
    /// it is the one background-allowed scan. `nil` until the host configures it.
    private var networkWatcher: NetworkWatcher?
    /// Sink that forwards a scan's events to the alert engine (`engine.ingest`).
    private var networkEventSink: (@Sendable ([NetworkEvent]) async -> Void)?
    /// Whether the watcher tier is active (user-configurable, default ON).
    private var networkWatchEnabled = false
    /// Slow-tier interval between scans (user-configurable, default 45 s).
    private var networkWatchInterval: Duration = .seconds(45)
    /// Last time a network scan ran, so the slow tier fires on its own cadence
    /// independent of the (faster) live capture floor.
    private var lastNetworkWatch: Date = .distantPast

    /// Hard cap on the in-memory persist buffer. SensorsProvider alone emits many
    /// samples per tick; without a cap a stalled `historyStore.ingest` (or a long
    /// persist window) lets this grow unbounded. When exceeded we drop the OLDEST
    /// samples — the freshest data still persists, and RSS stays bounded.
    private let persistBufferCap = 20_000

    /// How often the SQLite history is rolled up + pruned. `compact()` runs the
    /// retention DELETEs that stop the samples table (and its WAL/page cache) growing
    /// without bound; nothing called it before, so the DB grew monotonically.
    private let compactInterval: Duration = .seconds(300)

    public init(historyStore: HistoryStore? = nil, persistInterval: Duration = .seconds(60)) {
        self.historyStore = historyStore
        self.persistInterval = persistInterval
    }

    // MARK: Registration
    public func register(_ provider: any MetricProvider) {
        providers.append(provider)
    }

    public func register(_ providers: [any MetricProvider]) {
        for provider in providers { register(provider) }
    }

    // MARK: Lifecycle
    public func start() {
        guard runTask == nil else { return }
        runTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    public func stop() {
        runTask?.cancel()
        runTask = nil
    }

    public func setPowerContext(_ context: PowerContext) {
        self.context = context
    }

    public func powerContext() -> PowerContext { context }

    // MARK: Network-watch tier configuration

    /// Install the background network watcher + its event sink and the initial
    /// enable/interval. Called once by the host during bootstrap. The watcher then
    /// runs on the slow tier inside `runLoop`, regardless of power context (NOT
    /// on-screen gated), as long as it is enabled.
    public func configureNetworkWatch(watcher: NetworkWatcher,
                                      enabled: Bool,
                                      interval: Duration,
                                      sink: @escaping @Sendable ([NetworkEvent]) async -> Void) {
        self.networkWatcher = watcher
        self.networkEventSink = sink
        self.networkWatchEnabled = enabled
        self.networkWatchInterval = interval
    }

    /// Update the watcher enable flag + interval (driven by `AppSettings`). Resetting
    /// the watcher's baseline on (re-)enable is the host's responsibility.
    public func setNetworkWatch(enabled: Bool, interval: Duration) {
        self.networkWatchEnabled = enabled
        self.networkWatchInterval = interval
    }

    // MARK: Pull access
    public func latest(_ module: ModuleID) -> ModuleSnapshot? { latestSnapshots[module] }
    public func latestAll() -> [ModuleID: ModuleSnapshot] { latestSnapshots }

    /// Push access. Each call returns an independent subscription.
    ///
    /// The buffer is bounded to the most-recent snapshot PER MODULE
    /// (`.bufferingNewest`): all live consumers (glance, alert, cooling, dashboard)
    /// only ever care about the freshest reading, so dropping stale snapshots when a
    /// consumer drains slowly (e.g. cooling blocking on an SMC fan read) caps each
    /// subscription's memory instead of letting heavy `ModuleSnapshot`s pile up in an
    /// unbounded buffer — the window-closed RSS-growth root cause.
    public func stream() -> AsyncStream<ModuleSnapshot> {
        let (stream, continuation) = AsyncStream<ModuleSnapshot>.makeStream(
            of: ModuleSnapshot.self,
            bufferingPolicy: .bufferingNewest(ModuleID.allCases.count)
        )
        let id = UUID()
        continuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    /// Forces an immediate capture of one module — including `isExpensive`
    /// providers that the periodic loop never schedules.
    public func sampleOnDemand(_ module: ModuleID) async -> [MetricSample] {
        let now = Date.now
        var samples: [MetricSample] = []
        for index in providers.indices where providers[index].moduleID == module {
            await warmUpIfNeeded(index)
            samples += await capture(index, at: now)
        }
        return samples
    }

    // MARK: Periodic loop
    private func runLoop() async {
        for index in providers.indices {
            await warmUpIfNeeded(index)
        }
        while !Task.isCancelled {
            // Slow background tier: the network watcher runs on its own ~45 s cadence
            // regardless of power context (NOT on-screen gated) — the one scan allowed
            // with the window closed. Checked every iteration; it self-throttles to its
            // configured interval, so the actual scan is a small periodic blip.
            await maybeRunNetworkWatch(.now)

            guard let floor = context.liveFloor else {
                // .suspended — idle until the context changes.
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            await captureTick(floor: floor)
            try? await Task.sleep(for: floor)
        }
    }

    /// Fire the network watcher's cheap scan if it is enabled and its interval has
    /// elapsed, forwarding any emitted events to the sink (the alert engine's
    /// `ingest`). Self-throttled by `networkWatchInterval`; does NOTHING when disabled.
    private func maybeRunNetworkWatch(_ now: Date) async {
        guard networkWatchEnabled,
              let watcher = networkWatcher,
              let sink = networkEventSink else { return }
        guard now.timeIntervalSince(lastNetworkWatch) >= networkWatchInterval.seconds else { return }
        lastNetworkWatch = now
        let events = await watcher.scan(now: now)
        if !events.isEmpty { await sink(events) }
    }

    private func captureTick(floor: Duration) async {
        let now = Date.now
        let floorSeconds = floor.seconds
        for index in providers.indices where !providers[index].isExpensive {
            await warmUpIfNeeded(index)   // covers a provider registered after start()
            let interval = Swift.max(providers[index].preferredInterval.seconds, floorSeconds)
            if let last = lastSampled[index], now.timeIntervalSince(last) < interval - 0.001 { continue }
            persistBuffer.append(contentsOf: await capture(index, at: now))
        }
        // Defensive: never let the in-memory buffer balloon between flushes.
        if persistBuffer.count > persistBufferCap {
            persistBuffer.removeFirst(persistBuffer.count - persistBufferCap)
        }
        await persistIfDue(now)
    }

    /// Sample one provider and publish its module's snapshot. Returns only this
    /// provider's fresh samples (what gets persisted), never the merged set.
    private func capture(_ index: Int, at now: Date) async -> [MetricSample] {
        let module = providers[index].moduleID
        let samples = await providers[index].sample()
        guard !Task.isCancelled else { return [] }
        lastSampled[index] = now
        latestByProvider[index] = module == .process
            ? Array(samples.prefix(ProcessProvider.sharedSampleLimit)) : samples
        let merged = providers.indices
            .filter { providers[$0].moduleID == module }
            .flatMap { latestByProvider[$0] ?? [] }
        publish(module: module, samples: merged, at: now)
        return samples
    }

    private func publish(module: ModuleID, samples: [MetricSample], at timestamp: Date) {
        let snapshot = ModuleSnapshot(module: module, timestamp: timestamp, samples: samples)
        latestSnapshots[module] = snapshot
        for continuation in continuations.values { continuation.yield(snapshot) }
    }

    private func persistIfDue(_ now: Date) async {
        guard let historyStore else { persistBuffer.removeAll(); return }
        guard now.timeIntervalSince(lastPersist) >= persistInterval.seconds else { return }
        let batch = persistBuffer
        persistBuffer.removeAll()
        lastPersist = now
        if !batch.isEmpty { await historyStore.ingest(batch) }

        // Periodically roll up + prune so the samples table (and its WAL/page cache)
        // does not grow without bound across a long-running session.
        if now.timeIntervalSince(lastCompact) >= compactInterval.seconds {
            lastCompact = now
            await historyStore.compact(now: now)
        }
    }

    private func warmUpIfNeeded(_ index: Int) async {
        guard warmed.insert(index).inserted else { return }
        await providers[index].warmUp()
    }
}

extension Duration {
    /// This duration expressed as fractional seconds.
    var seconds: TimeInterval {
        let c = components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1_000_000_000_000_000_000
    }
}
