import Foundation

/// Battery telemetry provider.
///
/// Refactors the synchronous `BatteryService` read path into a `MetricProvider`.
/// It is implemented as an `actor` because `SMCReader` is a non-`Sendable`
/// `final class` — it owns a mutable `io_connect_t` connection and a `deinit`
/// that closes it — so it cannot be captured by a `Sendable` struct under
/// Swift 6 strict concurrency. Actor isolation both satisfies `Sendable` and
/// moves the blocking IOKit/SMC RPCs off the main thread.
///
/// This provider is purely *additive*: it reuses `IOKitBatteryReader`,
/// `SMCReader`, and the rich `BatterySnapshot` shape verbatim, so the existing
/// menu-bar / dashboard UI binding and the (renamed) battery history JSON store
/// remain untouched. `snapshot()` carries the identical assembly logic of the
/// original `BatteryService.snapshot()`; `sample()` flattens that snapshot into
/// the generic `MetricSample` stream consumed by `SystemMonitor`.
actor BatteryProvider: MetricProvider {

    // MARK: - MetricProvider conformance (nonisolated synchronous requirements)

    /// `moduleID` / `preferredInterval` are synchronous `get` requirements that
    /// `SystemMonitor` reads without `await`, so they must be `nonisolated`.
    nonisolated let moduleID: ModuleID = .battery

    /// Battery state changes slowly; 5s keeps the periodic loop cheap. The
    /// effective live interval is `max(preferredInterval, context.liveFloor)`.
    nonisolated var preferredInterval: Duration { .seconds(5) }

    // `isExpensive` (false) and `warmUp()` are inherited from the protocol's
    // default implementations — the battery read path is cheap and stateless,
    // so it stays in the periodic loop and needs no one-time warm-up.

    // MARK: - Backing readers (actor-isolated)

    private let ioReader = IOKitBatteryReader()

    /// Cached for the provider's lifetime — `IOServiceOpen` on every `sample()`
    /// would be wasteful. `nil` when the SMC service can't be opened, in which
    /// case temperature/power degrade to ioreg / V×A fallbacks.
    private let smc = SMCReader()

    init() {}

    // MARK: - Rich snapshot (existing UI path)

    /// Behaviour-preserving port of the original `BatteryService.snapshot()`.
    ///
    /// Returns `nil` on machines with no battery (the `AppleSmartBattery`
    /// IORegistry match fails), exactly as before — callers early-return and the
    /// UI keeps its last value.
    func snapshot(healthLanguage: AppLanguage? = .preferred) -> BatterySnapshot? {
        guard let raw = ioReader.read() else { return nil }
        return assemble(from: raw, healthLanguage: healthLanguage)
    }

    // MARK: - Generic metric surface

    /// Flattens the rich snapshot into `MetricSample`s for the generic pipeline.
    /// Never throws; absence of a battery yields `[]` (graceful degradation).
    func sample() async -> [MetricSample] {
        // SQLite groups by labels, so stored conditions keep their original identifiers.
        guard let s = snapshot(healthLanguage: nil) else { return [] }
        let t = s.timestamp

        // `batPercent` is always present; we piggyback the non-numeric health
        // condition string onto it as a label, since the ground-truth MetricKey
        // set has no dedicated string-valued key (we don't invent new API).
        var out: [MetricSample] = [
            MetricSample(metric: .batPercent, value: Double(s.percent), timestamp: t,
                         labels: ["condition": s.healthCondition]),
            MetricSample(metric: .batVoltage, value: s.voltage, timestamp: t),
            MetricSample(metric: .batAmperage, value: s.amperage, timestamp: t),
            MetricSample(metric: .batPowerWatts, value: s.powerWatts, timestamp: t),
            MetricSample(metric: .batCycleCount, value: Double(s.cycleCount), timestamp: t),
        ]

        if let temp = s.temperatureCelsius {
            out.append(MetricSample(metric: .batTemperature, value: temp, timestamp: t))
        }
        if let pct = s.maxCapacityPercent {
            out.append(MetricSample(metric: .batMaxCapacityPct, value: Double(pct), timestamp: t))
        }
        if let mins = s.timeRemainingMinutes {
            // ground-truth unit for `batTimeRemaining` is `.seconds`.
            out.append(MetricSample(metric: .batTimeRemaining, value: Double(mins) * 60, timestamp: t))
        }
        return out
    }

    // MARK: - Assembly (factored out of BatteryService — identical logic)

    /// Verbatim port of the original `BatteryService.snapshot()` body, reused by
    /// both `snapshot()` and `sample()` so they never diverge in key/fallback
    /// handling.
    private func assemble(from raw: IOKitBatteryReader.Raw, healthLanguage: AppLanguage?) -> BatterySnapshot {
        let voltageMV = raw.int("Voltage") ?? raw.int("AppleRawBatteryVoltage") ?? 0
        let voltage = Double(voltageMV) / 1000

        // MUST go through `signed()` — a naive `intValue` reports ~1.8e19 while
        // discharging because the registry stores amperage as unsigned 64-bit.
        let amperageMA = IOKitBatteryReader.signed(raw.int("Amperage") ?? 0)
        let amperage = Double(amperageMA) / 1000

        let isCharging = raw.bool("IsCharging") ?? false
        let external = raw.bool("ExternalConnected") ?? false

        // Power: prefer SMC live rail (`PPBR`), else derive from V×A.
        let smcPower = smc?.readFloat("PPBR")
        let derivedPower = voltage * amperage
        let power: Double = {
            if let p = smcPower, p != 0 {
                // PPBR is positive when discharging; align to charging convention.
                return isCharging ? abs(p) : -abs(p)
            }
            return derivedPower
        }()

        // Temperature: SMC `TB0T` (°C) is most accurate; fall back to ioreg
        // `Temperature` (centi-°C). Sanity-gated to 0 < t < 100.
        let smcTemp = smc?.readFloat("TB0T")
        let ioregTemp = raw.int("Temperature").map { Double($0) / 100 }
        let temperature = (smcTemp.map { $0 > 0 && $0 < 100 ? $0 : nil } ?? nil) ?? ioregTemp

        // Per-cell voltages (mV) — absent on many machines.
        var cells: [Int] = []
        if let cv = raw.batteryData["CellVoltage"] as? [Any] {
            cells = cv.compactMap { ($0 as? NSNumber)?.intValue }
        }

        // Adapter details (semi-private; empty array on battery → all nil).
        var adapterWatts: Int?
        var adapterName: String?
        var adapterManufacturer: String?
        if let details = raw.properties["AppleRawAdapterDetails"] as? [Any],
           let first = details.first as? [String: Any] {
            adapterWatts = (first["Watts"] as? NSNumber)?.intValue
            adapterName = first["Name"] as? String
            adapterManufacturer = first["Manufacturer"] as? String
        }

        // `TimeRemaining`: 65535 / huge values mean "calculating" → nil.
        let timeRemaining = raw.int("TimeRemaining")
        let validTimeRemaining = (timeRemaining.map { $0 > 0 && $0 < 60000 ? $0 : nil }) ?? nil

        return BatterySnapshot(
            timestamp: .now,
            percent: raw.int("CurrentCapacity") ?? 0,
            isCharging: isCharging,
            externalConnected: external,
            fullyCharged: raw.bool("FullyCharged") ?? false,
            timeRemainingMinutes: validTimeRemaining,
            voltage: voltage,
            amperage: amperage,
            powerWatts: power,
            currentChargeMAh: raw.int("AppleRawCurrentCapacity") ?? 0,
            fullChargeCapacityMAh: BatteryService.fullChargeCapacityMAh(from: raw),
            designCapacityMAh: raw.bdInt("DesignCapacity") ?? 0,
            cycleCount: raw.int("CycleCount") ?? raw.bdInt("CycleCount") ?? 0,
            healthCondition: BatteryService.healthCondition(from: raw, language: healthLanguage),
            maxCapacityPercent: BatteryService.maxCapacityPercent(from: raw),
            temperatureCelsius: temperature,
            cellVoltagesMV: cells,
            adapterWatts: adapterWatts,
            adapterName: adapterName,
            adapterManufacturer: adapterManufacturer
        )
    }
}
