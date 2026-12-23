import Foundation

/// Assembles a `BatterySnapshot` from the IOKit registry and SMC sensors.
struct BatteryService {
    private let ioReader = IOKitBatteryReader()
    private let smc = SMCReader()

    func snapshot() -> BatterySnapshot? {
        guard let raw = ioReader.read() else { return nil }

        let voltageMV = raw.int("Voltage") ?? raw.int("AppleRawBatteryVoltage") ?? 0
        let voltage = Double(voltageMV) / 1000

        let amperageMA = IOKitBatteryReader.signed(raw.int("Amperage") ?? 0)
        let amperage = Double(amperageMA) / 1000

        let isCharging = raw.bool("IsCharging") ?? false
        let external = raw.bool("ExternalConnected") ?? false

        // Power: prefer SMC live rail, else derive from V×A.
        let smcPower = smc?.readFloat("PPBR")   // battery power rate (W)
        let derivedPower = voltage * amperage
        let power: Double = {
            if let p = smcPower, p != 0 {
                // PPBR is positive when discharging; align sign with charging convention.
                return isCharging ? abs(p) : -abs(p)
            }
            return derivedPower
        }()

        // Temperature: SMC TB0T (°C) is most accurate; fall back to ioreg Temperature (centi-°C).
        let smcTemp = smc?.readFloat("TB0T")
        let ioregTemp = raw.int("Temperature").map { Double($0) / 100 }
        let temperature = (smcTemp.map { $0 > 0 && $0 < 100 ? $0 : nil } ?? nil) ?? ioregTemp

        // Cells
        var cells: [Int] = []
        if let cv = raw.batteryData["CellVoltage"] as? [Any] {
            cells = cv.compactMap { ($0 as? NSNumber)?.intValue }
        }

        // Adapter details
        var adapterWatts: Int?
        var adapterName: String?
        var adapterManufacturer: String?
        if let details = raw.properties["AppleRawAdapterDetails"] as? [Any],
           let first = details.first as? [String: Any] {
            adapterWatts = (first["Watts"] as? NSNumber)?.intValue
            adapterName = first["Name"] as? String
            adapterManufacturer = first["Manufacturer"] as? String
        }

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
            fullChargeCapacityMAh: Self.fullChargeCapacityMAh(from: raw),
            designCapacityMAh: raw.bdInt("DesignCapacity") ?? 0,
            cycleCount: raw.int("CycleCount") ?? raw.bdInt("CycleCount") ?? 0,
            healthCondition: Self.healthCondition(from: raw),
            maxCapacityPercent: Self.maxCapacityPercent(from: raw),
            temperatureCelsius: temperature,
            cellVoltagesMV: cells,
            adapterWatts: adapterWatts,
            adapterName: adapterName,
            adapterManufacturer: adapterManufacturer
        )
    }

    /// Prefer the reported condition. For the capacity fallback, nil language selects the stored series ID.
    static func healthCondition(from raw: IOKitBatteryReader.Raw, language: AppLanguage? = nil) -> String {
        if let condition = raw.string("BatteryHealthCondition"), !condition.isEmpty {
            return condition
        }
        // Heuristic mirroring macOS: below ~80% design capacity → "Check Battery".
        let condition: BatteryHealthCondition
        if let percent = maxCapacityPercent(from: raw) {
            condition = percent >= 80 ? .normal : .check
        } else {
            condition = .unknown
        }
        return language.map(condition.label(in:)) ?? condition.rawValue
    }

    static func fullChargeCapacityMAh(from raw: IOKitBatteryReader.Raw) -> Int {
        raw.int("NominalChargeCapacity") ?? raw.bdInt("NominalChargeCapacity") ?? raw.bdInt("AppleRawMaxCapacity") ?? 0
    }

    static func maxCapacityPercent(from raw: IOKitBatteryReader.Raw) -> Int? {
        maxCapacityPercent(designMAh: raw.bdInt("DesignCapacity") ?? 0, fullMAh: fullChargeCapacityMAh(from: raw))
    }

    static func maxCapacityPercent(designMAh: Int, fullMAh: Int) -> Int? {
        guard designMAh > 0, fullMAh > 0 else { return nil }
        return Int(exactly: (Double(fullMAh) * 100 / Double(designMAh)).rounded())
    }
}
