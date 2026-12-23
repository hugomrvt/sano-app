import Foundation

/// Cooling rule engine — the fan-control counterpart of `AlertEngine`.
///
/// Owns the persisted `CoolingRule` set, is fed the live `ModuleSnapshot` stream,
/// evaluates each enabled rule with **hysteresis** (the condition must hold for
/// `hysteresisSeconds` before it engages, and hold cleared for the same window
/// before it disengages), computes the desired fan target, and drives the injected
/// `FanController`. While the controller is the default `DisabledFanBackend` every
/// computed write is a safe no-op — the engine still runs end-to-end so the UI
/// shows real desired targets and live fan state.
///
/// Foundation-only by design (lives in `SanoCore`): no SwiftUI / UserNotifications.
///
/// `actor` for the same reasons as `AlertEngine`: a single serial domain owns the
/// rule set, the per-rule engage state, and the controller calls.
public actor CoolingRuleEngine {

    // MARK: Persistence keys
    public static let rulesDefaultsKey = "sano.cooling.rules"
    private static let seededDefaultsKey = "sano.cooling.seeded"
    /// Persists the user's explicit acknowledgement of the thermal/warranty
    /// warning. Manual control + on-demand boost stay refused until this is set
    /// (belt-and-braces alongside `controlAvailable`).
    private static let acknowledgedKey = "sano.cooling.warningAcknowledged"

    // MARK: Stored state
    private var rules: [CoolingRule]
    private var enabledRules: [CoolingRule]
    private let controller: FanController
    private let defaults: UserDefaults

    /// Whether the user has acknowledged the thermal/warranty warning this install.
    private var warningAcknowledged: Bool
    // Reconcile inherited manual mode on first unlock and outstanding writes before going idle.
    private var needsAutoCheck: Bool

    /// Per-rule hysteresis: when the condition first started holding, and the last
    /// engaged/disengaged decision. Keyed by rule id.
    private var conditionSince: [UUID: Date] = [:]
    private var engaged: Set<UUID> = []

    /// The most recent desired targets the engine computed (one per driven fan),
    /// for the UI to render the "engine wants" overlay even while writes no-op.
    private var desiredTargets: [Int: FanTarget] = [:]

    /// An active on-demand override (max-cool / boost) and when it expires. While
    /// set it wins over every rule. `nil` ⇒ rules drive.
    private var override: (target: Double, percent: Bool, until: Date)?

    private var feedTask: Task<Void, Never>?

    /// Throttle for the SMC fan readout so a `.sensors` tick does not trigger a fresh
    /// ~14-syscall fan walk every time. Fan RPM moves slowly; refreshing every few
    /// seconds is plenty and removes a second SMC hammer on the background path.
    private typealias FanRead = (tick: Date, at: ContinuousClock.Instant, task: Task<[FanInfo], Never>)
    private var fanRead: FanRead?
    private static let fanReadInterval: TimeInterval = 4

    public init(controller: FanController,
                defaults: UserDefaults = .standard) {
        self.controller = controller
        self.defaults = defaults
        self.warningAcknowledged = defaults.bool(forKey: Self.acknowledgedKey)
        self.needsAutoCheck = warningAcknowledged

        if let data = defaults.data(forKey: Self.rulesDefaultsKey) {
            if let loaded = try? JSONDecoder().decode([CoolingRule].self, from: data) {
                self.rules = loaded
            } else {
                Diagnostics.shared.report(.cooling, "rule set decode failed — keeping empty set (\(data.count) bytes)")
                self.rules = []
            }
        } else if !defaults.bool(forKey: Self.seededDefaultsKey) {
            self.rules = CoolingRule.defaults()
        } else {
            self.rules = []
        }

        enabledRules = rules.filter(\.enabled)
        if !controller.controlAvailable {
            Diagnostics.shared.flag(.fanControlUnavailable)
        }
    }

    // MARK: Capability / acknowledgement

    /// Whether the controller can actually take effect (false for the disabled
    /// backend). The UI gates manual control on this AND `isAcknowledged`.
    public var controlAvailable: Bool { controller.controlAvailable }

    public var isAcknowledged: Bool { warningAcknowledged }

    /// Record the user's acknowledgement of the thermal/warranty warning.
    public func acknowledgeWarning() {
        warningAcknowledged = true
        needsAutoCheck = true
        defaults.set(true, forKey: Self.acknowledgedKey)
    }

    // MARK: Rules CRUD (mirrors AlertEngine)

    public func allRules() -> [CoolingRule] { rules }

    public func add(_ rule: CoolingRule) {
        rules.append(rule)
        persistRules()
    }

    public func update(_ rule: CoolingRule) {
        guard let idx = rules.firstIndex(where: { $0.id == rule.id }) else { return }
        rules[idx] = rule
        conditionSince[rule.id] = nil
        engaged.remove(rule.id)
        persistRules()
    }

    public func delete(id: UUID) {
        rules.removeAll { $0.id == id }
        conditionSince[id] = nil
        engaged.remove(id)
        persistRules()
    }

    public func setEnabled(_ enabled: Bool, id: UUID) {
        guard let idx = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[idx].enabled = enabled
        if !enabled { conditionSince[id] = nil; engaged.remove(id) }
        persistRules()
    }

    public func replaceAll(_ newRules: [CoolingRule]) {
        rules = newRules
        conditionSince.removeAll()
        engaged.removeAll()
        persistRules()
    }

    // MARK: Live fan state (for the app)

    /// Also refresh on demand while the engine is idle and the Fan pane is visible.
    public func fans() async -> [FanInfo] {
        await readFans(at: .now).task.value
    }

    private func readFans(at now: Date) -> FanRead {
        if let fanRead, (0..<Self.fanReadInterval).contains(now.timeIntervalSince(fanRead.tick)) {
            return fanRead
        }
        let read: FanRead = (now, .now, Task { [controller] in await controller.readFans() })
        fanRead = read
        return read
    }

    /// The desired targets the engine currently wants (engine-computed, possibly
    /// no-op'd by a disabled controller). Keyed by fan id.
    public func currentDesiredTargets() -> [Int: FanTarget] { desiredTargets }

    // MARK: On-demand commands

    /// Engage maximum cooling on every fan for `duration` (clamped to each fan's
    /// max). Refused (no-op) while control is unavailable or unacknowledged — the
    /// engine computes the desired targets so the UI can preview them, but the
    /// controller no-ops the write.
    public func maxCool(for duration: TimeInterval = 300) async {
        override = (target: 100, percent: true, until: Date.now.addingTimeInterval(duration))
        await applyDesired(now: .now)
    }

    /// Engage a fixed boost duty (0…100 %) on every fan for `duration`.
    public func boost(percent: Double, for duration: TimeInterval = 300) async {
        override = (target: percent, percent: true, until: Date.now.addingTimeInterval(duration))
        await applyDesired(now: .now)
    }

    /// Cancel any active override and return to rule-driven (or auto) control.
    public func clearOverride() async {
        override = nil
        do {
            try await controller.setAuto()
        } catch {
            // Expected refusal while the disabled backend is in place; a signed
            // helper failing here is a real fault worth surfacing.
            if controller.controlAvailable {
                Diagnostics.shared.report(.cooling, "setAuto failed", error: error)
            }
        }
        await applyDesired(now: .now)
    }

    // MARK: Live feed (mirrors AlertEngine)

    /// Start consuming a live `ModuleSnapshot` stream. Idempotent.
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

    /// Only read fans or query the helper when there is control work to do.
    public func evaluate(_ snapshot: ModuleSnapshot, now: Date = .now) async {
        for rule in enabledRules where rule.metric.module == snapshot.module {
            updateEngagement(rule: rule, in: snapshot, now: now)
        }
        guard override != nil || !engaged.isEmpty || !desiredTargets.isEmpty
                || (snapshot.module == .sensors && (needsAutoCheck || (warningAcknowledged && !enabledRules.isEmpty))) else { return }

        await applyDesired(now: now)
    }

    /// Update one rule's engaged/disengaged state with hysteresis. Only acts on a
    /// snapshot of the rule's own module; a gap (metric not reported) does not
    /// flip the state.
    private func updateEngagement(rule: CoolingRule, in snapshot: ModuleSnapshot, now: Date) {
        let samples = snapshot.values(rule.metric).filter { s in
            rule.sensorKey == nil || s.labels["key"] == rule.sensorKey
        }
        guard !samples.isEmpty else { return }   // gap: hold current state

        // Worst (hottest / highest) series drives the rule.
        let worst = samples.map(\.value).max() ?? 0
        let conditionMet = worst >= rule.tempThreshold

        if conditionMet {
            let since = conditionSince[rule.id] ?? now
            if conditionSince[rule.id] == nil { conditionSince[rule.id] = now }
            if now.timeIntervalSince(since) >= rule.hysteresisSeconds {
                engaged.insert(rule.id)
            }
        } else {
            // Condition cleared: require the same hold before disengaging, reusing
            // the timer slot to debounce the falling edge too.
            let since = conditionSince[rule.id] ?? now
            if conditionSince[rule.id] == nil { conditionSince[rule.id] = now }
            if now.timeIntervalSince(since) >= rule.hysteresisSeconds {
                engaged.remove(rule.id)
                conditionSince[rule.id] = nil
            }
        }
        // Reset the timer when the condition matches the engaged state, so the next
        // edge starts a fresh hold.
        if engaged.contains(rule.id) == conditionMet {
            conditionSince[rule.id] = nil
        }
    }

    /// The last command sent per fan (`rpm == nil` ⇒ "back to auto") and when.
    private var lastCommand: [Int: (rpm: Double?, at: Date, completedAt: ContinuousClock.Instant?)] = [:]

    /// Whether this exact command already went to the fan within the readout
    /// refresh window. The cached readout cannot confirm it yet, so resending on
    /// every snapshot would only hammer the helper — and if the SMC ignores the
    /// write, this caps the retries at one per window instead of one per snapshot.
    private func writePendingOrRecent(_ rpm: Double?, to fanID: Int, now: Date) -> Bool {
        guard let last = lastCommand[fanID] else { return false }
        return last.completedAt == nil || (last.rpm == rpm && abs(now.timeIntervalSince(last.at)) < Self.fanReadInterval)
    }

    /// Compute the desired target per fan (override > engaged rules > auto) and ask
    /// the controller to apply it. Every `setTarget` no-ops while control is
    /// unavailable; we still record `desiredTargets` for the UI.
    private func applyDesired(now: Date) async {
        let read = readFans(at: now)
        let fans = await read.task.value

        // Expire a lapsed override.
        if let ov = override, now >= ov.until { override = nil }

        var newDesired: [Int: FanTarget] = [:]
        // A real write needs BOTH a live backend and the user's acknowledgement of
        // the thermal warning; until then targets are recorded for preview only.
        let canWrite = warningAcknowledged && controller.controlAvailable
        // The loop re-arms this for any pending or manual fan, even without write access.
        needsAutoCheck = fans.isEmpty && !lastCommand.isEmpty

        for fan in fans {
            let desiredRPM: Double?

            if let ov = override {
                desiredRPM = ov.percent ? fan.rpm(forPercent: ov.target) : fan.clamp(ov.target)
            } else {
                desiredRPM = ruleDrivenRPM(forFan: fan)
            }

            guard let rpm = desiredRPM else {
                // Nothing drives this fan any more: hand it back to firmware
                // control, or it would stay pinned at its last manual target.
                if fan.mode == .auto, let completedAt = lastCommand[fan.id]?.completedAt, read.at > completedAt {
                    lastCommand[fan.id] = nil
                }
                guard lastCommand[fan.id] != nil || (warningAcknowledged && fan.mode == .manual) else { continue }
                needsAutoCheck = true
                if canWrite, !writePendingOrRecent(nil, to: fan.id, now: now) {
                    lastCommand[fan.id] = (nil, now, nil)
                    do { try await controller.setAuto(fanID: fan.id) }
                    catch { Diagnostics.shared.report(.cooling, "setAuto(\(fan.id)) failed", error: error) }
                    lastCommand[fan.id]?.completedAt = .now
                }
                continue
            }
            let target = controller.clampedTarget(rpm, for: fan)
            newDesired[fan.id] = target

            // Every snapshot of every module lands here: write only when the SMC
            // is not already holding this target (the readout is the truth, so a
            // firmware reset — e.g. after sleep — is re-applied on its own).
            let alreadyHeld = fan.mode == .manual
                && fan.targetRPM.map { abs($0 - target.rpm) < 1 } == true
            guard canWrite, !alreadyHeld, !writePendingOrRecent(target.rpm, to: fan.id, now: now) else { continue }
            lastCommand[fan.id] = (target.rpm, now, nil)
            do {
                try await controller.setTarget(target, for: fan)
            } catch {
                Diagnostics.shared.report(.cooling, "setTarget(\(fan.id)) failed", error: error)
            }
            lastCommand[fan.id]?.completedAt = .now
        }

        desiredTargets = newDesired
    }

    /// Resolve the desired RPM for one fan from the engaged rules: the highest
    /// duty wins (cooling is fail-safe upward). `nil` ⇒ no engaged rule drives it.
    private func ruleDrivenRPM(forFan fan: FanInfo) -> Double? {
        var best: Double?
        for rule in enabledRules where engaged.contains(rule.id) {
            guard rule.fanID == nil || rule.fanID == fan.id else { continue }
            let rpm: Double
            if let explicit = rule.fanTargetRPM {
                rpm = fan.clamp(explicit)
            } else {
                rpm = fan.rpm(forPercent: rule.fanTargetPercent)
            }
            best = max(best ?? rpm, rpm)
        }
        return best
    }

    // MARK: Persistence

    private func persistRules() {
        enabledRules = rules.filter(\.enabled)
        defaults.set(true, forKey: Self.seededDefaultsKey)
        guard let data = try? JSONEncoder().encode(rules) else {
            Diagnostics.shared.report(.cooling, "rule set encode failed — changes not persisted")
            return
        }
        defaults.set(data, forKey: Self.rulesDefaultsKey)
    }
}
