import Foundation
import IOKit

// MARK: - Pure value type (Sendable, no pointers escape)

/// One snapshot of the integrated GPU's live counters, decoded from the
/// IOAccelerator service's `PerformanceStatistics` dictionary.
///
/// A pure `Sendable` value type: every `IOKit` / `CoreFoundation` pointer used to
/// produce it stays inside the synchronous, `nonisolated` reader below — only
/// this struct ever crosses back out. All fields are optional because Apple does
/// not contract any particular key on any particular SoC: a missing key simply
/// yields `nil` and the corresponding ``MetricSample`` is never emitted (real
/// data only, graceful degradation).
struct GPUStats: Sendable {
    /// Human-readable accelerator name (IORegistry entry name, e.g.
    /// `AGXAcceleratorG13X`), attached as a `device` label for the UI.
    var deviceName: String?

    /// Overall device busy %, key "Device Utilization %".
    var deviceUtilization: Double?
    /// 3D renderer (shader) busy %, key "Renderer Utilization %".
    var rendererUtilization: Double?
    /// Tiler (geometry/binning) busy %, key "Tiler Utilization %".
    var tilerUtilization: Double?

    /// Resident VRAM in bytes, key "In use system memory".
    var inUseMemory: Double?
    /// Allocated VRAM in bytes, key "Alloc system memory".
    var allocatedMemory: Double?

    /// True once at least one field was decoded — distinguishes "GPU present but
    /// idle / partial keys" from "no IOAccelerator at all" (the latter → `nil`).
    var hasAnyValue: Bool {
        deviceUtilization != nil || rendererUtilization != nil || tilerUtilization != nil
            || inUseMemory != nil || allocatedMemory != nil
    }
}

/// Pure, `nonisolated` reader for the Apple-Silicon integrated GPU via the
/// `IOAccelerator` IOService and its `PerformanceStatistics` property dictionary.
///
/// `IOServiceMatching("IOAccelerator")` matches the concrete `AGXAccelerator*`
/// subclass instances by provider-class hierarchy — the long-proven path (asitop,
/// macmon, iStats) for reading utilization/VRAM without any private framework.
/// The whole `io_iterator_t` walk and `CFDictionary` decode happen inside this
/// one synchronous function; no `UnsafePointer`/`io_object_t` ever reaches an
/// actor or `async` boundary. Returns `nil` on any failure (no accelerator, no
/// `PerformanceStatistics`, no recognised keys).
enum IOAcceleratorReader {
    static func read() -> GPUStats? {
        guard let matching = IOServiceMatching("IOAccelerator") else { return nil }

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == kIOReturnSuccess,
              iterator != 0
        else { return nil }
        defer { IOObjectRelease(iterator) }

        // A machine can expose several IOAccelerator nodes (eGPU, virtual, the
        // SoC GPU). Return the first that actually decodes live counters.
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            guard let cf = IORegistryEntryCreateCFProperty(
                service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0
            ) else { continue }

            guard let perf = cf.takeRetainedValue() as? [String: Any] else { continue }

            var stats = GPUStats()
            stats.deviceName = registryName(service)
            stats.deviceUtilization   = percent(perf, "Device Utilization %")
            stats.rendererUtilization = percent(perf, "Renderer Utilization %")
            stats.tilerUtilization    = percent(perf, "Tiler Utilization %")
            stats.inUseMemory         = bytes(perf, "In use system memory")
            stats.allocatedMemory     = bytes(perf, "Alloc system memory")

            if stats.hasAnyValue { return stats }
        }

        return nil
    }

    /// IORegistry entry name (`io_name_t`, 128-byte C buffer) or `nil`.
    private static func registryName(_ entry: io_registry_entry_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetName(entry, &buffer) == kIOReturnSuccess else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty ? nil : name
    }

    /// Decode a percentage value, clamped to a sane `0...100`. `nil` if the key is
    /// absent, non-numeric, non-finite, or negative (treated as "no reading").
    private static func percent(_ dict: [String: Any], _ key: String) -> Double? {
        guard let raw = number(dict, key), raw >= 0 else { return nil }
        return min(raw, 100)
    }

    /// Decode a byte count. `nil` if absent, non-numeric, non-finite, or negative.
    private static func bytes(_ dict: [String: Any], _ key: String) -> Double? {
        guard let raw = number(dict, key), raw >= 0 else { return nil }
        return raw
    }

    /// `CFNumber`/`NSNumber` → finite `Double`, or `nil`.
    private static func number(_ dict: [String: Any], _ key: String) -> Double? {
        guard let n = dict[key] as? NSNumber else { return nil }
        let value = n.doubleValue
        return value.isFinite ? value : nil
    }
}

// MARK: - GPUProvider

/// A ``MetricProvider`` for the `.gpu` module, reading the Apple-Silicon
/// integrated GPU's live utilization and VRAM from the `IOAccelerator`
/// IOService's `PerformanceStatistics` dictionary.
///
/// Emits, when present:
///   - ``MetricKey/gpuUtilization``     — "Device Utilization %"
///   - ``MetricKey/gpuRendererUtil``    — "Renderer Utilization %"
///   - ``MetricKey/gpuTilerUtil``       — "Tiler Utilization %"
///   - ``MetricKey/gpuMemoryInUse``     — "In use system memory" (bytes)
///   - ``MetricKey/gpuMemoryAllocated`` — "Alloc system memory" (bytes)
///
/// The sensors provider supplies ``MetricKey/gpuTemperature`` from its latest
/// validated SMC readings, independently of IOAccelerator availability.
///
/// A plain `struct` (trivially `Sendable`: no stored mutable state). Utilization
/// is an instantaneous gauge, so unlike the network/disk delta providers it needs
/// no actor-held baseline. The blocking IOKit work lives entirely in the
/// `nonisolated` ``IOAcceleratorReader``. Cheap and periodic-loop safe, so
/// `isExpensive` stays at its `false` default and no `warmUp()` is required.
public struct GPUProvider: MetricProvider {

    private let sensors: SensorsProvider?

    public init() { sensors = nil }
    init(sensors: SensorsProvider) { self.sensors = sensors }

    public var moduleID: ModuleID { .gpu }

    /// 3 s: the IOAccelerator service match + `PerformanceStatistics` CFDictionary
    /// bridge is re-done every sample, so sampling no faster than the background
    /// floor keeps that IOKit walk off the hot path. The `SystemMonitor` still clamps
    /// it to at least the active power context's `liveFloor`.
    public var preferredInterval: Duration { .seconds(3) }

    public func sample() async -> [MetricSample] {
        var out: [MetricSample] = []
        if let temperature = sensors?.gpuTemperature() { out.append(temperature) }
        guard let stats = IOAcceleratorReader.read() else { return out }

        let now = Date.now
        let labels: [String: String] = stats.deviceName.map { ["device": $0] } ?? [:]

        func emit(_ metric: MetricKey, _ value: Double?) {
            guard let value else { return }
            out.append(MetricSample(metric: metric, value: value, timestamp: now, labels: labels))
        }

        emit(.gpuUtilization, stats.deviceUtilization)
        emit(.gpuRendererUtil, stats.rendererUtilization)
        emit(.gpuTilerUtil, stats.tilerUtilization)
        emit(.gpuMemoryInUse, stats.inUseMemory)
        emit(.gpuMemoryAllocated, stats.allocatedMemory)

        return out
    }
}
