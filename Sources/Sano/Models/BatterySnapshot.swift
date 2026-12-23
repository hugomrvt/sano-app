import Foundation

/// A single point-in-time reading of every battery metric we track.
public struct BatterySnapshot: Identifiable, Codable, Sendable {
    public var id: Date { timestamp }
    public let timestamp: Date

    // Charge
    public let percent: Int                 // 0–100
    public let isCharging: Bool
    public let externalConnected: Bool      // adapter plugged in
    public let fullyCharged: Bool
    public let timeRemainingMinutes: Int?   // nil when "calculating"

    // Electrical
    public let voltage: Double              // V
    public let amperage: Double             // A (negative = discharging)
    public let powerWatts: Double           // V × A (signed)

    // Capacity
    public let currentChargeMAh: Int        // AppleRawCurrentCapacity
    public let fullChargeCapacityMAh: Int   // NominalChargeCapacity
    public let designCapacityMAh: Int       // DesignCapacity

    // Health
    public let cycleCount: Int
    public let healthCondition: String      // "Normal", "Check Battery", ...
    public let maxCapacityPercent: Int?     // macOS "Maximum Capacity" figure

    // Thermals
    public let temperatureCelsius: Double?  // SMC TB0T or ioreg-derived

    // Cells
    public let cellVoltagesMV: [Int]

    // Adapter
    public let adapterWatts: Int?
    public let adapterName: String?
    public let adapterManufacturer: String?

    public init(
        timestamp: Date,
        percent: Int,
        isCharging: Bool,
        externalConnected: Bool,
        fullyCharged: Bool,
        timeRemainingMinutes: Int?,
        voltage: Double,
        amperage: Double,
        powerWatts: Double,
        currentChargeMAh: Int,
        fullChargeCapacityMAh: Int,
        designCapacityMAh: Int,
        cycleCount: Int,
        healthCondition: String,
        maxCapacityPercent: Int?,
        temperatureCelsius: Double?,
        cellVoltagesMV: [Int],
        adapterWatts: Int?,
        adapterName: String?,
        adapterManufacturer: String?
    ) {
        self.timestamp = timestamp
        self.percent = percent
        self.isCharging = isCharging
        self.externalConnected = externalConnected
        self.fullyCharged = fullyCharged
        self.timeRemainingMinutes = timeRemainingMinutes
        self.voltage = voltage
        self.amperage = amperage
        self.powerWatts = powerWatts
        self.currentChargeMAh = currentChargeMAh
        self.fullChargeCapacityMAh = fullChargeCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.cycleCount = cycleCount
        self.healthCondition = healthCondition
        self.maxCapacityPercent = maxCapacityPercent
        self.temperatureCelsius = temperatureCelsius
        self.cellVoltagesMV = cellVoltagesMV
        self.adapterWatts = adapterWatts
        self.adapterName = adapterName
        self.adapterManufacturer = adapterManufacturer
    }

    /// Computed capacity health from raw mAh, as a fallback for `maxCapacityPercent`.
    public var capacityHealthPercent: Double? {
        guard designCapacityMAh > 0 else { return nil }
        return Double(fullChargeCapacityMAh) / Double(designCapacityMAh) * 100
    }

    /// Spread between the highest and lowest cell voltage, in mV.
    public var cellImbalanceMV: Int? {
        guard let lo = cellVoltagesMV.min(), let hi = cellVoltagesMV.max() else { return nil }
        return hi - lo
    }

    public enum ChargeStatus: Sendable {
        case charging, onBattery, pluggedNotCharging, full
    }

    public var status: ChargeStatus {
        if fullyCharged { return .full }
        if isCharging { return .charging }
        if externalConnected { return .pluggedNotCharging }
        return .onBattery
    }
}
