import Foundation
import IOKit

/// Reads the rich `AppleSmartBattery` IORegistry entry.
///
/// This is where the deepest detail lives: design vs. full-charge capacity,
/// per-cell voltages, cycle count, signed amperage, and the nested `BatteryData`
/// blob that carries lifetime temperature extremes.
struct IOKitBatteryReader {

    /// A raw, lightly-typed dump of the registry properties we care about.
    struct Raw {
        var properties: [String: Any] = [:]
        var batteryData: [String: Any] = [:]

        func int(_ key: String) -> Int? {
            (properties[key] as? NSNumber)?.intValue
        }
        func bool(_ key: String) -> Bool? {
            if let n = properties[key] as? NSNumber { return n.boolValue }
            if let b = properties[key] as? Bool { return b }
            return nil
        }
        func string(_ key: String) -> String? {
            properties[key] as? String
        }
        func bdInt(_ key: String) -> Int? {
            (batteryData[key] as? NSNumber)?.intValue
        }
    }

    /// Amperage is reported as an unsigned 64-bit value; reinterpret as signed.
    static func signed(_ value: Int) -> Int {
        let u = UInt64(bitPattern: Int64(value))
        if u >= (UInt64(1) << 63) {
            return Int(Int64(bitPattern: u))
        }
        return value
    }

    func read() -> Raw? {
        let matching = IOServiceMatching("AppleSmartBattery")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        let result = IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0)
        guard result == KERN_SUCCESS, let dict = unmanaged?.takeRetainedValue() as? [String: Any] else {
            return nil
        }

        var raw = Raw()
        raw.properties = dict
        if let bd = dict["BatteryData"] as? [String: Any] {
            raw.batteryData = bd
        }
        return raw
    }
}
