import Foundation

/// Battery state of a single connected Bluetooth accessory (R-BT).
///
/// Populated from IORegistry (`IOBluetoothDevice` / `apple-vendor` battery keys)
/// by `BluetoothBatteryProvider`. Single-cell peripherals (mouse, keyboard,
/// trackpad) carry only `percent`; multi-cell accessories (AirPods) additionally
/// expose `leftPercent` / `rightPercent` / `casePercent`. Only REAL, reported
/// levels are filled — absent components stay `nil`, never fabricated.
public struct BluetoothDeviceBattery: Identifiable, Sendable, Hashable, Codable {

    /// Coarse accessory class, used to pick an SF Symbol and group the UI section.
    public enum Kind: String, Sendable, Codable, Hashable, CaseIterable {
        case headphones   // AirPods / BT headphones / earbuds
        case mouse
        case trackpad
        case keyboard
        case other
    }

    /// Stable identity for SwiftUI diffing — the accessory name plus its kind.
    public var id: String { name + "|" + kind.rawValue }

    /// User-facing accessory name (IORegistry "Product"/"BatteryName").
    public let name: String
    public let kind: Kind

    /// Primary / overall level, 0–100. For AirPods this is the lower of the two
    /// buds when a single figure is wanted; for single-cell devices it is the
    /// device's only level.
    public let percent: Int

    /// `true` charging, `false` discharging, `nil` when the device doesn't report it.
    public let isCharging: Bool?

    // Optional per-component levels (AirPods). `nil` when not applicable / unreported.
    public let leftPercent: Int?
    public let rightPercent: Int?
    public let casePercent: Int?

    public init(
        name: String,
        kind: Kind,
        percent: Int,
        isCharging: Bool? = nil,
        leftPercent: Int? = nil,
        rightPercent: Int? = nil,
        casePercent: Int? = nil
    ) {
        self.name = name
        self.kind = kind
        self.percent = percent
        self.isCharging = isCharging
        self.leftPercent = leftPercent
        self.rightPercent = rightPercent
        self.casePercent = casePercent
    }

    /// `true` when the accessory reports distinct left/right/case levels.
    public var hasComponents: Bool {
        leftPercent != nil || rightPercent != nil || casePercent != nil
    }
}
