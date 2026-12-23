import Foundation
import IOKit
import os

// MARK: - SensorsProvider

/// A ``MetricProvider`` for the `.sensors` module.
///
/// Reads the Apple System Management Controller (SMC) by *enumerating* every key
/// the running machine exposes (`#KEY` + `kSMCGetKeyFromIndex`) rather than
/// hard-coding a fixed key list — the only robust strategy across SoC variants
/// (M-series P/E clusters, GPU, battery, fanless MacBook Air, Intel TC0P/TG0P …).
///
/// Filtered families, each mapped to a ``MetricKey`` and labelled by its raw SMC key:
///   - `T*`     → ``MetricKey/sensorTemperature`` (°C)
///   - `F*Ac`   → ``MetricKey/sensorFanRPM``       (RPM, actual)
///   - `V*`     → ``MetricKey/sensorVoltage``      (V)
///   - `I*`     → ``MetricKey/sensorCurrent``      (A)
///   - `P*`     → ``MetricKey/sensorPower``        (W)
///
/// Read-only: no fan-control / no key writes (those need a privileged user-client).
/// Missing keys, type changes, and transient nil reads are tolerated silently.
public struct SensorsProvider: MetricProvider {

    // Reference-typed so the value-typed provider can cache enumerated keys
    // across `warmUp()` / `sample()` and remain `Sendable`. Nil when the SMC
    // user-client could not be opened (e.g. App Sandbox) — provider then no-ops.
    private let reader: SMCSensorReader?

    /// Monotonic tick counter (boxed for value-type mutation across `sample()`),
    /// used to gate the near-static voltage/current/power rails to a slower cadence
    /// than the fast-moving temperature/fan reads.
    private let tick: TickCounter

    /// Per-entry classification (metric family, slow-rail flag, labels) computed
    /// once from the warm-up key enumeration. The SMC key set is static for the
    /// process lifetime, so re-deriving family/labels per tick is pure waste.
    private let classified: ClassificationCache

    // The GPU provider publishes this sweep's mean with its original timestamp.
    private let gpuReading = OSAllocatedUnfairLock<MetricSample?>(initialState: nil)
    func gpuTemperature(at now: Date = .now) -> MetricSample? {
        gpuReading.withLock { reading in
            if let timestamp = reading?.timestamp, now.timeIntervalSince(timestamp) > 2 * preferredInterval.seconds {
                reading = nil
            }
            return reading
        }
    }

    /// Read the slow (V*/I*/P*) rail set only once every Nth sample. At the
    /// background 3 s floor this means the rails refresh ~every 15 s — they barely
    /// move, and this removes the bulk of the per-tick SMC syscalls.
    private static let slowEvery = 5
    public static let fastInterval: TimeInterval = 3
    public static let slowInterval = fastInterval * Double(slowEvery)

    public static func interval(for metric: MetricKey, key: String) -> TimeInterval {
        switch metric {
        case .sensorVoltage, .sensorCurrent: slowInterval
        case .sensorPower: key == "PSTR" || key == "PDTR" ? fastInterval : slowInterval
        default: fastInterval
        }
    }

    public init() {
        self.reader = SMCSensorReader()
        self.tick = TickCounter()
        self.classified = ClassificationCache()
    }

    public var moduleID: ModuleID { .sensors }

    /// SMC reads are blocking syscalls and the temperatures/fans this reads at full
    /// cadence change slowly; 3 s keeps the background floor (also 3 s) binding so
    /// the heavy SMC sweep never runs faster than the rest of the pipeline.
    public var preferredInterval: Duration { .seconds(Self.fastInterval) }

    /// Part of the periodic loop — not gated behind `sampleOnDemand`.
    public var isExpensive: Bool { false }

    /// One-time `#KEY` enumeration; caches the sensor-family key set + key-info.
    public func warmUp() async {
        reader?.warmUp()
    }

    public func sample() async -> [MetricSample] {
        guard let reader else { return [] }
        let now = Date.now
        // Decide whether this tick reads the slow rails. The fast set (temps + fan
        // RPM) is read every tick; the slow set (voltage/current/power) only every
        // `slowEvery`-th tick.
        let n = tick.next()
        let includeSlow = (n % Self.slowEvery == 0)
        var samples: [MetricSample] = []
        // Family classification and labels are memoized on first use — only the
        // actual SMC value reads happen per tick.
        for item in classified.items(building: { Self.classify(reader.sensorEntries()) }) {
            // Skip the near-static rails on non-slow ticks: this is the syscall cut.
            if !includeSlow, item.slow { continue }
            guard let value = reader.readDouble(item.entry) else { continue }
            // Reject NaN/±inf from a mis-typed decode for every family — a bogus
            // rail must read as "no data", never as a fabricated number.
            guard value.isFinite else { continue }
            // Per-family physical-plausibility gate. Out-of-range reads (a temp
            // sensor that returns 0 °C because its cluster is parked, a voltage
            // rail reporting an impossible magnitude) are dropped so the pane
            // shows a polished empty state rather than a misleading value.
            guard Self.isPlausible(value, for: item.metric) else { continue }
            samples.append(
                MetricSample(metric: item.metric, value: value, timestamp: now, labels: item.labels)
            )
        }
        recordGPUTemperature(in: samples, at: now)
        return samples
    }

    func recordGPUTemperature(in readings: [MetricSample], at time: Date) {
        var sum = 0.0, count = 0
        // GPU temperature covers Apple Silicon Tg* sensor keys only.
        for reading in readings where reading.metric == .sensorTemperature && reading.labels["key"]?.hasPrefix("Tg") == true {
            sum += reading.value
            count += 1
        }
        let mean = count > 0 ? MetricSample(metric: .gpuTemperature, value: sum / Double(count), timestamp: time) : nil
        gpuReading.withLock { $0 = mean }
    }

    /// One-shot mapping of the enumerated SMC entries to their metric family,
    /// slow-rail flag, and UI labels. See `ClassificationCache` for the label
    /// semantics (the `group` bucketing hint the Sensors pane relies on).
    private static func classify(_ entries: [SensorEntry]) -> [ClassificationCache.Item] {
        entries.compactMap { entry in
            guard let metric = sensorMetric(forKey: entry.key) else { return nil }
            var labels: [String: String] = ["key": entry.key]
            if let group = Self.group(for: metric) {
                labels["group"] = group
            }
            return ClassificationCache.Item(
                // PSTR (system total) and PDTR (DC in) feed the Power pane's live figure,
                // so they ride the fast set; the other rails stay slow.
                entry: entry, metric: metric,
                slow: Self.interval(for: metric, key: entry.key) == Self.slowInterval, labels: labels)
        }
    }

    /// Per-family sanity gate applied to every decoded SMC reading.
    ///
    /// Bounds are deliberately wide — the goal is to discard physically
    /// impossible decodes (mis-typed keys, parked-cluster zeros), not to second-
    /// guess a real sensor. A value that passes is emitted verbatim; a value that
    /// fails is treated as "no reading" so the UI degrades to an empty state.
    private static func isPlausible(_ value: Double, for metric: MetricKey) -> Bool {
        switch metric {
        case .sensorTemperature:
            // Parked die-temp keys read 0 °C; nothing in a Mac runs above 150 °C.
            return value > 0 && value <= 150
        case .sensorFanRPM:
            // Actual RPM is non-negative; cap well above any real fan.
            return value >= 0 && value <= 100_000
        case .sensorVoltage:
            // Internal rails span sub-volt logic supplies to the ~30 V adapter
            // input; reject negatives and absurd magnitudes.
            return value >= 0 && value <= 100
        case .sensorCurrent:
            // Per-rail currents are well under a few hundred amps; allow a wide
            // ceiling and drop only impossible negatives/magnitudes.
            return value >= 0 && value <= 1_000
        case .sensorPower:
            // Per-rail watts are bounded by the whole-system power envelope.
            return value >= 0 && value <= 1_000
        default:
            return true
        }
    }

    /// UI-bucketing hint for the voltage/current/power families, which all share
    /// one ``MetricKey`` per family and are otherwise only disambiguated by the
    /// raw SMC `key`. Returns `nil` for families with their own dedicated key.
    private static func group(for metric: MetricKey) -> String? {
        switch metric {
        case .sensorVoltage: return "voltage"
        case .sensorCurrent: return "current"
        case .sensorPower:   return "power"
        default:             return nil
        }
    }
}

/// Classify a raw SMC FourCC key into the sensor ``MetricKey`` it represents,
/// or `nil` if the key is not a recognised sensor family.
///
/// `F*` is restricted to the `…Ac` (actual RPM) suffix so count/min/max/target/
/// safe-speed keys (`FNum`, `F0Mn`, `F0Mx`, `F0Tg`, `F0Sf`) are ignored.
private func sensorMetric(forKey key: String) -> MetricKey? {
    guard let first = key.first else { return nil }
    switch first {
    // Apple Silicon `Tf**` are thermal-control parameters, not sensors (on an M2 Max:
    // a steady 115.6, negatives, zeros), `Ta0*` are fixed 0 / 9.5 constants, and
    // `TVM*` mixes −99.9 / 0.0 / 0.5 with a steady ~110 (TVM4) above every CPU die.
    // As temperatures they faked a 115 °C "Airflow" hotspot and fed the fan curve.
    // ponytail: prefix denylist from one M2 Max dump; other SoCs may need entries.
    case "T":
        let notSensors = ["Tf", "Ta0", "TVM"]
        return notSensors.contains { key.hasPrefix($0) } ? nil : .sensorTemperature
    case "F": return key.hasSuffix("Ac") ? .sensorFanRPM : nil
    case "V": return .sensorVoltage
    case "I": return .sensorCurrent
    case "P": return .sensorPower
    default:  return nil
    }
}

/// Memoized per-entry classification. The SMC key set is enumerated once at
/// warm-up and never changes for the process lifetime, so the metric family,
/// slow-rail flag, and label dictionary of every entry are computed exactly once
/// (lazily, on the first `sample()` after warm-up). The `group` label is the
/// UI-bucketing hint the Sensors pane groups voltage/current/power rails by;
/// temperatures/fans carry no group (they have dedicated keys).
/// A reference box for the same reason as `TickCounter`: the provider is value-
/// typed and `Sendable`; the lock serializes the one-time build.
private final class ClassificationCache: @unchecked Sendable {
    struct Item: Sendable {
        let entry: SensorEntry
        let metric: MetricKey
        let slow: Bool
        let labels: [String: String]
    }

    private let lock = NSLock()
    private var cached: [Item]?

    func items(building build: () -> [Item]) -> [Item] {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let built = build()
        // Only memoize a non-empty enumeration: an early call before the reader
        // warmed up would otherwise pin the provider to an empty key set forever.
        if !built.isEmpty { cached = built }
        return built
    }
}

/// A tiny reference box for the per-provider monotonic tick counter, letting the
/// value-typed `SensorsProvider.sample()` advance a counter across calls while the
/// struct itself stays `Sendable`. Serialized with an `NSLock` because `sample()`
/// runs off-main on the monitor's task.
private final class TickCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock(); defer { lock.unlock() }
        value &+= 1
        return value
    }
}

/// A cached sensor key paired with its static SMC key-info (dataType/dataSize).
/// The key-info never changes at runtime, so caching it at warm-up lets each
/// per-tick read issue a SINGLE ReadKey syscall instead of GetKeyInfo+ReadKey.
struct SensorEntry: Sendable {
    let key: String
    fileprivate let dataType: UInt32
    fileprivate let dataSize: UInt32
}

// MARK: - SMCSensorReader

/// Generalized, read-only AppleSMC client built on the Apple-Silicon-proven
/// IOKit user-client pattern: every op uses kernel method index `2`
/// (`kSMCHandleYPCEvent`) with the actual SMC command in `data8`.
///
/// `@unchecked Sendable`: `io_connect_t` is a process-wide handle and the
/// `GetKeyInfo → ReadKey` pair must not interleave, so all public entry points
/// serialize on an `NSLock`. Never invoke on `@MainActor` — these are blocking
/// syscalls meant for an off-main polling task.
private final class SMCSensorReader: @unchecked Sendable {

    // MARK: SMC wire structures (mirror the AppleSMC.kext layout)

    private struct SMCVersion {
        var major: UInt8 = 0
        var minor: UInt8 = 0
        var build: UInt8 = 0
        var reserved: UInt8 = 0
        var release: UInt16 = 0
    }

    private struct SMCLimitData {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    private struct SMCKeyInfoData {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    private struct SMCParamStruct {
        var key: UInt32 = 0
        var vers = SMCVersion()
        var pLimitData = SMCLimitData()
        var keyInfo = SMCKeyInfoData()
        // The kernel struct is 80 bytes: C pads `keyInfo` to 12. Swift would pack
        // `result` into that tail padding (→ 76 bytes, kIOReturnBadArgument).
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: SMCBytes =
            (0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0, 0,0,0,0,0,0,0,0)
    }

    /// The 32-byte SMC value payload tuple type.
    private typealias SMCBytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                                  UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    /// SMC command bytes (placed in `data8`, NOT the IOConnect selector).
    private enum Command: UInt8 {
        case readKey      = 5
        case getKeyFromIndex = 8
        case getKeyInfo   = 9
    }

    /// The ONLY kernel method index for AppleSMC user-client struct calls.
    private static let kernelIndexSMC: UInt32 = 2

    private let lock = NSLock()
    private var connection: io_connect_t = 0

    /// Cached sensor-family entries (key + static key-info) discovered at warm-up.
    /// `nil` => not yet enumerated; lazily filled on first `sensorEntries()`.
    /// Caching the key-info removes the per-read GetKeyInfo syscall (halving the
    /// per-key syscall count).
    private var cachedEntries: [SensorEntry]?

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
            return nil
        }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    // MARK: Public API (lock-serialized)

    /// Enumerate `#KEY` and cache only the keys belonging to a sensor family,
    /// capturing each key's static key-info in the same pass.
    func warmUp() {
        lock.lock(); defer { lock.unlock() }
        cachedEntries = enumerateSensorEntriesLocked()
    }

    /// Sensor-family entries; enumerates on demand if warm-up never ran or returned
    /// empty (keys can appear/disappear with power state, so re-probe when empty).
    func sensorEntries() -> [SensorEntry] {
        lock.lock(); defer { lock.unlock() }
        if let cached = cachedEntries, !cached.isEmpty { return cached }
        let entries = enumerateSensorEntriesLocked()
        cachedEntries = entries
        return entries
    }

    /// Read using a cached entry — issues ONLY the ReadKey syscall (the key-info is
    /// already known), then decodes. Returns `nil` on any failure — never throws.
    func readDouble(_ entry: SensorEntry) -> Double? {
        lock.lock(); defer { lock.unlock() }
        var input = SMCParamStruct()
        input.key = fourCC(entry.key)
        input.keyInfo.dataType = entry.dataType
        input.keyInfo.dataSize = entry.dataSize
        guard let out = call(.readKey, &input) else { return nil }
        return decode(
            type: fourCCToString(entry.dataType),
            size: Int(entry.dataSize),
            bytes: out.bytes
        )
    }

    // MARK: Enumeration (caller holds lock)

    private func enumerateSensorEntriesLocked() -> [SensorEntry] {
        guard let count = keyCountLocked() else { return [] }
        var entries: [SensorEntry] = []
        entries.reserveCapacity(Int(count))
        for index in 0..<count {
            var input = SMCParamStruct()
            input.data32 = index
            guard let out = call(.getKeyFromIndex, &input), out.key != 0 else { continue }
            let key = fourCCToString(out.key)
            guard sensorMetric(forKey: key) != nil else { continue }
            // Fetch the static key-info ONCE, now, so per-tick reads can skip it.
            var probe = SMCParamStruct()
            probe.key = out.key
            guard let info = call(.getKeyInfo, &probe) else { continue }
            entries.append(SensorEntry(
                key: key,
                dataType: info.keyInfo.dataType,
                dataSize: info.keyInfo.dataSize
            ))
        }
        return entries
    }

    /// Read the `#KEY` count via the normal GetKeyInfo + ReadKey path (BE ui32).
    private func keyCountLocked() -> UInt32? {
        var probe = SMCParamStruct()
        probe.key = fourCC("#KEY")
        guard let info = call(.getKeyInfo, &probe) else { return nil }
        probe.keyInfo = info.keyInfo
        guard let out = call(.readKey, &probe) else { return nil }
        let b = out.bytes
        return (UInt32(b.0) << 24) | (UInt32(b.1) << 16) | (UInt32(b.2) << 8) | UInt32(b.3)
    }

    // MARK: Decode (caller holds lock)

    /// Generic fixed-point / float / integer decoder.
    private func decode(type: String, size: Int, bytes: SMCBytes) -> Double? {
        guard size > 0 else { return nil }
        let a = [bytes.0, bytes.1, bytes.2, bytes.3,
                 bytes.4, bytes.5, bytes.6, bytes.7]
        let t = type.trimmingCharacters(in: .whitespaces)

        switch t {
        case "flt":
            // 4-byte little-endian IEEE-754.
            guard size >= 4 else { return nil }
            let raw = UInt32(a[0]) | (UInt32(a[1]) << 8) | (UInt32(a[2]) << 16) | (UInt32(a[3]) << 24)
            return Double(Float(bitPattern: raw))

        case "ui8", "ui16", "ui32", "ui64", "si8", "si16", "si32", "si64":
            // Big-endian integer over `size` bytes.
            var v: UInt64 = 0
            for i in 0..<min(size, 8) { v = (v << 8) | UInt64(a[i]) }
            if t.hasPrefix("si") {
                let bits = min(size, 8) * 8
                if bits == 64 { return Double(Int64(bitPattern: v)) }
                let shift = 64 - bits
                return Double((Int64(bitPattern: v << shift)) >> shift)
            }
            return Double(v)

        default:
            // [s|f]p<intHex><fracHex>: sp78 (signed 7.8, /256),
            // fpe2 (unsigned 14.2, /4), fp88, fp4c …
            guard t.count == 4,
                  let lead = t.first, lead == "s" || lead == "f",
                  let frac = UInt8(String(Array(t)[3]), radix: 16) else { return nil }
            var raw: UInt32 = 0
            for i in 0..<min(size, 4) { raw = (raw << 8) | UInt32(a[i]) }
            let value: Double
            if lead == "s" {
                let bits = min(size, 4) * 8
                let shift = 32 - bits
                value = Double((Int32(bitPattern: raw << shift)) >> shift)
            } else {
                value = Double(raw)
            }
            return value / Double(1 << frac)
        }
    }

    // MARK: IOKit call (caller holds lock)

    /// Issue a single SMC struct call. Selector is ALWAYS `kernelIndexSMC` (2);
    /// the SMC command goes in `data8`. Returns the output only on a clean
    /// `kIOReturnSuccess` *and* `out.result == 0`.
    private func call(_ command: Command, _ input: inout SMCParamStruct) -> SMCParamStruct? {
        input.data8 = command.rawValue
        var output = SMCParamStruct()
        var outputSize = MemoryLayout<SMCParamStruct>.stride
        let inputSize = MemoryLayout<SMCParamStruct>.stride

        let kr = withUnsafeMutablePointer(to: &output) { outPtr -> kern_return_t in
            withUnsafePointer(to: &input) { inPtr in
                IOConnectCallStructMethod(
                    connection,
                    Self.kernelIndexSMC,
                    inPtr, inputSize,
                    outPtr, &outputSize
                )
            }
        }
        guard kr == kIOReturnSuccess, output.result == 0 else { return nil }
        return output
    }

    // MARK: FourCC helpers

    private func fourCC(_ s: String) -> UInt32 {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) + UInt32($1) }
    }

    private func fourCCToString(_ v: UInt32) -> String {
        String(decoding: [UInt8(truncatingIfNeeded: v >> 24),
                          UInt8(truncatingIfNeeded: v >> 16),
                          UInt8(truncatingIfNeeded: v >> 8),
                          UInt8(truncatingIfNeeded: v)], as: UTF8.self)
    }
}
