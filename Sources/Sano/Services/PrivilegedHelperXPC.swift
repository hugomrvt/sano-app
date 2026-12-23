import Foundation

/// The XPC contract between the (sandboxed, unsigned-here) app and the privileged
/// `launchd` daemon that would perform the actual SMC writes as root.
///
/// IMPORTANT — this file only DECLARES the protocol. The helper executable itself
/// is NOT built here (see the epic notes): with zero signing identities on this
/// machine the daemon can neither be signed nor installed via `SMAppService`, so
/// no write ever reaches the SMC. `PrivilegedFanBackend` holds the (gated) client
/// side so a signed build can wire it up later without re-architecting.
///
/// SECURITY (TG Pro / CVE-2019-13013 lesson): a privileged helper must NOT trust
/// any caller. The real helper implementation MUST verify the connecting client's
/// code signature (audit token → `SecCode` → designated-requirement match against
/// the app's Team ID) inside `NSXPCListener.shouldAccept(newConnection:)` and
/// reject anything else, so a malicious local process cannot drive the fans.
///
/// `@objc` + `NSXPCConnection`-compatible: every method is one-way-ish with a
/// completion reply, all parameters are property-list / `NSError` types.
@objc public protocol FanControlHelperProtocol {
    /// Command a single fan to an (already app-side clamped) RPM target. The helper
    /// re-clamps to `[safeRPM, maxRPM]` it reads itself before writing `F{n}Tg`,
    /// and flips that fan's `FS!` manual bit. Never trusts the passed bounds.
    func setFanTarget(fanID: Int,
                      rpm: Double,
                      safeRPM: Double,
                      maxRPM: Double,
                      reply: @escaping (NSError?) -> Void)

    /// Return one fan (or all, `fanID < 0`) to firmware/automatic control by
    /// clearing its `FS!` manual bit.
    func setAuto(fanID: Int, reply: @escaping (NSError?) -> Void)

    /// Liveness / version handshake so the app can confirm the installed helper
    /// matches the embedded one before trusting the write path.
    func helperVersion(reply: @escaping (String) -> Void)
}
