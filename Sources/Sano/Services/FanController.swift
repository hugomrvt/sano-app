import Foundation

/// Errors surfaced by a `FanController` write path.
public enum FanControlError: Error, Sendable, Equatable {
    /// Control is not available on this build/machine. The default
    /// `DisabledFanBackend` throws this for every write, because the SMC write
    /// path (`F{n}Tg` + the `FS!` bitmask) needs root via a *signed* privileged
    /// helper that is not installed. This is the expected, non-alarming state of a
    /// locally-built, unsigned app.
    case controlUnavailable
    /// The requested fan index does not exist on this machine.
    case unknownFan(Int)
    /// The privileged helper rejected or could not satisfy the request.
    case helperError(String)
    /// The SMC write itself failed at the kernel boundary.
    case smcWriteFailed(String)
}

/// The fan-control abstraction.
///
/// Reading fan state is always available (it goes through the existing SMC read
/// path). *Writing* — committing a target or returning a fan to firmware/auto —
/// requires root and therefore a signed privileged helper; the safe default
/// (`DisabledFanBackend`) reports `controlAvailable == false` and makes every
/// write a no-op that throws `FanControlError.controlUnavailable`.
///
/// `Sendable` so a backend can be held by the `CoolingRuleEngine` actor and called
/// across the actor boundary.
public protocol FanController: Sendable {
    /// Whether the write path (`setTarget` / `setAuto`) can actually take effect.
    /// `false` for the default backend — the UI must surface a clear, non-alarming
    /// "requires a signed build" banner and keep manual control gated.
    var controlAvailable: Bool { get }

    /// Read the live state of every fan (RPM + envelope + safe floor + mode).
    /// Always available; returns `[]` when the SMC cannot be opened.
    func readFans() async -> [FanInfo]

    /// Command a fan to a target RPM. Implementations MUST clamp the target into
    /// the fan's `[effectiveFloor, maxRPM]` band before any SMC write. Throws
    /// `controlUnavailable` on the default backend.
    func setTarget(_ target: FanTarget, for fan: FanInfo) async throws

    /// Hand a fan (or all fans) back to firmware/automatic control. Throws
    /// `controlUnavailable` on the default backend. `nil` ⇒ all fans.
    func setAuto(fanID: Int?) async throws
}

public extension FanController {
    /// Clamp helper shared by every backend: resolve the safe RPM for a request
    /// against a fan's `[effectiveFloor, maxRPM]` band. Centralised so no backend
    /// can forget the floor.
    func clampedTarget(_ requestedRPM: Double, for fan: FanInfo) -> FanTarget {
        FanTarget(id: fan.id, rpm: fan.clamp(requestedRPM))
    }

    /// Convenience: `setAuto()` ⇒ all fans.
    func setAuto() async throws { try await setAuto(fanID: nil) }
}

/// The default, SAFE fan controller.
///
/// - `controlAvailable == false`: there is no signed privileged helper, so writes
///   cannot — and must not — touch the SMC.
/// - `readFans()` reads RPM / min / max / safe / target through a read-only SMC
///   client (the proven Apple-Silicon IOKit user-client pattern), so the fan pane
///   shows real live data even though control is disabled.
/// - `setTarget` / `setAuto` are strict no-ops that throw `controlUnavailable` —
///   they never write `F{n}Tg` or the `FS!` bitmask.
///
/// `@unchecked Sendable`: the only stored state is the SMC reader, which is itself
/// internally lock-serialised and `Sendable`.
public final class DisabledFanBackend: FanController, @unchecked Sendable {

    private let reader: SMCFanReader?

    public init() {
        self.reader = SMCFanReader()
    }

    public var controlAvailable: Bool { false }

    public func readFans() async -> [FanInfo] {
        reader?.readFans() ?? []
    }

    /// SAFE NO-OP. Control is gated behind a signed helper that is not installed,
    /// so committing a target is impossible by design. We still clamp (so the
    /// thrown error reflects the value that *would* have been written, and so the
    /// clamp path is exercised), then refuse.
    public func setTarget(_ target: FanTarget, for fan: FanInfo) async throws {
        _ = fan.clamp(target.rpm)   // exercise the floor; value intentionally discarded
        throw FanControlError.controlUnavailable
    }

    /// SAFE NO-OP. Returning a fan to auto also requires the SMC `FS!` write.
    public func setAuto(fanID: Int?) async throws {
        throw FanControlError.controlUnavailable
    }
}
