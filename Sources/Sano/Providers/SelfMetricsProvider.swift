//
//  SelfMetricsProvider.swift
//  Sano
//
//  R-PERF self-measurement — Sano measures ITS OWN resource use so the app can
//  show it in-app (transparency + a live guardrail against the PRD §6 budget of
//  < 1.5 % CPU). Reuses the same libproc knowledge as ProcessProvider, but scoped
//  to our own PID (getpid()):
//
//    • CPU %  — proc_pid_rusage(RUSAGE_INFO_CURRENT): cumulative (ri_user_time +
//               ri_system_time) in Mach ticks → ns, diffed across two reads and
//               divided by wall-clock elapsed. Values are "% of one core" (the
//               `top` convention); a single busy core reads ~100 %.
//    • Memory — proc_pidinfo(PROC_PIDTASKINFO): pti_resident_size (physical bytes).
//    • Threads — pti_threadnum (live thread count), a cheap secondary signal.
//
//  All libproc calls are entitlement-free for our OWN process and stable on
//  macOS 14/15/26 (Darwin 23/24/25), sandboxed or not.
//
//  Concurrency: an `actor` (so it is `Sendable` and satisfies
//  `MetricProvider: Sendable`). The mutable CPU baseline (last cumulative ns +
//  the instant it was taken) is actor-isolated. The raw libproc read is a pure
//  `nonisolated` function that only returns the `Sendable` `SelfSnapshot` value
//  type — no pointer ever crosses the actor boundary.
//

import Darwin
import Foundation

// MARK: - Pure value type (Sendable, no pointers escape)

/// Sano's own cumulative counters captured in a single read.
struct SelfSnapshot: Sendable {
    /// Cumulative CPU time (user + system) in nanoseconds — diffed across two
    /// reads to derive an instantaneous CPU percentage.
    let cpuNanos: UInt64
    /// Resident (physical) memory footprint in bytes.
    let residentBytes: UInt64
    /// Live thread count.
    let threadCount: Int
}

// MARK: - Pure, nonisolated reader for our own process

enum SelfReader {
    /// Read our own CPU time, resident memory, and thread count. Returns `nil` only
    /// if the (normally-infallible, own-process) task-info read fails.
    static func read() -> SelfSnapshot? {
        let pid = getpid()

        // --- Resident memory + thread count: PROC_PIDTASKINFO ---
        var task = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let rc = withUnsafeMutablePointer(to: &task) { ptr -> Int32 in
            proc_pidinfo(pid, PROC_PIDTASKINFO, 0, ptr, taskSize)
        }
        guard rc == taskSize else { return nil }

        let residentBytes = task.pti_resident_size
        let threadCount = Int(task.pti_threadnum)

        // --- CPU time: RUSAGE_INFO_CURRENT (cumulative user + system ns) ---
        // Prefer rusage's ri_user_time / ri_system_time over pti_total_*; both are
        // cumulative Mach ticks (see MachTime), but rusage is the documented R-PERF path.
        var cpuNanos = task.pti_total_user &+ task.pti_total_system
        var usage = rusage_info_current()
        let rusageRC = withUnsafeMutablePointer(to: &usage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        if rusageRC == 0 {
            cpuNanos = usage.ri_user_time &+ usage.ri_system_time
        }

        return SelfSnapshot(cpuNanos: MachTime.nanos(cpuNanos),
                            residentBytes: residentBytes,
                            threadCount: threadCount)
    }
}

// MARK: - Provider

/// Periodic `MetricProvider` that measures Sano's OWN process.
///
/// `isExpensive == false`: a single libproc read on our own PID is trivially
/// cheap, so it runs in the periodic loop and continuously feeds the in-app
/// "Performance" / self-usage card. A modest `preferredInterval` keeps the
/// measurement itself well within the < 1.5 % CPU budget it reports against.
public actor SelfMetricsProvider: MetricProvider {

    public nonisolated var moduleID: ModuleID { .system }
    public nonisolated var preferredInterval: Duration { .seconds(2) }
    // isExpensive defaults to false — this is cheap and periodic-loop safe.

    /// Cumulative CPU nanoseconds from the previous sample (cross-call baseline).
    private var lastCPUNanos: UInt64?
    /// Instant the `lastCPUNanos` snapshot was taken, for a measured wall-clock delta.
    private var lastInstant: ContinuousClock.Instant?

    /// In-call settling window used when no fresh cross-call baseline exists, so
    /// even a cold first sample yields a real CPU reading.
    private let settleWindow: Duration = .milliseconds(200)

    /// Bounds within which a stored cross-call baseline is trusted for a delta.
    /// Below the floor the elapsed time is too small to be meaningful; above the
    /// ceiling the prior sample is stale and we re-settle in-call instead.
    private let minElapsed: Double = 0.1
    private let maxElapsed: Double = 30.0

    private let clock = ContinuousClock()

    public init() {}

    public func warmUp() async {
        // Seed the CPU baseline so the very first sample() can already yield a delta.
        if let snap = SelfReader.read() {
            lastCPUNanos = snap.cpuNanos
            lastInstant = clock.now
        }
    }

    public func sample() async -> [MetricSample] {
        let timestamp = Date.now

        guard let first = SelfReader.read() else { return [] }
        let firstInstant = clock.now

        // Choose the baseline: a fresh prior call (fast path, single read) or an
        // in-call settling window (cold/stale, two reads).
        let baselineCPU: UInt64?
        let current: SelfSnapshot
        let elapsed: Double

        if let prevNanos = lastCPUNanos, let prevInstant = lastInstant,
           case let dt = Self.seconds(prevInstant.duration(to: firstInstant)),
           dt >= minElapsed, dt <= maxElapsed {
            // Fast path: diff this single read against the prior call's counter.
            baselineCPU = prevNanos
            current = first
            elapsed = dt
            lastInstant = firstInstant
        } else {
            // Cold or stale: take a second read after a short settling window.
            try? await Task.sleep(for: settleWindow)
            let secondInstant = clock.now
            let dt = Self.seconds(firstInstant.duration(to: secondInstant))
            if let second = SelfReader.read(), dt > 0 {
                baselineCPU = first.cpuNanos
                current = second
                elapsed = dt
                lastInstant = secondInstant
            } else {
                // Settling failed: report memory/threads now, no CPU delta this tick.
                baselineCPU = nil
                current = first
                elapsed = 0
                lastInstant = firstInstant
            }
        }

        // Instantaneous CPU% over wall time (% of one core; >100 % is possible on
        // multi-core). A missing baseline or non-monotonic delta degrades to 0
        // rather than spiking.
        var cpuPercent = 0.0
        if elapsed > 0, let prev = baselineCPU, current.cpuNanos >= prev {
            let deltaNanos = Double(current.cpuNanos - prev)
            cpuPercent = max(0, (deltaNanos / (elapsed * 1_000_000_000)) * 100.0)
        }

        // Persist the current counter as the next baseline.
        lastCPUNanos = current.cpuNanos

        return [
            MetricSample(metric: .selfCPU, value: cpuPercent, timestamp: timestamp),
            MetricSample(metric: .selfResidentBytes,
                         value: Double(current.residentBytes), timestamp: timestamp),
        ]
    }

    /// `Duration` → seconds as `Double`, preserving sub-second precision.
    private static func seconds(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) + Double(c.attoseconds) * 1e-18
    }
}
