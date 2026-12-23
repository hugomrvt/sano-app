//
//  FanControlHelper.swift
//  SanoFanHelper  (privileged daemon — NOT part of the default app build)
//
//  The XPC listener delegate + service object for the privileged fan-control
//  helper. Runs as root under `launchd`, registered by the app through
//  `SMAppService.daemon(_:)`. NOT compiled into SanoCore / SanoApp; built only
//  as the signed `SanoFanHelper` executable (the integrator wires the target in
//  for a signed build — it cannot run on this machine: 0 signing identities).
//
//  ⚠️ SECURITY (TG Pro / CVE-2019-13013 lesson) ───────────────────────────────
//  A root helper MUST NOT trust any caller. Before accepting a connection we
//  verify the *client's* code signature against a designated requirement pinned
//  to our Team ID + bundle identifier, using the connection's audit token. Any
//  process that does not satisfy the requirement is rejected, so a malicious local
//  binary cannot drive the fans. We re-clamp every target server-side as well.
//
//  NOTE: `FanControlHelperProtocol` is the shared contract declared in SanoCore
//  (`PrivilegedHelperXPC.swift`). In a real signed build that one protocol file is
//  shared between the app and this helper target.
//

import Foundation

/// The object vended over XPC: implements the fan-control protocol by delegating
/// to the root-only `SMCFanWriter`.
final class FanControlHelper: NSObject, FanControlHelperProtocol, Sendable {

    /// Bump in lockstep with the app's embedded copy so the app can confirm the
    /// installed helper matches before trusting the write path.
    static let version = "1.0.0"

    private let writer = SMCFanWriter()

    // MARK: - FanControlHelperProtocol

    func setFanTarget(fanID: Int,
                      rpm: Double,
                      safeRPM: Double,
                      maxRPM: Double,
                      reply: @escaping (NSError?) -> Void) {
        // `safeRPM`/`maxRPM` from the caller are advisory only — `SMCFanWriter`
        // re-reads `F{n}Sf`/`F{n}Mx` from the SMC and re-clamps. We never trust
        // bounds supplied across the connection.
        guard let writer else {
            reply(Self.error(.smcUnavailable, "AppleSMC user client unavailable"))
            return
        }
        do {
            try writer.setFanTarget(fanID: fanID, rpm: rpm)
            reply(nil)
        } catch {
            reply(Self.error(.writeFailed, "setFanTarget(\(fanID)) failed: \(error)"))
        }
    }

    func setAuto(fanID: Int, reply: @escaping (NSError?) -> Void) {
        guard let writer else {
            reply(Self.error(.smcUnavailable, "AppleSMC user client unavailable"))
            return
        }
        do {
            try writer.setAuto(fanID: fanID)
            reply(nil)
        } catch {
            reply(Self.error(.writeFailed, "setAuto(\(fanID)) failed: \(error)"))
        }
    }

    func helperVersion(reply: @escaping (String) -> Void) {
        reply(Self.version)
    }

    // MARK: - NSError mapping

    enum Code: Int {
        case smcUnavailable = 1
        case writeFailed    = 2
    }

    private static func error(_ code: Code, _ message: String) -> NSError {
        NSError(domain: "at.mourlev.Sano.FanHelper",
                code: code.rawValue,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// The `NSXPCListener` delegate that vends a `FanControlHelper`.
///
/// Client trust is NOT decided here: `main.swift` pins the listener with
/// `setConnectionCodeSigningRequirement` (bundle id + this helper's own Team ID),
/// so the system rejects any other caller — from the kernel audit token, never a
/// spoofable pid — before this delegate is ever asked.
final class FanControlListenerDelegate: NSObject, NSXPCListenerDelegate {

    func listener(_ listener: NSXPCListener,
                  shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        let helper = FanControlHelper()
        newConnection.exportedInterface = NSXPCInterface(with: FanControlHelperProtocol.self)
        newConnection.exportedObject = helper
        // Fail safe: if the app quits or crashes mid-override, hand every fan back
        // to firmware control instead of leaving it pinned at a manual target.
        newConnection.invalidationHandler = { helper.setAuto(fanID: -1) { _ in } }
        newConnection.resume()
        return true
    }
}
