import Foundation

// MARK: - Rule kind

/// The two suspicious network changes the background watcher diffs for.
///
/// `newListener` — a process started accepting inbound connections (a socket in
/// `LISTEN` state), the classic backdoor / unexpected-server signal. A listener on
/// a non-loopback address is the higher-severity case (reachable off-box), but the
/// watcher surfaces any *new* listener.
///
/// `newOutboundPublic` — the Mac opened an `ESTABLISHED` connection to a public
/// (routable) remote IP it had not been talking to before — the cheap exfiltration
/// / beaconing signal. Loopback / private (RFC-1918, link-local, CGNAT) peers never
/// count; a user allowlist suppresses known-good hosts.
///
/// Raw `String` so it persists stably in the rule JSON and reads naturally in the UI.
public enum NetworkWatchKind: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    case newListener        = "newListener"
    case newOutboundPublic  = "newOutboundPublic"

    public var id: String { rawValue }
}

// MARK: - Rule

/// A user-configurable network-watch rule, persisted by the `AlertEngine` alongside
/// (but separately from) the threshold `AlertRule` set. One rule per
/// `NetworkWatchKind` in the seeded defaults.
///
/// `cooldownSeconds` is the anti-noise floor: once this rule fires, it will not fire
/// again until that many seconds have elapsed (grouping a burst of new endpoints into
/// one alert). `allowlist` only applies to `newOutboundPublic`: remote hosts / IPs
/// the user has marked known-good and never wants flagged.
///
/// `Codable` + `Sendable` so the engine can persist the whole set to JSON and hand
/// immutable copies across the actor boundary.
public struct NetworkWatchRule: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var kind: NetworkWatchKind
    public var enabled: Bool
    /// Known-good hosts / IPs to never flag. Only meaningful for `newOutboundPublic`.
    /// Matched against the remote IP (and, later, its reverse-DNS) of a candidate
    /// outbound connection. Empty by default.
    public var allowlist: [String]
    /// Minimum seconds between two fires of this rule (anti-noise). 0 = no cooldown.
    public var cooldownSeconds: Double

    public init(id: UUID = UUID(),
                kind: NetworkWatchKind,
                enabled: Bool = true,
                allowlist: [String] = [],
                cooldownSeconds: Double = 300) {
        self.id = id
        self.kind = kind
        self.enabled = enabled
        self.allowlist = allowlist
        self.cooldownSeconds = cooldownSeconds
    }
}

public extension NetworkWatchRule {
    /// The default network-watch rules seeded on first run: one of each kind,
    /// enabled, with a 5-minute anti-noise cooldown and an empty allowlist.
    static func defaults() -> [NetworkWatchRule] {
        [
            NetworkWatchRule(kind: .newListener, enabled: true,
                             allowlist: [], cooldownSeconds: 300),
            NetworkWatchRule(kind: .newOutboundPublic, enabled: true,
                             allowlist: [], cooldownSeconds: 300),
        ]
    }
}

// MARK: - Event (watcher → engine)

/// One suspicious change emitted by `NetworkWatcher.scan()` after diffing the current
/// scan against its held baseline. Carries the offending endpoint so the engine /
/// host can build a network-context `Incident` without re-scanning.
///
/// For `newListener`, `listener` is set (the new `LISTEN` socket). For
/// `newOutboundPublic`, `connection` is set (a representative `ESTABLISHED` socket to
/// the new peer) and `remoteIP` is the distinct public IP that is new this scan.
///
/// `Codable` (every member is) so an event can be logged / round-tripped if needed;
/// it is otherwise a transient value passed straight to `AlertEngine.ingest`.
public struct NetworkEvent: Sendable, Codable, Hashable {
    public let kind: NetworkWatchKind
    /// The new listening socket — set for `newListener`.
    public let listener: ListeningPort?
    /// A representative connection to the new peer — set for `newOutboundPublic`.
    public let connection: NetConnection?
    /// The distinct new public remote IP — set for `newOutboundPublic`.
    public let remoteIP: String?
    /// When this endpoint was first observed (the scan instant that surfaced it).
    public let firstSeen: Date

    public init(kind: NetworkWatchKind,
                listener: ListeningPort? = nil,
                connection: NetConnection? = nil,
                remoteIP: String? = nil,
                firstSeen: Date = .now) {
        self.kind = kind
        self.listener = listener
        self.connection = connection
        self.remoteIP = remoteIP
        self.firstSeen = firstSeen
    }
}

// MARK: - Incident network context

/// The network context captured at the instant a network-watch rule fired: the
/// offending listener or connection (process, pid, local→remote) plus a reverse-DNS
/// of *that* endpoint resolved locally at capture time only (never in the background
/// scan path). Carried as the optional `networkContext` on `CapturedSnapshot`, so a
/// network incident is a regular `Incident` whose snapshot has this populated.
///
/// Pure value type; `Codable` so it persists in the incident journal alongside the
/// process / sensor readings.
public struct NetworkIncidentContext: Sendable, Codable, Hashable {
    public let kind: NetworkWatchKind
    public let processName: String
    public let pid: Int32
    public let proto: NetTransport
    public let localAddress: String
    public let localPort: Int
    /// `nil` for a pure listener (no remote peer yet).
    public let remoteAddress: String?
    public let remotePort: Int?
    /// Local `getnameinfo` reverse-DNS of the remote endpoint, resolved ONLY at
    /// capture time (never in the periodic scan). `nil` when unresolved / not
    /// applicable. The background watcher itself does no DNS.
    public let reverseDNS: String?
    public let firstSeen: Date

    public init(kind: NetworkWatchKind,
                processName: String,
                pid: Int32,
                proto: NetTransport,
                localAddress: String,
                localPort: Int,
                remoteAddress: String? = nil,
                remotePort: Int? = nil,
                reverseDNS: String? = nil,
                firstSeen: Date) {
        self.kind = kind
        self.processName = processName
        self.pid = pid
        self.proto = proto
        self.localAddress = localAddress
        self.localPort = localPort
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.reverseDNS = reverseDNS
        self.firstSeen = firstSeen
    }
}

// MARK: - Incident factory for network events

public extension Incident {
    /// Build an `Incident` for a fired network-watch rule. A network incident reuses
    /// the existing `Incident` shape (so the journal, store, and notification stream
    /// are unchanged) and is distinguished purely by `capturedSnapshot.networkContext
    /// != nil`.
    ///
    /// The threshold-oriented scalar fields do not apply to a network event, so they
    /// carry documented placeholders: `metric` is a nominal `.netUpBytesPerSec` (keeps
    /// `incident.metric` non-optional for the existing journal/replay code that reads
    /// it), `op`/`threshold`/`triggeringValue` are inert. UI surfaces branch on the
    /// `networkContext` to render the real "New listener" / "Outbound to new host"
    /// copy instead of the threshold rendering.
    static func network(ruleId: UUID,
                        ruleName: String,
                        firedAt: Date,
                        snapshot: CapturedSnapshot) -> Incident {
        Incident(
            ruleId: ruleId,
            ruleName: ruleName,
            metric: .netUpBytesPerSec,
            op: .greaterThan,
            threshold: 0,
            firedAt: firedAt,
            triggeringValue: 0,
            capturedSnapshot: snapshot
        )
    }
}
