import SwiftUI
import SanoCore
import CoreWLAN

/// Detail pane for the `.network` module: the summed live rates over a mirror chart,
/// the interfaces with their address, the Wi-Fi link and the session totals. Every
/// value comes from `DashboardModel`'s live snapshot or from CoreWLAN; a reading
/// that is missing is not drawn.
struct NetworkPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    /// Latest CoreWLAN link. Read when a network sample arrives, never on its own
    /// timer, so the extra read stays inside the CPU budget.
    @State private var wifi: WiFiSnapshot?

    private static let chartWindow: TimeInterval = 90
    /// Wi-Fi and totals are label/value content: a fixed column, not a share of the width.
    private static let secondaryWidth: CGFloat = 340
    private static let minPrimary: CGFloat = 700

    var body: some View {
        PaneScaffold { metrics in
            if dashboard.hasLiveData(.network) {
                VStack(spacing: Theme.Layout.gap) {
                    content(metrics)
                    HistoryRangeChart(title: loc.pick("Throughput by interface", "Débits par interface"),
                                      metrics: [.netDownBytesPerSec, .netUpBytesPerSec], formatValue: PaneFormat.rate)
                }
            } else if dashboard.snapshot(.network) != nil {
                ContentUnavailableView(
                    loc.pick("Network isn’t reporting", "Le réseau ne renvoie rien"),
                    systemImage: "network.slash",
                    description: Text(loc.pick("macOS returned no interface counters for this sample.",
                                               "macOS n’a renvoyé aucun compteur d’interface pour cet échantillon."))
                )
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                CollectingState(
                    title: loc[.collectingTitle],
                    message: loc.pick("Sano is measuring network throughput. The first values appear after a few seconds.",
                                      "Sano mesure le débit réseau. Les premières valeurs apparaissent après quelques secondes."),
                    systemImage: "network"
                )
                .frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .onChange(of: dashboard.snapshot(.network)?.timestamp, initial: true) {
            let link = WiFiReader.read()
            if link != wifi { wifi = link }
        }
    }

    private func content(_ metrics: PaneMetrics) -> some View {
        let readings = interfaceReadings()
        let points = dashboard.recent(.network, within: Self.chartWindow).compactMap(Self.ratePoint)
        let sideBySide = metrics.fitsSecondary(Self.secondaryWidth, minPrimary: Self.minPrimary)
        // Under the primary region the two secondary tiles share a row when there is room.
        let tiles = !sideBySide && metrics.widthClass != .compact
            ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Layout.gap))
            : AnyLayout(VStackLayout(spacing: Theme.Layout.gap))

        return PaneSplit(metrics, secondaryWidth: Self.secondaryWidth, minPrimary: Self.minPrimary) {
            VStack(spacing: Theme.Layout.gap) {
                NetworkPrimaryCard(
                    down: Self.sum(readings.map(\.down)),
                    up: Self.sum(readings.map(\.up)),
                    points: points,
                    window: Self.chartWindow,
                    chartHeight: metrics.widthClass.value(compact: 160, regular: 220, wide: 260)
                )
                NetworkInterfacesCard(readings: readings, showsTotals: metrics.widthClass != .compact)
            }
        } secondary: {
            tiles {
                // Only while associated: no link (Ethernet only, Wi-Fi off) means no tile.
                if let wifi, wifi.associated {
                    NetworkWiFiCard(wifi: wifi)
                }
                NetworkTotalsCard(
                    down: Self.sum(readings.map(\.downTotal)),
                    up: Self.sum(readings.map(\.upTotal))
                )
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Snapshot → readings

    /// Sum of the readings that exist; nil when none does, so an unknown is never a zero.
    private static func sum(_ values: [Double?]) -> Double? {
        let known = values.compactMap { $0 }
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    /// One chart point per network sample: the rates of every interface, summed, so the
    /// chart, the hero figures, the sidebar and the menu bar all show the same quantity.
    /// Nil for a sample that carries totals only (the first one after launch).
    private static func ratePoint(_ snapshot: ModuleSnapshot) -> MirrorRatePoint? {
        var down = 0.0, up = 0.0, hasRate = false
        for sample in snapshot.samples {
            switch sample.metric {
            case .netDownBytesPerSec: down += sample.value; hasRate = true
            case .netUpBytesPerSec: up += sample.value; hasRate = true
            default: break
            }
        }
        return hasRate ? MirrorRatePoint(timestamp: snapshot.timestamp, above: down, below: up) : nil
    }

    /// One row per interface, joined on the `iface` label. Interfaces with an address
    /// first, then by name: the order never reads a rate or a total, so a row moves
    /// only when an interface appears, disappears or gains or loses its address.
    private func interfaceReadings() -> [InterfaceReading] {
        var byName: [String: InterfaceReading] = [:]
        for sample in dashboard.snapshot(.network)?.samples ?? [] {
            guard let name = sample.labels["iface"] else { continue }
            var reading = byName[name] ?? InterfaceReading(id: name)
            switch sample.metric {
            case .netDownBytesPerSec: reading.down = sample.value
            case .netUpBytesPerSec: reading.up = sample.value
            case .netDownTotalBytes: reading.downTotal = sample.value
            case .netUpTotalBytes: reading.upTotal = sample.value
            default: continue
            }
            if let ip = sample.labels["ip"] { reading.ip = ip }
            byName[name] = reading
        }
        return byName.values.sorted { lhs, rhs in
            if (lhs.ip == nil) != (rhs.ip == nil) { return lhs.ip != nil }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }
}

// MARK: - Value types

/// One interface's joined live readings. Rates are optional because the first sample
/// after an interface appears only carries cumulative totals.
struct InterfaceReading: Identifiable {
    let id: String
    var down: Double?
    var up: Double?
    var downTotal: Double?
    var upTotal: Double?
    var ip: String?
}

// MARK: - Wi-Fi link snapshot (CoreWLAN)

/// Frequency band an 802.11 channel sits in — derived from the channel band so the
/// UI can show "2.4 GHz / 5 GHz / 6 GHz" without leaking a CoreWLAN type.
private enum WiFiBand {
    case ghz24, ghz5, ghz6, unknown

    /// Nil when the band is not known: the channel is then shown alone.
    var label: String? {
        switch self {
        case .ghz24:   "2.4 GHz"
        case .ghz5:    "5 GHz"
        case .ghz6:    "6 GHz"
        case .unknown: nil
        }
    }
}

/// A pure, `Sendable` snapshot of the current Wi-Fi link. Built synchronously from a
/// non-`Sendable` `CWInterface` inside `WiFiReader.read()`; only this value type
/// escapes, so no CoreWLAN object ever crosses an isolation boundary. Every field is
/// optional because CoreWLAN returns partial data — e.g. SSID/BSSID can be `nil`
/// without Location permission — and the UI must degrade, never fabricate.
private struct WiFiSnapshot: Sendable, Equatable {
    /// True when the interface reports an active association to a network.
    let associated: Bool
    let ssid: String?
    let bssid: String?
    /// Received signal strength, dBm (negative; closer to 0 is stronger).
    let rssi: Int?
    /// Noise floor, dBm.
    let noise: Int?
    /// IEEE channel number.
    let channel: Int?
    let band: WiFiBand
    /// Negotiated PHY transmit rate, Mbps.
    let txRate: Double?
    /// Nil when CoreWLAN reports it unknown; the card words it in the app's language.
    let security: CWSecurity?

    /// Signal quality in 0…1, mapped from the conventional usable RSSI window of
    /// −90 dBm (unusable) … −30 dBm (excellent). Used purely for the meter width;
    /// the raw dBm is always shown alongside so nothing is hidden behind the bar.
    var signalFraction: Double {
        guard let rssi else { return 0 }
        let clamped = min(max(Double(rssi), -90), -30)
        return (clamped + 90) / 60
    }

    enum Quality { case strong, fair, weak }

    /// The bucket behind both the word and the bar's tint. Nil without a measurement.
    var quality: Quality? {
        guard rssi != nil else { return nil }
        return signalFraction >= 0.66 ? .strong : signalFraction >= 0.33 ? .fair : .weak
    }
}

/// Pure, `@MainActor`-free reader for the current Wi-Fi link via CoreWLAN.
///
/// `CWInterface` is reference-typed and not `Sendable`, so — exactly like
/// `NetworkProvider`'s `getifaddrs` reader — every pointer/object touch is confined
/// to this one synchronous function and only the `Sendable` `WiFiSnapshot` leaves.
/// All accessors are wrapped defensively: CoreWLAN throws/returns `nil` freely (no
/// hardware, Wi-Fi powered off, sandbox/permission limits), and every such case maps
/// to a graceful "not associated" or a `nil` field — never a crash, never a fake.
private enum WiFiReader {
    static func read() -> WiFiSnapshot {
        // No default Wi-Fi interface ⇒ machine has no Wi-Fi (or it's unavailable).
        guard let iface = CWWiFiClient.shared().interface() else {
            return WiFiSnapshot(associated: false, ssid: nil, bssid: nil, rssi: nil,
                                noise: nil, channel: nil, band: .unknown,
                                txRate: nil, security: nil)
        }

        let ssid = iface.ssid()
        let bssid = iface.bssid()
        let rssi = iface.rssiValue()
        let noise = iface.noiseMeasurement()
        let txRate = iface.transmitRate()
        let security = iface.security()

        let channelObj = iface.wlanChannel()
        let channel = channelObj.map { Int($0.channelNumber) }
        let band: WiFiBand = {
            guard let channelObj else { return .unknown }
            switch channelObj.channelBand {
            case .band2GHz: return .ghz24
            case .band5GHz: return .ghz5
            case .band6GHz: return .ghz6
            default:        return .unknown
            }
        }()

        // `serviceActive` is the truest "is the link up" signal; pair it with the
        // presence of any concrete reading so a powered-but-idle radio reads as
        // not-associated rather than showing an all-dashes card.
        let hasReading = ssid != nil || channelObj != nil || rssi != 0
        let associated = iface.serviceActive() && hasReading

        return WiFiSnapshot(
            associated: associated,
            ssid: ssid,
            bssid: bssid,
            // rssiValue()/noiseMeasurement() return 0 when there is no link; treat 0
            // as "no measurement" so the meter doesn't render a phantom reading.
            rssi: rssi == 0 ? nil : rssi,
            noise: noise == 0 ? nil : noise,
            channel: channel,
            band: band,
            txRate: txRate > 0 ? txRate : nil,
            security: security == .unknown ? nil : security
        )
    }
}

// MARK: - Wi-Fi detail card

/// The Wi-Fi link, rendered only while associated. It leads with the signal in plain
/// words (the dBm value backs the word, the bar backs both) and lists only the fields
/// CoreWLAN actually returned: macOS withholds the network name and BSSID from an app
/// without Location access, so those lines are usually absent rather than dashed.
private struct NetworkWiFiCard: View {
    @Environment(\.localization) private var loc
    let wifi: WiFiSnapshot

    var body: some View {
        // No title dot: this tile has no series; the bar's tint is a quality, not a legend.
        ChartCard(title: loc[.wifiHeader]) {
            Image(systemName: "wifi")
                .foregroundStyle(Theme.Ink.secondary)
                .accessibilityHidden(true)
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                if let ssid = wifi.ssid {
                    Text(ssid)
                        .font(Theme.Typo.headline)
                        .foregroundStyle(Theme.Ink.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel(loc[.wifiSSID])
                        .accessibilityValue(ssid)
                }
                if let rssi = wifi.rssi, let quality = wifi.quality {
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        ValueRow(loc[.wifiRSSI], value: word(quality), detail: "\(rssi) dBm")
                        ThresholdBar(fraction: wifi.signalFraction, tint: tint(quality), height: 8)
                            .accessibilityHidden(true)
                    }
                }
                let rows = specRows
                if !rows.isEmpty {
                    if wifi.rssi != nil { Divider() }
                    ForEach(rows, id: \.label) { row in
                        ValueRow(row.label, value: row.value)
                    }
                }
            }
            // The bar and the divider end where the rows end.
            .frame(maxWidth: Theme.Layout.rowMaxWidth, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// Label and value of every field that has a reading, in display order.
    private var specRows: [(label: String, value: String)] {
        var rows: [(label: String, value: String)] = []
        if let channel = wifi.channel {
            rows.append((loc[.wifiChannel], wifi.band.label.map { "\(channel) · \($0)" } ?? "\(channel)"))
        }
        if let rate = wifi.txRate {
            rows.append((loc[.wifiTxRate], "\(PaneFormat.decimal(rate, fraction: 0)) \(loc.pick("Mbps", "Mb/s"))"))
        }
        if let security = wifi.security.flatMap(securityName) {
            rows.append((loc[.wifiSecurity], security))
        }
        if let noise = wifi.noise { rows.append((loc[.wifiNoise], "\(noise) dBm")) }
        if let bssid = wifi.bssid { rows.append((loc[.wifiBSSID], bssid)) }
        return rows
    }

    /// The protocol names stay as they are; the plain words are translated, as macOS does.
    private func securityName(_ security: CWSecurity) -> String? {
        switch security {
        case .none:               loc.pick("Open", "Ouvert")
        case .WEP:                "WEP"
        case .wpaPersonal:        loc.pick("WPA Personal", "WPA Personnel")
        case .wpaPersonalMixed:   loc.pick("WPA/WPA2 Personal", "WPA/WPA2 Personnel")
        case .wpa2Personal:       loc.pick("WPA2 Personal", "WPA2 Personnel")
        case .personal:           loc.pick("Personal", "Personnel")
        case .dynamicWEP:         loc.pick("Dynamic WEP", "WEP dynamique")
        case .wpaEnterprise:      loc.pick("WPA Enterprise", "WPA Entreprise")
        case .wpaEnterpriseMixed: loc.pick("WPA/WPA2 Enterprise", "WPA/WPA2 Entreprise")
        case .wpa2Enterprise:     loc.pick("WPA2 Enterprise", "WPA2 Entreprise")
        case .enterprise:         loc.pick("Enterprise", "Entreprise")
        case .wpa3Personal:       loc.pick("WPA3 Personal", "WPA3 Personnel")
        case .wpa3Enterprise:     loc.pick("WPA3 Enterprise", "WPA3 Entreprise")
        case .wpa3Transition:     loc.pick("WPA3 Transition", "WPA3 transition")
        case .OWE:                "OWE"
        case .oweTransition:      loc.pick("OWE Transition", "OWE transition")
        case .unknown:            nil
        @unknown default:         nil
        }
    }

    private func word(_ quality: WiFiSnapshot.Quality) -> String {
        switch quality {
        case .strong: loc.pick("Strong", "Fort")
        case .fair: loc.pick("Fair", "Moyen")
        case .weak: loc.pick("Weak", "Faible")
        }
    }

    private func tint(_ quality: WiFiSnapshot.Quality) -> Color {
        switch quality {
        case .strong: Theme.Semantic.ok
        case .fair: Theme.Semantic.warn
        case .weak: Theme.Semantic.danger
        }
    }
}
