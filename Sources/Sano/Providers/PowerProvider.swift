//
//  PowerProvider.swift
//  Sano
//
//  Energy / DVFS telemetry MetricProvider for the `.power` module — CPU/GPU/ANE
//  package power (watts) and CPU/GPU per-cluster DVFS frequency (MHz), all read
//  from the private IOReport framework (macmon-style channel walk over the
//  "Energy Model", "CPU Stats" and "GPU Stats" groups).
//
//  EVERYTHING here is private/fragile and therefore FLAG-GATED + FAIL-CLOSED:
//  IOReport is reached by `dlopen`-ing the framework binary directly and
//  `dlsym`-resolving each symbol. If the framework, any required symbol, or any
//  channel group is missing on the running macOS, the corresponding reader's
//  `init?` returns nil and that metric is simply never emitted — the Power pane
//  shows its "IOReport unavailable" empty state instead of a fabricated value.
//  No path here can crash, throw, or busy-retry.
//
//  Concurrency: PowerProvider is an `actor` (so it is `Sendable` and satisfies
//  `MetricProvider: Sendable`). The two IOReport readers hold non-Sendable
//  CoreFoundation subscription handles and previous-sample baselines; they are
//  actor-isolated stored properties and never cross an isolation boundary. Only
//  the pure `[MetricSample]` result ever leaves the actor.
//
//  Budget: one paired IOReport subscription (energy + frequency) sampled once per
//  cadence tick, each call a single `IOReportCreateSamples` + delta + iterate —
//  the same shape the existing CPUProvider already runs, comfortably inside the
//  <1.5% CPU budget at the normal live cadence.
//

import Darwin
import Foundation
import IOKit

// MARK: - Sendable value types (only these cross back out of the readers)

/// One energy snapshot: integrated package power per SoC subsystem, in watts.
/// Every field is optional because no channel is contractual on any given SoC /
/// macOS — a missing rail simply yields `nil` and its sample is never emitted.
private struct PowerSnapshot: Sendable {
    var cpuWatts: Double?
    var gpuWatts: Double?
    var aneWatts: Double?

    /// Whole-SoC package total. Computed from whatever rails decoded, so it is
    /// emitted only when at least one component rail was present.
    /// Nil without the CPU rail: GPU + ANE alone is not a package total.
    var totalWatts: Double? {
        guard let cpuWatts else { return nil }
        return cpuWatts + (gpuWatts ?? 0) + (aneWatts ?? 0)
    }
}

// MARK: - IOReport symbol surface (shared dlopen handle + dlsym helpers)

/// IOReport ships as `/usr/lib/libIOReport.dylib` (what macmon links); there is
/// no `IOReport.framework` on current macOS. The framework path stays as a
/// fallback for older systems. Shared with `CPUProvider`.
func ioReportHandle() -> UnsafeMutableRawPointer? {
    dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY)
        ?? dlopen("/System/Library/PrivateFrameworks/IOReport.framework/IOReport", RTLD_LAZY)
}

/// DVFS frequencies (MHz, ascending) of one pmgr table, e.g. "voltage-states5".
/// Recent macOS moved the Hz column to "<key>-sram" and left other values in the
/// plain key, so the `-sram` variant wins; a table whose top entry is under
/// 100 MHz is not a frequency table and yields `[]` (no clock, never a wrong one).
func pmgrFrequenciesMHz(_ key: String) -> [Double] {
    let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("pmgr"))
    guard service != 0 else { return [] }
    defer { IOObjectRelease(service) }
    for candidate in [key + "-sram", key] {
        guard let data = IORegistryEntryCreateCFProperty(
            service, candidate as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data
        else { continue }
        let words = data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
        // (freqHz, voltage) pairs: every even word.
        let mhz = stride(from: 0, to: words.count, by: 2).compactMap { words[$0] == 0 ? nil : Double(words[$0]) / 1e6 }
        if let top = mhz.max(), top >= 100 { return mhz }
    }
    return []
}

/// Thin `dlopen`/`dlsym` wrapper over the private IOReport framework. Holds the
/// process-wide handle and the resolved C function pointers both readers need.
/// `init?` returns nil on the first missing symbol — callers degrade to
/// "unavailable" and never retry-spam.
///
/// Non-Sendable on purpose: the resolved function pointers are confined to the
/// PowerProvider actor.
private final class IOReportSymbols {

    typealias CopyChannelsFn = @convention(c)
        (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    typealias MergeChannelsFn = @convention(c)
        (CFMutableDictionary, CFMutableDictionary, CFTypeRef?) -> Void
    typealias CreateSubscriptionFn = @convention(c)
        (UnsafeRawPointer?, CFMutableDictionary,
         UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    typealias CreateSamplesFn = @convention(c)
        (OpaquePointer?, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias CreateSamplesDeltaFn = @convention(c)
        (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    typealias IterateFn = @convention(c)
        (CFDictionary, @convention(block) (CFDictionary) -> Int32) -> Void
    typealias ChannelGetGroupFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias ChannelGetSubGroupFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias ChannelGetNameFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias ChannelGetUnitLabelFn = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    typealias SimpleGetIntegerValueFn = @convention(c) (CFDictionary, Int32) -> Int64
    typealias StateGetCountFn = @convention(c) (CFDictionary) -> Int32
    typealias StateGetNameForIndexFn = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    typealias StateGetResidencyFn = @convention(c) (CFDictionary, Int32) -> Int64

    let copyChannels: CopyChannelsFn
    let mergeChannels: MergeChannelsFn?     // optional — only needed to merge multiple groups
    let createSubscription: CreateSubscriptionFn
    let createSamples: CreateSamplesFn
    let createSamplesDelta: CreateSamplesDeltaFn
    let iterate: IterateFn
    let channelGetGroup: ChannelGetGroupFn
    let channelGetSubGroup: ChannelGetSubGroupFn?
    let channelGetName: ChannelGetNameFn
    let channelGetUnitLabel: ChannelGetUnitLabelFn?
    let simpleGetIntegerValue: SimpleGetIntegerValueFn
    let stateGetCount: StateGetCountFn
    let stateGetNameForIndex: StateGetNameForIndexFn
    let stateGetResidency: StateGetResidencyFn

    init?() {
        guard let handle = ioReportHandle() else { return nil }

        func sym<T>(_ name: String) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }

        // Required surface — bail to "unavailable" on the FIRST missing one.
        guard
            let copyChannels: CopyChannelsFn                 = sym("IOReportCopyChannelsInGroup"),
            let createSubscription: CreateSubscriptionFn     = sym("IOReportCreateSubscription"),
            let createSamples: CreateSamplesFn               = sym("IOReportCreateSamples"),
            let createSamplesDelta: CreateSamplesDeltaFn     = sym("IOReportCreateSamplesDelta"),
            let iterate: IterateFn                           = sym("IOReportIterate"),
            let channelGetGroup: ChannelGetGroupFn           = sym("IOReportChannelGetGroup"),
            let channelGetName: ChannelGetNameFn             = sym("IOReportChannelGetChannelName"),
            let simpleGetIntegerValue: SimpleGetIntegerValueFn = sym("IOReportSimpleGetIntegerValue"),
            let stateGetCount: StateGetCountFn               = sym("IOReportStateGetCount"),
            let stateGetNameForIndex: StateGetNameForIndexFn = sym("IOReportStateGetNameForIndex"),
            let stateGetResidency: StateGetResidencyFn       = sym("IOReportStateGetResidency")
        else { return nil }

        self.copyChannels = copyChannels
        self.createSubscription = createSubscription
        self.createSamples = createSamples
        self.createSamplesDelta = createSamplesDelta
        self.iterate = iterate
        self.channelGetGroup = channelGetGroup
        self.channelGetName = channelGetName
        self.simpleGetIntegerValue = simpleGetIntegerValue
        self.stateGetCount = stateGetCount
        self.stateGetNameForIndex = stateGetNameForIndex
        self.stateGetResidency = stateGetResidency

        // Optional surface — features degrade individually if absent.
        self.mergeChannels = sym("IOReportMergeChannels")
        self.channelGetSubGroup = sym("IOReportChannelGetSubGroup")
        self.channelGetUnitLabel = sym("IOReportChannelGetUnitLabel")
    }
}

// MARK: - Package-power reader ("Energy Model" group)

/// Reads CPU / GPU / ANE package power from the IOReport "Energy Model" group.
///
/// Channels in that group report **accumulated energy** (millijoule / microjoule
/// / nanojoule depending on the channel's unit label), so instantaneous power is
/// `Δenergy / Δt` across two samples. We capture a monotonic timestamp alongside
/// the previous sample to divide by the real elapsed interval (robust to cadence
/// jitter), and use the per-channel unit label to scale energy → joules before
/// dividing → watts.
///
/// Non-Sendable: confined to the PowerProvider actor.
private final class EnergyReader {

    private let sym: IOReportSymbols
    private let subscription: OpaquePointer
    private let subscribedChannels: CFMutableDictionary

    private var prevSamples: CFDictionary?
    private var prevTimestamp: Double?   // mach_continuous seconds

    init?(_ sym: IOReportSymbols) {
        self.sym = sym

        guard let channels = sym.copyChannels(
            "Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue()
        else { return nil }

        var subbed: Unmanaged<CFMutableDictionary>?
        guard let sub = sym.createSubscription(nil, channels, &subbed, 0, nil) else { return nil }

        self.subscription = sub
        self.subscribedChannels = subbed?.takeRetainedValue() ?? channels
    }

    /// One power snapshot in watts, or an all-nil snapshot on the warmup sample
    /// (no delta baseline yet) / on any failure.
    func sample() -> PowerSnapshot {
        let now = EnergyReader.monotonicSeconds()
        guard let cur = sym.createSamples(subscription, subscribedChannels, nil)?.takeRetainedValue()
        else { return PowerSnapshot() }
        defer {
            prevSamples = cur
            prevTimestamp = now
        }
        guard let prev = prevSamples,
              let prevTS = prevTimestamp,
              let delta = sym.createSamplesDelta(prev, cur, nil)?.takeRetainedValue()
        else { return PowerSnapshot() }

        let dt = now - prevTS
        guard dt > 0 else { return PowerSnapshot() }

        var cpuJ = 0.0, gpuJ = 0.0, aneJ = 0.0
        var sawCPU = false, sawGPU = false, sawANE = false

        sym.iterate(delta) { [self] channel in
            guard let nameCF = sym.channelGetName(channel)?.takeUnretainedValue() else { return 0 }
            let name = (nameCF as String).uppercased()

            // Channel value is accumulated energy over the delta window; scale to joules.
            let raw = Double(sym.simpleGetIntegerValue(channel, 0))
            let unit = (sym.channelGetUnitLabel?(channel)?.takeUnretainedValue() as String?)?.lowercased() ?? ""
            let joules = raw * EnergyReader.energyScaleToJoules(unit)

            // macmon-style name matching across SoC generations. CPU rails appear
            // as "CPU Energy" / "ECPU"/"PCPU"; GPU as "GPU Energy"; ANE as "ANE".
            if name.contains("CPU") { cpuJ += joules; sawCPU = true }
            else if name.contains("GPU") { gpuJ += joules; sawGPU = true }
            else if name.contains("ANE") { aneJ += joules; sawANE = true }
            return 0 // kIOReportIterOk
        }

        var snap = PowerSnapshot()
        // A running CPU never spends exactly 0 J: macOS 27 lists the CPU energy
        // channels but leaves them at 0, which is a blanked rail, not a reading.
        if sawCPU && cpuJ > 0 { snap.cpuWatts = cpuJ / dt }
        if sawGPU { snap.gpuWatts = gpuJ / dt }
        if sawANE { snap.aneWatts = aneJ / dt }
        return snap
    }

    /// Energy-unit label → joules-per-unit. IOReport energy channels are labelled
    /// "mJ" / "uJ" / "nJ" (occasionally "J"); default to mJ — the most common —
    /// when the label is missing rather than dropping the rail.
    private static func energyScaleToJoules(_ unit: String) -> Double {
        if unit.contains("nj") { return 1e-9 }
        if unit.contains("uj") || unit.contains("µj") { return 1e-6 }
        if unit.contains("mj") { return 1e-3 }
        if unit == "j" || unit.contains(" j") { return 1.0 }
        return 1e-3 // sane default: millijoules
    }

    /// Monotonic clock in seconds (immune to wall-clock adjustments).
    private static func monotonicSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000.0
    }
}

// MARK: - Per-cluster frequency reader ("CPU Stats" + "GPU Stats")

/// Reads residency-weighted average DVFS frequency per cluster for the CPU
/// ("CPU Stats" → "CPU Core Performance States") and the GPU ("GPU Stats" →
/// "GPU Performance States"), mapping channel residencies onto the IORegistry
/// p-state → Hz tables (pmgr "voltage-states*" properties).
///
/// Emits one value per cluster, keyed by a normalized cluster label:
///   - CPU: "E" / "P"
///   - GPU: "GPU"
///
/// Non-Sendable: confined to the PowerProvider actor.
private final class FrequencyReader {

    private let sym: IOReportSymbols
    private let subscription: OpaquePointer
    private let subscribedChannels: CFMutableDictionary

    /// Active (non-idle) DVFS frequencies in MHz, ordered low → high.
    private let eFreqsMHz: [Double]
    private let pFreqsMHz: [Double]
    private let gpuFreqsMHz: [Double]

    private var prevSamples: CFDictionary?

    init?(_ sym: IOReportSymbols) {
        self.sym = sym

        // p-state → Hz tables from the IORegistry "pmgr" node.
        let e = FrequencyReader.voltageStatesMHz("voltage-states1")  // ECPU
        let p = FrequencyReader.voltageStatesMHz("voltage-states5")  // PCPU
        let g = FrequencyReader.voltageStatesMHz("voltage-states9")  // GPU
        guard !e.isEmpty || !p.isEmpty || !g.isEmpty else { return nil }
        self.eFreqsMHz = e
        self.pFreqsMHz = p
        self.gpuFreqsMHz = g

        guard let cpuChannels = sym.copyChannels(
            "CPU Stats" as CFString, "CPU Core Performance States" as CFString, 0, 0, 0)?
            .takeRetainedValue()
        else { return nil }

        // Best-effort: fold the GPU performance-state channels into the same
        // subscription when the merge symbol is available; otherwise CPU-only.
        if let merge = sym.mergeChannels,
           let gpuChannels = sym.copyChannels(
               "GPU Stats" as CFString, "GPU Performance States" as CFString, 0, 0, 0)?
               .takeRetainedValue() {
            merge(cpuChannels, gpuChannels, nil)
        }

        var subbed: Unmanaged<CFMutableDictionary>?
        guard let sub = sym.createSubscription(nil, cpuChannels, &subbed, 0, nil) else { return nil }
        self.subscription = sub
        self.subscribedChannels = subbed?.takeRetainedValue() ?? cpuChannels
    }

    /// Reads the DVFS table from the IORegistry "pmgr" node: an array of
    /// (freqHz: u32, voltage: u32) pairs. Returns the nonzero frequencies in MHz.
    private static func voltageStatesMHz(_ key: String) -> [Double] { pmgrFrequenciesMHz(key) }

    /// Per-cluster residency-weighted average frequency in MHz, keyed by
    /// normalized cluster label ("E"/"P"/"GPU"). Empty on the warmup sample (no
    /// delta baseline) or on any failure.
    func sample() -> [String: Double] {
        guard let cur = sym.createSamples(subscription, subscribedChannels, nil)?.takeRetainedValue()
        else { return [:] }
        defer { prevSamples = cur }
        guard let prev = prevSamples,
              let delta = sym.createSamplesDelta(prev, cur, nil)?.takeRetainedValue()
        else { return [:] }

        // Accumulate weighted freq + residency per normalized cluster so multiple
        // physical channels of the same cluster (e.g. ECPU0/ECPU1) fold together.
        var weightedSum: [String: Double] = [:]
        var residencySum: [String: Double] = [:]

        sym.iterate(delta) { [self] channel in
            guard let nameCF = sym.channelGetName(channel)?.takeUnretainedValue() else { return 0 }
            let upper = (nameCF as String).uppercased()

            let cluster: String
            let freqs: [Double]
            if upper.contains("GPU") {
                cluster = "GPU"; freqs = gpuFreqsMHz
            } else if upper.hasPrefix("E") {
                cluster = "E"; freqs = eFreqsMHz
            } else if upper.hasPrefix("P") {
                cluster = "P"; freqs = pFreqsMHz
            } else {
                return 0 // not a recognised cluster channel
            }
            guard !freqs.isEmpty else { return 0 }

            let count = Int(sym.stateGetCount(channel))
            var activeIndex = 0
            for i in 0..<count {
                let res = Double(sym.stateGetResidency(channel, Int32(i)))
                guard res >= 0 else { continue }
                let stateName = (sym.stateGetNameForIndex(channel, Int32(i))?.takeUnretainedValue()
                    as String?)?.uppercased() ?? ""
                let isIdle = stateName.contains("IDLE")
                    || stateName.contains("OFF")
                    || stateName.contains("DOWN")
                if isIdle { continue }
                if activeIndex < freqs.count {
                    weightedSum[cluster, default: 0]  += res * freqs[activeIndex]
                    residencySum[cluster, default: 0] += res
                }
                activeIndex += 1
            }
            return 0 // kIOReportIterOk
        }

        var result: [String: Double] = [:]
        for (cluster, residency) in residencySum where residency > 0 {
            result[cluster] = (weightedSum[cluster] ?? 0) / residency
        }
        return result
    }
}

// MARK: - PowerProvider

/// A ``MetricProvider`` for the `.power` module: CPU/GPU/ANE package power and
/// CPU/GPU per-cluster DVFS frequency, all via the private IOReport framework
/// (flag-gated, fail-closed). When IOReport is unavailable on the running macOS,
/// `sample()` simply returns `[]` and the Power pane renders its "unavailable"
/// empty state — never a fabricated reading.
///
/// Emits, when present:
///   - ``MetricKey/cpuPackagePower``     — CPU package watts
///   - ``MetricKey/gpuPackagePower``     — GPU package watts
///   - ``MetricKey/anePackagePower``     — Apple Neural Engine watts
///   - ``MetricKey/packagePowerTotal``   — sum of the above
///   - ``MetricKey/cpuClusterFrequency`` — labels:["cluster"] ("E"/"P"), MHz
///   - ``MetricKey/gpuClusterFrequency`` — labels:["cluster"] ("GPU"), MHz
public actor PowerProvider: MetricProvider {

    public nonisolated let moduleID: ModuleID = .power
    public nonisolated let preferredInterval: Duration = .seconds(3)
    // isExpensive defaults to false — a single paired IOReport delta per tick,
    // periodic-loop safe within the <1.5% CPU budget.

    private let enabled: Bool

    private var energyReader: EnergyReader?
    private var frequencyReader: FrequencyReader?
    private var warmedUp = false

    public init(enabled: Bool = true) {
        self.enabled = enabled
    }

    public func warmUp() async {
        warmedUp = true
        guard enabled else { return }
        guard let sym = IOReportSymbols() else {
            Diagnostics.shared.flag(.ioReportUnavailable)
            return
        }
        energyReader = EnergyReader(sym)
        frequencyReader = FrequencyReader(sym)
        if energyReader == nil && frequencyReader == nil {
            Diagnostics.shared.flag(.ioReportUnavailable)
        }
        // Prime each delta baseline so the first real sample() already yields data.
        _ = energyReader?.sample()
        _ = frequencyReader?.sample()
    }

    public func sample() async -> [MetricSample] {
        // Lazily warm up if the host invoked sample() before warmUp() — keeps the
        // provider correct regardless of registration order.
        if !warmedUp { await warmUp() }
        guard energyReader != nil || frequencyReader != nil else { return [] }

        let now = Date()
        var out: [MetricSample] = []

        if let energy = energyReader {
            let snap = energy.sample()
            func emitW(_ metric: MetricKey, _ value: Double?) {
                guard let value, value.isFinite, value >= 0 else { return }
                out.append(MetricSample(metric: metric, value: value, timestamp: now))
            }
            emitW(.cpuPackagePower, snap.cpuWatts)
            emitW(.gpuPackagePower, snap.gpuWatts)
            emitW(.anePackagePower, snap.aneWatts)
            emitW(.packagePowerTotal, snap.totalWatts)
        }

        if let freq = frequencyReader {
            for (cluster, mhz) in freq.sample() where mhz.isFinite && mhz > 0 {
                let metric: MetricKey = cluster == "GPU" ? .gpuClusterFrequency : .cpuClusterFrequency
                out.append(MetricSample(metric: metric, value: mhz, timestamp: now,
                                        labels: ["cluster": cluster]))
            }
        }

        return out
    }
}
