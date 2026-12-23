import Foundation

/// Physical/semantic unit of a metric value.
public enum MetricUnit: String, Sendable, Codable {
    case percent, bytes, bytesPerSecond, megahertz, celsius, rpm, volts, amperes, watts, seconds, scalar
}

/// Stable integer identity for every metric series. The raw `Int32` is the value
/// stored in the SQLite `metric` column, so these numbers MUST remain stable.
public enum MetricKey: Int32, Sendable, Codable, Hashable, CaseIterable {
    // CPU 1000-1999
    case cpuTotalLoad = 1000, cpuUserLoad = 1001, cpuSystemLoad = 1002, cpuIdleLoad = 1003, cpuNiceLoad = 1004
    case cpuCoreLoad  = 1010   // labels:["core","cluster"]
    case cpuFrequency = 1020   // MHz, IOReport best-effort, labels:["cluster"]
    case cpuLoadAvg1  = 1030, cpuLoadAvg5 = 1031, cpuLoadAvg15 = 1032
    case cpuUptime    = 1040
    // Memory 2000-2999
    case memUsed = 2000, memAvailable = 2001
    case memWired = 2010, memActive = 2011, memInactive = 2012, memCompressed = 2013, memFree = 2014
    case memSwapUsed = 2020, memSwapTotal = 2021
    case memPressure = 2030   // 0=unknown 1=normal 2=warn 4=critical
    // GPU 3000-3999 (IOAccelerator / IOReport)
    case gpuUtilization = 3000, gpuRendererUtil = 3001, gpuTilerUtil = 3002
    case gpuMemoryInUse = 3010, gpuMemoryAllocated = 3011   // VRAM in-use vs. allocated
    case gpuTemperature = 3020
    // Disk 4000-4999 (DiskArbitration + statfs + IOBlockStorageDriver), labels:["volume"|"bsd"]
    case diskTotalBytes = 4000, diskAvailableBytes = 4001, diskReadBytesPerSec = 4010, diskWriteBytesPerSec = 4011
    case diskSmartOK = 4020   // 0=failing/unknown 1=verified (SMART status)
    // Network 5000-5999
    case netDownBytesPerSec = 5000, netUpBytesPerSec = 5001, netDownTotalBytes = 5010, netUpTotalBytes = 5011  // labels:["iface"]
    // Sensors 6000-6999 (SMC, disambiguated by labels["key"]).
    // Voltage/current/power families (SMC keys V*/I*/P*) reuse the existing
    // sensorVoltage/sensorCurrent/sensorPower series — one series per SMC family,
    // each physical rail disambiguated by labels["key"] (the raw 4-char SMC key) +
    // an optional labels["group"] the provider sets for UI bucketing.
    case sensorTemperature = 6000, sensorFanRPM = 6010, sensorVoltage = 6020, sensorCurrent = 6030, sensorPower = 6040
    // Battery 7000-7999
    case batPercent = 7000, batPowerWatts = 7001, batVoltage = 7002, batAmperage = 7003, batTemperature = 7004
    case batCycleCount = 7010, batMaxCapacityPct = 7011, batTimeRemaining = 7020
    // Bluetooth peripheral battery 7100-7199 (IORegistry, slow tier).
    // Connected accessories (AirPods, mouse, trackpad, keyboard) disambiguated by
    // labels:["name","kind","charging"]. Left/Right/Case are the per-component
    // levels AirPods expose; single-cell devices use `btDeviceBattery` only. All
    // percent; absent (no connected device reports a level) => no sample.
    case btDeviceBattery = 7100        // overall / single-cell device percent
    case btDeviceBatteryLeft = 7101    // e.g. AirPods left bud
    case btDeviceBatteryRight = 7102   // e.g. AirPods right bud
    case btDeviceBatteryCase = 7103    // e.g. AirPods case
    // Process 8000-8999 (on-demand only) — labels:["pid","name"]
    case procCPU = 8000, procResidentBytes = 8001
    case procDiskReadBytes = 8010, procDiskWriteBytes = 8011   // cumulative per-process I/O
    // System self-measurement 9000-9099
    case selfCPU = 9000, selfResidentBytes = 9001
    // Thermal pressure 9050 — ProcessInfo.thermalState sampled over time.
    // 0=nominal 1=fair 2=serious 4=critical (mirrors ProcessInfo.ThermalState raw
    // values; unknown => absent, never fabricated). Lives in the System range so it
    // surfaces in the static "Système" pane, not a periodic Power provider.
    case thermalPressure = 9050
    // Power / energy 9100-9199 (IOReport, private framework — best-effort, fail-closed).
    // Frequencies are per-cluster (labels["cluster"]=="E"|"P"|"GPU"); package power
    // rails are CPU / GPU / ANE watts. All hidden silently when IOReport is
    // unavailable on the running macOS — never zero-filled.
    case cpuClusterFrequency = 9100   // MHz, labels:["cluster"] (E/P), Apple Silicon
    case gpuClusterFrequency = 9101   // MHz, labels:["cluster"] (GPU)
    case cpuPackagePower     = 9110   // W, CPU package (sum of clusters)
    case gpuPackagePower     = 9111   // W, GPU package
    case anePackagePower     = 9112   // W, Apple Neural Engine
    case packagePowerTotal   = 9113   // W, whole-SoC package power

    public var module: ModuleID {
        switch rawValue {
        case 1000..<2000: .cpu
        case 2000..<3000: .memory
        case 3000..<4000: .gpu
        case 4000..<5000: .disk
        case 5000..<6000: .network
        case 6000..<7000: .sensors
        case 7000..<8000: .battery
        case 8000..<9000: .process
        case 9100..<9200: .power      // IOReport frequency + package-power rails
        default:          .system     // self-measurement + thermal pressure
        }
    }

    public var unit: MetricUnit {
        switch self {
        case .cpuTotalLoad, .cpuUserLoad, .cpuSystemLoad, .cpuIdleLoad, .cpuNiceLoad, .cpuCoreLoad,
             .gpuUtilization, .gpuRendererUtil, .gpuTilerUtil, .batPercent, .batMaxCapacityPct, .procCPU, .selfCPU,
             .btDeviceBattery, .btDeviceBatteryLeft, .btDeviceBatteryRight, .btDeviceBatteryCase: .percent
        case .memUsed, .memAvailable, .memWired, .memActive, .memInactive, .memCompressed, .memFree,
             .memSwapUsed, .memSwapTotal, .gpuMemoryInUse, .gpuMemoryAllocated, .diskTotalBytes, .diskAvailableBytes,
             .netDownTotalBytes, .netUpTotalBytes, .procResidentBytes, .procDiskReadBytes, .procDiskWriteBytes,
             .selfResidentBytes: .bytes
        case .diskReadBytesPerSec, .diskWriteBytesPerSec, .netDownBytesPerSec, .netUpBytesPerSec: .bytesPerSecond
        case .cpuFrequency, .cpuClusterFrequency, .gpuClusterFrequency: .megahertz
        case .cpuLoadAvg1, .cpuLoadAvg5, .cpuLoadAvg15, .memPressure, .batCycleCount, .diskSmartOK,
             .thermalPressure: .scalar
        case .cpuUptime, .batTimeRemaining: .seconds
        case .sensorTemperature, .gpuTemperature, .batTemperature: .celsius
        case .sensorFanRPM: .rpm
        case .sensorVoltage, .batVoltage: .volts
        case .sensorCurrent, .batAmperage: .amperes
        case .sensorPower, .batPowerWatts,
             .cpuPackagePower, .gpuPackagePower, .anePackagePower, .packagePowerTotal: .watts
        }
    }
}
