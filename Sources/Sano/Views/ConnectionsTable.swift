import SwiftUI
import SanoCore
import AppKit

// MARK: - Browser

/// One tile: the controls row (section, the section's own control, the filter) over
/// the table of the current section. The table is the pane's only vertical scroller.
struct ConnectionsBrowser: View {
    @Environment(\.localization) private var loc
    let snapshot: NetworkInspectionSnapshot
    let events: [NetworkEvent]
    let width: PaneWidth
    @Binding var section: ConnectionsSection
    @Binding var filter: String
    @Binding var geoEnabled: Bool
    let onTerminate: (TerminateTarget) -> Void
    let onExportBaseline: () -> Void
    let onImportBaseline: () -> Void
    let onClearJournal: () -> Void

    /// Here and not in the connections table: its picker sits in the controls row.
    @State private var grouping: ConnectionsGrouping = .none
    /// Here and not in the tables: a section change rebuilds the table, which would
    /// reset its sort and selection.
    @State private var connectionsSort = [KeyPathComparator(\ConnectionsRow.processName)]
    @State private var connectionsSelection = Set<ConnectionsRow.ID>()
    @State private var listeningSort = [KeyPathComparator(\ListeningPort.exposureRank),
                                        KeyPathComparator(\ListeningPort.port)]
    @State private var hostsSort = [KeyPathComparator(\RemoteEndpoint.connectionCount, order: .reverse)]
    @State private var trafficSort = [KeyPathComparator(\ProcessNetUsage.totalBytes, order: .reverse)]
    /// The address Show Connections opened, matched exactly while the filter still
    /// reads it: a substring would also list 1.2.3.45 for 1.2.3.4.
    @State private var shownHost: String?

    var body: some View {
        GroupBox {
            table
                // Header plus five rows. ponytail: below that the pane overflows its viewport
                // (compact, short, French is the tightest case); raise the window minimum if hit.
                .frame(minHeight: 160, maxHeight: .infinity)
        } label: {
            controls
        }
    }

    // MARK: Controls

    private var controls: some View {
        // Regular: section on its own line. Compact: the section's own control on its own line.
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if width == .regular { sectionPicker }
            HStack(alignment: .top, spacing: Theme.Space.m) {
                if width != .regular { sectionPicker }
                if width != .compact { contextual }
                Spacer(minLength: Theme.Space.s)
                PaneFilterField(text: $filter,
                                prompt: loc.pick("Filter", "Filtrer"),
                                help: loc.pick("Filter the table (⌘F)", "Filtrer le tableau (⌘F)"))
            }
            if width == .compact { contextual }
        }
    }

    @ViewBuilder
    private var sectionPicker: some View {
        let picker = Picker(loc.pick("Show", "Afficher"), selection: $section) {
            ForEach(ConnectionsSection.allCases, id: \.self) { option in
                Text(segmentTitle(option)).tag(option)
            }
        }
        .labelsHidden()
        .fixedSize()
        // Five segments do not fit beside the filter in a narrow pane.
        if width == .compact {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented)
        }
    }

    /// The unfiltered row count where it is a total. Not for Traffic (a process count
    /// says little) nor for the Journal (it would be the loaded page, not the total).
    private func segmentTitle(_ option: ConnectionsSection) -> String {
        let count: Int? = switch option {
        case .connections: snapshot.connections.count
        case .listening: snapshot.listeningPorts.count
        case .hosts: snapshot.remoteEndpoints.count
        case .traffic, .journal: nil
        }
        let title = connectionsTitle(option, loc)
        return count.map { "\(title) \($0)" } ?? title
    }

    /// The control that belongs to the current section only.
    @ViewBuilder
    private var contextual: some View {
        switch section {
        case .connections:
            Picker(loc.pick("Group by", "Grouper par"), selection: $grouping) {
                Text(loc.pick("Flat", "À plat")).tag(ConnectionsGrouping.none)
                Text(loc.pick("Process", "Processus")).tag(ConnectionsGrouping.process)
                Text(loc.pick("Host", "Hôte")).tag(ConnectionsGrouping.remoteHost)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        case .hosts:
            // The lookup sends remote IPs to an online service: the switch sits with the
            // table it fills, and what it does is always written next to it.
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Toggle(loc[.connectionsGeoToggle], isOn: $geoEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Text(loc[.connectionsGeoToggleHint])
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420, alignment: .leading)
        case .journal:
            HStack(spacing: Theme.Space.s) {
                Menu(loc.pick("Baseline", "Base")) {
                    Button(loc.pick("Export baseline…", "Exporter la base…"), action: onExportBaseline)
                    Button(loc.pick("Import baseline…", "Importer une base…"), action: onImportBaseline)
                }
                .fixedSize()
                if !events.isEmpty {
                    Button(loc.pick("Clear…", "Effacer…"), action: onClearJournal)
                }
                // The journal is cut at one page: say so rather than pass it for the whole.
                if events.count >= ConnectionsPane.journalLimit {
                    Text(loc.pick("Latest \(events.count) events", "\(events.count) derniers événements"))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
            .controlSize(.small)
        case .listening, .traffic:
            EmptyView()
        }
    }

    // MARK: Table of the current section

    @ViewBuilder
    private var table: some View {
        switch section {
        case .connections:
            let all = ConnectionsRow.rows(snapshot)
            let shown = shownHost == filter ? all.filter { $0.remoteAddr == filter } : matching(all) { $0.text }
            ConnectionsActiveTable(rows: shown, grouping: grouping, width: width, sortOrder: $connectionsSort,
                                   selection: $connectionsSelection, onTerminate: onTerminate)
                .overlay {
                    placeholder(total: all.count, shown: shown.count, title: loc[.connectionsEmptyTitle],
                                detail: loc[.connectionsEmptyBody], systemImage: "point.3.connected.trianglepath.dotted")
                }
        case .listening:
            let all = snapshot.listeningPorts
            let shown = matching(all) { connectionsText($0, loc) }
            ConnectionsListeningTable(rows: shown, width: width, sortOrder: $listeningSort, onTerminate: onTerminate)
                .overlay {
                    placeholder(total: all.count, shown: shown.count,
                                title: loc[.connectionsListeningEmpty], systemImage: "ear")
                }
        case .hosts:
            let all = snapshot.remoteEndpoints
            let shown = matching(all) { connectionsText($0, loc) }
            ConnectionsHostsTable(rows: shown, width: width, geoEnabled: geoEnabled, sortOrder: $hostsSort) { ip in
                section = .connections
                shownHost = ip
                filter = ip
            }
            .overlay {
                placeholder(total: all.count, shown: shown.count,
                            title: loc[.connectionsRemoteEmpty], systemImage: "globe")
            }
        case .traffic:
            let all = snapshot.topTalkers
            let shown = matching(all, connectionsText)
            ConnectionsTrafficTable(rows: shown, width: width, sortOrder: $trafficSort)
                .overlay {
                    placeholder(total: all.count, shown: shown.count,
                                title: loc[.connectionsTopTalkersEmpty], systemImage: "arrow.up.arrow.down")
                }
        case .journal:
            // The offset in the loaded page is the identity: an event has no id of its own.
            let all = events.enumerated().map { offset, event in
                ConnectionsJournalRow(id: offset,
                                      symbol: event.kind == .newListener ? "ear.badge.waveform" : "arrow.up.right.circle",
                                      time: AlertFormat.firedAt(event.firstSeen, loc),
                                      label: connectionsEventLabel(event, loc))
            }
            let shown = matching(all) { $0.text }
            ConnectionsJournalTable(rows: shown)
                .overlay {
                    placeholder(total: all.count, shown: shown.count,
                                title: loc.pick("No watcher events recorded yet.",
                                                "Aucun événement du veilleur pour l’instant."),
                                systemImage: "clock.arrow.circlepath")
                }
        }
    }

    /// Rows whose text (the same text ⌘C copies) contains the query, ignoring case and accents.
    private func matching<Row>(_ rows: [Row], _ text: (Row) -> String) -> [Row] {
        filter.isEmpty ? rows : rows.filter { text($0).localizedStandardContains(filter) }
    }

    /// Over the empty table, so its header and its sort order stay: nothing to show,
    /// or nothing that matches. Own strings rather than `ContentUnavailableView.search`,
    /// whose text follows the system language instead of the app's.
    @ViewBuilder
    private func placeholder(total: Int, shown: Int, title: String,
                             detail: String? = nil, systemImage: String) -> some View {
        if total == 0 {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                if let detail { Text(detail) }
            }
        } else if shown == 0 {
            ContentUnavailableView {
                Label(loc.pick("No matches for “\(filter)”", "Aucun résultat pour « \(filter) »"),
                      systemImage: "magnifyingglass")
            } actions: {
                Button(loc.pick("Clear filter", "Effacer le filtre")) { filter = "" }
            }
        }
    }
}

/// How the connections table folds its rows into sections.
private enum ConnectionsGrouping: Hashable {
    case none, process, remoteHost
}

@MainActor
func connectionsTitle(_ section: ConnectionsSection, _ loc: Localization) -> String {
    switch section {
    case .connections: loc[.connectionsTitle]
    case .listening: loc.pick("Listening", "En écoute")
    case .hosts: loc.pick("Hosts", "Hôtes")
    case .traffic: loc.pick("Traffic", "Trafic")
    case .journal: loc.pick("Journal", "Journal")
    }
}

// MARK: - Shared by the five tables

@MainActor
func connectionsCopy(_ lines: [String]) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
}

/// The ⌘C payload: one string, a line per selected row. Empty disables Copy.
func connectionsPayload(_ lines: [String]) -> [String] {
    lines.isEmpty ? [] : [lines.joined(separator: "\n")]
}

/// Hides the secondary columns in a compact pane. The header menu still shows them.
func connectionsHide<Row>(_ ids: [String], when hidden: Bool,
                                  in columns: inout TableColumnCustomization<Row>) {
    for id in ids { columns[visibility: id] = hidden ? .hidden : .automatic }
}

/// The destructive menu item of the two tables whose rows name a process. It only
/// sets the target: the signal is sent from the shared confirmation dialog.
struct ConnectionsTerminateItem: View {
    @Environment(\.localization) private var loc
    /// The process of the one selected row; nil when the selection is not a single row.
    let target: TerminateTarget?
    let action: (TerminateTarget) -> Void

    var body: some View {
        Button(role: .destructive) {
            if let target { action(target) }
        } label: {
            Label(loc.pick("Terminate Process…", "Terminer le processus…"), systemImage: "xmark.octagon")
        }
        // One process at a time, and never Sano itself.
        .disabled(target == nil || target?.pid == ProcessInfo.processInfo.processIdentifier)
    }
}

func connectionsNumber(_ value: some BinaryInteger) -> some View {
    Text(String(value))
        .monospacedDigit()
        .foregroundStyle(Theme.Ink.secondary)
}

func connectionsProto(_ proto: NetTransport) -> some View {
    Text(proto.displayName)
        .font(Theme.Typo.caption.monospaced())
        .foregroundStyle(Theme.Ink.secondary)
}

func connectionsName(_ name: String, help: String? = nil) -> some View {
    Text(name)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(help ?? name)
}

func connectionsAddress(_ text: String) -> some View {
    Text(text)
        .font(Theme.Typo.callout.monospaced())
        .foregroundStyle(Theme.Ink.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(text)
}

// MARK: - Connections

/// A connection folded into display values, with an identity that survives a scan
/// (the model's own `UUID` is new on every scan, which dropped the selection).
private struct ConnectionsRow: Identifiable {
    let id: String
    let pid: Int32
    let processName: String
    let proto: NetTransport
    let local: String
    /// Empty for a socket with no peer (a listener, an unconnected UDP socket).
    let remote: String
    let remoteAddr: String
    /// Reverse DNS of the peer, empty when unknown.
    let host: String
    let state: NetConnectionState

    var protoName: String { proto.displayName }
    /// UDP has no state machine: a dash, not the literal "NONE".
    var stateText: String { state == .none ? "—" : state.rawValue }

    /// Tab-separated: what the filter searches and what Copy puts on the pasteboard.
    var text: String {
        [processName, String(pid), protoName, local, remote, host, stateText].joined(separator: "\t")
    }

    static func rows(_ snapshot: NetworkInspectionSnapshot) -> [ConnectionsRow] {
        let hosts = Dictionary(snapshot.remoteEndpoints.compactMap { endpoint in
            endpoint.reverseDNS.map { (endpoint.remoteIP, $0) }
        }, uniquingKeysWith: { first, _ in first })
        var seen: [String: Int] = [:]
        return snapshot.connections.map { connection in
            let hasPeer = !(connection.remoteAddr.isEmpty || connection.remoteAddr == "0.0.0.0"
                            || connection.remoteAddr == "::" || connection.remotePort == 0)
            let key = "\(connection.pid)|\(connection.proto.rawValue)|\(connection.localAddr):\(connection.localPort)|\(connection.remoteAddr):\(connection.remotePort)"
            let occurrence = seen[key, default: 0] + 1
            seen[key] = occurrence
            return ConnectionsRow(
                id: occurrence == 1 ? key : "\(key)#\(occurrence)",
                pid: connection.pid,
                processName: connection.processName,
                proto: connection.proto,
                local: endpoint(connection.localAddr, connection.localPort),
                remote: hasPeer ? endpoint(connection.remoteAddr, connection.remotePort) : "",
                remoteAddr: hasPeer ? connection.remoteAddr : "",
                host: hasPeer ? hosts[connection.remoteAddr] ?? "" : "",
                state: connection.state)
        }
    }

    private static func endpoint(_ address: String, _ port: Int) -> String {
        let host = address.isEmpty ? "*" : address
        if port == 0 { return host }
        return host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"    // IPv6 needs brackets
    }
}

private struct ConnectionsActiveTable: View {
    @Environment(\.localization) private var loc
    let rows: [ConnectionsRow]
    let grouping: ConnectionsGrouping
    let width: PaneWidth
    @Binding var sortOrder: [KeyPathComparator<ConnectionsRow>]
    @Binding var selection: Set<ConnectionsRow.ID>
    let onTerminate: (TerminateTarget) -> Void

    @State private var columns = TableColumnCustomization<ConnectionsRow>()

    var body: some View {
        // The id breaks ties, so equal rows keep their order from one scan to the next.
        let sorted = rows.sorted(using: sortOrder + [KeyPathComparator(\.id)])

        Table(of: ConnectionsRow.self, selection: $selection, sortOrder: $sortOrder,
              columnCustomization: $columns) {
            TableColumn(loc[.connectionsColProcess], value: \.processName) { row in
                connectionsName(row.processName, help: "\(row.processName) · PID \(row.pid)")
            }
            .width(min: 130, ideal: 200)
            .customizationID("process")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("PID", value: \.pid) { connectionsNumber($0.pid) }
                .width(min: 54, ideal: 64)
                .alignment(.numeric)
                .customizationID("pid")

            TableColumn(loc[.connectionsColProto], value: \.protoName) { connectionsProto($0.proto) }
                .width(min: 50, ideal: 60)
                .customizationID("proto")

            TableColumn(loc[.connectionsColLocal], value: \.local) { connectionsAddress($0.local) }
                .width(min: 130, ideal: 190)
                .customizationID("local")

            TableColumn(loc[.connectionsColRemote], value: \.remote) { connectionsAddress($0.remote) }
                .width(min: 130, ideal: 220)
                .customizationID("remote")
                .disabledCustomizationBehavior(.visibility)

            TableColumn(loc.pick("Host", "Hôte"), value: \.host) { row in
                connectionsName(row.host).foregroundStyle(Theme.Ink.secondary)
            }
            .width(min: 140, ideal: 260)
            .customizationID("host")

            TableColumn(loc[.connectionsColState], value: \.stateText) { row in
                Text(row.stateText)
                    .font(Theme.Typo.caption)
                    .monospacedDigit()
                    .foregroundStyle(stateInk(row.state))
                    .lineLimit(1)
            }
            .width(min: 88, ideal: 110)
            .customizationID("state")
            .disabledCustomizationBehavior(.visibility)
        } rows: {
            ForEach(groups(sorted)) { group in
                if let title = group.title {
                    Section {
                        ForEach(group.rows) { TableRow($0) }
                    } header: {
                        HStack(spacing: Theme.Space.s) {
                            Text(title)
                            Text(group.rows.count, format: .number).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ForEach(group.rows) { TableRow($0) }
                }
            }
        }
        .verreTable()
        .accessibilityLabel(connectionsTitle(.connections, loc))
        .contextMenu(forSelectionType: ConnectionsRow.ID.self) { ids in
            let picked = sorted.filter { ids.contains($0.id) }
            if !picked.isEmpty {
                let addresses = picked.map(\.remoteAddr).filter { !$0.isEmpty }
                Button(loc.pick("Copy", "Copier")) { connectionsCopy(picked.map(\.text)) }
                Button(loc.pick("Copy Address", "Copier l’adresse")) { connectionsCopy(addresses) }
                    .disabled(addresses.isEmpty)
                Divider()
                ConnectionsTerminateItem(
                    target: picked.count == 1 ? TerminateTarget(pid: picked[0].pid, name: picked[0].processName) : nil,
                    action: onTerminate)
            }
        }
        .copyable(connectionsPayload(sorted.filter { selection.contains($0.id) }.map(\.text)))
        .onChange(of: width, initial: true) {
            connectionsHide(["pid", "proto", "local", "host"], when: width == .compact, in: &columns)
        }
    }

    /// The state is its literal text; the ink only ranks it (live, pending, the rest).
    private func stateInk(_ state: NetConnectionState) -> Color {
        switch state {
        case .established: Theme.Ink.primary
        case .listen, .synSent, .synReceived: Theme.Ink.secondary
        default: Theme.Ink.tertiary
        }
    }

    private struct RowGroup: Identifiable {
        let title: String?
        var rows: [ConnectionsRow]
        var id: String { title ?? "" }
    }

    /// Groups appear in the order their first member does and rows keep the sorted
    /// order inside a group, so grouping never fights the column sort.
    private func groups(_ rows: [ConnectionsRow]) -> [RowGroup] {
        guard grouping != .none else { return [RowGroup(title: nil, rows: rows)] }
        var index: [String: Int] = [:]
        var result: [RowGroup] = []
        for row in rows {
            let key = grouping == .process ? "\(row.processName) · \(row.pid)"
                : row.remoteAddr.isEmpty ? loc.pick("No remote host", "Aucun hôte distant")
                : row.host.isEmpty ? row.remoteAddr : "\(row.remoteAddr) · \(row.host)"
            if let at = index[key] {
                result[at].rows.append(row)
            } else {
                index[key] = result.count
                result.append(RowGroup(title: key, rows: [row]))
            }
        }
        return result
    }
}
