import Foundation
import os

/// Persistence / engine subsystems that can fail at runtime. Each gets its own
/// `os.Logger` category so `log stream --predicate 'subsystem == "at.mourlev.sano"'`
/// can be filtered per area.
public enum DiagnosticsSubsystem: String, CaseIterable, Sendable {
    case history       // SQLite time-series store
    case glanceBridge  // App Group widget bridge
    case alerts        // AlertEngine rule persistence
    case cooling       // CoolingRuleEngine rule persistence + fan writes
    case incidents     // IncidentStore JSON journal
}

/// A capability the app runs without on this install. Unlike a transient failure
/// these are steady states — surfaced once in Settings, not counted.
public enum DegradedCapability: String, CaseIterable, Sendable {
    case appGroupUnavailable   // widget shows placeholder data
    case ioReportUnavailable   // package power / cluster frequency metrics absent
    case fanControlUnavailable // helper not signed: fan writes are no-ops
}

/// A point-in-time copy of the diagnostics state for the UI.
public struct DiagnosticsSnapshot: Sendable, Equatable {
    public struct Failure: Sendable, Equatable {
        public let count: Int
        public let lastMessage: String
        public let lastAt: Date
    }
    public let failures: [DiagnosticsSubsystem: Failure]
    public let degraded: Set<DegradedCapability>

    public var isHealthy: Bool { failures.isEmpty && degraded.isEmpty }
}

/// Central runtime health: unified logging plus in-memory failure counters and
/// degraded-capability flags. Every formerly-silent `try?` funnels through
/// `report(_:_:error:)` so persistence failures are visible in the log stream
/// and in the Settings health section instead of vanishing.
///
/// Lock-based rather than an actor so synchronous code (SQLite callbacks,
/// static bridge functions, provider warm-up) can report without hopping
/// isolation domains.
public final class Diagnostics: @unchecked Sendable {

    public static let shared = Diagnostics()

    public static let logSubsystem = "at.mourlev.sano"

    private let lock = NSLock()
    private var failures: [DiagnosticsSubsystem: DiagnosticsSnapshot.Failure] = [:]
    private var degraded: Set<DegradedCapability> = []

    private let loggers: [DiagnosticsSubsystem: Logger]

    public init() {
        var loggers: [DiagnosticsSubsystem: Logger] = [:]
        for subsystem in DiagnosticsSubsystem.allCases {
            loggers[subsystem] = Logger(subsystem: Self.logSubsystem, category: subsystem.rawValue)
        }
        self.loggers = loggers
    }

    /// Log a failure and bump the subsystem's counter. `error` is appended when present.
    public func report(_ subsystem: DiagnosticsSubsystem, _ message: String, error: Error? = nil, now: Date = .now) {
        let full = error.map { "\(message): \($0)" } ?? message
        loggers[subsystem]?.error("\(full, privacy: .public)")
        lock.lock()
        let previous = failures[subsystem]
        failures[subsystem] = .init(count: (previous?.count ?? 0) + 1, lastMessage: full, lastAt: now)
        lock.unlock()
    }

    /// Mark a capability as degraded on this install. Idempotent; logged once.
    public func flag(_ capability: DegradedCapability) {
        lock.lock()
        let inserted = degraded.insert(capability).inserted
        lock.unlock()
        if inserted {
            Logger(subsystem: Self.logSubsystem, category: "capability")
                .notice("degraded: \(capability.rawValue, privacy: .public)")
        }
    }

    /// Clear a degraded flag (e.g. the App Group became available after signing).
    public func unflag(_ capability: DegradedCapability) {
        lock.lock()
        degraded.remove(capability)
        lock.unlock()
    }

    public func snapshot() -> DiagnosticsSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return DiagnosticsSnapshot(failures: failures, degraded: degraded)
    }

    /// Reset counters (used by tests and the Settings "clear" action).
    public func reset() {
        lock.lock()
        failures.removeAll()
        degraded.removeAll()
        lock.unlock()
    }
}
