import Darwin
import Foundation

// MARK: - IP classification (pure, no I/O)

/// Pure, `nonisolated` classifier for remote IP literals. Decides whether an
/// address is *public* (globally routable) versus private / loopback / link-local /
/// CGNAT / multicast. No network, no allocation beyond a tiny byte buffer, no
/// pointer ever escapes — parsing goes through `inet_pton` into fixed structs.
///
/// An unparseable string is treated as **not public** (conservative: we never flag
/// a destination we cannot positively classify as routable).
enum NetIPClassifier {

    /// `true` only for a globally-routable unicast address.
    static func isPublic(_ ip: String) -> Bool {
        // IPv4 literal.
        var v4 = in_addr()
        if inet_pton(AF_INET, ip, &v4) == 1 {
            // `s_addr` is stored in network byte order, so its raw bytes are the
            // dotted octets in order.
            let octets = withUnsafeBytes(of: v4.s_addr) { Array($0) }
            return isPublicV4(octets)
        }

        // IPv6 literal.
        var v6 = in6_addr()
        if inet_pton(AF_INET6, ip, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }   // 16 bytes
            return isPublicV6(bytes)
        }

        return false
    }

    private static func isPublicV4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        let o0 = b[0], o1 = b[1]
        switch o0 {
        case 0:                                   return false   // "this" network
        case 10:                                  return false   // RFC1918
        case 127:                                 return false   // loopback
        case 169 where o1 == 254:                 return false   // link-local
        case 172 where (16...31).contains(o1):    return false   // RFC1918
        case 192 where o1 == 168:                 return false   // RFC1918
        case 100 where (64...127).contains(o1):   return false   // CGNAT 100.64/10
        case 224...:                              return false   // multicast + reserved
        default:                                  return true
        }
    }

    private static func isPublicV6(_ b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }

        // Unspecified (::) and loopback (::1): first 15 bytes zero.
        if b[0..<15].allSatisfy({ $0 == 0 }), b[15] == 0 || b[15] == 1 {
            return false
        }
        // Link-local fe80::/10.
        if b[0] == 0xFE, (b[1] & 0xC0) == 0x80 { return false }
        // Unique-local fc00::/7.
        if (b[0] & 0xFE) == 0xFC { return false }
        // Multicast ff00::/8.
        if b[0] == 0xFF { return false }
        // IPv4-mapped ::ffff:a.b.c.d — classify by the embedded v4.
        if b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF {
            return isPublicV4(Array(b[12..<16]))
        }
        return true
    }
}

// MARK: - Well-known port labels (pure)

/// Cheap, static lookup of human-readable service names for common ports. Used to
/// annotate remote endpoints (e.g. `443 → https`, `53 → dns`). Returns `nil` for
/// ports with no well-known mapping so the UI can fall back to the bare number.
public enum NetPortLabels {
    public static func label(for port: Int) -> String? {
        switch port {
        case 20, 21:    "ftp"
        case 22:        "ssh"
        case 23:        "telnet"
        case 25:        "smtp"
        case 53:        "dns"
        case 67, 68:    "dhcp"
        case 80:        "http"
        case 110:       "pop3"
        case 119:       "nntp"
        case 123:       "ntp"
        case 143:       "imap"
        case 161, 162:  "snmp"
        case 389:       "ldap"
        case 443:       "https"
        case 445:       "smb"
        case 465, 587:  "smtps"
        case 514:       "syslog"
        case 636:       "ldaps"
        case 853:       "dns-tls"
        case 993:       "imaps"
        case 995:       "pop3s"
        case 1433:      "mssql"
        case 1521:      "oracle"
        case 3306:      "mysql"
        case 3389:      "rdp"
        case 5432:      "postgres"
        case 5900:      "vnc"
        case 6379:      "redis"
        case 8080:      "http-alt"
        case 8443:      "https-alt"
        case 27017:     "mongodb"
        default:        nil
        }
    }
}

// MARK: - Reverse DNS (pure, blocking; run off the actor's hot path)

/// Pure, `nonisolated` reverse-DNS (PTR) resolver via `getnameinfo`. Local-only —
/// it asks the system resolver, requires no extra permissions, and is what the
/// default (non-geo) mode uses.
///
/// `getnameinfo` is *blocking*, so callers fan these out across the cooperative
/// pool (bounded) rather than serializing them on an actor. `NI_NAMEREQD` makes the
/// call fail rather than echo the numeric address back, so a `nil` return cleanly
/// means "no PTR record".
enum ReverseDNSResolver {

    /// Resolve `ip` to a hostname, or `nil` if there is no PTR record / the literal
    /// is unparseable. Never throws; any failure degrades to `nil`.
    static func lookup(_ ip: String) -> String? {
        // IPv4
        var a4 = in_addr()
        if inet_pton(AF_INET, ip, &a4) == 1 {
            var sa = sockaddr_in()
            sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_addr = a4
            return withUnsafePointer(to: &sa) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    nameInfo($0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        // IPv6
        var a6 = in6_addr()
        if inet_pton(AF_INET6, ip, &a6) == 1 {
            var sa6 = sockaddr_in6()
            sa6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            sa6.sin6_family = sa_family_t(AF_INET6)
            sa6.sin6_addr = a6
            return withUnsafePointer(to: &sa6) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    nameInfo($0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }

        return nil
    }

    private static func nameInfo(_ sa: UnsafePointer<sockaddr>, _ len: socklen_t) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let rc = getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
        guard rc == 0 else { return nil }
        var name = String(cString: host)
        if name.hasSuffix(".") { name.removeLast() }   // strip FQDN trailing dot
        return name.isEmpty ? nil : name
    }
}

// MARK: - Opt-in geo/ASN enrichment (default OFF, network-touching)

/// Abstraction over the single optional geo/ASN lookup. Injected so the resolver
/// stays testable and the network call is trivially swappable. It is only ever
/// invoked when the user has opted in (`geo: true`); in the default mode no
/// implementation is touched, honoring R-PRIV ("never call out when off").
public protocol GeoLookupProviding: Sendable {
    /// Best-effort geo/ASN for one public IP. Returns `nil` on any failure — never
    /// throws, never fabricates.
    func lookup(ip: String) async -> GeoInfo?
}

/// Default `GeoLookupProviding` backed by a single HTTPS request per IP. This is
/// the only part of network inspection that leaves the machine, mirroring the
/// existing opt-in public-IP request: it runs strictly under the user's geo toggle
/// and is constructed lazily-cheap (owns no connection until `lookup` is called).
///
/// The endpoint returns JSON `country_code` / `country_name` / `asn` / `org`. Any
/// non-2xx, timeout, decode error, or provider-side error degrades to `nil`.
public struct HTTPGeoLookupProvider: GeoLookupProviding {
    private let session: URLSession
    private let timeout: TimeInterval

    public init(session: URLSession = .shared, timeout: TimeInterval = 5) {
        self.session = session
        self.timeout = timeout
    }

    public func lookup(ip: String) async -> GeoInfo? {
        guard let url = URL(string: "https://ipapi.co/\(ip)/json/") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            let raw = try JSONDecoder().decode(RawGeoPayload.self, from: data)
            return raw.toGeoInfo()
        } catch {
            return nil   // graceful: enrichment is best-effort, never load-bearing
        }
    }

    /// Tolerant decode surface: every field optional, plus a provider error flag.
    private struct RawGeoPayload: Decodable {
        let country_code: String?
        let country_name: String?
        let asn: String?        // e.g. "AS15169"
        let org: String?
        let error: Bool?
        let reason: String?

        func toGeoInfo() -> GeoInfo? {
            if error == true { return nil }
            // Parse "AS15169" → 15169; tolerate a bare number or missing value.
            let asnNumber: Int? = asn.flatMap { raw in
                let digits = raw.uppercased().hasPrefix("AS")
                    ? String(raw.dropFirst(2)) : raw
                return Int(digits)
            }
            let info = GeoInfo(
                countryCode: country_code?.nilIfBlank,
                countryName: country_name?.nilIfBlank,
                asn: asnNumber,
                asnOrg: org?.nilIfBlank
            )
            // Don't surface a wholly-empty record.
            if info.countryCode == nil, info.countryName == nil,
               info.asn == nil, info.asnOrg == nil { return nil }
            return info
        }
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Resolver actor (grouping + DNS + flags + opt-in geo)

/// Composes ESTABLISHED connections into the `[RemoteEndpoint]` view: groups by
/// remote IP, classifies public vs. private, reverse-resolves hostnames, and —
/// only under the opt-in toggle — enriches with geo/ASN.
///
/// An `actor` so it can own caches that persist across on-demand scans: reverse-DNS
/// (including negative results) and geo. This keeps repeated Refreshes cheap and is
/// why `NetworkInspector` holds one instance and composes it. It owns no resources
/// until `endpoints(...)` runs, matching the EXPENSIVE / on-demand contract; the
/// geo path never executes when `geo == false`.
public actor RemoteEndpointResolver {

    /// Reverse-DNS cache. Stores the `Optional` result so a confirmed "no PTR"
    /// (`.some(nil)`) is not re-queried every scan; a missing key means "unknown".
    private var dnsCache: [String: String?] = [:]
    /// Geo cache, public IPs only, populated solely under the opt-in toggle.
    private var geoCache: [String: GeoInfo] = [:]

    private let geoProvider: any GeoLookupProviding

    /// Bound on concurrent blocking PTR lookups so a host talking to many peers
    /// can't flood the cooperative pool.
    private static let maxDNSConcurrency = 16
    /// Geo is a remote HTTPS call; keep its fan-out small and polite.
    private static let maxGeoConcurrency = 4

    public init(geoProvider: any GeoLookupProviding = HTTPGeoLookupProvider()) {
        self.geoProvider = geoProvider
    }

    /// Build the grouped remote-endpoint view from a full connection list.
    ///
    /// - Parameters:
    ///   - connections: every enumerated socket; only `.established` rows with a
    ///     real remote IP contribute.
    ///   - resolveDNS: reverse-resolve each unique remote IP (local, default ON).
    ///   - geo: enrich public IPs with geo/ASN. **Opt-in only** — when `false` the
    ///     geo provider is never contacted.
    /// - Returns: endpoints sorted by connection count (busiest first), then IP.
    public func endpoints(from connections: [NetConnection],
                          resolveDNS: Bool,
                          geo: Bool) async -> [RemoteEndpoint] {
        // 1. Group ESTABLISHED connections by remote IP.
        struct Group { var ports: Set<Int> = []; var count = 0 }
        var groups: [String: Group] = [:]
        for c in connections where c.state == .established {
            let ip = c.remoteAddr
            guard isRoutableLiteral(ip) else { continue }
            var g = groups[ip] ?? Group()
            if c.remotePort > 0 { g.ports.insert(c.remotePort) }
            g.count += 1
            groups[ip] = g
        }
        guard !groups.isEmpty else { return [] }

        let ips = Array(groups.keys)
        let publicFlags = Dictionary(uniqueKeysWithValues:
            ips.map { ($0, NetIPClassifier.isPublic($0)) })

        // 2. Reverse DNS (local) for IPs not already cached.
        if resolveDNS {
            let pending = ips.filter { dnsCache[$0] == nil }
            if !pending.isEmpty {
                let resolved = await Self.mapBoundedAsync(
                    pending, maxConcurrent: Self.maxDNSConcurrency
                ) { ip in ReverseDNSResolver.lookup(ip) }
                for (ip, name) in resolved { dnsCache[ip] = name }
            }
        }

        // 3. Opt-in geo enrichment — public IPs only, never when off.
        if geo {
            let pending = ips.filter { (publicFlags[$0] ?? false) && geoCache[$0] == nil }
            if !pending.isEmpty {
                let provider = geoProvider
                let enriched = await Self.mapBoundedAsync(
                    pending, maxConcurrent: Self.maxGeoConcurrency
                ) { ip in await provider.lookup(ip: ip) }
                for (ip, info) in enriched {
                    if let info { geoCache[ip] = info }
                }
            }
        }

        // 4. Assemble + sort.
        let endpoints = groups.map { ip, g -> RemoteEndpoint in
            RemoteEndpoint(
                remoteIP: ip,
                reverseDNS: resolveDNS ? (dnsCache[ip] ?? nil) : nil,
                ports: g.ports,
                connectionCount: g.count,
                isPublic: publicFlags[ip] ?? false,
                geo: geo ? geoCache[ip] : nil
            )
        }
        return endpoints.sorted {
            $0.connectionCount != $1.connectionCount
                ? $0.connectionCount > $1.connectionCount
                : $0.remoteIP < $1.remoteIP
        }
    }

    /// Reject placeholders / unspecified literals that can't be a real peer.
    private func isRoutableLiteral(_ ip: String) -> Bool {
        switch ip {
        case "", "*", "0.0.0.0", "::", "::0": false
        default: true
        }
    }

    // MARK: Bounded fan-out helpers

    /// Run an `async` transform over `keys`, never more than `maxConcurrent` in
    /// flight at once. Order of the returned pairs is unspecified.
    private static func mapBoundedAsync<V: Sendable>(
        _ keys: [String],
        maxConcurrent: Int,
        _ transform: @Sendable @escaping (String) async -> V
    ) async -> [(String, V)] {
        guard !keys.isEmpty else { return [] }
        let limit = max(1, min(maxConcurrent, keys.count))

        return await withTaskGroup(of: (String, V).self) { group in
            var index = 0
            while index < limit {
                let key = keys[index]; index += 1
                group.addTask { (key, await transform(key)) }
            }

            var results: [(String, V)] = []
            results.reserveCapacity(keys.count)
            while let pair = await group.next() {
                results.append(pair)
                if index < keys.count {
                    let key = keys[index]; index += 1
                    group.addTask { (key, await transform(key)) }
                }
            }
            return results
        }
    }
}
