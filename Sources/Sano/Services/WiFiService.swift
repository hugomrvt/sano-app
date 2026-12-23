import CoreWLAN
import Foundation

// MARK: - Pure value types (Sendable, no CoreWLAN object escapes)

/// One point-in-time reading of the associated Wi-Fi link.
///
/// This is a pure value type: all `CWWiFiClient` / `CWInterface` work stays
/// inside a single synchronous, nonisolated function (`WiFiService.snapshot()`)
/// and only this `Sendable` struct crosses back out. No CoreWLAN reference
/// object ever reaches an actor boundary — mirroring the `BatterySnapshot` /
/// `InterfaceCounters` pattern used elsewhere in the codebase.
///
/// Every field is optional and degrades gracefully:
/// - `nil` snapshot ⇒ no Wi-Fi hardware present.
/// - `ssid == nil` ⇒ associated but the OS withheld the name (CoreWLAN returns
///   `nil` for SSID/BSSID without Location authorization). Other electrical
///   fields (`rssi`, `noise`, `channel`, `txRate`) remain available regardless.
/// - `isAssociated == false` ⇒ Wi-Fi is on but not joined to a network.
public struct WiFiSnapshot: Sendable, Equatable {
    public let timestamp: Date

    /// BSD name of the Wi-Fi interface (e.g. `"en0"`).
    public let interfaceName: String?

    /// `true` when the interface is in station mode and joined to a network.
    public let isAssociated: Bool

    /// Network name. `nil` when not associated or withheld for privacy.
    public let ssid: String?
    /// Access-point MAC address. `nil` when not associated or withheld.
    public let bssid: String?

    /// Received signal strength (dBm, typically -100…-30). `nil` when unavailable.
    public let rssiDBm: Int?
    /// Noise floor (dBm). `nil` when unavailable.
    public let noiseDBm: Int?
    /// Derived signal-to-noise ratio (dB), `rssi - noise`, when both are present.
    public var snrDB: Int? {
        guard let r = rssiDBm, let n = noiseDBm else { return nil }
        return r - n
    }

    /// Channel number on the current band. `nil` when not associated.
    public let channel: Int?
    /// Human-facing band label ("2.4 GHz" / "5 GHz" / "6 GHz"). `nil` when unknown.
    public let band: Band?

    /// Negotiated PHY transmit rate in megabits/sec. `nil` when not associated.
    public let txRateMbps: Double?

    /// Active security mode of the link.
    public let security: Security?

    /// Wi-Fi frequency band.
    public enum Band: Sendable, Equatable {
        case ghz2_4
        case ghz5
        case ghz6

        public var label: String {
            switch self {
            case .ghz2_4: return "2.4 GHz"
            case .ghz5:   return "5 GHz"
            case .ghz6:   return "6 GHz"
            }
        }
    }

    /// Link security mode, collapsed to the families a user cares about.
    public enum Security: Sendable, Equatable {
        case none
        case wep
        case wpaPersonal
        case wpa2Personal
        case wpa3Personal
        case wpaEnterprise
        case wpa2Enterprise
        case wpa3Enterprise
        case enhancedOpen   // OWE
        case unknown

        /// Stable, display-ready label (kept here so the pane needs no mapping).
        public var label: String {
            switch self {
            case .none:            return "Open"
            case .wep:             return "WEP"
            case .wpaPersonal:     return "WPA Personal"
            case .wpa2Personal:    return "WPA2 Personal"
            case .wpa3Personal:    return "WPA3 Personal"
            case .wpaEnterprise:   return "WPA Enterprise"
            case .wpa2Enterprise:  return "WPA2 Enterprise"
            case .wpa3Enterprise:  return "WPA3 Enterprise"
            case .enhancedOpen:    return "Enhanced Open"
            case .unknown:         return "Unknown"
            }
        }
    }
}

// MARK: - Service

/// Reads the current Wi-Fi link state via CoreWLAN's `CWWiFiClient`.
///
/// A plain `struct` (like `BatteryService`): it owns no mutable state and is
/// cheap to create per call. `snapshot()` is fully synchronous and nonisolated
/// — a Network-pane provider can call it on demand or at the network cadence
/// and hand the returned `Sendable` value across actor hops freely.
///
/// CoreWLAN requires no special entitlement for these read-only link
/// properties, and no Location authorization for the electrical fields. SSID /
/// BSSID may be withheld without Location access on recent macOS; that is
/// handled by surfacing `nil` rather than failing the whole snapshot.
public struct WiFiService {

    public init() {}

    /// Capture the current Wi-Fi link state.
    ///
    /// Returns `nil` only when there is no Wi-Fi interface at all (e.g. a Mac
    /// with Wi-Fi disabled at the hardware level, or a machine without a
    /// wireless card). When an interface exists but is not joined to a network,
    /// a snapshot with `isAssociated == false` and `nil` link fields is
    /// returned so the UI can distinguish "no Wi-Fi" from "not connected".
    public func snapshot() -> WiFiSnapshot? {
        // `CWWiFiClient.shared` is a process-wide singleton; `interface()`
        // returns the default Wi-Fi interface or `nil` if none exists.
        guard let interface = CWWiFiClient.shared().interface() else {
            return nil
        }

        let associated = interface.interfaceMode() == .station

        return WiFiSnapshot(
            timestamp: .now,
            interfaceName: interface.interfaceName,
            isAssociated: associated,
            ssid: associated ? interface.ssid() : nil,
            bssid: associated ? interface.bssid() : nil,
            rssiDBm: associated ? Self.nonZero(interface.rssiValue()) : nil,
            noiseDBm: associated ? Self.nonZero(interface.noiseMeasurement()) : nil,
            channel: associated ? Self.channelNumber(interface.wlanChannel()) : nil,
            band: associated ? Self.band(interface.wlanChannel()) : nil,
            txRateMbps: associated ? Self.positive(interface.transmitRate()) : nil,
            security: Self.security(interface.security())
        )
    }

    // MARK: - Mapping helpers

    /// CoreWLAN returns `0` for `rssiValue` / `noiseMeasurement` when no live
    /// measurement is available; treat that sentinel as "unknown".
    private static func nonZero(_ value: Int) -> Int? {
        value == 0 ? nil : value
    }

    /// `transmitRate` is `0.0` when not associated; clamp to `nil`.
    private static func positive(_ value: Double) -> Double? {
        value > 0 ? value : nil
    }

    private static func channelNumber(_ channel: CWChannel?) -> Int? {
        guard let channel else { return nil }
        let number = channel.channelNumber
        return number > 0 ? number : nil
    }

    private static func band(_ channel: CWChannel?) -> WiFiSnapshot.Band? {
        switch channel?.channelBand {
        case .band2GHz: return .ghz2_4
        case .band5GHz: return .ghz5
        case .band6GHz: return .ghz6
        default:        return nil   // .bandUnknown / nil
        }
    }

    private static func security(_ security: CWSecurity) -> WiFiSnapshot.Security {
        switch security {
        case .none:
            return .none
        case .WEP, .dynamicWEP:
            return .wep
        case .wpaPersonal, .wpaPersonalMixed:
            return .wpaPersonal
        case .wpa2Personal, .personal:
            return .wpa2Personal
        case .wpa3Personal, .wpa3Transition:
            return .wpa3Personal
        case .wpaEnterprise, .wpaEnterpriseMixed:
            return .wpaEnterprise
        case .wpa2Enterprise, .enterprise:
            return .wpa2Enterprise
        case .wpa3Enterprise:
            return .wpa3Enterprise
        case .OWE, .oweTransition:
            return .enhancedOpen
        default:
            // Includes `.unknown` (NSIntegerMax) and any future cases.
            return .unknown
        }
    }
}
