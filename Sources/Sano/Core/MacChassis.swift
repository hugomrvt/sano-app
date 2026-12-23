import Foundation

/// The physical enclosure the app runs in, used to pick the thermal-map drawing.
///
/// The drawing only places parts. Fan count and sensors always come from the
/// machine (SMC), never from this enum.
public enum MacChassis: String, Sendable, CaseIterable {
    case macBookPro16
    /// 14-inch with Pro or Max chip: two fans.
    case macBookPro14
    /// 14-inch with the base chip: one fan.
    case macBookPro14Base
    case macBookAir
    case macBookNeo
    case iMac24
    /// The 2024-and-later enclosure.
    case macMini
    case macStudio
    /// The 2019 tower enclosure (Intel 2019 and M2 Ultra 2023).
    case macPro
    /// A recognised Mac family with no chassis drawing yet (Intel Macs, 13-inch
    /// MacBook Pro, Mac mini 2020–2023). Shown with the logical schematic.
    case undrawn
    /// Identifier not recognised at all.
    case unknown

    /// Fans the enclosure has, used only when the SMC reports no fan readings.
    public var defaultFanCount: Int {
        switch self {
        case .macBookPro16, .macBookPro14, .iMac24, .macStudio: 2
        case .macBookPro14Base, .macMini: 1
        case .macBookAir, .macBookNeo: 0
        case .macPro: 4
        case .undrawn, .unknown: 0
        }
    }

    /// Map a `hw.model` identifier to its enclosure.
    ///
    /// Sources: Apple's "Identify your MacBook Pro / MacBook Air / iMac / Mac mini /
    /// Mac Studio / Mac Pro model" support pages. `Mac17,5` (MacBook Neo) comes from
    /// The Apple Wiki and EveryMac: Apple had not listed it at the time of writing.
    public static func from(modelIdentifier id: String) -> MacChassis {
        if let hit = table[id] { return hit }
        // Older naming scheme = a real Mac family, but one we have no plan for.
        // ponytail: prefix match; "Mac" alone is not a family (Apple Silicon MacN,M).
        if ["MacBook", "iMac", "Macmini", "MacPro", "Xserve"].contains(where: id.hasPrefix) {
            return .undrawn
        }
        return .unknown
    }

    /// The chassis of the Mac the app is running on.
    public static var current: MacChassis {
        from(modelIdentifier: sysctlString("hw.model") ?? "")
    }

    /// `sysctlbyname` string value, trimmed, or nil.
    public static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }
        let s = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private static let table: [String: MacChassis] = {
        var t: [String: MacChassis] = [:]
        func put(_ c: MacChassis, _ ids: String...) { for id in ids { t[id] = c } }
        put(.macBookPro16, "MacBookPro18,1", "MacBookPro18,2", "Mac14,6", "Mac14,10",
            "Mac15,7", "Mac15,9", "Mac15,11", "Mac16,5", "Mac16,7",
            "Mac17,6", "Mac17,8", "Mac17,10", "Mac17,12")
        put(.macBookPro14, "MacBookPro18,3", "MacBookPro18,4", "Mac14,5", "Mac14,9",
            "Mac15,6", "Mac15,8", "Mac15,10", "Mac16,6", "Mac16,8",
            "Mac17,7", "Mac17,9", "Mac17,11", "Mac17,13")
        put(.macBookPro14Base, "Mac15,3", "Mac16,1", "Mac17,2", "Mac18,1")
        put(.macBookAir, "MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13",
            "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4")
        put(.macBookNeo, "Mac17,5")
        put(.iMac24, "iMac21,1", "iMac21,2", "Mac15,4", "Mac15,5", "Mac16,2", "Mac16,3", "Mac18,2")
        put(.macMini, "Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5")
        put(.macStudio, "Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9",
            "Mac17,14", "Mac17,15")
        put(.macPro, "MacPro7,1", "Mac14,8")
        // Recognised Apple Silicon Macs in enclosures not drawn yet.
        put(.undrawn, "MacBookPro17,1", "Mac14,7", "Macmini9,1", "Mac14,3", "Mac14,12")
        return t
    }()
}
