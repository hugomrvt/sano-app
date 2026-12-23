import SwiftUI
import SanoCore

/// Detail pane for the cross-cutting `.connections` route, the network-security
/// surface: "is anything on my Mac talking or listening that I should worry about?".
/// One on-demand `NetworkInspectionSnapshot` is shown as the security signals
/// (worst first) above one table at a time: connections, listening ports, remote
/// hosts, per-process traffic, and the background watcher's journal.
///
/// ON-DEMAND CONTRACT: socket and `nettop` enumeration is expensive, so it never runs
/// in the periodic loop. This pane is the only trigger: one scan when it appears and
/// one per Refresh (or when the opt-in lookup toggle flips). Every scan is gated on
/// `dashboard.isOnScreen`, so a closed or off-screen window does no socket work.
///
/// PRIVACY: reverse DNS is local (`getnameinfo`) and on by default; the location and
/// network-owner lookup sends remote IPs to an online service, so it is opt-in, off
/// by default. While it is on, the header says so.
///
/// NO-ROOT LIMIT: without a privileged helper libproc only exposes the user's own
/// processes' sockets. The footnote under the table states it on every section.
struct ConnectionsPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    /// How many watcher events one scan loads; the journal says so when the page is full.
    static let journalLimit = 100

    /// The latest on-demand inspection result; `nil` until the first scan returns.
    @State private var snapshot: NetworkInspectionSnapshot?
    /// `true` while a scan is in flight (disables Refresh, changes the status line).
    @State private var isScanning = false

    @State private var section: ConnectionsSection = .connections
    /// One query for the five tables, so it survives a switch of section.
    @State private var filter = ""

    @Bindable private var settings = AppServices.shared.settings

    /// Background-watcher audit journal, loaded with each scan.
    @State private var watcherEvents: [NetworkEvent] = []
    /// Pending SIGTERM confirmation. Non-nil presents the dialog.
    @State private var killTarget: TerminateTarget?
    /// One line of feedback above the footnote: a failed terminate, a baseline or journal result.
    @State private var notice: String?
    @State private var confirmsClearEvents = false

    var body: some View {
        PaneScaffold(fillsHeightFrom: .compact) { metrics in
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                PaneHeader(status: status) {
                    if settings.publicIPLookupEnabled {
                        // The way back to the switch, from every section.
                        Button { section = .hosts } label: {
                            Label(loc.pick("Online lookup on", "Recherche en ligne activée"), systemImage: "globe")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help(loc[.connectionsGeoToggleHint])
                    }
                }

                if let snapshot {
                    SecuritySignalsCard(signals: snapshot.signals,
                                        width: metrics.widthClass,
                                        short: metrics.height < 640)
                    ConnectionsBrowser(
                        snapshot: snapshot,
                        events: watcherEvents,
                        width: metrics.widthClass,
                        section: $section,
                        filter: $filter,
                        geoEnabled: $settings.publicIPLookupEnabled,
                        onTerminate: { killTarget = $0 },
                        onExportBaseline: exportBaseline,
                        onImportBaseline: importBaseline,
                        onClearJournal: { confirmsClearEvents = true }
                    )
                } else {
                    CollectingState(
                        title: loc.pick("Scanning connections…", "Analyse des connexions…"),
                        message: loc.pick("Sano is enumerating your processes' sockets. This runs only on demand.",
                                          "Sano énumère les sockets de vos processus. Cela ne s’exécute qu’à la demande."),
                        systemImage: "shield.lefthalf.filled"
                    )
                }

                ConnectionsFootnote(notice: notice)
            }
        }
        .paneRefresh(loc[.connectionsRefresh],
                     help: loc.pick("Scan again (⌘R)", "Relancer l’analyse (⌘R)"),
                     isBusy: isScanning) { Task { await refresh() } }
        // On-demand: one scan as the pane appears. `.task` is torn down on disappear,
        // so nothing scans while the pane is closed.
        .task { await refresh() }
        // Cover the race where the window becomes visible just after appear.
        .onChange(of: dashboard.isOnScreen) { _, onScreen in
            if onScreen && snapshot == nil { Task { await refresh() } }
        }
        // Re-scan when the opt-in lookup flips so its results appear or clear.
        .onChange(of: settings.publicIPLookupEnabled) { _, _ in Task { await refresh() } }
        .terminateConfirmation($killTarget) { target, delivered in
            if delivered {
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    await refresh()
                }
            } else {
                notice = loc.pick(
                "Couldn’t terminate “\(target.name)”. It may have already quit or belong to another user.",
                    "Impossible de terminer « \(target.name) ». Le processus s’est peut-être déjà arrêté ou appartient à un autre utilisateur.")
            }
        }
        .confirmationDialog(
            loc.pick("Clear watcher journal?", "Effacer le journal du veilleur ?"),
            isPresented: $confirmsClearEvents,
            titleVisibility: .visible
        ) {
            Button(loc.pick("Clear journal", "Effacer le journal"), role: .destructive) {
                Task {
                    if await dashboard.clearNetworkEvents() {
                        watcherEvents = []
                        notice = loc.pick("Watcher journal cleared.", "Journal du veilleur effacé.")
                    } else {
                        notice = loc.pick(
                        "The journal couldn’t be deleted. Try again or check disk permissions.",
                            "Le journal n’a pas pu être supprimé. Réessayez ou vérifiez les autorisations du disque.")
                    }
                }
            }
            Button(loc.pick("Cancel", "Annuler"), role: .cancel) {}
        } message: {
            Text(loc.pick("Recorded network watcher events will be permanently deleted.",
                          "Les événements réseau enregistrés seront supprimés définitivement."))
        }
    }

    /// What is shown and how fresh it is. Nil only when the pane was built off screen
    /// and has not scanned yet.
    private var status: String? {
        if isScanning { return loc.pick("Scanning…", "Analyse…") }
        return snapshot.map {
            "\(loc.pick("Last scan", "Dernière analyse")) · \(PaneFormat.clock($0.timestamp, seconds: true))"
        }
    }

    // MARK: Baseline export / import (C4)

    @MainActor
    private func exportBaseline() {
        Task { @MainActor in
            guard let baseline = await dashboard.exportNetworkBaseline() else {
                notice = loc.pick("No baseline yet — the watcher hasn't scanned.",
                                  "Pas encore de base — le veilleur n'a pas analysé.")
                return
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            guard let data = try? encoder.encode(baseline) else {
                notice = loc.pick("The baseline could not be encoded.",
                                  "La base n’a pas pu être encodée.")
                return
            }
            let panel = NSSavePanel()
            panel.title = loc.pick("Export network baseline", "Exporter la base réseau")
            panel.nameFieldStringValue = "sano-network-baseline.json"
            panel.allowedContentTypes = [.json]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                notice = loc.pick("Baseline exported (\(baseline.listeners.count) listeners, \(baseline.publicRemoteIPs.count) hosts).",
                                  "Base exportée (\(baseline.listeners.count) écouteurs, \(baseline.publicRemoteIPs.count) hôtes).")
            } catch {
                notice = loc.pick("Export failed: \(error.localizedDescription)",
                                  "Échec de l’export : \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func importBaseline() {
        let panel = NSOpenPanel()
        panel.title = loc.pick("Import network baseline", "Importer une base réseau")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else {
            notice = loc.pick("The selected file could not be read.",
                              "Le fichier sélectionné n’a pas pu être lu.")
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let baseline = try? decoder.decode(NetworkBaseline.self, from: data) else {
            notice = loc.pick("Not a valid baseline file.", "Fichier de base invalide.")
            return
        }
        Task { @MainActor in
            await dashboard.importNetworkBaseline(baseline)
            notice = loc.pick("Baseline imported — next scan diffs against it.",
                              "Base importée — la prochaine analyse s'y compare.")
        }
    }

    // MARK: On-demand scanning

    /// Force one EXPENSIVE network-inspection pass and store it. Gated on
    /// `isOnScreen` (no off-screen socket work) and guarded against re-entrancy so an
    /// appear and a fast Refresh never double-trigger.
    @MainActor
    private func refresh() async {
        guard dashboard.isOnScreen else { return }
        guard !isScanning else { return }
        isScanning = true
        notice = nil
        let geo = settings.publicIPLookupEnabled
        snapshot = await dashboard.inspectNetwork(resolveDNS: true, geo: geo)
        watcherEvents = await dashboard.recentNetworkEvents(limit: Self.journalLimit)
        isScanning = false
        // The lookup was flipped while this scan ran: what is shown must match the switch.
        if geo != settings.publicIPLookupEnabled { await refresh() }
    }
}

/// The five tables of the pane; one is on screen at a time.
enum ConnectionsSection: Hashable, CaseIterable {
    case connections, listening, hosts, traffic, journal
}
