import Foundation

/// A portable snapshot of the background watcher's diff baseline (C4): the
/// listeners and public remote hosts considered "known good" on a machine.
/// Export it after setting a machine up clean, then import it later (or on
/// another machine) — the next scan flags exactly what differs.
public struct NetworkBaseline: Sendable, Codable, Hashable {
    public struct Listener: Sendable, Codable, Hashable {
        public let port: Int
        public let proto: NetTransport
        public let boundToNonLoopback: Bool
        public let processName: String

        public init(port: Int, proto: NetTransport, boundToNonLoopback: Bool, processName: String) {
            self.port = port
            self.proto = proto
            self.boundToNonLoopback = boundToNonLoopback
            self.processName = processName
        }
    }

    public let exportedAt: Date
    public let listeners: [Listener]
    public let publicRemoteIPs: [String]

    public init(exportedAt: Date, listeners: [Listener], publicRemoteIPs: [String]) {
        self.exportedAt = exportedAt
        self.listeners = listeners
        self.publicRemoteIPs = publicRemoteIPs
    }
}
