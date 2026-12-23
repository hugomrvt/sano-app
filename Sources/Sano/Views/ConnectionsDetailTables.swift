import SwiftUI
import SanoCore

// MARK: - Listening

extension ListeningPort {
    /// Listeners reachable from the network sort first.
    var exposureRank: Int { boundToNonLoopback ? 0 : 1 }
}

@MainActor
private func connectionsExposure(_ port: ListeningPort, _ loc: Localization) -> String {
    port.boundToNonLoopback
        ? loc.pick("Reachable from the network", "Joignable depuis le réseau")
        : loc.pick("This Mac only", "Ce Mac uniquement")
}

@MainActor
func connectionsText(_ port: ListeningPort, _ loc: Localization) -> String {
    [String(port.port), port.proto.displayName, port.processName, String(port.pid),
     connectionsExposure(port, loc)].joined(separator: "\t")
}

struct ConnectionsListeningTable: View {
    @Environment(\.localization) private var loc
    let rows: [ListeningPort]
    let width: PaneWidth
    @Binding var sortOrder: [KeyPathComparator<ListeningPort>]
    let onTerminate: (TerminateTarget) -> Void

    // ponytail: `ListeningPort.id` is a new UUID on every scan, so this selection does
    // not survive a refresh. Wrap the rows like `ConnectionsRow` if that is missed.
    @State private var selection = Set<ListeningPort.ID>()
    @State private var columns = TableColumnCustomization<ListeningPort>()

    var body: some View {
        let sorted = rows.sorted(using: sortOrder)

        Table(sorted, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn(loc.pick("Port", "Port"), value: \.port) { port in
                Text(String(port.port))
                    .font(Theme.Typo.body.monospaced().weight(.semibold))
                    .foregroundStyle(Theme.Ink.primary)
            }
            .width(min: 64, ideal: 80)
            .customizationID("port")
            .disabledCustomizationBehavior(.visibility)

            TableColumn(loc[.connectionsColProto], value: \.proto.displayName) { connectionsProto($0.proto) }
                .width(min: 50, ideal: 60)
                .customizationID("proto")

            TableColumn(loc[.connectionsColProcess], value: \.processName) { connectionsName($0.processName) }
                .width(min: 130, ideal: 240)
                .customizationID("process")

            TableColumn("PID", value: \.pid) { connectionsNumber($0.pid) }
                .width(min: 54, ideal: 64)
                .alignment(.numeric)
                .customizationID("pid")

            // The warning lives here, on the glyph; the port number stays in ink.
            TableColumn(loc.pick("Exposure", "Exposition"), value: \.exposureRank) { port in
                if port.boundToNonLoopback {
                    StatusLabel(connectionsExposure(port, loc), systemImage: "exclamationmark.triangle.fill",
                                tint: Theme.Semantic.warn, emphasized: true)
                } else {
                    StatusLabel(connectionsExposure(port, loc), systemImage: "lock.fill")
                }
            }
            .width(min: 150, ideal: 220)
            .customizationID("exposure")
        }
        .verreTable()
        .accessibilityLabel(connectionsTitle(.listening, loc))
        .contextMenu(forSelectionType: ListeningPort.ID.self) { ids in
            let picked = sorted.filter { ids.contains($0.id) }
            if !picked.isEmpty {
                Button(loc.pick("Copy", "Copier")) { connectionsCopy(picked.map { connectionsText($0, loc) }) }
                Divider()
                // An unknown listener is the row a person most plausibly wants to stop.
                ConnectionsTerminateItem(
                    target: picked.count == 1 ? TerminateTarget(pid: picked[0].pid, name: picked[0].processName) : nil,
                    action: onTerminate)
            }
        }
        .copyable(connectionsPayload(sorted.filter { selection.contains($0.id) }.map { connectionsText($0, loc) }))
        .onChange(of: width, initial: true) {
            connectionsHide(["pid"], when: width == .compact, in: &columns)
        }
    }
}

// MARK: - Hosts

private extension RemoteEndpoint {
    var displayName: String { reverseDNS ?? remoteIP }
    /// Public hosts sort first.
    var scopeRank: Int { isPublic ? 0 : 1 }
}

/// Sorted ports, with a name for the common ones ("443 https"), cut after six.
private func connectionsPortsText(_ endpoint: RemoteEndpoint) -> String {
    let sorted = endpoint.ports.sorted()
    let shown = sorted.prefix(6).map { port in
        connectionsWellKnownPort(port).map { "\(port) \($0)" } ?? String(port)
    }
    return shown.joined(separator: ", ") + (sorted.count > 6 ? " +\(sorted.count - 6)" : "")
}

private func connectionsWellKnownPort(_ port: Int) -> String? {
    switch port {
    case 80:    "http"
    case 443:   "https"
    case 53:    "dns"
    case 22:    "ssh"
    case 25, 465, 587: "smtp"
    case 993:   "imaps"
    case 143:   "imap"
    case 110:   "pop3"
    case 123:   "ntp"
    case 3478:  "stun"
    case 5223:  "apns"
    case 8080:  "http-alt"
    default:    nil
    }
}

/// The opt-in lookup's result, "US · AS13335 Cloudflare", with only the parts present.
/// Empty when the lookup is off or returned nothing for this host.
private func connectionsGeoSummary(_ endpoint: RemoteEndpoint) -> String {
    guard let geo = endpoint.geo else { return "" }
    var parts: [String] = []
    if let country = geo.countryName ?? geo.countryCode { parts.append(country) }
    if let asn = geo.asn {
        parts.append(geo.asnOrg.map { "AS\(asn) \($0)" } ?? "AS\(asn)")
    } else if let org = geo.asnOrg {
        parts.append(org)
    }
    return parts.joined(separator: " · ")
}

@MainActor
private func connectionsScope(_ endpoint: RemoteEndpoint, _ loc: Localization) -> String {
    endpoint.isPublic ? loc.pick("Public", "Public") : loc.pick("Private", "Privé")
}

@MainActor
func connectionsText(_ endpoint: RemoteEndpoint, _ loc: Localization) -> String {
    [endpoint.displayName, endpoint.remoteIP, connectionsPortsText(endpoint), String(endpoint.connectionCount),
     connectionsScope(endpoint, loc), connectionsGeoSummary(endpoint)].joined(separator: "\t")
}

struct ConnectionsHostsTable: View {
    @Environment(\.localization) private var loc
    let rows: [RemoteEndpoint]
    let width: PaneWidth
    let geoEnabled: Bool
    @Binding var sortOrder: [KeyPathComparator<RemoteEndpoint>]
    /// Opens the Connections section filtered to one address.
    let onShowConnections: (String) -> Void

    @State private var selection = Set<RemoteEndpoint.ID>()
    @State private var columns = TableColumnCustomization<RemoteEndpoint>()

    var body: some View {
        let sorted = rows.sorted(using: sortOrder + [KeyPathComparator(\.remoteIP)])

        Table(sorted, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn(loc.pick("Host", "Hôte"), value: \.displayName) { endpoint in
                connectionsName(endpoint.displayName).fontWeight(.medium)
            }
            .width(min: 160, ideal: 280)
            .customizationID("host")
            .disabledCustomizationBehavior(.visibility)

            TableColumn(loc.pick("Address", "Adresse"), value: \.remoteIP) { connectionsAddress($0.remoteIP) }
                .width(min: 120, ideal: 200)
                .customizationID("address")

            TableColumn(loc.pick("Ports", "Ports")) { endpoint in
                connectionsName(connectionsPortsText(endpoint)).foregroundStyle(Theme.Ink.secondary)
            }
            .width(min: 100, ideal: 200)
            .customizationID("ports")

            TableColumn(loc[.connectionsTitle], value: \.connectionCount) { connectionsNumber($0.connectionCount) }
                .width(min: 70, ideal: 90)
                .alignment(.numeric)
                .customizationID("count")

            // Almost every host is public: a word and a neutral glyph, not a warning.
            TableColumn(loc.pick("Scope", "Portée"), value: \.scopeRank) { endpoint in
                if endpoint.isPublic {
                    StatusLabel(connectionsScope(endpoint, loc), systemImage: "globe",
                                tint: Theme.Ink.secondary, emphasized: true)
                } else {
                    StatusLabel(connectionsScope(endpoint, loc), systemImage: "house")
                }
            }
            .width(min: 90, ideal: 120)
            .customizationID("scope")

            TableColumn(loc.pick("Location and owner", "Pays et propriétaire")) { endpoint in
                connectionsName(connectionsGeoSummary(endpoint)).foregroundStyle(Theme.Ink.secondary)
            }
            .width(min: 140, ideal: 260)
            .customizationID("geo")
        }
        .verreTable()
        .accessibilityLabel(connectionsTitle(.hosts, loc))
        .contextMenu(forSelectionType: RemoteEndpoint.ID.self) { ids in
            // A host's id is its address.
            let picked = sorted.filter { ids.contains($0.id) }
            if !picked.isEmpty {
                Button(loc.pick("Copy", "Copier")) { connectionsCopy(picked.map { connectionsText($0, loc) }) }
                Button(loc.pick("Show Connections", "Afficher les connexions")) { onShowConnections(picked[0].remoteIP) }
                    .disabled(picked.count != 1)
                Button(loc.pick("Copy Address", "Copier l’adresse")) { connectionsCopy(picked.map(\.remoteIP)) }
            }
        } primaryAction: { ids in
            if ids.count == 1, let ip = ids.first { onShowConnections(ip) }
        }
        .copyable(connectionsPayload(sorted.filter { selection.contains($0.id) }.map { connectionsText($0, loc) }))
        .onChange(of: width, initial: true) { applyColumns() }
        .onChange(of: geoEnabled) { applyColumns() }
    }

    private func applyColumns() {
        connectionsHide(["address", "ports"], when: width == .compact, in: &columns)
        // Without the lookup the column would be a blank at every width.
        connectionsHide(["geo"], when: width == .compact || !geoEnabled, in: &columns)
    }
}

// MARK: - Traffic

extension ProcessNetUsage {
    var totalBytes: UInt64 { bytesIn + bytesOut }
}

@MainActor
func connectionsText(_ usage: ProcessNetUsage) -> String {
    [usage.name, String(usage.pid), PaneFormat.bytes(Double(usage.bytesIn)),
     PaneFormat.bytes(Double(usage.bytesOut))].joined(separator: "\t")
}

struct ConnectionsTrafficTable: View {
    @Environment(\.localization) private var loc
    let rows: [ProcessNetUsage]
    let width: PaneWidth
    @Binding var sortOrder: [KeyPathComparator<ProcessNetUsage>]

    @State private var selection = Set<ProcessNetUsage.ID>()
    @State private var columns = TableColumnCustomization<ProcessNetUsage>()

    var body: some View {
        let sorted = rows.sorted(using: sortOrder + [KeyPathComparator(\.pid)])

        Table(sorted, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
            TableColumn(loc[.connectionsColProcess], value: \.name) { connectionsName($0.name) }
                .width(min: 130, ideal: 260)
                .customizationID("process")
                .disabledCustomizationBehavior(.visibility)

            TableColumn("PID", value: \.pid) { connectionsNumber($0.pid) }
                .width(min: 54, ideal: 64)
                .alignment(.numeric)
                .customizationID("pid")

            TableColumn(loc[.networkReceived], value: \.bytesIn) { bytes($0.bytesIn, symbol: "arrow.down", key: .netDownBytesPerSec) }
                .width(min: 90, ideal: 120)
                .alignment(.numeric)
                .customizationID("received")

            TableColumn(loc[.networkSent], value: \.bytesOut) { bytes($0.bytesOut, symbol: "arrow.up", key: .netUpBytesPerSec) }
                .width(min: 90, ideal: 120)
                .alignment(.numeric)
                .customizationID("sent")
        }
        .verreTable()
        .accessibilityLabel(connectionsTitle(.traffic, loc))
        .contextMenu(forSelectionType: ProcessNetUsage.ID.self) { ids in
            let picked = sorted.filter { ids.contains($0.id) }
            if !picked.isEmpty {
                Button(loc.pick("Copy", "Copier")) { connectionsCopy(picked.map(connectionsText)) }
            }
        }
        .copyable(connectionsPayload(sorted.filter { selection.contains($0.id) }.map(connectionsText)))
        .onChange(of: width, initial: true) {
            connectionsHide(["pid"], when: width == .compact, in: &columns)
        }
    }

    /// The arrow carries the direction; its colour is the same series colour as in the Network pane.
    private func bytes(_ value: UInt64, symbol: String, key: MetricKey) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Image(systemName: symbol)
                .font(Theme.Typo.caption2.weight(.bold))
                .foregroundStyle(Theme.metricColor(key))
                .accessibilityHidden(true)
            Text(PaneFormat.bytes(Double(value)))
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.secondary)
        }
    }
}

// MARK: - Journal

struct ConnectionsJournalRow: Identifiable {
    let id: Int
    let symbol: String
    let time: String
    let label: String

    var text: String { "\(time)\t\(label)" }
}

@MainActor
func connectionsEventLabel(_ event: NetworkEvent, _ loc: Localization) -> String {
    switch event.kind {
    case .newListener:
        guard let listener = event.listener else { return loc.pick("New listener", "Nouvel écouteur") }
        let reach = listener.boundToNonLoopback
            ? loc.pick("reachable from the network", "joignable depuis le réseau")
            : loc.pick("this Mac only", "ce Mac uniquement")
        let socket = "\(listener.proto.displayName) \(listener.port) (\(reach))"
        return loc.pick("New listener — \(listener.processName) on \(socket)",
                        "Nouvel écouteur — \(listener.processName) sur \(socket)")
    case .newOutboundPublic:
        // The address is the event: without it there is only the kind to state.
        let target = event.remoteIP.map { ip in
            event.connection.map { "\($0.processName) → \(ip):\($0.remotePort)" } ?? ip
        }
        let kind = loc.pick("New outbound host", "Nouvel hôte sortant")
        return target.map { "\(kind) — \($0)" } ?? kind
    }
}

/// The watcher's audit trail, newest first as loaded. No sortable header: its order is time.
struct ConnectionsJournalTable: View {
    @Environment(\.localization) private var loc
    let rows: [ConnectionsJournalRow]

    @State private var selection = Set<ConnectionsJournalRow.ID>()

    var body: some View {
        Table(rows, selection: $selection) {
            TableColumn(loc.pick("Time", "Heure")) { row in
                Text(row.time)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
            }
            .width(min: 96, ideal: 120, max: 160)

            TableColumn(loc.pick("Event", "Événement")) { row in
                Label {
                    connectionsName(row.label)
                } icon: {
                    Image(systemName: row.symbol).foregroundStyle(Theme.Ink.secondary)
                }
            }
            .width(min: 240)
        }
        .verreTable()
        .accessibilityLabel(connectionsTitle(.journal, loc))
        .contextMenu(forSelectionType: ConnectionsJournalRow.ID.self) { ids in
            let picked = rows.filter { ids.contains($0.id) }
            if !picked.isEmpty {
                Button(loc.pick("Copy", "Copier")) { connectionsCopy(picked.map(\.text)) }
            }
        }
        .copyable(connectionsPayload(rows.filter { selection.contains($0.id) }.map(\.text)))
    }
}
