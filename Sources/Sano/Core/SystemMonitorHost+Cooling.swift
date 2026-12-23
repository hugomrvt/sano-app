import Foundation

/// Cooling / fan-control wiring for `SystemMonitorHost`: the public app-facing
/// surface (cooling-rule CRUD, live fan state, capability flags, the thermal
/// acknowledgement gate, and the on-demand boost commands) that `DashboardModel` /
/// the Fan pane reach across the module boundary.
///
/// Every write ultimately routes to the default `DisabledFanBackend`, so these
/// methods are safe to call while control is unavailable: rule edits persist and
/// the engine recomputes desired targets, but no SMC write occurs.
extension SystemMonitorHost {

    // MARK: - Capability

    /// Whether the fan write path can take effect. `false` with the default
    /// disabled backend — the Fan pane must show the "requires a signed build"
    /// banner and keep manual control gated.
    public func fanControlAvailable() async -> Bool {
        let available = await coolingEngine?.controlAvailable ?? false
        if available { Diagnostics.shared.unflag(.fanControlUnavailable) }
        return available
    }

    /// `true` only in a build that embeds the signed privileged helper: the Fan
    /// pane then offers "Enable" instead of the "needs a signed build" notice.
    public nonisolated var fanHelperBundled: Bool {
        #if SANO_SIGNED_HELPER
        true
        #else
        false
        #endif
    }

    /// The user's opt-in to fan control: registers the helper daemon and sends
    /// them to System Settings to approve it. Returns an error message, or `nil`.
    public func enableFanControl() -> String? {
        #if SANO_SIGNED_HELPER
        (fanController as? PrivilegedFanBackend)?.enable()
        #else
        nil
        #endif
    }

    /// Whether the user has acknowledged the thermal/warranty warning. Manual
    /// control + boost stay refused until both this and `fanControlAvailable` hold.
    public func coolingWarningAcknowledged() async -> Bool {
        await coolingEngine?.isAcknowledged ?? false
    }

    /// Record the user's explicit acknowledgement of the thermal/warranty warning.
    public func acknowledgeCoolingWarning() async {
        await coolingEngine?.acknowledgeWarning()
    }

    // MARK: - Live fan state

    /// The current fan readout (RPM / min / max / safe / target / mode). Empty
    /// before bootstrap or on a fanless machine.
    public func fans() async -> [FanInfo] {
        guard let coolingEngine else { return [] }
        return await coolingEngine.fans()
    }

    /// The targets the cooling engine currently wants, keyed by fan id (rendered as
    /// the "engine wants" overlay even while writes no-op). Empty before bootstrap.
    public func desiredFanTargets() async -> [Int: FanTarget] {
        guard let coolingEngine else { return [:] }
        return await coolingEngine.currentDesiredTargets()
    }

    // MARK: - Cooling rules CRUD (forwards to the engine actor)

    public func coolingRules() async -> [CoolingRule] {
        guard let coolingEngine else { return [] }
        return await coolingEngine.allRules()
    }

    public func addCoolingRule(_ rule: CoolingRule) async {
        await coolingEngine?.add(rule)
    }

    public func updateCoolingRule(_ rule: CoolingRule) async {
        await coolingEngine?.update(rule)
    }

    public func deleteCoolingRule(id: UUID) async {
        await coolingEngine?.delete(id: id)
    }

    public func setCoolingRuleEnabled(_ enabled: Bool, id: UUID) async {
        await coolingEngine?.setEnabled(enabled, id: id)
    }

    /// Restore the seeded default cooling rules (replacing the current set).
    public func restoreDefaultCoolingRules() async {
        await coolingEngine?.replaceAll(CoolingRule.defaults())
    }

    // MARK: - On-demand commands (safe no-ops while control is unavailable)

    /// Engage maximum cooling for `duration`. The engine computes the desired
    /// per-fan targets so the UI previews them; the disabled backend no-ops the
    /// write.
    public func maxCool(for duration: TimeInterval = 300) async {
        await coolingEngine?.maxCool(for: duration)
    }

    /// Engage a fixed boost duty (0…100 %) for `duration`.
    public func boostFans(percent: Double, for duration: TimeInterval = 300) async {
        await coolingEngine?.boost(percent: percent, for: duration)
    }

    /// Cancel any active boost / max-cool override and return to rule-driven (or
    /// firmware/auto) control.
    public func clearFanOverride() async {
        await coolingEngine?.clearOverride()
    }
}
