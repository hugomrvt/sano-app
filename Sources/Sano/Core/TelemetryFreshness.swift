import Foundation

/// Whether the live telemetry stream is still current enough to call "live".
public enum TelemetryFreshness: Equatable, Sendable {
    case collecting
    case live
    case stale

    public init(
        lastTick: Date?,
        now: Date = .now,
        staleAfter: TimeInterval = 10
    ) {
        guard let lastTick else {
            self = .collecting
            return
        }
        self = now.timeIntervalSince(lastTick) <= max(0, staleAfter) ? .live : .stale
    }
}
