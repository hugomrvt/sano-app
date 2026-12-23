//
//  main.swift
//  SanoFanHelper  (privileged daemon)
//
//  Entry point for the root-only fan-control helper. Launched by `launchd`
//  (registered from the app via `SMAppService.daemon(_:)`), listens on a Mach
//  service, and performs the SMC writes the app cannot.
//
//  Embedded at `Sano.app/Contents/Library/LaunchDaemons/` next to its launchd
//  plist (see project.yml). Only useful in a build signed with a real Apple team:
//  ad-hoc / unsigned, it refuses to start (no Team ID to pin clients to).
//

import Foundation
import Security

// The Mach service name MUST match `MachServices` in the launchd plist AND
// `PrivilegedFanBackend.machServiceName`.
let machServiceName = "at.mourlev.Sano.FanHelper"

/// The Team ID this helper itself is signed with, or `nil` when ad-hoc/unsigned.
/// Read from our own signature so the client pin can never drift from the team
/// that actually signed the build.
func ownTeamID() -> String? {
    var me: SecCode?
    var staticMe: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
          SecCodeCopyStaticCode(me, [], &staticMe) == errSecSuccess, let staticMe,
          SecCodeCopySigningInformation(staticMe, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
    else { return nil }
    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
}

// SECURITY (TG Pro / CVE-2019-13013 lesson): a root helper must not trust any
// caller. Fail closed without a Team ID, and let the system reject every client
// that is not the genuine Sano app signed by the SAME team.
guard let team = ownTeamID(), !team.isEmpty else {
    NSLog("SanoFanHelper: no Team ID in own signature — refusing to run.")
    exit(1)
}

// Fail safe at both ends of our life: never inherit, and never leave behind, a fan
// pinned in manual mode (previous crash; launchd stopping us when the user turns
// the background item off in System Settings).
func resetFans() { try? SMCFanWriter()?.setAuto(fanID: -1) }
resetFans()
signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler { resetFans(); exit(0) }
termSource.resume()

let delegate = FanControlListenerDelegate()

// A Mach-service listener (the privileged-daemon flavour), NOT an anonymous one.
// A debuggable client (get-task-allow, i.e. any Xcode Debug build of the app) is
// refused too: another local process could attach to it and drive us through it.
let listener = NSXPCListener(machServiceName: machServiceName)
listener.setConnectionCodeSigningRequirement(
    "anchor apple generic and identifier \"at.mourlev.sano\" "
    + "and certificate leaf[subject.OU] = \"\(team)\" "
    + "and !(entitlement[\"com.apple.security.get-task-allow\"] exists)")
listener.delegate = delegate
listener.resume()

// Park the main thread on the run loop forever; XPC connections are serviced on
// listener-managed queues. launchd owns this process's lifecycle.
RunLoop.main.run()
