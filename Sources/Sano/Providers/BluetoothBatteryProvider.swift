import Foundation
import IOKit

/// Battery levels of connected Bluetooth accessories (R-BT) — AirPods, mouse,
/// trackpad, keyboard — read straight from the IORegistry.
///
/// macOS publishes peripheral battery levels as plain IORegistry properties on a
/// handful of `IOService` classes (`BatteryPercent` for HID peripherals like the
/// Magic Mouse / Trackpad / Keyboard, and the `BatteryPercentCombined` /
/// `…Left` / `…Right` / `…Case` family for multi-cell accessories such as AirPods).
/// We therefore reach them with the **already-linked** IOKit framework alone — no
/// `IOBluetooth` / `CoreBluetooth` link, no new dependency, no network egress.
///
/// The read is deliberately cheap: it asks the kernel for a few *indexed* class
/// matches (`IOServiceGetMatchingServices`) and only dumps properties for the
/// handful of entries those return — never a full-tree walk — so it stays on the
/// SLOW (60 s) tier without regressing the ~0 % window-closed baseline.
///
/// Absence degrades gracefully to an empty array: a Mac with no battery-reporting
/// accessory (or Bluetooth off) simply yields `[]`, and no level is ever fabricated
/// — only real, in-range (1…100 %) readings are surfaced.
public struct BluetoothBatteryProvider: MetricProvider {

    /// Bluetooth accessory battery rolls up under the `.battery` module so it
    /// surfaces as a section of the Battery pane.
    public let moduleID: ModuleID = .battery

    /// Peripheral battery changes very slowly — a 60 s cadence keeps the periodic
    /// loop cheap. The effective live interval is `max(preferredInterval, liveFloor)`.
    public var preferredInterval: Duration { .seconds(60) }

    public init() {}

    // MARK: - Rich per-accessory snapshot (Battery pane's Bluetooth section)

    /// Connected accessories that report a battery level, de-duplicated and sorted
    /// by name. Empty when nothing reports (Bluetooth off / no such accessory).
    ///
    /// Synchronous IOKit reads — callers run it off the main actor (the provider is
    /// `Sendable`, the result is `Sendable`).
    public func devices() -> [BluetoothDeviceBattery] {
        var byKey: [String: BluetoothDeviceBattery] = [:]

        for cls in Self.candidateClasses {
            for props in Self.matchedProperties(forClass: cls) {
                guard let device = Self.makeDevice(from: props) else { continue }
                // Prefer a richer reading (multi-cell over single) when the same
                // physical accessory surfaces under more than one class.
                let key = Self.dedupeKey(props: props, device: device)
                if let existing = byKey[key], existing.hasComponents, !device.hasComponents {
                    continue
                }
                byKey[key] = device
            }
        }

        return byKey.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Generic metric surface

    /// Flattens connected accessories into the generic metric stream. Never throws;
    /// no connected device that reports a level => `[]`.
    public func sample() async -> [MetricSample] {
        let timestamp = Date.now
        var out: [MetricSample] = []

        for device in devices() {
            var labels = ["name": device.name, "kind": device.kind.rawValue]
            if let charging = device.isCharging {
                labels["charging"] = charging ? "1" : "0"
            }

            out.append(MetricSample(metric: .btDeviceBattery,
                                    value: Double(device.percent),
                                    timestamp: timestamp, labels: labels))
            if let left = device.leftPercent {
                out.append(MetricSample(metric: .btDeviceBatteryLeft,
                                        value: Double(left), timestamp: timestamp, labels: labels))
            }
            if let right = device.rightPercent {
                out.append(MetricSample(metric: .btDeviceBatteryRight,
                                        value: Double(right), timestamp: timestamp, labels: labels))
            }
            if let casePercent = device.casePercent {
                out.append(MetricSample(metric: .btDeviceBatteryCase,
                                        value: Double(casePercent), timestamp: timestamp, labels: labels))
            }
        }
        return out
    }
}

// MARK: - IORegistry reading

private extension BluetoothBatteryProvider {

    /// `IOService` classes that carry peripheral battery properties. Each is an
    /// indexed kernel match, so querying all of them is cheap; classes that don't
    /// exist on a given machine simply match nothing.
    ///   • `AppleDeviceManagementHIDEventService` — Magic Mouse / Trackpad / Keyboard
    ///     (and AirPods used as a HID device), carrying `BatteryPercent` and, for
    ///     multi-cell accessories, the `…Combined/Left/Right/Case` family.
    ///   • `BNB*Device` — legacy Bluetooth HID peripherals.
    ///   • `AppleHSBluetoothDevice` — headset/AirPods exposure on some macOS builds.
    static let candidateClasses = [
        "AppleDeviceManagementHIDEventService",
        "BNBMouseDevice",
        "BNBTrackpadDevice",
        "AppleHSBluetoothDevice",
    ]

    /// Property dictionaries for every live service of `cls`. Releases every IOKit
    /// handle it touches.
    static func matchedProperties(forClass cls: String) -> [[String: Any]] {
        guard let matching = IOServiceMatching(cls) else { return [] }

        var iterator: io_iterator_t = 0
        // IOServiceGetMatchingServices consumes a reference to `matching`.
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS, iterator != 0 else { return [] }
        defer { IOObjectRelease(iterator) }

        var result: [[String: Any]] = []
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            var unmanaged: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(entry, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = unmanaged?.takeRetainedValue() as? [String: Any] {
                result.append(dict)
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return result
    }

    /// Builds a device from a registry entry's properties, or `nil` when the entry
    /// reports no usable (in-range, non-zero) battery level. Real data only.
    static func makeDevice(from props: [String: Any]) -> BluetoothDeviceBattery? {
        func percent(_ key: String) -> Int? {
            guard let number = props[key] as? NSNumber else { return nil }
            let value = number.intValue
            return (0...100).contains(value) ? value : nil
        }

        let left = percent("BatteryPercentLeft")
        let right = percent("BatteryPercentRight")
        let casePercent = percent("BatteryPercentCase")
        let combined = percent("BatteryPercentCombined")
        let single = percent("BatteryPercent")

        // Resolve the overall figure: Apple's own combined value if present, else the
        // lower of the two buds, else the single-cell level. Require ≥ 1 % so a
        // disconnected accessory that reports a stale `0` is treated as "no reading"
        // rather than a fabricated empty battery.
        let primary: Int? = {
            if let combined { return combined }
            if let left, let right { return min(left, right) }
            return left ?? right ?? single
        }()
        guard let percent = primary, percent >= 1 else { return nil }

        let hasComponents = left != nil || right != nil || casePercent != nil
        let rawName = (props["Product"] as? String)
            ?? (props["BatteryName"] as? String)
            ?? (props["DisplayName"] as? String)
        let kind = classify(name: rawName, props: props, hasComponents: hasComponents)

        let trimmed = rawName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (trimmed?.isEmpty == false) ? trimmed! : Self.fallbackName(for: kind)

        return BluetoothDeviceBattery(
            name: name,
            kind: kind,
            percent: percent,
            isCharging: chargingState(props: props),
            leftPercent: left,
            rightPercent: right,
            casePercent: casePercent
        )
    }

    /// Best-effort charging flag. The Bluetooth battery keys rarely carry a reliable
    /// charging signal, so this returns `nil` unless an explicit boolean is present —
    /// never guessed.
    static func chargingState(props: [String: Any]) -> Bool? {
        for key in ["BatteryIsCharging", "AppleRawExternalConnected", "ExternalConnected"] {
            if let number = props[key] as? NSNumber { return number.boolValue }
            if let flag = props[key] as? Bool { return flag }
        }
        return nil
    }

    /// Classifies an accessory from its name first (robust across locales the device
    /// itself reports) and HID usage as a fallback.
    static func classify(name: String?, props: [String: Any],
                         hasComponents: Bool) -> BluetoothDeviceBattery.Kind {
        let lower = (name ?? "").lowercased()

        if hasComponents
            || lower.contains("airpod") || lower.contains("buds")
            || lower.contains("headphone") || lower.contains("earphone")
            || lower.contains("beats") {
            return .headphones
        }
        if lower.contains("trackpad") { return .trackpad }
        if lower.contains("mouse")    { return .mouse }
        if lower.contains("keyboard") { return .keyboard }

        // HID usage fallback — Generic Desktop (0x01) mouse/keyboard, Digitizer (0x0D).
        let page = (props["PrimaryUsagePage"] as? NSNumber)?.intValue
        let usage = (props["PrimaryUsage"] as? NSNumber)?.intValue
        if page == 0x01 {
            switch usage {
            case 0x02: return .mouse
            case 0x06: return .keyboard
            default:   break
            }
        }
        if page == 0x0D { return .trackpad }

        return .other
    }

    /// Neutral fallback when the OS reports no product name (rare — real accessories
    /// always carry one). The localized UI chrome (section header, Left/Right/Case)
    /// is handled in the view layer; this is only a last-resort device label.
    static func fallbackName(for kind: BluetoothDeviceBattery.Kind) -> String {
        switch kind {
        case .headphones: "Bluetooth headphones"
        case .mouse:      "Bluetooth mouse"
        case .trackpad:   "Bluetooth trackpad"
        case .keyboard:   "Bluetooth keyboard"
        case .other:      "Bluetooth device"
        }
    }

    /// Stable de-dupe key — the hardware address when exposed, else the device id.
    static func dedupeKey(props: [String: Any], device: BluetoothDeviceBattery) -> String {
        if let address = props["DeviceAddress"] as? String, !address.isEmpty { return address }
        if let serial = props["SerialNumber"] as? String, !serial.isEmpty { return serial }
        return device.id
    }
}
