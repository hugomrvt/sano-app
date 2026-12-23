import Darwin
import Foundation

// MARK: - Pure value types (Sendable, no pointers escape)

/// One process's cumulative counters captured in a single read.
///
/// A pure value type: every `libproc` call that produces it lives inside a
/// synchronous, `nonisolated` function and only this `Sendable` struct crosses
/// back out. No `UnsafePointer`/`UnsafeMutableRawPointer` ever reaches the
/// actor boundary.
struct ProcessSnapshot: Sendable {
    let pid: pid_t
    let executable: String
    /// Cumulative CPU time (user + system) in nanoseconds — diffed across two
    /// reads to derive an instantaneous CPU percentage.
    let cpuNanos: UInt64
    /// Resident (physical) memory footprint in bytes.
    let residentBytes: UInt64
    /// Cumulative bytes read from disk by this process (logical I/O).
    let diskReadBytes: UInt64
    /// Cumulative bytes written to disk by this process (logical I/O).
    let diskWriteBytes: UInt64

    func cpuPercent(since previous: ProcessSnapshot?, elapsed: Double) -> Double {
        guard elapsed > 0, let previous, executable == previous.executable,
              cpuNanos >= previous.cpuNanos else { return 0 }
        return Double(cpuNanos - previous.cpuNanos) / (elapsed * 1_000_000_000) * 100
    }
}

/// `pti_total_*` and `ri_*_time` are Mach absolute-time ticks, not nanoseconds
/// (125/3 on Apple Silicon, 1/1 on Intel). Measured against CLOCK_PROCESS_CPUTIME_ID.
enum MachTime {
    static let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info()
        mach_timebase_info(&info)
        return info.denom == 0 ? (1, 1) : (UInt64(info.numer), UInt64(info.denom))
    }()

    static func nanos(_ ticks: UInt64) -> UInt64 {
        ticks.multipliedReportingOverflow(by: timebase.numer).partialValue / timebase.denom
    }
}

/// Pure, `nonisolated` reader for per-process telemetry via `libproc`.
///
/// All work is best-effort: a process that vanishes mid-scan, or one we lack
/// the entitlement to inspect, is silently skipped (graceful degradation) rather
/// than failing the whole sample.
enum ProcessReader {
    /// Enumerate all live PIDs and read CPU/memory/I-O for each. Returns `[]` on
    /// total failure.
    static func read() -> [ProcessSnapshot] {
        let pids = listPIDs()
        guard !pids.isEmpty else { return [] }

        var out: [ProcessSnapshot] = []
        out.reserveCapacity(pids.count)
        for pid in pids where pid > 0 {
            if let snap = readOne(pid) {
                out.append(snap)
            }
        }
        return out
    }

    /// `proc_listpids(PROC_ALL_PIDS)` with the standard two-call size probe.
    private static func listPIDs() -> [pid_t] {
        let stride = MemoryLayout<pid_t>.stride

        // Size probe: a nil buffer returns the byte count the kernel would fill.
        let neededBytes = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard neededBytes > 0 else { return [] }

        // Over-allocate a little: the process table can grow between the probe
        // and the fill call.
        let capacity = Int(neededBytes) / stride + 32
        var pids = [pid_t](repeating: 0, count: capacity)

        let filledBytes = pids.withUnsafeMutableBytes { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return proc_listpids(UInt32(PROC_ALL_PIDS), 0, base, Int32(raw.count))
        }
        guard filledBytes > 0 else { return [] }

        let count = min(Int(filledBytes) / stride, pids.count)
        return Array(pids[0..<count])
    }

    /// Read CPU time, resident memory, and disk I/O for a single PID. Returns
    /// `nil` if the task info read fails (process gone, or insufficient rights).
    private static func readOne(_ pid: pid_t) -> ProcessSnapshot? {
        // --- CPU + resident memory: PROC_PIDTASKINFO ---
        var task = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
        let rc = withUnsafeMutablePointer(to: &task) { ptr -> Int32 in
            proc_pidinfo(pid, PROC_PIDTASKINFO, 0, ptr, taskSize)
        }
        // A short/zero return means EPERM/ESRCH or a truncated copy — skip it.
        guard rc == taskSize else { return nil }

        let cpuNanos = MachTime.nanos(task.pti_total_user &+ task.pti_total_system)
        let residentBytes = task.pti_resident_size

        // --- Disk I/O: RUSAGE_INFO_CURRENT (best-effort, zero on failure) ---
        var diskRead: UInt64 = 0
        var diskWrite: UInt64 = 0
        var usage = rusage_info_current()
        let rusageRC = withUnsafeMutablePointer(to: &usage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        if rusageRC == 0 {
            diskRead = usage.ri_diskio_bytesread
            diskWrite = usage.ri_diskio_byteswritten
        }

        return ProcessSnapshot(
            pid: pid,
            executable: executable(for: pid),
            cpuNanos: cpuNanos,
            residentBytes: residentBytes,
            diskReadBytes: diskRead,
            diskWriteBytes: diskWrite
        )
    }

    /// Full path when available, otherwise the short process name or PID.
    private static func executable(for pid: pid_t) -> String {
        // PROC_PIDPATHINFO_MAXSIZE is marked unavailable in recent SDKs ("structure
        // not supported"), so use its definition directly: (4 * MAXPATHLEN).
        var pathBuf = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathRC = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if pathRC > 0 {
            return String(decoding: pathBuf.prefix(Int(pathRC)).prefix { $0 != 0 }, as: UTF8.self)
        }

        var nameBuf = [UInt8](repeating: 0, count: 256)
        let nameRC = proc_name(pid, &nameBuf, UInt32(nameBuf.count))
        if nameRC > 0 {
            let short = String(decoding: nameBuf.prefix(Int(nameRC)).prefix { $0 != 0 }, as: UTF8.self)
            if !short.isEmpty { return short }
        }

        return "pid \(pid)"
    }
}

// MARK: - Provider

/// On-demand readings for every inspectable process, ranked by CPU.
///
/// An `actor` because it owns mutable per-PID CPU baseline state. The heavy
/// `libproc` enumeration is a pure `nonisolated` call returning `Sendable`
/// value types; nothing unsafe crosses the actor boundary.
public actor ProcessProvider: MetricProvider {
    static let sharedSampleLimit = 12 * 4  // Four consecutive metrics per CPU-ranked process.
    public nonisolated var moduleID: ModuleID { .process }
    public nonisolated var preferredInterval: Duration { .seconds(2) }
    public nonisolated var isExpensive: Bool { true }   // on-demand only

    /// In-call settling window used when no fresh cross-call baseline exists, so
    /// even a cold first refresh yields a real CPU reading (à la `top -l 2`).
    private let settleWindow: Duration = .milliseconds(350)

    /// Bounds within which a stored cross-call baseline is trusted for a delta.
    /// Below the floor the elapsed time is too small to be meaningful; above the
    /// ceiling the prior sample is stale (pane was closed/backgrounded) and we
    /// re-settle in-call instead.
    private let minElapsed: Double = 0.1
    private let maxElapsed: Double = 30.0

    private let clock = ContinuousClock()

    private var lastCPU: [pid_t: ProcessSnapshot] = [:]
    private var metadata: [pid_t: (executable: String, labels: [String: String])] = [:]
    /// Instant the `lastCPU` snapshot was taken, for measured-elapsed deltas.
    private var lastInstant: ContinuousClock.Instant?

    public init() {}

    public func sample() async -> [MetricSample] {
        let timestamp = Date.now

        let first = ProcessReader.read()
        let firstInstant = clock.now
        guard !first.isEmpty else { return [] }

        // Choose the baseline: a fresh prior call (fast path, single read) or an
        // in-call settling window (cold/stale, two reads).
        let baselineCPU: [pid_t: ProcessSnapshot]
        let current: [ProcessSnapshot]
        let currentInstant: ContinuousClock.Instant
        let elapsed: Double

        if let prevInstant = lastInstant,
           case let dt = seconds(prevInstant.duration(to: firstInstant)),
           dt >= minElapsed, dt <= maxElapsed {
            // Fast path: diff this single read against the prior call's counters.
            baselineCPU = lastCPU
            current = first
            currentInstant = firstInstant
            elapsed = dt
        } else {
            // Cold or stale: take a second read after a short window.
            do { try await Task.sleep(for: settleWindow) } catch { return [] }
            let second = ProcessReader.read()
            let secondInstant = clock.now
            let dt = seconds(firstInstant.duration(to: secondInstant))

            baselineCPU = Dictionary(first.map { ($0.pid, $0) },
                                     uniquingKeysWith: { lhs, _ in lhs })
            if second.isEmpty || dt <= 0 {
                // Settling failed: fall back to the first read with no CPU delta.
                current = first
                currentInstant = firstInstant
                elapsed = 0
            } else {
                current = second
                currentInstant = secondInstant
                elapsed = dt
            }
        }

        // Compute instantaneous CPU% (total CPU time over wall time; values can
        // exceed 100% on multi-core, matching the `top` convention). Any missing
        // baseline or non-monotonic delta degrades to 0 rather than spiking.
        var ranked: [(snapshot: ProcessSnapshot, cpu: Double)] = []
        ranked.reserveCapacity(current.count)
        for snap in current {
            ranked.append((snap, snap.cpuPercent(since: baselineCPU[snap.pid], elapsed: elapsed)))
        }

        // Persist the current counters as the next baseline before returning.
        lastCPU = Dictionary(current.map { ($0.pid, $0) },
                             uniquingKeysWith: { lhs, _ in lhs })
        lastInstant = currentInstant

        ranked.sort { $0.cpu > $1.cpu }
        var nextMetadata: [pid_t: (executable: String, labels: [String: String])] = [:]
        nextMetadata.reserveCapacity(ranked.count)

        var samples: [MetricSample] = []
        samples.reserveCapacity(ranked.count * 4)
        for row in ranked {
            let pid = row.snapshot.pid
            let executable = row.snapshot.executable
            let labels: [String: String]
            if let cached = metadata[pid], cached.executable == executable {
                labels = cached.labels
            } else {
                labels = Self.labels(pid: pid, executable: executable)
            }
            nextMetadata[pid] = (executable, labels)
            samples.append(MetricSample(metric: .procCPU, value: row.cpu,
                                        timestamp: timestamp, labels: labels))
            samples.append(MetricSample(metric: .procResidentBytes,
                                        value: Double(row.snapshot.residentBytes),
                                        timestamp: timestamp, labels: labels))
            samples.append(MetricSample(metric: .procDiskReadBytes,
                                        value: Double(row.snapshot.diskReadBytes),
                                        timestamp: timestamp, labels: labels))
            samples.append(MetricSample(metric: .procDiskWriteBytes,
                                        value: Double(row.snapshot.diskWriteBytes),
                                        timestamp: timestamp, labels: labels))
        }
        metadata = nextMetadata
        return samples
    }

    private static func labels(pid: pid_t, executable: String) -> [String: String] {
        let name = (executable as NSString).lastPathComponent
        var labels = ["pid": String(pid), "name": name]
        // Bundled helpers and XPC services need not register with Launch Services.
        let suffix = "/Contents/MacOS/" + name
        if executable.hasSuffix(suffix) {
            let path = executable.dropLast(suffix.count)
            labels["bundleID"] = Bundle(path: String(path))?.bundleIdentifier
        }
        return labels
    }

    /// `Duration` → seconds as `Double`, preserving sub-second precision.
    private nonisolated func seconds(_ duration: Duration) -> Double {
        let c = duration.components
        return Double(c.seconds) + Double(c.attoseconds) * 1e-18
    }
}
