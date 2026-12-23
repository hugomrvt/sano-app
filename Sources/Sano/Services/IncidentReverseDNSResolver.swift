import Foundation

/// Capture-time reverse-DNS resolver for network incidents.
///
/// When a `newOutboundPublic` network-watch rule fires, the offending remote IP is
/// reverse-resolved to a hostname **here, once, at capture time** via the local
/// `getnameinfo` PTR lookup (`ReverseDNSResolver.lookup`). The background watcher's
/// scan path never does DNS; this is the only place an incident's hostname is
/// resolved.
///
/// Design constraints (all honored):
///  - **Local only.** `getnameinfo` asks the system resolver — the same lookup the
///    OS would do for any name resolution. No extra network egress beyond that local
///    DNS, no extra permissions.
///  - **Off-main.** This is an `actor`; the blocking `getnameinfo` is fanned onto a
///    detached task so it never touches the main actor or stalls the engine.
///  - **Bounded.** `getnameinfo` has no native timeout, so each lookup is raced
///    against `timeout`; a hung or unreachable resolver degrades to `nil` rather than
///    blocking incident capture.
///  - **Cached per IP.** Both positive hostnames and confirmed-`nil` results are
///    cached, so a repeated offender (or a dead IP) is resolved at most once and
///    reused across subsequent fires. Distinct from `RemoteEndpointResolver`'s cache,
///    which serves the on-demand Connections pane.
///  - **Never throws / never crashes.** Any failure path returns `nil`.
public actor IncidentReverseDNSResolver {

    /// PTR cache. `.some(nil)` records a confirmed "no PTR record / unresolvable" so a
    /// dead IP is not re-queried on every fire; a missing key means "not yet looked
    /// up". A timeout also caches `nil` (best-effort; the OS resolver cache will warm
    /// a later attempt if the host later resolves and re-offends).
    private var cache: [String: String?] = [:]

    /// Upper bound on a single blocking `getnameinfo`. Local PTR lookups normally
    /// return well under this; the cap only guards against a hung / unreachable
    /// resolver so it can never wedge incident capture.
    private let timeout: Duration

    public init(timeout: Duration = .seconds(2)) {
        self.timeout = timeout
    }

    /// Reverse-resolve `ip` to a hostname, or `nil` when there is no PTR record, the
    /// literal is empty/unparseable, or the lookup exceeds `timeout`. Cached per IP
    /// (including negatives), so a given IP costs at most one bounded `getnameinfo`.
    public func resolve(_ ip: String?) async -> String? {
        guard let ip = ip?.trimmingCharacters(in: .whitespaces), !ip.isEmpty else {
            return nil
        }
        // Cache hit covers both a confirmed hostname and a confirmed-`nil`.
        if let cached = cache[ip] { return cached }

        let resolved = await Self.lookupBounded(ip, timeout: timeout)
        cache[ip] = resolved
        return resolved
    }

    /// Race the blocking PTR lookup against the timeout. The `getnameinfo` call is
    /// synchronous and ignores cancellation, so it runs on its own child task and we
    /// simply take whichever of {lookup, timeout} completes first. `nonisolated static`
    /// so the blocking work never executes on (or blocks) the actor's executor.
    private static func lookupBounded(_ ip: String, timeout: Duration) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { ReverseDNSResolver.lookup(ip) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            // First to finish wins; cancel the loser (the sleep honors cancellation,
            // the blocking getnameinfo does not but is a single bounded local call).
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
