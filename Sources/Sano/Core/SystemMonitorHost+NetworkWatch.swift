import Foundation

/// Network-watch wiring for `SystemMonitorHost`: the capture-time network-context
/// builder handed to the `AlertEngine`, and the app-facing network-rule CRUD that
/// `DashboardModel` / the Alerts pane reach across the module boundary. Kept separate
/// from `+Alerts` so the network-watcher surface is isolated.
extension SystemMonitorHost {

    /// Build the `NetworkContextCapture` closure the engine calls when a network-watch
    /// rule fires. It projects the offending `NetworkEvent` (listener or connection)
    /// into a `NetworkIncidentContext`. Reverse-DNS is resolved here, at capture time
    /// only, locally — NEVER in the watcher's background scan path.
    ///
    /// The returned closure is `@Sendable` and captures a single long-lived
    /// `IncidentReverseDNSResolver` (an `actor`, hence `Sendable`) so its per-IP PTR
    /// cache persists across fires for the app's lifetime; `makeNetworkCapture()` is
    /// called exactly once at bootstrap. The resolver does its bounded, local
    /// `getnameinfo` off the engine actor, so handing the closure to the engine stays
    /// safe.
    static func makeNetworkCapture() -> AlertEngine.NetworkContextCapture {
        let reverseDNS = IncidentReverseDNSResolver()
        return { event in
            switch event.kind {
            case .newListener:
                let l = event.listener
                return NetworkIncidentContext(
                    kind: .newListener,
                    processName: l?.processName ?? "",
                    pid: l?.pid ?? 0,
                    proto: l?.proto ?? .tcp,
                    localAddress: l?.boundToNonLoopback == true ? "0.0.0.0" : "127.0.0.1",
                    localPort: l?.port ?? 0,
                    remoteAddress: nil,
                    remotePort: nil,
                    // Listeners have no remote peer to resolve.
                    reverseDNS: nil,
                    firstSeen: event.firstSeen
                )

            case .newOutboundPublic:
                let c = event.connection
                let remoteAddress = c?.remoteAddr ?? event.remoteIP
                // Capture-time, local-only reverse-DNS of THIS offending endpoint —
                // one bounded `getnameinfo`, cached per IP, off the engine actor. The
                // background watcher itself does no DNS; degrades to `nil` on no PTR /
                // timeout so the journal & notification still render the bare IP.
                let host = await reverseDNS.resolve(remoteAddress)
                return NetworkIncidentContext(
                    kind: .newOutboundPublic,
                    processName: c?.processName ?? "",
                    pid: c?.pid ?? 0,
                    proto: c?.proto ?? .tcp,
                    localAddress: c?.localAddr ?? "",
                    localPort: c?.localPort ?? 0,
                    remoteAddress: remoteAddress,
                    remotePort: c?.remotePort,
                    reverseDNS: host,
                    firstSeen: event.firstSeen
                )
            }
        }
    }

    // MARK: - App-facing network-rule CRUD (forwards to the engine actor)

    /// The current network-watch rule set, or `[]` before bootstrap.
    public func networkRules() async -> [NetworkWatchRule] {
        guard let alertEngine else { return [] }
        return await alertEngine.allNetworkRules()
    }

    public func addNetworkRule(_ rule: NetworkWatchRule) async {
        await alertEngine?.addNetworkRule(rule)
    }

    public func updateNetworkRule(_ rule: NetworkWatchRule) async {
        await alertEngine?.updateNetworkRule(rule)
    }

    public func deleteNetworkRule(id: UUID) async {
        await alertEngine?.deleteNetworkRule(id: id)
    }

    public func setNetworkRuleEnabled(_ enabled: Bool, id: UUID) async {
        await alertEngine?.setNetworkRuleEnabled(enabled, id: id)
    }

    /// Restore the seeded default network-watch rules (replacing the current set).
    public func restoreDefaultNetworkRules() async {
        await alertEngine?.replaceAllNetworkRules(NetworkWatchRule.defaults())
    }
}
