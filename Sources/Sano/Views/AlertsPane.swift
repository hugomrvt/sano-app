import SwiftUI
import AppKit
import UserNotifications
import SanoCore

/// Alerts surface: did anything go wrong, and is Sano actually watching?
///
/// Outcome first: the incident journal is the primary region, the rules that feed it
/// are the secondary column (threshold rules, then network-watch rules). A status
/// line above both says how many rules can fire right now and when one last did;
/// notices say when nothing is watching or when notifications are off.
///
/// Replay lives in the Analytics surface; this pane only hands the chosen incident
/// to `onReplay`. Nothing here reads live samples except the leaf views that show a
/// rule's current reading, so the pane is not re-evaluated on every telemetry tick.
struct AlertsPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    /// Integrator hook: invoked with the incident the user chose to replay. The
    /// Analytics surface owns the actual replay; this pane just hands off the id.
    var onReplay: ((Incident) -> Void)?

    /// Local copy of the rule set. Rules aren't observable on the model (unlike the
    /// journal), so the pane fetches them via `alertRules()` and re-fetches after
    /// every mutation. The incident journal binds straight to `dashboard.incidents`.
    @State private var rules: [AlertRule] = []
    @State private var editorTarget: RuleEditorTarget?
    @State private var deleteTarget: AlertRule?
    @State private var didLoad = false
    /// False until both rule sets have been fetched once: until then the cards show
    /// neither rows nor their "no rules" state, which would be a wrong first paint.
    @State private var rulesLoaded = false

    /// Local copy of the network-watch rule set (one per `NetworkWatchKind`). Like the
    /// threshold rules these aren't observable on the model, so the pane fetches them
    /// via `networkRules()` and re-fetches after every mutation.
    @State private var networkRules: [NetworkWatchRule] = []
    @State private var networkEditorTarget: NetworkRuleEditorTarget?
    @State private var confirmsClearJournal = false
    @State private var confirmsRestoreRules = false
    @State private var confirmsRestoreNetworkRules = false
    @State private var journalError: String?
    /// True only once the system has said so: an unknown status shows no notice.
    @State private var notificationsOff = false

    /// The journal, sourced from the observable model so live fires appear without a
    /// second stream subscription here.
    private var incidents: [Incident] { dashboard.incidents }

    /// The journal shows what `DashboardModel.refreshIncidents()` loads (its default limit).
    private static let journalLimit = 100

    var body: some View {
        // The background watcher is switched in Settings; while it is off the network
        // rules cannot fire, whatever their own switches say. `AppSettings` is
        // observable, so a change there updates the pane.
        let watcherOn = AppServices.shared.settings.networkWatchEnabled
        let active = rules.filter(\.enabled).count + (watcherOn ? networkRules.filter(\.enabled).count : 0)

        PaneScaffold { metrics in
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                // A blank line while loading keeps the cards from moving when the counts land.
                PaneHeader(status: rulesLoaded
                           ? AlertFormat.statusLine(active: active, total: rules.count + networkRules.count,
                                                    last: incidents.first?.firedAt, loc)
                           : " ")
                if rulesLoaded {
                    notices(nothingActive: active == 0)
                }
                PaneSplit(metrics, secondaryWidth: 360) {
                    journalCard(nothingActive: rulesLoaded && active == 0)
                } secondary: {
                    VStack(spacing: Theme.Layout.gap) {
                        rulesCard
                        networkRulesCard(watcherOn: watcherOn)
                    }
                }
            }
        }
        .task { await loadOnce() }
        // The user may be coming back from System Settings.
        .onChange(of: dashboard.isOnScreen) { _, onScreen in
            if onScreen { Task { await refreshNotificationStatus() } }
        }
        .sheet(item: $editorTarget) { target in
            RuleEditorSheet(target: target) { result in
                Task { await apply(result) }
            }
            .environment(\.localization, loc)
            .environment(dashboard)
        }
        .sheet(item: $networkEditorTarget) { target in
            NetworkRuleEditorSheet(rule: target.rule) { result in
                Task { await applyNetwork(result) }
            }
            .environment(\.localization, loc)
        }
        .alertRuleDeleteConfirmation($deleteTarget) { rule in
            Task { await apply(.delete(id: rule.id)) }
        }
        .confirmationDialog(
            loc[.alertsJournalClear],
            isPresented: $confirmsClearJournal,
            titleVisibility: .visible
        ) {
            Button(loc[.alertsJournalClear], role: .destructive) {
                Task { await clearJournal() }
            }
            Button(loc.language == .fr ? "Annuler" : "Cancel", role: .cancel) {}
        } message: {
            Text(loc.language == .fr
                 ? "Tous les incidents enregistrés seront supprimés définitivement."
                 : "All recorded incidents will be permanently deleted.")
        }
        .confirmationDialog(
            loc[.alertsRestoreDefaults],
            isPresented: $confirmsRestoreRules,
            titleVisibility: .visible
        ) {
            Button(loc[.alertsRestoreDefaults], role: .destructive) {
                Task { await restoreDefaults() }
            }
            Button(loc.language == .fr ? "Annuler" : "Cancel", role: .cancel) {}
        } message: {
            Text(loc.language == .fr
                 ? "Les règles d’alerte actuelles seront remplacées par les valeurs par défaut."
                 : "Your current alert rules will be replaced with the defaults.")
        }
        .confirmationDialog(
            loc[.networkRulesRestore],
            isPresented: $confirmsRestoreNetworkRules,
            titleVisibility: .visible
        ) {
            Button(loc[.networkRulesRestore], role: .destructive) {
                Task { await restoreNetworkDefaults() }
            }
            Button(loc.language == .fr ? "Annuler" : "Cancel", role: .cancel) {}
        } message: {
            Text(loc.language == .fr
                 ? "Les règles réseau actuelles seront remplacées par les valeurs par défaut."
                 : "Your current network rules will be replaced with the defaults.")
        }
        .alert(
            loc.language == .fr ? "Suppression impossible" : "Couldn’t clear journal",
            isPresented: Binding(
                get: { journalError != nil },
                set: { if !$0 { journalError = nil } }
            )
        ) {
            Button("OK") { journalError = nil }
        } message: {
            Text(journalError ?? "")
        }
    }

    // MARK: - Notices

    @ViewBuilder
    private func notices(nothingActive: Bool) -> some View {
        if nothingActive {
            StatusLabel(loc.pick("No rule is active, so Sano isn’t watching anything.",
                                 "Aucune règle n’est active : Sano ne surveille rien."),
                        systemImage: "exclamationmark.triangle.fill", tint: Theme.Semantic.warn, emphasized: true)
        } else if notificationsOff {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                StatusLabel(loc.pick("Notifications are off for Sano. Incidents are still recorded in the journal.",
                                     "Les notifications sont désactivées pour Sano. Les incidents restent consignés dans le journal."),
                            systemImage: "bell.slash", emphasized: true)
                Button(loc.pick("Open Notification Settings", "Ouvrir les réglages de notifications")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
    }

    /// The overflow menu of a rules card: its rare, destructive commands live here.
    private func moreMenu(@ViewBuilder items: () -> some View) -> some View {
        let label = loc.pick("More actions", "Autres actions")
        return Menu(content: items) {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(label)
        .accessibilityLabel(label)
    }

    // MARK: - Journal card

    private func journalCard(nothingActive: Bool) -> some View {
        ChartCard(title: loc[.alertsJournalHeader]) {
            if !incidents.isEmpty {
                Button(loc[.alertsJournalClear], systemImage: "trash") {
                    confirmsClearJournal = true
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        } content: {
            if incidents.isEmpty {
                ContentUnavailableView {
                    Label(loc[.alertsJournalEmptyTitle], systemImage: "checkmark.seal")
                } description: {
                    Text(nothingActive
                         ? loc.pick("No rule is active, so nothing will be recorded here.",
                                    "Aucune règle n’est active : rien ne sera consigné ici.")
                         : loc[.alertsJournalEmptyBody])
                        .foregroundStyle(Theme.Ink.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.l)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(incidents) { incident in
                        IncidentRow(incident: incident) {
                            onReplay?(incident)
                        }
                        .transition(.opacity)
                    }
                    if incidents.count >= Self.journalLimit {
                        Text(loc.pick("Showing the \(incidents.count) most recent incidents.",
                                      "Affichage des \(incidents.count) incidents les plus récents."))
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.Ink.secondary)
                            .padding(.top, Theme.Space.s)
                    }
                }
                // A rule that fires while the pane is open: rows shift, the new one fades in.
                .sanoAnimation(Theme.Motion.outQuick, value: incidents.first?.id)
            }
        }
    }

    // MARK: - Rules card

    private var rulesCard: some View {
        ChartCard(title: loc[.alertsRulesHeader]) {
            HStack(spacing: Theme.Space.s) {
                Button(loc[.alertsRuleNew], systemImage: "plus") {
                    editorTarget = .new
                }
                .buttonStyle(.borderless)
                if !rules.isEmpty {
                    moreMenu {
                        Button(loc[.alertsRestoreDefaults], systemImage: "arrow.counterclockwise") {
                            confirmsRestoreRules = true
                        }
                    }
                }
            }
            .controlSize(.small)
        } content: {
            if rulesLoaded {
                if rules.isEmpty {
                    emptyRules
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(rules) { rule in
                            RuleRow(
                                rule: rule,
                                onToggle: { enabled in Task { await setEnabled(enabled, rule: rule) } },
                                onEdit: { editorTarget = .edit(rule) },
                                onDelete: { deleteTarget = rule }
                            )
                        }
                    }
                }
            }
        }
    }

    private var emptyRules: some View {
        ContentUnavailableView {
            Label(loc[.alertsRulesEmptyTitle], systemImage: "bell.badge")
        } description: {
            Text(loc[.alertsRulesEmptyBody])
                .foregroundStyle(Theme.Ink.secondary)
        } actions: {
            Button(loc[.alertsRuleNew]) { editorTarget = .new }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Semantic.brand)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.l)
    }

    // MARK: - Network rules card

    /// The background network-watch rule set: one row per kind (new listening port;
    /// outbound to a new public host). The watcher itself is enabled and tuned from
    /// Settings; this card governs what each detected change does, and says so when
    /// the watcher is off. Restoring defaults re-seeds one enabled rule per kind.
    private func networkRulesCard(watcherOn: Bool) -> some View {
        ChartCard(title: loc[.alertsNetworkRulesHeader]) {
            if !networkRules.isEmpty {
                moreMenu {
                    Button(loc[.networkRulesRestore], systemImage: "arrow.counterclockwise") {
                        confirmsRestoreNetworkRules = true
                    }
                }
                .controlSize(.small)
            }
        } content: {
            if rulesLoaded {
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    if !watcherOn {
                        // The switches below stay operable: they are stored preferences.
                        StatusLabel(loc.pick("Network watch is off in Settings, so these rules can’t fire.",
                                             "La surveillance réseau est désactivée dans les réglages : ces règles ne peuvent pas se déclencher."),
                                    systemImage: "pause.circle", emphasized: true)
                    }
                    if networkRules.isEmpty {
                        emptyNetworkRules
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(networkRules) { rule in
                                NetworkRuleRow(
                                    rule: rule,
                                    onToggle: { enabled in Task { await setNetworkEnabled(enabled, rule: rule) } },
                                    onEdit: { networkEditorTarget = NetworkRuleEditorTarget(rule: rule) }
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    private var emptyNetworkRules: some View {
        ContentUnavailableView {
            Label(loc[.alertsNetworkRulesHeader], systemImage: "network.badge.shield.half.filled")
        } description: {
            Text(loc[.networkRulesEmpty])
                .foregroundStyle(Theme.Ink.secondary)
        } actions: {
            Button(loc[.networkRulesRestore]) { Task { await restoreNetworkDefaults() } }
                .buttonStyle(.borderedProminent)
                .tint(Theme.Semantic.brand)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.Space.l)
    }

    // MARK: - Data

    private func loadOnce() async {
        guard !didLoad else { return }
        didLoad = true
        // Start the journal silently, then ask for notification access only when the
        // user actually visits this alert-focused surface and has an enabled rule.
        await dashboard.startAlerts()
        await refreshRules()
        await refreshNetworkRules()
        rulesLoaded = true
        if rules.contains(where: \.enabled) || networkRules.contains(where: \.enabled) {
            await dashboard.requestNotificationAuthorization()
        }
        await refreshNotificationStatus()
    }

    /// Whether the system would deliver Sano's notifications. Read here because
    /// `AlertNotifier` keeps its own answer private and this pane is the only surface
    /// that shows it.
    private func refreshNotificationStatus() async {
        // ponytail: same bundle guard as `AlertNotifier.init` (the center traps without
        // a bundle id); move this to `DashboardModel` if a second surface ever needs it.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsOff = !(status == .authorized || status == .provisional)
    }

    private func refreshRules() async {
        rules = await dashboard.alertRules().sorted { lhs, rhs in
            lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func refreshNetworkRules() async {
        // Stable order by kind so the two rows never reshuffle between fetches.
        networkRules = await dashboard.networkRules().sorted { lhs, rhs in
            lhs.kind.rawValue < rhs.kind.rawValue
        }
    }

    private func applyNetwork(_ result: NetworkRuleEditorResult) async {
        switch result {
        case .save(let rule):
            if rule.enabled { await requestNotifications() }
            await dashboard.updateNetworkRule(rule)
        }
        await refreshNetworkRules()
    }

    /// Asks for notification access (the system prompts once), then re-reads the answer.
    private func requestNotifications() async {
        await dashboard.requestNotificationAuthorization()
        await refreshNotificationStatus()
    }

    private func setNetworkEnabled(_ enabled: Bool, rule: NetworkWatchRule) async {
        // The switch moves at once; the engine call and the refetch follow.
        if let index = networkRules.firstIndex(where: { $0.id == rule.id }) { networkRules[index].enabled = enabled }
        if enabled { await requestNotifications() }
        await dashboard.setNetworkRuleEnabled(enabled, id: rule.id)
        await refreshNetworkRules()
    }

    private func restoreNetworkDefaults() async {
        await requestNotifications()
        await dashboard.restoreDefaultNetworkRules()
        await refreshNetworkRules()
    }

    private func apply(_ result: RuleEditorResult) async {
        switch result {
        case .save(let rule, let isNew):
            if rule.enabled { await requestNotifications() }
            if isNew { await dashboard.addAlertRule(rule) }
            else { await dashboard.updateAlertRule(rule) }
        case .delete(let id):
            await dashboard.deleteAlertRule(id: id)
        }
        await refreshRules()
    }

    private func setEnabled(_ enabled: Bool, rule: AlertRule) async {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index].enabled = enabled }
        if enabled { await requestNotifications() }
        await dashboard.setAlertRuleEnabled(enabled, id: rule.id)
        await refreshRules()
    }

    private func restoreDefaults() async {
        await requestNotifications()
        await dashboard.restoreDefaultAlertRules()
        await refreshRules()
    }

    private func clearJournal() async {
        // The model refreshes from the persisted truth either way; a failed disk
        // write therefore leaves the existing journal visible across relaunches.
        guard await dashboard.clearIncidents() else {
            journalError = loc.language == .fr
                ? "Le journal n’a pas pu être supprimé. Réessayez ou vérifiez les autorisations du disque."
                : "The journal couldn’t be deleted. Try again or check disk permissions."
            return
        }
    }
}
