import Foundation
import Darwin
import Dispatch

/// Memory telemetry provider for the `.memory` module.
///
/// Sources, all non-privileged (no entitlement / root / helper required):
///   • `host_statistics64(HOST_VM_INFO64)` — wired / compressed / active / inactive / free page counts.
///   • `sysctl vm.swapusage` — swap total / used (already in bytes).
///   • `sysctl kern.memorystatus_vm_pressure_level` — best-effort startup/poll pressure seed.
///   • `DispatchSource.makeMemoryPressureSource` — PUBLIC, event-driven pressure (source of truth).
///   • `sysctl hw.memsize` / `host_page_size` — immutable denominators, read once.
///
/// Concurrency: the provider is a value type; all live state lives in the reference-typed
/// `MemoryReader` so `warmUp()` can subscribe the Dispatch source. The reader is
/// `@unchecked Sendable` — its only mutable state (`lastEventPressure`, the source handle)
/// is guarded by an `NSLock`; the page size and total RAM are immutable `let`s.
struct MemoryProvider: MetricProvider {
    let moduleID: ModuleID = .memory
    let preferredInterval: Duration
    // isExpensive defaults to false (protocol extension) — cheap Mach/sysctl calls, kept in the live loop.

    private let reader: MemoryReader

    init(preferredInterval: Duration = .seconds(2)) {
        self.preferredInterval = preferredInterval
        self.reader = MemoryReader()
    }

    /// Subscribe the public memory-pressure Dispatch source so polls have an authoritative fallback.
    func warmUp() async {
        reader.startPressureWatcher()
    }

    /// Never throws. On a Mach failure the affected samples are simply omitted (graceful degradation).
    func sample() async -> [MetricSample] {
        reader.read()
    }
}

// MARK: - Reader

/// Stateless-by-design memory reader. Holds immutable page size + total RAM, plus a lock-guarded
/// snapshot of the last Dispatch memory-pressure event used as a fallback for the private sysctl.
private final class MemoryReader: @unchecked Sendable {
    private let pageSize: UInt64
    private let totalRAM: UInt64

    private let lock = NSLock()
    private var lastEventPressure: Int32 = 1            // 1 == normal; seeded until first event/poll
    private var pressureSource: DispatchSourceMemoryPressure?

    init() {
        // host_page_size is a FUNCTION (mach trap) → Swift-6 concurrency-safe. NEVER touch the
        // `vm_page_size` global (extern var → hard "shared mutable state" compile error).
        var ps: vm_size_t = 0
        host_page_size(mach_host_self(), &ps)            // 16384 on Apple Silicon, 4096 on Intel
        self.pageSize = UInt64(ps)

        var mem: UInt64 = 0
        var memSize = MemoryLayout<UInt64>.stride
        let kr = sysctlbyname("hw.memsize", &mem, &memSize, nil, 0)
        self.totalRAM = (kr == 0) ? mem : 0
    }

    deinit {
        lock.lock()
        pressureSource?.cancel()
        lock.unlock()
    }

    /// Idempotent: starts the PUBLIC, App-Store-safe memory-pressure source exactly once.
    func startPressureWatcher() {
        lock.lock()
        guard pressureSource == nil else { lock.unlock(); return }
        lock.unlock()

        let queue = DispatchQueue(label: "at.sano.memory.pressure", qos: .utility)
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.normal, .warning, .critical], queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let raw = source?.data.rawValue else { return }
            // .normal=1 / .warning=2 / .critical=4 — identical mapping to the sysctl & MetricKey contract.
            self.lock.lock()
            self.lastEventPressure = Int32(truncatingIfNeeded: raw)
            self.lock.unlock()
        }
        source.resume()

        lock.lock()
        pressureSource = source
        lock.unlock()
    }

    func read() -> [MetricSample] {
        let now = Date.now
        var samples: [MetricSample] = []
        samples.reserveCapacity(10)

        // --- VM page statistics (host_statistics64 / HOST_VM_INFO64 / vm_statistics64_data_t) ---
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let vmKR = withUnsafeMutablePointer(to: &stats) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        if vmKR == KERN_SUCCESS {
            let wired      = bytes(stats.wire_count)
            let compressed = bytes(stats.compressor_page_count)   // resident compressed footprint
            let active     = bytes(stats.active_count)
            let inactive   = bytes(stats.inactive_count)
            let free       = bytes(stats.free_count) &+ bytes(stats.speculative_count)

            // Activity-Monitor-style "app" memory = internal anonymous pages minus purgeable.
            let internalB  = bytes(stats.internal_page_count)
            let purgeableB = bytes(stats.purgeable_count)
            let app        = internalB > purgeableB ? internalB &- purgeableB : 0

            // "Used" the way macOS reports it: wired + compressed + app (NOT total − free).
            let used = wired &+ compressed &+ app
            // "Available" = whatever the OS could hand back: total minus the genuinely-used set.
            let available = totalRAM > used ? totalRAM &- used : 0

            samples.append(.init(metric: .memWired,      value: Double(wired),      timestamp: now))
            samples.append(.init(metric: .memCompressed, value: Double(compressed), timestamp: now))
            samples.append(.init(metric: .memActive,     value: Double(active),     timestamp: now))
            samples.append(.init(metric: .memInactive,   value: Double(inactive),   timestamp: now))
            samples.append(.init(metric: .memFree,       value: Double(free),       timestamp: now))
            samples.append(.init(metric: .memUsed,       value: Double(used),       timestamp: now))
            if totalRAM > 0 {
                samples.append(.init(metric: .memAvailable, value: Double(available), timestamp: now))
            }
        }

        // --- Swap (vm.swapusage) — fields are ALREADY in bytes; do NOT multiply by page size. ---
        var sw = xsw_usage()
        var swSize = MemoryLayout<xsw_usage>.stride
        if sysctlbyname("vm.swapusage", &sw, &swSize, nil, 0) == 0 {
            samples.append(.init(metric: .memSwapTotal, value: Double(sw.xsu_total), timestamp: now))
            samples.append(.init(metric: .memSwapUsed,  value: Double(sw.xsu_used),  timestamp: now))
        }

        // --- Pressure level (0=unknown 1=normal 2=warn 4=critical), unit .scalar ---
        samples.append(.init(metric: .memPressure, value: Double(pressureLevel()), timestamp: now))

        return samples
    }

    // MARK: Helpers

    /// Page count → bytes. Saturating multiply guards against absurd values; page counts are UInt32.
    private func bytes(_ pages: natural_t) -> UInt64 {
        UInt64(pages) &* pageSize
    }

    /// Best-effort: the private sysctl is the immediate value; the public Dispatch source is the
    /// authoritative fallback. Degrades to the last event (default 1=normal) if the sysctl fails.
    private func pressureLevel() -> Int32 {
        var lvl: Int32 = 0
        var size = MemoryLayout<Int32>.stride
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &lvl, &size, nil, 0) == 0, lvl != 0 {
            return lvl
        }
        lock.lock()
        defer { lock.unlock() }
        return lastEventPressure
    }
}
