import Darwin
import Foundation
import Network

// MARK: - Pure value types (Sendable, no pointers escape)

/// One interface's cumulative 64-bit byte counters as reported by the kernel.
///
/// This is a pure value type: the `sysctl`/`getifaddrs` pointer work that
/// produces it stays inside a single synchronous, nonisolated function and
/// only this `Sendable` struct crosses back out. No `UnsafePointer` ever
/// reaches the actor boundary.
struct InterfaceCounters: Sendable {
    let name: String
    let rxBytes: UInt64   // if_data64.ifi_ibytes (cumulative)
    let txBytes: UInt64   // if_data64.ifi_obytes (cumulative)
}

/// Pure, nonisolated reader for per-interface cumulative throughput via
/// `sysctl(NET_RT_IFLIST2)`. Returns `[]` on any failure (graceful degradation).
///
/// Prefer this over `getifaddrs`, whose `if_data` exposes only 32-bit counters
/// that wrap at 4 GiB. `NET_RT_IFLIST2` yields `if_data64` with true 64-bit
/// `ifi_ibytes`/`ifi_obytes`.
enum NetworkCounterReader {
    static func read() -> [InterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_UNSPEC, NET_RT_IFLIST2, 0]

        // Two-call pattern: size probe, then fill. The probe size is advisory —
        // the reply can grow between calls (ENOMEM), so retry a few times.
        var out: [InterfaceCounters] = []

        for _ in 0..<4 {
            var len = 0
            guard sysctl(&mib, u_int(mib.count), nil, &len, nil, 0) == 0, len > 0 else {
                return []
            }

            var buffer = [UInt8](repeating: 0, count: len)
            var filled = len
            let rc = buffer.withUnsafeMutableBytes { raw -> Int32 in
                guard let base = raw.baseAddress else { return -1 }
                return sysctl(&mib, u_int(mib.count), base, &filled, nil, 0)
            }

            if rc != 0 {
                if errno == ENOMEM { continue }   // reply grew; re-probe and retry
                return []
            }

            out = parse(buffer, length: filled)
            return out
        }

        return out
    }

    /// Walk the `if_msghdr2` records in the `sysctl` reply. The reply mixes
    /// record types (`RTM_IFINFO2`, `RTM_NEWMADDR2`, …) so only records whose
    /// `ifm_type == RTM_IFINFO2` are reinterpreted as `if_msghdr2`.
    private static func parse(_ buffer: [UInt8], length: Int) -> [InterfaceCounters] {
        var result: [InterfaceCounters] = []

        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }

            var off = 0
            let hdrSize = MemoryLayout<if_msghdr>.size
            while off + hdrSize <= length {
                let hdr = base.advanced(by: off).assumingMemoryBound(to: if_msghdr.self)
                let msglen = Int(hdr.pointee.ifm_msglen)
                if msglen == 0 { break }   // malformed-record guard: avoid infinite loop

                if hdr.pointee.ifm_type == UInt8(RTM_IFINFO2),
                   off + MemoryLayout<if_msghdr2>.size <= length {
                    let m2 = base.advanced(by: off).assumingMemoryBound(to: if_msghdr2.self)
                    let data = m2.pointee.ifm_data   // if_data64, value copy

                    var nameBuf = [CChar](repeating: 0, count: Int(IFNAMSIZ))
                    let idx = UInt32(m2.pointee.ifm_index)
                    let name = if_indextoname(idx, &nameBuf) != nil
                        ? String(cString: nameBuf)
                        : "if\(idx)"

                    result.append(
                        InterfaceCounters(
                            name: name,
                            rxBytes: UInt64(data.ifi_ibytes),
                            txBytes: UInt64(data.ifi_obytes)
                        )
                    )
                }

                off += msglen
            }
        }

        return result
    }
}

/// Pure, nonisolated reader for private (LAN) IPv4 addresses keyed by interface
/// name via `getifaddrs`. Returns `[ifaceName: ipString]`.
///
/// Skips loopback (`lo0`) and IPv4 link-local (`169.254.0.0/16`). The
/// `ifaddrs` pointer never escapes this function.
enum PrivateAddressReader {
    static func read() -> [String: String] {
        var addresses: [String: String] = [:]

        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [:] }
        defer { freeifaddrs(head) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }

            guard let sa = ptr.pointee.ifa_addr else { continue }
            let family = sa.pointee.sa_family
            guard family == UInt8(AF_INET) else { continue }   // IPv4 only

            let name = String(cString: ptr.pointee.ifa_name)
            if name == "lo0" { continue }
            // Prefer the first non-loopback address per interface.
            if addresses[name] != nil { continue }

            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let saLen = socklen_t(sa.pointee.sa_len)
            let rc = getnameinfo(
                sa, saLen,
                &hostBuf, socklen_t(hostBuf.count),
                nil, 0,
                NI_NUMERICHOST
            )
            guard rc == 0 else { continue }

            let host = String(cString: hostBuf)
            if host.hasPrefix("169.254.") { continue }   // IPv4 link-local
            addresses[name] = host
        }

        return addresses
    }
}

// MARK: - Provider

/// `MetricProvider` for network telemetry: per-interface RX/TX throughput
/// (bytes/sec), cumulative totals, and private LAN IPv4 (as a sample label).
///
/// An `actor` because it owns mutable per-interface baseline state. The
/// expensive bits — the `sysctl` walk and `getifaddrs` iteration — are pure
/// nonisolated calls returning `Sendable` value types; `NWPathMonitor` pushes
/// connectivity updates in via a `Task` hop.
public actor NetworkProvider: MetricProvider {
    public nonisolated var moduleID: ModuleID { .network }
    public nonisolated var preferredInterval: Duration { .seconds(1) }
    public nonisolated var isExpensive: Bool { false }

    /// Per-interface counter snapshot from the previous tick, used for deltas.
    private struct Baseline {
        var rx: UInt64
        var tx: UInt64
        var at: ContinuousClock.Instant
    }

    private var baselines: [String: Baseline] = [:]
    private let clock = ContinuousClock()

    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "at.mourlev.sano.nwpath")
    private var pathStatus: NWPath.Status = .requiresConnection
    private var liveInterfaces: Set<String> = []

    /// Interfaces excluded from throughput emission (loopback + virtual links
    /// that double-count or carry no user-meaningful traffic).
    private static let excludedExact: Set<String> = ["lo0"]
    private static let excludedPrefixes = ["awdl", "llw", "utun", "bridge", "gif", "stf", "ap"]

    public init() {}

    /// Subscribe once to push-based connectivity updates. Idempotent enough for
    /// a single warm-up call from `SystemMonitor`.
    public func warmUp() async {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            // Callback arrives on `pathQueue`; NWPath is a Sendable value type,
            // so hop onto the actor to mutate state safely.
            Task { await self?.ingest(path) }
        }
        pathMonitor.start(queue: pathQueue)
    }

    private func ingest(_ path: NWPath) {
        pathStatus = path.status
        liveInterfaces = Set(path.availableInterfaces.map(\.name))
    }

    private func shouldEmit(_ name: String) -> Bool {
        if Self.excludedExact.contains(name) { return false }
        for prefix in Self.excludedPrefixes where name.hasPrefix(prefix) { return false }
        return true
    }

    public func sample() async -> [MetricSample] {
        let now = clock.now
        let timestamp = Date.now
        let counters = NetworkCounterReader.read()
        let privateIPs = PrivateAddressReader.read()

        var samples: [MetricSample] = []
        // Seen this tick — prune stale baselines for vanished interfaces afterward.
        var seen: Set<String> = []

        for c in counters {
            seen.insert(c.name)

            // Record/refresh the baseline regardless of whether we emit rates,
            // so the next tick has a counter to diff against.
            let previous = baselines[c.name]
            baselines[c.name] = Baseline(rx: c.rxBytes, tx: c.txBytes, at: now)

            guard shouldEmit(c.name) else { continue }

            var labels: [String: String] = ["iface": c.name]
            if let ip = privateIPs[c.name] { labels["ip"] = ip }

            // Cumulative totals are always meaningful, even on the baseline tick.
            samples.append(
                MetricSample(metric: .netDownTotalBytes, value: Double(c.rxBytes),
                             timestamp: timestamp, labels: labels)
            )
            samples.append(
                MetricSample(metric: .netUpTotalBytes, value: Double(c.txBytes),
                             timestamp: timestamp, labels: labels)
            )

            // Rates require two ticks. First sight of an interface = baseline only.
            guard let prev = previous else { continue }

            // Always use measured elapsed time from ContinuousClock — scheduling
            // jitter or app suspension would corrupt a rate derived from the
            // nominal interval.
            let elapsed = prev.at.duration(to: now)
            let dt = Double(elapsed.components.seconds)
                + Double(elapsed.components.attoseconds) * 1e-18
            guard dt > 0 else { continue }

            // Monotonic-delta clamp. ANY negative delta — counter wrap, the
            // NET_RT_IFLIST2 64→32-bit truncation bug, or an iface down/up
            // reset — is treated as a re-baseline emitting 0, never an
            // underflowed UInt64 spike.
            let down = c.rxBytes >= prev.rx ? Double(c.rxBytes - prev.rx) / dt : 0
            let up   = c.txBytes >= prev.tx ? Double(c.txBytes - prev.tx) / dt : 0

            samples.append(
                MetricSample(metric: .netDownBytesPerSec, value: down,
                             timestamp: timestamp, labels: labels)
            )
            samples.append(
                MetricSample(metric: .netUpBytesPerSec, value: up,
                             timestamp: timestamp, labels: labels)
            )
        }

        // Drop baselines for interfaces that disappeared so a later reappearance
        // re-baselines cleanly instead of diffing against a stale counter.
        for key in baselines.keys where !seen.contains(key) {
            baselines.removeValue(forKey: key)
        }

        return samples
    }
}
