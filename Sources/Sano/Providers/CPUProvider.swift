//
//  CPUProvider.swift
//  Sano
//
//  CPU telemetry MetricProvider — total load (user/system/idle/nice via
//  host_statistics64 tick-deltas), per-core load (host_processor_info),
//  E/P-core topology (sysctl hw.perflevel*), load averages (getloadavg),
//  uptime (sysctl kern.boottime), and best-effort per-cluster DVFS frequency
//  (private IOReport, flag-gated, fail-closed).
//
//  All public Mach/sysctl APIs are entitlement-free and stable on macOS 14/15/26
//  (Darwin 23/24/25), sandboxed or not. Only the IOReport frequency path is
//  private/fragile and is gated behind `frequencyEnabled` with silent degradation.
//
//  Concurrency: CPUProvider is an `actor`, so it is `Sendable` and satisfies the
//  `MetricProvider: Sendable` requirement. All mutable, non-Sendable state
//  (previous-tick caches, the IOReport subscription handle) is actor-isolated.
//

import Darwin
import Foundation
import IOKit

// MARK: - Sendable value types

private struct CPUTicks: Sendable {
    var user: UInt32
    var system: UInt32
    var idle: UInt32
    var nice: UInt32
}

/// Per-window fractions in 0...1.
private struct CPULoad: Sendable {
    var user: Double
    var system: Double
    var idle: Double
    var nice: Double
}

private struct CPUTopology: Sendable {
    var pCores: Int
    var eCores: Int
    var logical: Int
    var physical: Int
}

// MARK: - Tick-delta math

@inline(__always)
private func loadDelta(_ now: CPUTicks, _ prev: CPUTicks) -> CPULoad {
    // Wrapping subtraction in UInt32 handles the ~497-day natural_t wraparound.
    let du = Double(now.user   &- prev.user)
    let ds = Double(now.system &- prev.system)
    let di = Double(now.idle   &- prev.idle)
    let dn = Double(now.nice   &- prev.nice)
    let t  = du + ds + di + dn
    guard t > 0 else { return CPULoad(user: 0, system: 0, idle: 1, nice: 0) }
    return CPULoad(user: du / t, system: ds / t, idle: di / t, nice: dn / t)
}

// MARK: - Stateless raw reads (no shared mutable state -> callable from any isolation)

private func readAggregateTicks() -> CPUTicks? {
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    var info = host_cpu_load_info()
    var count = mach_msg_type_number_t(
        MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
    let kr = withUnsafeMutablePointer(to: &info) { p -> kern_return_t in
        p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(host, HOST_CPU_LOAD_INFO, $0, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return nil }
    let c = info.cpu_ticks // (user, system, idle, nice) — order fixed by CPU_STATE_* enum
    return CPUTicks(user: c.0, system: c.1, idle: c.2, nice: c.3)
}

private func readPerCoreTicks() -> [CPUTicks]? {
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    var ncpu: natural_t = 0
    var info: processor_info_array_t?
    var infoCount: mach_msg_type_number_t = 0
    guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &ncpu, &info, &infoCount) == KERN_SUCCESS,
          let base = info else { return nil }
    // host_processor_info LEAKS unless the returned buffer is vm_deallocated every call.
    defer {
        vm_deallocate(mach_task_self_,
                      vm_address_t(bitPattern: base),
                      vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
    }
    let S = Int(CPU_STATE_MAX)
    return (0..<Int(ncpu)).map { i in
        CPUTicks(user:   UInt32(bitPattern: base[S * i + Int(CPU_STATE_USER)]),
                 system: UInt32(bitPattern: base[S * i + Int(CPU_STATE_SYSTEM)]),
                 idle:   UInt32(bitPattern: base[S * i + Int(CPU_STATE_IDLE)]),
                 nice:   UInt32(bitPattern: base[S * i + Int(CPU_STATE_NICE)]))
    }
}

private func sysctlInt(_ name: String) -> Int? {
    var v: Int = 0
    var sz = MemoryLayout<Int>.size // 32-bit keys write only the low 4 bytes; v is zeroed so LE-safe.
    return sysctlbyname(name, &v, &sz, nil, 0) == 0 ? v : nil
}

private func readTopology() -> CPUTopology {
    let logical  = sysctlInt("hw.logicalcpu") ?? sysctlInt("hw.ncpu") ?? 1
    let physical = sysctlInt("hw.physicalcpu") ?? logical
    // hw.nperflevels >= 2 only on Apple Silicon hetero SoCs; 1 (or absent) on Intel.
    if (sysctlInt("hw.nperflevels") ?? 1) >= 2 {
        let p = sysctlInt("hw.perflevel0.logicalcpu") ?? 0 // perflevel0 = Performance (P)
        let e = sysctlInt("hw.perflevel1.logicalcpu") ?? 0 // perflevel1 = Efficiency (E)
        return CPUTopology(pCores: p, eCores: e, logical: logical, physical: physical)
    }
    return CPUTopology(pCores: logical, eCores: 0, logical: logical, physical: physical)
}

private func loadAverages() -> (Double, Double, Double)? {
    var l = [Double](repeating: 0, count: 3)
    return getloadavg(&l, 3) == 3 ? (l[0], l[1], l[2]) : nil
}

private func uptimeSeconds() -> Double? {
    var tv = timeval()
    var sz = MemoryLayout<timeval>.stride
    // Prefer kern.boottime over ProcessInfo.systemUptime so sleep time is counted.
    guard sysctlbyname("kern.boottime", &tv, &sz, nil, 0) == 0, tv.tv_sec != 0 else { return nil }
    let boot = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
    return Date().timeIntervalSince1970 - boot
}

// MARK: - Best-effort per-cluster frequency (private IOReport, fail-closed)

/// dlopen/dlsym wrapper over the private IOReport framework plus the IORegistry
/// DVFS p-state -> Hz table. `init?` returns nil if the framework, any required
/// symbol, the channel subscription, or the frequency table is missing — so the
/// caller simply degrades to "frequency unavailable" and never retry-spams.
///
/// Non-Sendable on purpose: confined to the CPUProvider actor (actor-isolated
/// stored property), so it never crosses an isolation boundary.
private final class CPUFrequencyReader {

    private typealias CopyChannelsFn = @convention(c)
        (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias CreateSubscriptionFn = @convention(c)
        (UnsafeRawPointer?, CFMutableDictionary,
         UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    private typealias CreateSamplesFn = @convention(c)
        (OpaquePointer?, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias CreateSamplesDeltaFn = @convention(c)
        (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias IterateFn = @convention(c)
        (CFDictionary, @convention(block) (CFDictionary) -> Int32) -> Void
    private typealias ChannelGetNameFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias StateGetCountFn = @convention(c) (CFDictionary) -> Int32
    private typealias StateGetNameForIndexFn = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias StateGetResidencyFn = @convention(c) (CFDictionary, Int32) -> Int64

    private let createSamples: CreateSamplesFn
    private let createSamplesDelta: CreateSamplesDeltaFn
    private let iterate: IterateFn
    private let channelGetName: ChannelGetNameFn
    private let stateGetCount: StateGetCountFn
    private let stateGetNameForIndex: StateGetNameForIndexFn
    private let stateGetResidency: StateGetResidencyFn

    private let subscription: OpaquePointer
    private let subscribedChannels: CFMutableDictionary

    /// Active (non-idle) DVFS frequencies in MHz, ordered low -> high.
    private let eFreqsMHz: [Double]
    private let pFreqsMHz: [Double]

    private var prevSamples: CFDictionary?

    init?() {
        guard let handle = ioReportHandle() else { return nil }

        func sym<T>(_ name: String) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }

        // Bail to "unavailable" on the FIRST missing symbol — never crash or busy-retry.
        guard
            let copyChannels: CopyChannelsFn          = sym("IOReportCopyChannelsInGroup"),
            let createSub: CreateSubscriptionFn       = sym("IOReportCreateSubscription"),
            let createSamples: CreateSamplesFn        = sym("IOReportCreateSamples"),
            let createSamplesDelta: CreateSamplesDeltaFn = sym("IOReportCreateSamplesDelta"),
            let iterate: IterateFn                    = sym("IOReportIterate"),
            let channelGetName: ChannelGetNameFn      = sym("IOReportChannelGetChannelName"),
            let stateGetCount: StateGetCountFn        = sym("IOReportStateGetCount"),
            let stateGetNameForIndex: StateGetNameForIndexFn = sym("IOReportStateGetNameForIndex"),
            let stateGetResidency: StateGetResidencyFn = sym("IOReportStateGetResidency")
        else { return nil }

        // p-state -> Hz tables from the IORegistry "pmgr" node.
        let e = CPUFrequencyReader.voltageStatesMHz("voltage-states1") // ECPU
        let p = CPUFrequencyReader.voltageStatesMHz("voltage-states5") // PCPU
        guard !e.isEmpty || !p.isEmpty else { return nil }

        guard let channels = copyChannels(
            "CPU Stats" as CFString,
            "CPU Core Performance States" as CFString, 0, 0, 0)?.takeRetainedValue()
        else { return nil }

        var subbed: Unmanaged<CFMutableDictionary>?
        guard let sub = createSub(nil, channels, &subbed, 0, nil) else { return nil }

        self.createSamples = createSamples
        self.createSamplesDelta = createSamplesDelta
        self.iterate = iterate
        self.channelGetName = channelGetName
        self.stateGetCount = stateGetCount
        self.stateGetNameForIndex = stateGetNameForIndex
        self.stateGetResidency = stateGetResidency
        self.subscription = sub
        self.subscribedChannels = subbed?.takeRetainedValue() ?? channels
        self.eFreqsMHz = e
        self.pFreqsMHz = p
    }

    /// DVFS table of the pmgr node; see `pmgrFrequenciesMHz` (PowerProvider.swift).
    private static func voltageStatesMHz(_ key: String) -> [Double] { pmgrFrequenciesMHz(key) }

    /// Returns per-cluster residency-weighted average frequency in MHz, keyed by
    /// IOReport channel name (e.g. "ECPU", "PCPU", "ECPU0"). Empty on the warmup
    /// sample (no previous delta baseline) or on any failure.
    func sample() -> [String: Double] {
        guard let cur = createSamples(subscription, subscribedChannels, nil)?.takeRetainedValue()
        else { return [:] }
        defer { prevSamples = cur }
        guard let prev = prevSamples,
              let delta = createSamplesDelta(prev, cur, nil)?.takeRetainedValue()
        else { return [:] }

        var result: [String: Double] = [:]
        iterate(delta) { [self] channel in
            guard let nameCF = channelGetName(channel)?.takeUnretainedValue() else { return 0 }
            let name = nameCF as String
            let upper = name.uppercased()
            let freqs: [Double]
            if upper.hasPrefix("E") { freqs = eFreqsMHz }
            else if upper.hasPrefix("P") { freqs = pFreqsMHz }
            else { return 0 } // not a CPU cluster channel
            guard !freqs.isEmpty else { return 0 }

            let count = Int(stateGetCount(channel))
            var weighted = 0.0
            var activeResidency = 0.0
            var activeIndex = 0
            for i in 0..<count {
                let res = Double(stateGetResidency(channel, Int32(i)))
                guard res >= 0 else { continue }
                let stateName = (stateGetNameForIndex(channel, Int32(i))?.takeUnretainedValue()
                    as String?)?.uppercased() ?? ""
                let isIdle = stateName.contains("IDLE")
                    || stateName.contains("OFF")
                    || stateName.contains("DOWN")
                if isIdle { continue }
                if activeIndex < freqs.count {
                    weighted += res * freqs[activeIndex]
                    activeResidency += res
                }
                activeIndex += 1
            }
            if activeResidency > 0 { result[name] = weighted / activeResidency }
            return 0 // kIOReportIterOk — continue iteration
        }
        return result
    }
}

// MARK: - CPUProvider

public actor CPUProvider: MetricProvider {

    public nonisolated let moduleID: ModuleID = .cpu
    public nonisolated let preferredInterval: Duration = .seconds(1)
    // isExpensive defaults to false via the MetricProvider extension — CPU is cheap, periodic-loop safe.

    private let frequencyEnabled: Bool
    private let topology: CPUTopology

    private var prevAggregate: CPUTicks?
    private var prevPerCore: [CPUTicks]?
    private var frequencyReader: CPUFrequencyReader?

    public init(frequencyEnabled: Bool = true) {
        self.frequencyEnabled = frequencyEnabled
        self.topology = readTopology()
    }

    public func warmUp() async {
        // Seed previous-tick caches so the very first sample() already yields a delta.
        prevAggregate = readAggregateTicks()
        prevPerCore = readPerCoreTicks()
        if frequencyEnabled { frequencyReader = CPUFrequencyReader() }
        _ = frequencyReader?.sample() // prime the IOReport delta baseline
    }

    public func sample() async -> [MetricSample] {
        let now = Date()
        var out: [MetricSample] = []

        let (total, perCore) = readLoads()

        if let t = total {
            out.append(MetricSample(metric: .cpuTotalLoad,
                                    value: (t.user + t.system + t.nice) * 100, timestamp: now))
            out.append(MetricSample(metric: .cpuUserLoad,   value: t.user * 100,   timestamp: now))
            out.append(MetricSample(metric: .cpuSystemLoad, value: t.system * 100, timestamp: now))
            out.append(MetricSample(metric: .cpuIdleLoad,   value: t.idle * 100,   timestamp: now))
            out.append(MetricSample(metric: .cpuNiceLoad,   value: t.nice * 100,   timestamp: now))
        }

        for (i, load) in perCore.enumerated() {
            // Heuristic: host_processor_info orders E-cores first on Apple Silicon.
            let cluster = i < topology.eCores ? "E" : "P"
            let busy = (load.user + load.system + load.nice) * 100
            out.append(MetricSample(metric: .cpuCoreLoad, value: busy, timestamp: now,
                                    labels: ["core": String(i), "cluster": cluster]))
        }

        if let la = loadAverages() {
            out.append(MetricSample(metric: .cpuLoadAvg1,  value: la.0, timestamp: now))
            out.append(MetricSample(metric: .cpuLoadAvg5,  value: la.1, timestamp: now))
            out.append(MetricSample(metric: .cpuLoadAvg15, value: la.2, timestamp: now))
        }

        if let up = uptimeSeconds() {
            out.append(MetricSample(metric: .cpuUptime, value: up, timestamp: now))
        }

        if let reader = frequencyReader {
            for (cluster, mhz) in reader.sample() {
                out.append(MetricSample(metric: .cpuFrequency, value: mhz, timestamp: now,
                                        labels: ["cluster": cluster]))
            }
        }

        return out
    }

    /// Reads aggregate + per-core ticks, updates the previous-tick caches, and
    /// returns the windowed loads. `total` is nil and `perCore` empty until a
    /// baseline exists (a single warmup tick).
    private func readLoads() -> (total: CPULoad?, perCore: [CPULoad]) {
        var total: CPULoad?
        if let now = readAggregateTicks() {
            if let prev = prevAggregate { total = loadDelta(now, prev) }
            prevAggregate = now
        }
        var per: [CPULoad] = []
        if let now = readPerCoreTicks() {
            if let prev = prevPerCore, prev.count == now.count {
                per = zip(now, prev).map { loadDelta($0, $1) }
            }
            prevPerCore = now
        }
        return (total, per)
    }
}
