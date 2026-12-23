import SwiftUI
import SanoCore

// MARK: - Surface contract

/// The narrow, app-facing fan-control API the pane needs, mirroring
/// `SystemMonitorHost`'s cooling surface. Declared as a protocol so the pane
/// stays decoupled from the host/engine concretely and remains testable with a
/// stub, while the integrator binds it to the real `SystemMonitorHost` (or a
/// `DashboardModel` forward) without this file importing the engine.
///
/// `@MainActor` because the pane only ever calls it from the main-actor SwiftUI
/// graph; the methods are `async` because they hop to the `CoolingRuleEngine`
/// actor.
@MainActor
protocol FanControlSurface: AnyObject {
    /// Whether the SMC write path can actually take effect. `false` for the
    /// default disabled backend → the banner shows and writes are gated.
    func controlAvailable() async -> Bool
    /// Whether this build embeds the signed helper, i.e. control can be enabled.
    var helperBundled: Bool { get }
    /// The user's opt-in: install the helper. Returns an error message, or `nil`.
    func enableControl() async -> String?
    /// Whether the user has acknowledged the thermal/warranty warning.
    func warningAcknowledged() async -> Bool
    /// Record the user's explicit acknowledgement.
    func acknowledgeWarning() async

    /// Live per-fan state (RPM / envelope / safe floor / mode). `[]` on a
    /// fanless machine or before bootstrap.
    func fans() async -> [FanInfo]
    /// Targets the engine currently *wants*, keyed by fan id — rendered as the
    /// non-commanding "engine wants" overlay even while writes no-op.
    func desiredTargets() async -> [Int: FanTarget]

    /// The persisted cooling-rule set.
    func rules() async -> [CoolingRule]
    func addRule(_ rule: CoolingRule) async
    func updateRule(_ rule: CoolingRule) async
    func deleteRule(id: UUID) async
    func setRuleEnabled(_ enabled: Bool, id: UUID) async
    func restoreDefaultRules() async

    /// On-demand cooling (safe no-ops while control is unavailable; the engine
    /// still records desired targets for the preview overlay).
    func maxCool() async
    func boost(percent: Double) async
    func clearOverride() async
}

/// Concrete `FanControlSurface` over `SystemMonitorHost`'s public cooling API
/// (`SystemMonitorHost+Cooling.swift`). The integrator injects an instance of
/// this at the scene root. It touches ONLY the public surface — no engine import,
/// no private state — so it stays valid against the disabled backend.
@MainActor
final class HostFanControlSurface: FanControlSurface {
    private let host: SystemMonitorHost

    init(host: SystemMonitorHost) { self.host = host }

    func controlAvailable() async -> Bool { await host.fanControlAvailable() }
    var helperBundled: Bool { host.fanHelperBundled }
    func enableControl() async -> String? { host.enableFanControl() }
    func warningAcknowledged() async -> Bool { await host.coolingWarningAcknowledged() }
    func acknowledgeWarning() async { await host.acknowledgeCoolingWarning() }

    func fans() async -> [FanInfo] { await host.fans() }
    func desiredTargets() async -> [Int: FanTarget] { await host.desiredFanTargets() }

    func rules() async -> [CoolingRule] { await host.coolingRules() }
    func addRule(_ rule: CoolingRule) async { await host.addCoolingRule(rule) }
    func updateRule(_ rule: CoolingRule) async { await host.updateCoolingRule(rule) }
    func deleteRule(id: UUID) async { await host.deleteCoolingRule(id: id) }
    func setRuleEnabled(_ enabled: Bool, id: UUID) async { await host.setCoolingRuleEnabled(enabled, id: id) }
    func restoreDefaultRules() async { await host.restoreDefaultCoolingRules() }

    func maxCool() async { await host.maxCool(for: FanControlPane.overrideDuration) }
    func boost(percent: Double) async { await host.boostFans(percent: percent, for: FanControlPane.overrideDuration) }
    func clearOverride() async { await host.clearFanOverride() }
}

/// Safe environment default: no fans, no rules, control unavailable, warning not
/// acknowledged. Keeps previews and any unattached view rendering the empty +
/// banner states without crashing before the integrator injects the real one.
@MainActor
final class EmptyFanControlSurface: FanControlSurface {
    func controlAvailable() async -> Bool { false }
    var helperBundled: Bool { false }
    func enableControl() async -> String? { nil }
    func warningAcknowledged() async -> Bool { false }
    func acknowledgeWarning() async {}
    func fans() async -> [FanInfo] { [] }
    func desiredTargets() async -> [Int: FanTarget] { [:] }
    func rules() async -> [CoolingRule] { [] }
    func addRule(_ rule: CoolingRule) async {}
    func updateRule(_ rule: CoolingRule) async {}
    func deleteRule(id: UUID) async {}
    func setRuleEnabled(_ enabled: Bool, id: UUID) async {}
    func restoreDefaultRules() async {}
    func maxCool() async {}
    func boost(percent: Double) async {}
    func clearOverride() async {}
}

private struct FanControlEnvironmentKey: EnvironmentKey {
    static var defaultValue: any FanControlSurface {
        MainActor.assumeIsolated { EmptyFanControlSurface() }
    }
}

extension EnvironmentValues {
    /// The fan-control surface the pane drives. Read with
    /// `@Environment(\.fanControl)`; the integrator injects a
    /// `HostFanControlSurface` at the scene root.
    var fanControl: any FanControlSurface {
        get { self[FanControlEnvironmentKey.self] }
        set { self[FanControlEnvironmentKey.self] = newValue }
    }
}

extension View {
    /// Inject a `FanControlSurface` into the environment subtree.
    func fanControl(_ surface: any FanControlSurface) -> some View {
        environment(\.fanControl, surface)
    }
}
