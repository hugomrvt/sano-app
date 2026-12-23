import Foundation

/// Threshold rule engine. Owns the persisted rule set, evaluates each enabled
/// rule against the live metric stream with **hysteresis** (the condition must
/// hold for `durationSeconds`) and **cooldown** (no re-fire within
/// `cooldownSeconds`), and on a fire captures a `CapturedSnapshot`, persists an
/// `Incident` to the `IncidentStore`, and emits it on an `AsyncStream<Incident>`
/// so the app layer can post a notification and append to the journal.
///
/// Foundation-only by design (lives in `SanoCore`): it never imports
/// `UserNotifications` or SwiftUI. Snapshot capture is injected as a closure so
/// the app/host supplies the on-demand process sample + latest readings without
/// the engine depending on `SystemMonitorHost`.
public actor AlertEngine {

    /// Supplies the system state to embed in an incident when a rule fires.
    /// Injected by the host so the engine stays free of monitor/UI dependencies.
    /// Returns the captured snapshot for `firedAt`.
    public typealias SnapshotCapture = @Sendable (_ firedAt: Date) async -> CapturedSnapshot

    /// Builds the network context for a fired network-watch event: resolves the
    /// offending endpoint into a `NetworkIncidentContext`, including a capture-time
    /// (local-only) reverse-DNS. Injected by the host so the engine stays free of
    /// libproc / DNS dependencies and the watcher's background path does no DNS.
    public typealias NetworkContextCapture = @Sendable (_ event: NetworkEvent) async -> NetworkIncidentContext

    // MARK: Persistence keys
    /// `UserDefaults` key holding the JSON-encoded rule set.
    public static let rulesDefaultsKey = "sano.alerts.rules"
    /// Marks that defaults were already seeded, so deleting every rule does not
    /// resurrect the defaults on next launch.
    private static let seededDefaultsKey = "sano.alerts.seeded"
    /// `UserDefaults` key holding the JSON-encoded network-watch rule set.
    public static let networkRulesDefaultsKey = "sano.alerts.networkRules"
    /// Marks that the network-watch defaults were already seeded.
    private static let seededNetworkDefaultsKey = "sano.alerts.networkSeeded"
    private static let mutesKey = "sano.alerts.mutedUntil"

    // MARK: Stored state
    private var rules: [AlertRule]
    /// The persisted network-watch rule set, evaluated by `ingest(_:)`.
    private var networkRules: [NetworkWatchRule]
    private let store: IncidentStore
    private let capture: SnapshotCapture
    /// `nil` when no network-context builder was injected — `ingest` then no-ops.
    private let networkCapture: NetworkContextCapture?
    private let defaults: UserDefaults

    /// Per-rule evaluation state: when the condition first started holding
    /// (hysteresis) and when the rule last fired (cooldown). Keyed by rule id.
    private var conditionSince: [UUID: Date] = [:]
    private var lastFired: [UUID: Date] = [:]
    private var mutedUntil: [String: Date]

    /// Rolling per-rule, per-metric sample series feeding the derivative /
    /// anomaly / correlation kinds. One reduced value per ingested snapshot,
    /// trimmed to the rule's window. Threshold rules never touch this.
    private var series: [UUID: [MetricKey: [(t: Date, v: Double)]]] = [:]

    /// Per-network-rule cooldown state: when each network-watch rule last fired
    /// (anti-noise grouping of bursty endpoint changes). Keyed by rule id.
    private var lastNetworkFired: [UUID: Date] = [:]
    private struct NetworkProcess: Hashable {
        let ruleID: UUID
        let kind: NetworkWatchKind
        let name: String
    }
    private var networkFires: [NetworkProcess: Date] = [:]
    private var restoredNetworkFires = false

    /// Fan-out of fired incidents to app-layer subscribers (notification + journal).
    private var continuations: [UUID: AsyncStream<Incident>.Continuation] = [:]

    private var feedTask: Task<Void, Never>?

    /// Build the engine. Loads the persisted rule set, seeding the defaults on the
    /// very first run (and only then). `capture` is the host-provided snapshot
    /// builder; `defaults` is injectable for tests.
    public init(store: IncidentStore,
                capture: @escaping SnapshotCapture,
                networkCapture: NetworkContextCapture? = nil,
                defaults: UserDefaults = .standard) {
        self.store = store
        self.capture = capture
        self.networkCapture = networkCapture
        self.defaults = defaults

        if let data = defaults.data(forKey: Self.rulesDefaultsKey) {
            if let loaded = try? JSONDecoder().decode([AlertRule].self, from: data) {
                self.rules = loaded
            } else {
                Diagnostics.shared.report(.alerts, "rule set decode failed — keeping empty set (\(data.count) bytes)")
                self.rules = []
            }
        } else if !defaults.bool(forKey: Self.seededDefaultsKey) {
            self.rules = AlertRule.defaults()
            Self.save(rules, in: defaults, key: Self.rulesDefaultsKey, seededKey: Self.seededDefaultsKey)
        } else {
            self.rules = []
        }

        // Network-watch rules: same seed-once-then-honor-deletes contract as the
        // threshold rules, under their own keys.
        if let data = defaults.data(forKey: Self.networkRulesDefaultsKey) {
            if let loaded = try? JSONDecoder().decode([NetworkWatchRule].self, from: data) {
                self.networkRules = loaded
            } else {
                Diagnostics.shared.report(.alerts, "network rule set decode failed — keeping empty set (\(data.count) bytes)")
                self.networkRules = []
            }
        } else if !defaults.bool(forKey: Self.seededNetworkDefaultsKey) {
            self.networkRules = NetworkWatchRule.defaults()
            Self.save(networkRules, in: defaults, key: Self.networkRulesDefaultsKey, seededKey: Self.seededNetworkDefaultsKey)
        } else {
            self.networkRules = []
        }
        self.mutedUntil = Self.activeMutes(in: defaults, rules: rules, networkRules: networkRules)
    }

    // MARK: Rules CRUD

    /// The current rule set (immutable copies).
    public func allRules() -> [AlertRule] { rules }

    /// Silence banners for an hour. Fires still drive the journal and configured actions.
    public func muteForOneHour(ruleID: UUID, now: Date = .now) {
        guard rules.contains(where: { $0.id == ruleID }) ||
                networkRules.contains(where: { $0.id == ruleID }) else { return }
        mutedUntil = mutedUntil.filter { $0.value > now }
        mutedUntil[ruleID.uuidString] = now.addingTimeInterval(3600)
        defaults.set(mutedUntil, forKey: Self.mutesKey)
    }

    private func isMuted(_ id: UUID, at date: Date) -> Bool {
        mutedUntil[id.uuidString].map { date < $0 } ?? false
    }

    /// Add a new rule and persist.
    public func add(_ rule: AlertRule) {
        rules.append(rule)
        persistRules()
    }

    /// Replace an existing rule (matched by id) and persist. No-op if absent.
    /// Resets that rule's hysteresis timer so an edit re-arms cleanly.
    public func update(_ rule: AlertRule) {
        guard let idx = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[idx] = rule
        conditionSince[rule.id] = nil
        series[rule.id] = nil
        persistRules()
    }

    /// Delete a rule by id and persist, clearing its evaluation state.
    public func delete(id: UUID) {
        rules.removeAll { $0.id == id }
        conditionSince[id] = nil
        lastFired[id] = nil
        series[id] = nil
        persistRules()
    }

    /// Toggle a rule's enabled flag and persist.
    public func setEnabled(_ enabled: Bool, id: UUID) {
        guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[idx].enabled = enabled
        if !enabled {
            conditionSince[id] = nil
            series[id] = nil
        }
        persistRules()
    }

    /// Replace the entire rule set (e.g. a "restore defaults" action) and persist.
    public func replaceAll(_ newRules: [AlertRule]) {
        rules = newRules
        conditionSince.removeAll()
        series.removeAll()
        persistRules()
    }

    // MARK: Network-watch rules CRUD

    /// The current network-watch rule set (immutable copies).
    public func allNetworkRules() -> [NetworkWatchRule] { networkRules }

    public func addNetworkRule(_ rule: NetworkWatchRule) {
        networkRules.append(rule)
        persistNetworkRules()
    }

    /// Replace an existing network rule (matched by id) and persist. No-op if absent.
    public func updateNetworkRule(_ rule: NetworkWatchRule) {
        guard let idx = networkRules.firstIndex(where: { $0.id == rule.id }) else { return }
        networkRules[idx] = rule
        persistNetworkRules()
    }

    public func deleteNetworkRule(id: UUID) {
        networkRules.removeAll { $0.id == id }
        lastNetworkFired[id] = nil
        persistNetworkRules()
    }

    public func setNetworkRuleEnabled(_ enabled: Bool, id: UUID) {
        guard let idx = networkRules.firstIndex(where: { $0.id == id }) else { return }
        networkRules[idx].enabled = enabled
        persistNetworkRules()
    }

    /// Replace the entire network-watch rule set (e.g. "restore defaults") and persist.
    public func replaceAllNetworkRules(_ newRules: [NetworkWatchRule]) {
        networkRules = newRules
        persistNetworkRules()
    }

    // MARK: Network-event ingest

    private static func suppressesNetworkRepeat(lastFire: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastFire) < 24 * 3600
    }

    /// Ingest a batch of `NetworkEvent`s emitted by `NetworkWatcher`, applying the
    /// matching enabled rule's allowlist + cooldown, then — on a fire — building the
    /// capture-time network context, persisting a network `Incident`, and yielding it
    /// to subscribers (notification + journal). Mirrors `fire(rule:…)` for thresholds.
    ///
    /// A no-op when no `networkCapture` builder was injected (the engine then has no
    /// way to resolve the offending endpoint's context).
    public func ingest(_ events: [NetworkEvent], now: Date = .now) async {
        guard !events.isEmpty, let networkCapture else { return }
        if !restoredNetworkFires {
            for incident in await store.all() {
                guard let context = incident.capturedSnapshot.networkContext, !context.processName.isEmpty else { continue }
                let key = NetworkProcess(ruleID: incident.ruleId, kind: context.kind, name: context.processName)
                // Preserve newer fires, including any recorded while awaiting the store.
                networkFires[key] = max(networkFires[key] ?? .distantPast, incident.firedAt)
            }
            restoredNetworkFires = true
        }
        networkFires = networkFires.filter { Self.suppressesNetworkRepeat(lastFire: $0.value, now: now) }
        for event in events {
            guard let rule = networkRules.first(where: { $0.enabled && $0.kind == event.kind })
            else { continue }

            // Allowlist (outbound only): suppress known-good remote hosts / IPs.
            // Exact match on the offending remote IP, tolerating incidental
            // whitespace in user-entered allowlist entries (e.g. " 1.2.3.4 ").
            if rule.kind == .newOutboundPublic, let ip = event.remoteIP,
               rule.allowlist.contains(where: {
                   $0.trimmingCharacters(in: .whitespaces) == ip
               }) {
                continue
            }

            // Cooldown: anti-noise — group bursts into one alert per window.
            if let last = lastNetworkFired[rule.id], now.timeIntervalSince(last) < rule.cooldownSeconds {
                continue
            }
            // ponytail: unnamed processes skip dedup (cooldown only); Clear journal keeps dedup until relaunch.
            if let name = event.listener?.processName ?? event.connection?.processName, !name.isEmpty {
                let key = NetworkProcess(ruleID: rule.id, kind: event.kind, name: name)
                guard networkFires[key] == nil else { continue }
                networkFires[key] = now
            }
            lastNetworkFired[rule.id] = now
            let muted = isMuted(rule.id, at: now)

            let context = await networkCapture(event)
            let snapshot = CapturedSnapshot(timestamp: now, processes: [], readings: [],
                                            networkContext: context)
            let incident = Incident.network(ruleId: rule.id,
                                            ruleName: event.kind.rawValue,
                                            firedAt: now,
                                            snapshot: snapshot)
            await record(incident, bannerMuted: muted)
        }
    }

    // MARK: Incident stream

    /// Subscribe to fired incidents. Each call returns an independent stream.
    public func incidentStream() -> AsyncStream<Incident> {
        let (stream, continuation) = AsyncStream<Incident>.makeStream(of: Incident.self)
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

    // MARK: Live feed

    /// Start consuming a live `ModuleSnapshot` stream, evaluating every enabled
    /// rule on each snapshot. Idempotent — a second call is a no-op while a feed
    /// is already running.
    public func start(feeding stream: AsyncStream<ModuleSnapshot>) {
        guard feedTask == nil else { return }
        feedTask = Task { [weak self] in
            for await snapshot in stream {
                await self?.evaluate(snapshot)
            }
        }
    }

    public func stop() {
        feedTask?.cancel()
        feedTask = nil
    }

    /// Evaluate every enabled rule involving `snapshot.module` — a rule's primary
    /// metric, or the secondary series of a correlation rule (which may live in a
    /// different module than the primary).
    /// Public so a caller can also push individual snapshots (e.g. tests).
    public func evaluate(_ snapshot: ModuleSnapshot, now: Date = .now) async {
        for rule in rules where rule.enabled && involves(rule, module: snapshot.module) {
            await evaluate(rule: rule, in: snapshot, now: now)
        }
    }

    private func involves(_ rule: AlertRule, module: ModuleID) -> Bool {
        rule.metric.module == module
            || (rule.kind == .correlation && rule.secondaryMetric?.module == module)
    }

    private func evaluate(rule: AlertRule, in snapshot: ModuleSnapshot, now: Date) async {
        switch rule.kind {
        case .threshold:   await evaluateThreshold(rule: rule, in: snapshot, now: now)
        case .derivative:  await evaluateDerivative(rule: rule, in: snapshot, now: now)
        case .anomaly:     await evaluateAnomaly(rule: rule, in: snapshot, now: now)
        case .correlation: await evaluateCorrelation(rule: rule, in: snapshot, now: now)
        }
    }

    private func alertSamples(_ metric: MetricKey, in snapshot: ModuleSnapshot) -> [MetricSample] {
        let samples = snapshot.values(metric)
        guard metric == .diskAvailableBytes else { return samples }
        return samples.filter { $0.labels["alertEligible"] != "false" }
    }

    // MARK: Threshold kind

    private func evaluateThreshold(rule: AlertRule, in snapshot: ModuleSnapshot, now: Date) async {
        // A rule matches if ANY series of its metric crosses the threshold (e.g.
        // any SMC sensor over 90 °C, any volume under the free-space floor). Use
        // the worst (max-magnitude) crossing value as the triggering value.
        let samples = alertSamples(rule.metric, in: snapshot)
        guard !samples.isEmpty else {
            // Metric not reported this tick — do not reset hysteresis on a gap.
            return
        }

        let matching = samples.filter { rule.op.matches($0.value, rule.threshold) }
        guard let worst = triggeringSample(matching, op: rule.op) else {
            // Condition not (or no longer) met: clear the hysteresis timer.
            conditionSince[rule.id] = nil
            return
        }
        await gateAndFire(rule: rule, value: worst.value, now: now)
    }

    // MARK: Windowed kinds (derivative / anomaly / correlation)

    /// Fewest window points the anomaly baseline needs before a z-score means
    /// anything. Below this the rule silently observes.
    private static let anomalyMinPoints = 8
    /// Bucket used to timestamp-align the two series of a correlation rule —
    /// modules tick independently, so exact-equality pairing would never match.
    private static let correlationBucketSeconds: TimeInterval = 5
    /// Fewest shared buckets before a Pearson r is judged: any 2 points are
    /// trivially |r| = 1, so a short overlap must observe silently.
    private static let correlationMinSharedPoints = 5

    /// Append one reduced value of `metric` from `snapshot` to the rule's rolling
    /// series and trim the window. Reduction is op-oriented for single-series
    /// evaluation kinds (worst value for the rule's comparison direction) and the
    /// mean for correlation (which tracks overall movement, not extremes).
    private func appendSeries(rule: AlertRule, metric: MetricKey,
                              in snapshot: ModuleSnapshot, now: Date) {
        guard metric.module == snapshot.module else { return }
        let samples = alertSamples(metric, in: snapshot)
        guard let sampledAt = samples.map(\.timestamp).max() else { return }
        // A module fed by several providers republishes the others' last samples with
        // each snapshot: record a reading once, at the time it was actually taken.
        if let last = series[rule.id]?[metric]?.last, sampledAt <= last.t { return }
        let values = samples.map(\.value)
        let reduced: Double
        if rule.kind == .correlation {
            reduced = values.reduce(0, +) / Double(values.count)
        } else {
            switch rule.op {
            case .greaterThan, .greaterThanOrEqual: reduced = values.max() ?? 0
            case .lessThan, .lessThanOrEqual:       reduced = values.min() ?? 0
            }
        }
        var points = series[rule.id]?[metric] ?? []
        points.append((t: sampledAt, v: reduced))
        let cutoff = now.addingTimeInterval(-rule.windowSeconds)
        points.removeAll { $0.t < cutoff }
        series[rule.id, default: [:]][metric] = points
    }

    private func evaluateDerivative(rule: AlertRule, in snapshot: ModuleSnapshot, now: Date) async {
        appendSeries(rule: rule, metric: rule.metric, in: snapshot, now: now)
        guard let points = series[rule.id]?[rule.metric], points.count >= 2,
              let first = points.first, let last = points.last else { return }
        let dt = last.t.timeIntervalSince(first.t)
        guard dt > 0 else { return }
        let ratePerMinute = (last.v - first.v) / dt * 60
        guard rule.op.matches(ratePerMinute, rule.threshold) else {
            conditionSince[rule.id] = nil
            return
        }
        await gateAndFire(rule: rule, value: ratePerMinute, now: now)
    }

    private func evaluateAnomaly(rule: AlertRule, in snapshot: ModuleSnapshot, now: Date) async {
        appendSeries(rule: rule, metric: rule.metric, in: snapshot, now: now)
        guard let points = series[rule.id]?[rule.metric],
              points.count >= Self.anomalyMinPoints,
              let latest = points.last else { return }
        // Baseline over the window EXCLUDING the newest point, so the deviation
        // being judged does not drag its own reference.
        let baseline = points.dropLast().map(\.v)
        let n = Double(baseline.count)
        let mean = baseline.reduce(0, +) / n
        let variance = baseline.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / n
        let std = variance.squareRoot()
        // A flat baseline has no meaningful sigma — never fire on it.
        guard std > 1e-9 else {
            conditionSince[rule.id] = nil
            return
        }
        let zScore = abs(latest.v - mean) / std
        guard rule.op.matches(zScore, rule.threshold) else {
            conditionSince[rule.id] = nil
            return
        }
        await gateAndFire(rule: rule, value: zScore, now: now)
    }

    private func evaluateCorrelation(rule: AlertRule, in snapshot: ModuleSnapshot, now: Date) async {
        guard let secondary = rule.secondaryMetric else { return }
        appendSeries(rule: rule, metric: rule.metric, in: snapshot, now: now)
        appendSeries(rule: rule, metric: secondary, in: snapshot, now: now)
        guard let primary = series[rule.id]?[rule.metric],
              let other = series[rule.id]?[secondary] else { return }
        let bucketedPrimary = Self.bucketed(primary)
        let bucketedOther = Self.bucketed(other)
        let shared = Set(bucketedPrimary.keys).intersection(bucketedOther.keys).count
        guard shared >= Self.correlationMinSharedPoints else { return }
        let r = PearsonCorrelation.correlate(bucketedPrimary, bucketedOther)
        // Not enough overlap / flat series → undefined, observe silently (a gap,
        // not a "condition cleared").
        guard let r else { return }
        guard rule.op.matches(r, rule.threshold) else {
            conditionSince[rule.id] = nil
            return
        }
        await gateAndFire(rule: rule, value: r, now: now)
    }

    /// Snap a series to `correlationBucketSeconds` buckets (last write wins) so
    /// two independently-ticking modules share timestamps to pair on.
    private static func bucketed(_ points: [(t: Date, v: Double)]) -> [Date: Double] {
        var out: [Date: Double] = [:]
        for point in points {
            let bucket = (point.t.timeIntervalSince1970 / correlationBucketSeconds).rounded(.down)
                * correlationBucketSeconds
            out[Date(timeIntervalSince1970: bucket)] = point.v
        }
        return out
    }

    // MARK: Shared hysteresis + cooldown gate

    /// The common tail of every kind: hold `durationSeconds` (hysteresis), then
    /// respect `cooldownSeconds`, then fire with `value` as the triggering value.
    private func gateAndFire(rule: AlertRule, value: Double, now: Date) async {
        // Hysteresis: start (or continue) the holding window.
        let since = conditionSince[rule.id] ?? now
        if conditionSince[rule.id] == nil { conditionSince[rule.id] = now }
        guard now.timeIntervalSince(since) >= rule.durationSeconds else { return }

        // Cooldown: suppress re-fire within the window.
        if let last = lastFired[rule.id], now.timeIntervalSince(last) < rule.cooldownSeconds {
            return
        }

        await fire(rule: rule, value: value, now: now)
    }

    /// Pick the most severe crossing sample for the operator: the maximum value
    /// for `>`/`>=`, the minimum for `<`/`<=`.
    private func triggeringSample(_ samples: [MetricSample], op: AlertOperator) -> MetricSample? {
        switch op {
        case .greaterThan, .greaterThanOrEqual:
            samples.max { $0.value < $1.value }
        case .lessThan, .lessThanOrEqual:
            samples.min { $0.value < $1.value }
        }
    }

    private func fire(rule: AlertRule, value: Double, now: Date) async {
        lastFired[rule.id] = now
        // Re-arm hysteresis so the next fire requires a fresh hold (post-cooldown).
        conditionSince[rule.id] = nil

        let muted = isMuted(rule.id, at: now)
        let snapshot = await capture(now)
        let incident = Incident(
            ruleId: rule.id,
            ruleName: rule.name,
            metric: rule.metric,
            op: rule.op,
            threshold: rule.threshold,
            firedAt: now,
            triggeringValue: value,
            capturedSnapshot: snapshot,
            kind: rule.kind
        )
        await record(incident, bannerMuted: muted)

        // Opt-in side effect (R-SCRIPT): fire-and-forget so a slow webhook or
        // script never stalls rule evaluation. The runner logs its own failures.
        if let action = rule.action {
            Task.detached { await AlertActionRunner.run(incident, action: action) }
        }
    }

    // MARK: Persistence

    private func record(_ incident: Incident, bannerMuted: Bool) async {
        await store.record(incident)
        var liveIncident = incident
        liveIncident.bannerMuted = bannerMuted
        for continuation in continuations.values { continuation.yield(liveIncident) }
    }

    private static func activeMutes(in defaults: UserDefaults, rules: [AlertRule],
                                    networkRules: [NetworkWatchRule]) -> [String: Date] {
        guard let stored = defaults.dictionary(forKey: mutesKey) as? [String: Date], !stored.isEmpty else { return [:] }
        let ids = Set(rules.map(\.id.uuidString) + networkRules.map(\.id.uuidString))
        let now = Date.now
        let active = stored.filter { ids.contains($0.key) && $0.value > now }
        if active.count != stored.count { defaults.set(active, forKey: mutesKey) }
        return active
    }

    private func persistRules() {
        mutedUntil = Self.activeMutes(in: defaults, rules: rules, networkRules: networkRules)
        Self.save(rules, in: defaults, key: Self.rulesDefaultsKey, seededKey: Self.seededDefaultsKey)
    }

    private func persistNetworkRules() {
        mutedUntil = Self.activeMutes(in: defaults, rules: rules, networkRules: networkRules)
        Self.save(networkRules, in: defaults, key: Self.networkRulesDefaultsKey, seededKey: Self.seededNetworkDefaultsKey)
    }

    private static func save(_ rules: some Encodable, in defaults: UserDefaults, key: String, seededKey: String) {
        guard let data = try? JSONEncoder().encode(rules) else {
            Diagnostics.shared.report(.alerts, "\(key) encode failed — changes not persisted")
            return
        }
        defaults.set(data, forKey: key)
        defaults.set(true, forKey: seededKey)
    }
}
