import Foundation

/// Continuous, lightweight background watcher for suspicious network changes.
///
/// This is the ONE Sano subsystem deliberately allowed to run with the window
/// closed (it is NOT `isOnScreen`-gated). `SystemMonitor` drives `scan()` on a slow
/// background tier (≈ the user's configured interval, default 45 s). Each scan must
/// be CHEAP — a single `SocketEnumerator` pass (tens of ms) — so the window-closed
/// average CPU stays near zero with a small periodic blip.
///
/// What it does NOT do in the background path: NO reverse-DNS, NO `nettop`, NO geo
/// enrichment. Those stay strictly on the on-demand `NetworkInspector` / UI path.
/// The watcher does NO network egress whatsoever — it only reads local kernel
/// socket state and diffs it against an in-memory baseline.
///
/// Mechanism (each `scan()`):
///  1. Enumerate sockets once via `SocketEnumerator` (cheap, no DNS).
///  2. Derive the current LISTENING set + the set of distinct PUBLIC `ESTABLISHED`
///     remote IPs.
///  3. Diff against the held baseline to emit `NetworkEvent`s for NEW listeners and
///     NEW public remote IPs.
///  4. Advance the baseline to the current scan.
///
/// The very first scan establishes the baseline silently (emits nothing) so a fresh
/// launch does not flag every pre-existing listener / peer as "new".
///
/// `actor` because it owns the mutable cross-scan baseline.
public actor NetworkWatcher {

    /// Stable identity of a listening socket for baseline diffing: the same logical
    /// listener across scans even as ephemeral pids/inodes churn. Port + protocol +
    /// off-box reachability + owning process name. `Codable` so a baseline can be
    /// exported / imported (C4).
    struct ListenerKey: Hashable, Sendable, Codable {
        let port: Int
        let proto: NetTransport
        let boundToNonLoopback: Bool
        let processName: String
    }

    /// Listeners seen on the PREVIOUS scan. `nil` until the first scan completes,
    /// which suppresses a spurious "everything is new" on launch.
    private var knownListeners: Set<ListenerKey>?

    /// Distinct PUBLIC established remote IPs seen on the PREVIOUS scan. `nil` until
    /// the first scan completes (same launch-suppression rationale).
    private var knownPublicRemoteIPs: Set<String>?

    public init() {}

    /// Run one cheap scan and return the diff as `NetworkEvent`s.
    ///
    /// A single `SocketEnumerator` pass (no DNS, no `nettop`, no geo) yields the
    /// current LISTENING set and the set of distinct PUBLIC `ESTABLISHED` remote IPs;
    /// each is diffed against the held baseline to surface only what is *new* this
    /// scan. The first scan (baselines `nil`) records silently and emits nothing, so a
    /// fresh launch never flags pre-existing listeners / peers as suspicious.
    ///
    /// Allowlist handling lives one layer up: the watcher reports every new public peer
    /// and `AlertEngine.ingest` suppresses ones on a rule's allowlist. Keeping the
    /// allowlist out of the diff means a host that is later removed from the allowlist
    /// is not silently treated as already-seen.
    ///
    /// Output is sorted (listeners by proto/port, peers by IP) purely for stable,
    /// testable ordering — the engine's cooldown/grouping does not depend on it.
    public func scan(now: Date = .now) -> [NetworkEvent] {
        // 1. One cheap enumeration; everything below is derived from this single pass.
        let connections = SocketEnumerator.enumerateConnections()

        // 2a. Current LISTENING set, keyed for stable cross-scan identity. Keep one
        //     representative `ListeningPort` per key for the event payload.
        let listeningPorts = SocketEnumerator.listeningPorts(from: connections)
        var currentListenerKeys = Set<ListenerKey>(minimumCapacity: listeningPorts.count)
        var listenerByKey: [ListenerKey: ListeningPort] = [:]
        listenerByKey.reserveCapacity(listeningPorts.count)
        for port in listeningPorts {
            let k = key(for: port)
            if currentListenerKeys.insert(k).inserted {
                listenerByKey[k] = port
            }
        }

        // 2b. Distinct PUBLIC established remote IPs (the cheap exfiltration signal),
        //     each with a representative connection for incident context. UDP is
        //     stateless (never `.established`), so this is TCP outbound by construction.
        var currentPublicIPs = Set<String>()
        var connectionByIP: [String: NetConnection] = [:]
        for conn in connections where conn.state == .established {
            let ip = conn.remoteAddr
            guard NetIPClassifier.isPublic(ip) else { continue }
            if currentPublicIPs.insert(ip).inserted {
                connectionByIP[ip] = conn
            }
        }

        // 3. First scan establishes the baseline silently (emit nothing).
        guard let priorListeners = knownListeners,
              let priorPublicIPs = knownPublicRemoteIPs else {
            knownListeners = currentListenerKeys
            knownPublicRemoteIPs = currentPublicIPs
            return []
        }

        var events: [NetworkEvent] = []

        // NEW listeners — present now, absent from the previous baseline.
        let newListenerKeys = currentListenerKeys.subtracting(priorListeners)
        if !newListenerKeys.isEmpty {
            let newListeners = newListenerKeys
                .compactMap { listenerByKey[$0] }
                .sorted { ($0.proto.rawValue, $0.port) < ($1.proto.rawValue, $1.port) }
            for listener in newListeners {
                events.append(NetworkEvent(kind: .newListener,
                                           listener: listener,
                                           firstSeen: now))
            }
        }

        // NEW public remote peers — talking to a routable IP not seen last scan.
        let newPublicIPs = currentPublicIPs.subtracting(priorPublicIPs)
        if !newPublicIPs.isEmpty {
            for ip in newPublicIPs.sorted() {
                events.append(NetworkEvent(kind: .newOutboundPublic,
                                           connection: connectionByIP[ip],
                                           remoteIP: ip,
                                           firstSeen: now))
            }
        }

        // 4. Advance both baselines to the current scan.
        knownListeners = currentListenerKeys
        knownPublicRemoteIPs = currentPublicIPs

        return events
    }

    /// Reset the baseline (e.g. when the watcher is re-enabled after being off) so the
    /// next scan re-establishes silently rather than flagging the whole current set.
    public func reset() {
        knownListeners = nil
        knownPublicRemoteIPs = nil
    }

    // MARK: - Baseline export / import (C4)

    /// The current baseline as a portable document, or `nil` before the first scan.
    /// Lets a user snapshot a known-good machine state, compare across machines, or
    /// restore it after a reinstall.
    public func exportBaseline(now: Date = .now) -> NetworkBaseline? {
        guard let knownListeners, let knownPublicRemoteIPs else { return nil }
        return NetworkBaseline(
            exportedAt: now,
            listeners: knownListeners.map {
                NetworkBaseline.Listener(port: $0.port, proto: $0.proto,
                                         boundToNonLoopback: $0.boundToNonLoopback,
                                         processName: $0.processName)
            }.sorted { ($0.proto.rawValue, $0.port) < ($1.proto.rawValue, $1.port) },
            publicRemoteIPs: knownPublicRemoteIPs.sorted()
        )
    }

    /// Replace the baseline with an imported document. The NEXT scan diffs against
    /// it — anything on this machine that the imported baseline does not contain
    /// will surface as new.
    public func importBaseline(_ baseline: NetworkBaseline) {
        knownListeners = Set(baseline.listeners.map {
            ListenerKey(port: $0.port, proto: $0.proto,
                        boundToNonLoopback: $0.boundToNonLoopback,
                        processName: $0.processName)
        })
        knownPublicRemoteIPs = Set(baseline.publicRemoteIPs)
    }

    // MARK: - Diff helpers (used by the real scan in a later wave)

    /// Baseline identity for a listening socket.
    private func key(for listener: ListeningPort) -> ListenerKey {
        ListenerKey(port: listener.port,
                    proto: listener.proto,
                    boundToNonLoopback: listener.boundToNonLoopback,
                    processName: listener.processName)
    }
}
