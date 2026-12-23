import Foundation

/// On-demand, defensive network-inspection engine.
///
/// `NetworkInspector` is the actor that will enumerate the Mac's active TCP/UDP
/// sockets (libproc), derive listening ports, group remote endpoints, gather
/// best-effort per-process byte counts (`nettop`), and compute cheap posture
/// signals. It is an `actor` because a future implementation owns mutable
/// cross-scan state (e.g. the previous endpoint set, for "new since last scan"
/// diffing).
///
/// IMPORTANT — this is **EXPENSIVE / on-demand only**. It must NEVER be registered
/// as a periodic `MetricProvider` or driven from `SystemMonitor`'s capture loop.
/// The app reaches it exclusively through `SystemMonitorHost.inspectNetwork(...)`
/// (and the `DashboardModel` passthrough), triggered on pane appear + manual
/// Refresh and gated by the dashboard's `isOnScreen` flag so it does nothing
/// off-screen. This preserves the <1.5% CPU budget and the window-closed baseline.
public actor NetworkInspector {

    /// Reverse-DNS / geo-grouping engine. Held as one instance so its reverse-DNS
    /// (and opt-in geo) caches persist across on-demand scans, keeping repeated
    /// Refreshes cheap. It owns no resources until `endpoints(...)` runs.
    private let endpointResolver = RemoteEndpointResolver()

    /// Public remote IPs observed on the PREVIOUS pass — the cross-scan diff state
    /// that powers the "new external hosts since last refresh" signal. `nil` until
    /// the first pass completes, which suppresses a spurious "everything is new".
    private var previousRemoteIPs: Set<String>?

    public init() {}

    /// Run one full inspection pass and return the bundled snapshot.
    ///
    /// - Parameters:
    ///   - resolveDNS: Reverse-resolve remote IPs via local `getnameinfo`. Local,
    ///     no extra permissions, default ON in the UI.
    ///   - geo: Enrich remote endpoints with geo/ASN metadata. This is the only
    ///     part that may touch the network, so it is strictly OPT-IN (default OFF)
    ///     per R-PRIV; the caller passes the user's toggle state here.
    ///
    /// Composes the full snapshot from the four collectors:
    ///  1. `SocketEnumerator` — the libproc TCP/UDP socket walk (own processes; other
    ///     processes return EPERM and are skipped gracefully) + the LISTEN subset.
    ///  2. `RemoteEndpointResolver` — ESTABLISHED peers grouped per remote IP, with
    ///     local reverse-DNS and (opt-in only) geo/ASN enrichment.
    ///  3. `NetTopReader` — best-effort per-process byte counts via `nettop`; degrades
    ///     to `[]` (section omitted) when unavailable/unparseable, never blocking.
    ///  4. `NetworkSignalBuilder` — cheap, non-alarmist posture signals, fed the
    ///     previous pass's public-IP set for the "new since last scan" diff.
    ///
    /// Real data only: every collector degrades to empty rather than fabricating, so a
    /// no-root / EPERM-limited run simply yields fewer rows.
    public func inspect(resolveDNS: Bool, geo: Bool) async -> NetworkInspectionSnapshot {
        // 1. Local libproc socket walk + the LISTEN subset (needs no permissions for
        //    the user's own processes; foreign processes EPERM out and are skipped).
        let connections = SocketEnumerator.enumerateConnections()
        let listeningPorts = SocketEnumerator.listeningPorts(from: connections)

        // 2. Group ESTABLISHED peers per remote IP (+ local reverse-DNS, opt-in geo).
        let remoteEndpoints = await endpointResolver.endpoints(
            from: connections, resolveDNS: resolveDNS, geo: geo
        )

        // 3. Best-effort top talkers — independent of the socket walk, so it can still
        //    surface even when no owned sockets were visible. Omitted gracefully on
        //    failure.
        let topTalkers = await NetTopReader.read()

        // 4. Posture signals, diffed against the previous pass's public-IP baseline.
        let signals = NetworkSignalBuilder.build(
            connections: connections,
            listeningPorts: listeningPorts,
            remoteEndpoints: remoteEndpoints,
            previousRemoteIPs: previousRemoteIPs,
            geoEnabled: geo
        )

        // Advance the cross-scan baseline to this pass's public remote IPs.
        previousRemoteIPs = Set(remoteEndpoints.filter(\.isPublic).map(\.remoteIP))

        return NetworkInspectionSnapshot(
            timestamp: .now,
            connections: connections,
            listeningPorts: listeningPorts,
            remoteEndpoints: remoteEndpoints,
            topTalkers: topTalkers,
            signals: signals
        )
    }
}
