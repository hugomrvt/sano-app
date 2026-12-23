import Foundation

/// Computes the cheap, advisory "security posture" flags for a network inspection
/// pass. Pure and stateless: it derives `[SecuritySignal]` from already-collected
/// snapshot pieces plus the previous pass's remote-IP set (the cross-scan diff
/// state, which the `NetworkInspector` actor owns and passes in).
///
/// Design intent — DEFENSIVE and **non-alarmist**:
/// - Signals describe posture, they do not accuse. Wording stays neutral and asks
///   the user to verify rather than implying compromise.
/// - Normal activity (outbound browsing to public hosts) is surfaced as `.info`,
///   not a warning. Only genuinely "verify this" conditions (a listener reachable
///   off-device) reach `.warning`. Nothing here is `.critical` on its own — there
///   is no cheap signal that justifies that on the user's own machine.
///
/// Localization note: signal `title`/`detail` are data-driven (they embed live
/// counts and host names) and are produced here in English. The localized Loc
/// keys cover the section's static chrome (header / empty state); per-signal text
/// is dynamic by nature. Keeping it here avoids reaching the localization
/// environment from a `SanoCore` actor.
public enum NetworkSignalBuilder {

    /// Ports we consider "expected" for outbound traffic. A public, established TCP
    /// connection to anything outside this set is flagged as an uncommon-port
    /// connection (a weak exfiltration tell). Intentionally broad to stay quiet.
    private static let commonPorts: Set<Int> = [
        20, 21, 22, 25, 53, 67, 68, 80, 110, 123, 143, 443,
        465, 546, 547, 587, 853, 990, 993, 995, 1900,
        3478, 3479, 5222, 5223, 5228, 5353, 8080, 8443
    ]

    /// How many example hosts/ports to enumerate inline before collapsing to a
    /// "+N more" tail, so details stay concise.
    private static let exampleLimit = 4

    /// Build the posture signals for one snapshot.
    ///
    /// - Parameters:
    ///   - connections: all enumerated sockets (used for uncommon-port detection).
    ///   - listeningPorts: sockets in `LISTEN` state.
    ///   - remoteEndpoints: ESTABLISHED connections grouped by remote IP.
    ///   - previousRemoteIPs: the set of public remote IPs seen on the PREVIOUS
    ///     pass, or `nil` on the first pass. When `nil`, the "new since last scan"
    ///     diff is suppressed (everything would spuriously read as new).
    ///   - geoEnabled: whether opt-in geo/ASN enrichment was on; the distinct
    ///     countries/networks signal is only computed when it is.
    /// - Returns: signals sorted worst-severity first.
    public static func build(
        connections: [NetConnection],
        listeningPorts: [ListeningPort],
        remoteEndpoints: [RemoteEndpoint],
        previousRemoteIPs: Set<String>?,
        geoEnabled: Bool
    ) -> [SecuritySignal] {
        var signals: [SecuritySignal] = []

        if let s = nonLoopbackListenerSignal(listeningPorts) { signals.append(s) }
        if let s = publicOutboundSignal(remoteEndpoints) { signals.append(s) }
        if let s = newEndpointSignal(remoteEndpoints, previous: previousRemoteIPs) { signals.append(s) }
        if let s = uncommonPortSignal(connections, remoteEndpoints) { signals.append(s) }
        if geoEnabled, let s = distinctGeoSignal(remoteEndpoints) { signals.append(s) }

        // Worst-first; SecuritySignal has no stable secondary key, so keep the
        // insertion order within a severity bucket via a stable sort.
        return signals.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.severity != rhs.element.severity {
                    return lhs.element.severity > rhs.element.severity
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    // MARK: - Individual signals

    /// Listeners bound to a non-loopback address are reachable from the local
    /// network (or beyond) — the classic "is this a backdoor?" check. `.warning`.
    private static func nonLoopbackListenerSignal(_ ports: [ListeningPort]) -> SecuritySignal? {
        let exposed = ports.filter(\.boundToNonLoopback)
        guard !exposed.isEmpty else { return nil }

        // De-dup the inline examples by process + port for readable detail text.
        let examples = exposed
            .map { "\($0.processName) :\($0.port)/\($0.proto.displayName)" }
            .reduced(to: exampleLimit)

        let detail = "\(exposed.count) listener\(plural(exposed.count)) reachable off this device: "
            + examples
            + ". Verify each is something you intentionally run."

        return SecuritySignal(
            title: "Listeners reachable off-device",
            detail: detail,
            severity: .warning
        )
    }

    /// Established outbound connections to public (routable) hosts. This is normal
    /// for everyday use, so it is purely informational `.info`.
    private static func publicOutboundSignal(_ endpoints: [RemoteEndpoint]) -> SecuritySignal? {
        let publicEndpoints = endpoints.filter(\.isPublic)
        guard !publicEndpoints.isEmpty else { return nil }

        let connectionCount = publicEndpoints.reduce(0) { $0 + max($1.connectionCount, 1) }
        let detail = "\(connectionCount) active connection\(plural(connectionCount)) to "
            + "\(publicEndpoints.count) external host\(plural(publicEndpoints.count))."

        return SecuritySignal(
            title: "Outbound to public hosts",
            detail: detail,
            severity: .info
        )
    }

    /// Public remote hosts seen now but not on the previous pass. Suppressed on the
    /// first pass (no baseline). `.info` — new is not the same as bad.
    private static func newEndpointSignal(_ endpoints: [RemoteEndpoint],
                                          previous: Set<String>?) -> SecuritySignal? {
        let newHosts = endpoints.filter { endpoint in
            // `?? true` makes a nil baseline (first pass) report "already seen",
            // so nothing is spuriously flagged as new.
            endpoint.isPublic && !(previous?.contains(endpoint.remoteIP) ?? true)
        }
        guard !newHosts.isEmpty else { return nil }

        let labels = newHosts.map { $0.reverseDNS ?? $0.remoteIP }.reduced(to: exampleLimit)
        let detail = "\(newHosts.count) external host\(plural(newHosts.count)) since the last refresh: "
            + labels + "."

        return SecuritySignal(
            title: "New external hosts",
            detail: detail,
            severity: .info
        )
    }

    /// Public, established TCP connections on ports outside the common set — a weak
    /// signal that can accompany exfiltration or non-standard services. `.info`.
    private static func uncommonPortSignal(_ connections: [NetConnection],
                                           _ endpoints: [RemoteEndpoint]) -> SecuritySignal? {
        let publicIPs = Set(endpoints.filter(\.isPublic).map(\.remoteIP))
        guard !publicIPs.isEmpty else { return nil }

        let uncommon = connections.filter { c in
            c.proto == .tcp
                && c.state == .established
                && publicIPs.contains(c.remoteAddr)
                && c.remotePort > 0
                && !commonPorts.contains(c.remotePort)
        }
        guard !uncommon.isEmpty else { return nil }

        let ports = Set(uncommon.map(\.remotePort)).sorted()
        let hostCount = Set(uncommon.map(\.remoteAddr)).count
        let portList = ports.map(String.init).reduced(to: exampleLimit)
        let detail = "Established to \(hostCount) host\(plural(hostCount)) on uncommon port"
            + "\(plural(ports.count)) \(portList). Confirm these services are expected."

        return SecuritySignal(
            title: "Connections on uncommon ports",
            detail: detail,
            severity: .info
        )
    }

    /// Distinct countries / ASNs among the remote endpoints — only meaningful, and
    /// only computed, when opt-in geo enrichment is on. `.info`.
    private static func distinctGeoSignal(_ endpoints: [RemoteEndpoint]) -> SecuritySignal? {
        let countries = Set(endpoints.compactMap { $0.geo?.countryCode })
        let asns = Set(endpoints.compactMap { $0.geo?.asn })
        guard !countries.isEmpty || !asns.isEmpty else { return nil }

        var parts: [String] = []
        if !countries.isEmpty { parts.append("\(countries.count) countr\(countries.count == 1 ? "y" : "ies")") }
        if !asns.isEmpty { parts.append("\(asns.count) network\(plural(asns.count))") }

        return SecuritySignal(
            title: "Distinct destinations",
            detail: "Traffic spans " + parts.joined(separator: " and ") + ".",
            severity: .info
        )
    }

    // MARK: - Small helpers

    private static func plural(_ n: Int) -> String { n == 1 ? "" : "s" }
}

private extension Array where Element == String {
    /// Join up to `limit` elements with ", ", collapsing the remainder into a
    /// "(+N more)" tail so detail strings stay short.
    func reduced(to limit: Int) -> String {
        guard count > limit else { return joined(separator: ", ") }
        let head = prefix(limit).joined(separator: ", ")
        return head + " (+\(count - limit) more)"
    }
}
