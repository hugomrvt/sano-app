import Foundation

// MARK: - Shared enums

/// Transport protocol of a socket. Raw value is the lowercase wire name so it
/// round-trips cleanly through `Codable` and reads naturally in the UI.
public enum NetTransport: String, Codable, Sendable, CaseIterable {
    case tcp
    case udp

    /// Uppercased label for the connections table (`TCP` / `UDP`).
    public var displayName: String { rawValue.uppercased() }
}

/// TCP connection state, mirroring the kernel `tcpsi_state` values surfaced by
/// `socket_fdinfo`. `.none` covers UDP sockets (which are stateless) and the
/// `.unknown` bucket absorbs any future / unmapped kernel state so decoding never
/// fails. Raw values are the canonical `lsof`/`netstat` spellings.
public enum NetConnectionState: String, Codable, Sendable, CaseIterable {
    case closed       = "CLOSED"
    case listen       = "LISTEN"
    case synSent      = "SYN_SENT"
    case synReceived  = "SYN_RECEIVED"
    case established   = "ESTABLISHED"
    case closeWait    = "CLOSE_WAIT"
    case finWait1     = "FIN_WAIT_1"
    case closing      = "CLOSING"
    case lastAck      = "LAST_ACK"
    case finWait2     = "FIN_WAIT_2"
    case timeWait     = "TIME_WAIT"
    /// Stateless socket (UDP) — no TCP state machine applies.
    case none         = "NONE"
    /// Unmapped / future kernel state — kept so decoding is always total.
    case unknown      = "UNKNOWN"
}

/// Severity of a computed posture signal. `Comparable` so the UI can sort
/// "worst first". Deliberately independent of the AlertEngine's severity type:
/// network posture flags are advisory, not threshold alerts.
public enum NetSignalSeverity: String, Codable, Sendable, CaseIterable, Comparable {
    case info
    case warning
    case critical

    private var order: Int {
        switch self {
        case .info: 0
        case .warning: 1
        case .critical: 2
        }
    }

    public static func < (lhs: NetSignalSeverity, rhs: NetSignalSeverity) -> Bool {
        lhs.order < rhs.order
    }
}

// MARK: - Opt-in geo/ASN enrichment (default OFF, privacy-respecting per R-PRIV)

/// Optional geo/ASN metadata for a remote endpoint. Only ever populated when the
/// user explicitly opts in to network enrichment (mirrors the public-IP request);
/// `nil` in the default, fully-local mode. Every field is optional because any
/// lookup may partially fail.
public struct GeoInfo: Codable, Sendable, Hashable {
    public let countryCode: String?
    public let countryName: String?
    public let asn: Int?
    public let asnOrg: String?

    public init(countryCode: String? = nil,
                countryName: String? = nil,
                asn: Int? = nil,
                asnOrg: String? = nil) {
        self.countryCode = countryCode
        self.countryName = countryName
        self.asn = asn
        self.asnOrg = asnOrg
    }
}

// MARK: - Connection-level models

/// One active TCP/UDP socket owned by a process, as enumerated via libproc
/// (`proc_pidfdinfo` → `socket_fdinfo`). Pure value type; no kernel pointer ever
/// reaches this struct. `id` is a per-row identity for SwiftUI tables only and is
/// not part of the kernel data.
public struct NetConnection: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let pid: Int32
    public let processName: String
    public let proto: NetTransport
    public let localAddr: String
    public let localPort: Int
    public let remoteAddr: String
    public let remotePort: Int
    public let state: NetConnectionState

    public init(id: UUID = UUID(),
                pid: Int32,
                processName: String,
                proto: NetTransport,
                localAddr: String,
                localPort: Int,
                remoteAddr: String,
                remotePort: Int,
                state: NetConnectionState) {
        self.id = id
        self.pid = pid
        self.processName = processName
        self.proto = proto
        self.localAddr = localAddr
        self.localPort = localPort
        self.remoteAddr = remoteAddr
        self.remotePort = remotePort
        self.state = state
    }
}

/// A socket in `LISTEN` state — something accepting inbound connections (a
/// potential backdoor). `boundToNonLoopback` is the cheap posture flag: a listener
/// on `0.0.0.0`/`::`/a LAN address is reachable off-box, unlike a `127.0.0.1`-only
/// listener.
public struct ListeningPort: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let port: Int
    public let proto: NetTransport
    public let processName: String
    public let pid: Int32
    public let boundToNonLoopback: Bool

    public init(id: UUID = UUID(),
                port: Int,
                proto: NetTransport,
                processName: String,
                pid: Int32,
                boundToNonLoopback: Bool) {
        self.id = id
        self.port = port
        self.proto = proto
        self.processName = processName
        self.pid = pid
        self.boundToNonLoopback = boundToNonLoopback
    }
}

/// A distinct remote host the Mac is talking to: every ESTABLISHED connection to
/// the same IP collapsed into one row. `reverseDNS` is a local `getnameinfo`
/// result (no extra perms, default ON). `geo` is populated only under the opt-in
/// enrichment toggle. `isPublic` flags a non-private (routable) destination.
public struct RemoteEndpoint: Codable, Sendable, Identifiable, Hashable {
    public var id: String { remoteIP }
    public let remoteIP: String
    public let reverseDNS: String?
    public let ports: Set<Int>
    public let connectionCount: Int
    public let isPublic: Bool
    /// Opt-in only; `nil` in the default local-only mode.
    public let geo: GeoInfo?

    public init(remoteIP: String,
                reverseDNS: String? = nil,
                ports: Set<Int> = [],
                connectionCount: Int = 0,
                isPublic: Bool,
                geo: GeoInfo? = nil) {
        self.remoteIP = remoteIP
        self.reverseDNS = reverseDNS
        self.ports = ports
        self.connectionCount = connectionCount
        self.isPublic = isPublic
        self.geo = geo
    }
}

/// Per-process cumulative byte counts, best-effort from `nettop`. Omitted entirely
/// when `nettop` is unavailable/unparseable — never fabricated.
public struct ProcessNetUsage: Codable, Sendable, Identifiable, Hashable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let bytesIn: UInt64
    public let bytesOut: UInt64

    public init(pid: Int32, name: String, bytesIn: UInt64, bytesOut: UInt64) {
        self.pid = pid
        self.name = name
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

/// A cheap, computed posture flag (e.g. "listener on 0.0.0.0", "N new public
/// endpoints since last scan"). Surfaced as a concise, non-alarmist summary.
public struct SecuritySignal: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let title: String
    public let detail: String
    public let severity: NetSignalSeverity

    public init(id: UUID = UUID(),
                title: String,
                detail: String,
                severity: NetSignalSeverity) {
        self.id = id
        self.title = title
        self.detail = detail
        self.severity = severity
    }
}

// MARK: - Bundled snapshot

/// One on-demand network-inspection pass: every derived view bundled with the
/// capture timestamp. Produced by `NetworkInspector.inspect(resolveDNS:geo:)`.
/// Never produced by the periodic loop — this is an EXPENSIVE on-demand capture.
public struct NetworkInspectionSnapshot: Codable, Sendable {
    public let timestamp: Date
    public let connections: [NetConnection]
    public let listeningPorts: [ListeningPort]
    public let remoteEndpoints: [RemoteEndpoint]
    public let topTalkers: [ProcessNetUsage]
    public let signals: [SecuritySignal]

    public init(timestamp: Date = .now,
                connections: [NetConnection] = [],
                listeningPorts: [ListeningPort] = [],
                remoteEndpoints: [RemoteEndpoint] = [],
                topTalkers: [ProcessNetUsage] = [],
                signals: [SecuritySignal] = []) {
        self.timestamp = timestamp
        self.connections = connections
        self.listeningPorts = listeningPorts
        self.remoteEndpoints = remoteEndpoints
        self.topTalkers = topTalkers
        self.signals = signals
    }

    /// An empty snapshot stamped now — the graceful "nothing visible" state and the
    /// current stub return value.
    public static func empty(at timestamp: Date = .now) -> NetworkInspectionSnapshot {
        NetworkInspectionSnapshot(timestamp: timestamp)
    }
}
