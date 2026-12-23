import Foundation
#if SANO_SIGNED_HELPER
import ServiceManagement
#endif

/// A `FanController` that drives the fans through the **signed privileged helper**
/// (`SanoFanHelper`) over `NSXPCConnection`, registering it on demand via
/// `SMAppService.daemon(_:)`.
///
/// The XPC contract lives in `PrivilegedHelperXPC.swift` (`FanControlHelperProtocol`);
/// this class contains the registration / connection / proxy-call plumbing, gated
/// behind the `SANO_SIGNED_HELPER` compilation condition. On this machine that
/// flag is **never** set (0 signing identities), so:
///
///   • `ServiceManagement` is **not** imported — SanoCore stays Foundation-only.
///   • `controlAvailable` is hard-`false`.
///   • every write throws `FanControlError.controlUnavailable`.
///
/// A signed build (Apple Developer account, packaged `.app` with an embedded,
/// code-signed `SanoFanHelper` daemon under `Contents/Library/LaunchDaemons/`)
/// would compile with `-D SANO_SIGNED_HELPER`, at which point the live path
/// below becomes real and `controlAvailable` reflects the helper's registration +
/// reachability.
///
/// ── SAFETY (non-negotiable) ──────────────────────────────────────────────────
/// Even in a signed build this object never bypasses the floor: every target is
/// run through `FanInfo.clamp` (→ `[effectiveFloor, maxRPM]`) before it is sent,
/// AND the helper itself re-reads `F{n}Sf`/`F{n}Mx` and re-clamps server-side, so
/// a compromised or buggy app process can never command a fan below the firmware
/// safe minimum. The helper additionally verifies the *client's* code signature
/// (Team ID / designated requirement) before accepting any connection
/// (TG Pro / CVE-2019-13013 lesson).
///
/// `connectionLock` protects the XPC connection and cached registration status.
/// The read path delegates to the internally-locked `SMCFanReader`.
public final class PrivilegedFanBackend: FanController, @unchecked Sendable {

    /// The launchd label of the privileged daemon. MUST match:
    ///   • the helper's `CFBundleIdentifier` / `MachServices` key in its launchd
    ///     plist (`Contents/Library/LaunchDaemons/<label>.plist`), and
    ///   • the literal in `SanoFanHelper/main.swift` (kept identical on purpose).
    public static let machServiceName = "at.mourlev.Sano.FanHelper"

    /// The launchd plist file name registered through `SMAppService.daemon(_:)`.
    public static let daemonPlistName = "at.mourlev.Sano.FanHelper.plist"

    /// Read-only SMC client for `readFans()` — reading never needs the helper.
    private let reader: SMCFanReader?

    /// Serialises lazy creation / teardown of the XPC connection.
    private let connectionLock = NSLock()

    #if SANO_SIGNED_HELPER
    /// The live XPC connection, created on first write and reused. Invalidated and
    /// dropped on interruption so the next call re-establishes it.
    private var connection: NSXPCConnection?
    private var availability = FanControlAvailability()
    #endif

    public init() {
        self.reader = SMCFanReader()
    }

    // MARK: - Capability gate

    /// Whether the write path can actually take effect.
    ///
    /// Hard-`false` unless built `SANO_SIGNED_HELPER` **and** the daemon is
    /// registered/enabled via `SMAppService`. On this unsigned machine the whole
    /// branch is compiled out, so this is a constant `false` and the UI keeps
    /// manual control gated behind the "requires a signed build" banner.
    public var controlAvailable: Bool {
        #if SANO_SIGNED_HELPER
        let now = ContinuousClock.now
        if let cached = connectionLock.withLock({ availability.value(at: now) }) { return cached }
        let enabled = SMAppService.daemon(plistName: Self.daemonPlistName).status == .enabled
        return connectionLock.withLock { availability.store(enabled, at: now) }
        #else
        return false
        #endif
    }

    // MARK: - Read path (always available)

    public func readFans() async -> [FanInfo] {
        reader?.readFans() ?? []
    }

    // MARK: - Write path (gated)

    /// Command a fan to a target RPM through the privileged helper.
    ///
    /// Disabled build: clamps (to exercise the floor) then refuses — never touches
    /// the SMC, never opens a connection.
    public func setTarget(_ target: FanTarget, for fan: FanInfo) async throws {
        // Always clamp app-side first; the helper re-clamps server-side as well.
        let safeRPM = fan.clamp(target.rpm)

        #if SANO_SIGNED_HELPER
        let (id, floor, maxRPM) = (fan.id, fan.effectiveFloor, fan.maxRPM)
        try await callHelper { $0.setFanTarget(fanID: id, rpm: safeRPM, safeRPM: floor, maxRPM: maxRPM, reply: $1) }
        #else
        _ = safeRPM   // value intentionally discarded; control is gated off.
        throw FanControlError.controlUnavailable
        #endif
    }

    /// Hand a fan (or all fans, `nil`) back to firmware/automatic control.
    public func setAuto(fanID: Int?) async throws {
        #if SANO_SIGNED_HELPER
        try await callHelper { $0.setAuto(fanID: fanID ?? -1, reply: $1) }
        #else
        throw FanControlError.controlUnavailable
        #endif
    }

    // MARK: - Registration + connection (signed build only)

    #if SANO_SIGNED_HELPER

    /// Register the privileged daemon with `launchd` via `SMAppService`. Run once
    /// at the user's first opt-in; surfaces an approval prompt in System Settings.
    /// Throws if registration fails (e.g. user declined). Idempotent: a second
    /// call on an already-enabled service is a no-op.
    public func register() throws {
        defer { connectionLock.withLock { availability = FanControlAvailability() } }
        let service = SMAppService.daemon(plistName: Self.daemonPlistName)
        guard service.status != .enabled else { return }
        try service.register()
    }

    /// The user's opt-in: register the daemon and, while macOS still wants the
    /// user's approval, open System Settings ▸ Login Items so they can give it.
    /// Returns a user-facing error message, or `nil` (enabled / awaiting approval).
    public func enable() -> String? {
        let service = SMAppService.daemon(plistName: Self.daemonPlistName)
        do {
            try register()
        } catch {
            // A daemon awaiting approval reports it by throwing; anything else is real.
            guard service.status == .requiresApproval else { return error.localizedDescription }
        }
        if service.status != .enabled { SMAppService.openSystemSettingsLoginItems() }
        return nil
    }

    /// Unregister the daemon (e.g. when the user turns control back off).
    public func unregister() async throws {
        defer { connectionLock.withLock { availability = FanControlAvailability() } }
        let service = SMAppService.daemon(plistName: Self.daemonPlistName)
        try await service.unregister()
        connectionLock.withLock {
            connection?.invalidate()
            connection = nil
        }
    }

    /// Send one request to the helper over the (lazily opened) privileged XPC
    /// connection and await its reply. The remote interface is
    /// `FanControlHelperProtocol` (`PrivilegedHelperXPC.swift`).
    ///
    /// The proxy is created per call so its error handler belongs to THIS
    /// request: XPC runs exactly one of {error handler, reply}, so the
    /// continuation is resumed exactly once.
    private func callHelper(
        _ request: (FanControlHelperProtocol, @escaping (NSError?) -> Void) -> Void
    ) async throws {
        guard controlAvailable else { throw FanControlError.controlUnavailable }

        let conn = liveConnection()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let proxy = conn.remoteObjectProxyWithErrorHandler { error in
                cont.resume(throwing: FanControlError.helperError(error.localizedDescription))
            }
            guard let helper = proxy as? FanControlHelperProtocol else {
                cont.resume(throwing: FanControlError.helperError("helper proxy type mismatch"))
                return
            }
            request(helper) { err in
                if let err {
                    cont.resume(throwing: FanControlError.helperError(err.localizedDescription))
                } else {
                    cont.resume()
                }
            }
        }
    }

    /// Return the existing connection or create a fresh one. Serialised so two
    /// concurrent writes share a single connection.
    private func liveConnection() -> NSXPCConnection {
        connectionLock.lock(); defer { connectionLock.unlock() }
        if let existing = connection { return existing }

        let conn = NSXPCConnection(machServiceName: Self.machServiceName,
                                   options: .privileged)
        conn.remoteObjectInterface = NSXPCInterface(with: FanControlHelperProtocol.self)

        // Drop our cached connection on the far side going away so the next call
        // re-establishes cleanly.
        // Only forget THIS connection: a late callback from an older one must not
        // drop its replacement (releasing it would make the helper reset the fans).
        let id = ObjectIdentifier(conn)
        let forget: @Sendable () -> Void = { [weak self] in
            guard let self else { return }
            self.connectionLock.withLock {
                if self.connection.map(ObjectIdentifier.init) == id { self.connection = nil }
            }
        }
        conn.invalidationHandler = forget
        conn.interruptionHandler = forget

        conn.resume()
        connection = conn
        return conn
    }

    #endif
}

struct FanControlAvailability {
    private var enabled: Bool?
    private var checkedAt = ContinuousClock.now

    func value(at now: ContinuousClock.Instant) -> Bool? {
        guard let enabled, now < checkedAt.advanced(by: .seconds(enabled ? 30 : 2)) else { return nil }
        return enabled
    }

    mutating func store(_ enabled: Bool, at started: ContinuousClock.Instant) -> Bool {
        // A newer lookup or registration change can finish while this status read is unlocked.
        guard started >= checkedAt else { return enabled } // stale: answer, don't store
        checkedAt = started
        self.enabled = enabled
        return enabled
    }
}
