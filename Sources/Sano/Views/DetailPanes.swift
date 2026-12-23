import SwiftUI
import SanoCore

/// Privacy pane: a ledger of every connection Sano can make, each with its live
/// state and the control that changes it, beside what stays on the Mac and where.
///
/// Every sentence here describes the code as it is. The four ledger rows are the
/// only network callers in the app: `UpdateChecker` (opt-in feed fetch),
/// `HTTPGeoLookupProvider` (opt-in, ipapi.co), `AlertActionRunner` (per-rule
/// webhook) and the `getnameinfo` reverse lookups of Connections and network alerts.
/// A new caller needs a new row before it ships.
struct PrivacyView: View {
    @Environment(\.localization) private var loc
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.sanoNavigate) private var navigate
    @Environment(\.openSettings) private var openSettings

    /// Enabled alert rules with a webhook action; nil until loaded. The pane is
    /// rebuilt on every visit, so it is current after an edit in Alerts.
    @State private var webhookRuleCount: Int?

    /// The folder every store writes to (metrics database, battery history, journals).
    private static let dataFolder = URL.applicationSupportDirectory.appending(path: "Sano", directoryHint: .isDirectory)
    @State private var dataFolderExists = FileManager.default.fileExists(atPath: dataFolder.path)

    private var settings: AppSettings { AppServices.shared.settings }

    static func localStorageDescription(_ loc: Localization) -> String {
        loc.pick("Measurements are kept in a local SQLite database. Sano has no account and no server of its own.",
                 "Les mesures sont conservées dans une base SQLite locale. Sano n'a ni compte ni serveur propre.")
    }

    var body: some View {
        PaneScaffold { metrics in
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                verdict
                // By hand, not `PaneSplit`: in one column the ledger comes before the local tile.
                if metrics.fitsSecondary() {
                    HStack(alignment: .top, spacing: Theme.Layout.gap) {
                        localTile.frame(width: Theme.Layout.secondaryColumn)
                        ledgerTile
                    }
                } else {
                    ledgerTile
                    localTile
                }
            }
        }
        .task {
            webhookRuleCount = await dashboard.alertRules()
                .filter { $0.enabled && $0.action?.kind == .webhook }.count
        }
    }

    // MARK: Verdict

    private var updateCheckTitle: String { loc.pick("Software update check", "Vérification des mises à jour") }
    private var webhooksTitle: String { loc.pick("Alert webhooks", "Webhooks d'alerte") }
    private var ledgerTitle: String { loc.pick("Can connect out", "Peut se connecter à l'extérieur") }

    /// Computed from the switches, and never broader than what the code does: host
    /// name lookups run without a switch, so "nothing leaves" is never claimed.
    private var verdict: some View {
        var enabled: [String] = []
        if settings.publicIPLookupEnabled { enabled.append(loc.pick("Public IP lookup", "Recherche d’IP publiques")) }
        if settings.updateCheckEnabled { enabled.append(updateCheckTitle) }
        if (webhookRuleCount ?? 0) > 0 { enabled.append(webhooksTitle) }
        let headline = enabled.isEmpty
            ? loc.pick("Your measurements stay on this Mac.", "Vos mesures restent sur ce Mac.")
            : loc.pick("You have turned on: \(enabled.formatted(.list(type: .and).locale(loc.locale))).",
                       "Vous avez activé : \(enabled.formatted(.list(type: .and).locale(loc.locale))).")
        let detail = enabled.isEmpty
            ? loc.pick("Sano uses the network only in the cases listed under “\(ledgerTitle)”. Host name lookups are the only one that runs without being switched on.",
                       "Sano n'utilise le réseau que dans les cas listés sous « \(ledgerTitle) ». La résolution des noms d'hôte est le seul qui fonctionne sans être activé.")
            : loc.pick("Everything else stays on this Mac, apart from host name lookups.",
                       "Tout le reste reste sur ce Mac, hormis la résolution des noms d'hôte.")
        return GroupBox {
            HStack(alignment: .top, spacing: Theme.Space.m) {
                Image(systemName: "hand.raised.fill")
                    .font(.title)
                    .foregroundStyle(Theme.Semantic.brand)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text(headline)
                        .font(Theme.Typo.title)
                        .foregroundStyle(Theme.Ink.primary)
                        .accessibilityAddTraits(.isHeader)
                    paragraph(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Can connect out

    private var ledgerTile: some View {
        ChartCard(title: ledgerTitle) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                PrivacyLedgerRow(
                    symbol: "arrow.triangle.2.circlepath",
                    title: updateCheckTitle,
                    text: loc.pick("Fetches the feed URL you entered to compare version numbers. Sends no measurements.",
                                   "Interroge l'URL de flux que vous avez saisie pour comparer les numéros de version. N'envoie aucune mesure."),
                    extra: updateHost.map { loc.pick("Contacts \($0)", "Contacte \($0)") },
                    state: updateState,
                    link: .init(title: loc.pick("Open Settings…", "Ouvrir les réglages…")) {
                        SettingsView.Pane.show(.updates)
                        openSettings()
                    }
                )
                rowDivider
                PrivacyLedgerRow(
                    symbol: "mappin.and.ellipse",
                    title: loc.pick("Location of remote addresses", "Localisation des adresses distantes"),
                    text: loc[.connectionsGeoToggleHint],
                    state: settings.publicIPLookupEnabled ? on(loc.pick("On", "Activé")) : off(loc.pick("Off", "Désactivé")),
                    link: navigate.map { go in .init(title: loc.pick("Open Connections", "Ouvrir Connexions")) { go(.connections) } }
                )
                rowDivider
                PrivacyLedgerRow(
                    symbol: "paperplane",
                    title: webhooksTitle,
                    text: loc.pick("When a rule with a webhook fires, the incident is sent to the URL you set on that rule: the rule, its threshold and value, the time, and the readings and top processes captured at that moment.",
                                   "Quand une règle dotée d'un webhook se déclenche, l'incident est envoyé à l'URL définie sur cette règle : la règle, son seuil et la valeur, l'heure, ainsi que les mesures et les principaux processus relevés à cet instant."),
                    state: webhookState,
                    link: navigate.map { go in .init(title: loc.pick("Open Alerts", "Ouvrir Alertes")) { go(.alerts) } }
                )
                rowDivider
                PrivacyLedgerRow(
                    symbol: "text.magnifyingglass",
                    title: loc.pick("Host name lookups", "Résolution des noms d'hôte"),
                    text: loc.pick("To name remote addresses in Connections and in network alerts, Sano asks macOS to resolve them. The request goes to your DNS server and contains only the address.",
                                   "Pour nommer les adresses distantes dans Connexions et dans les alertes réseau, Sano demande à macOS de les résoudre. La requête part vers votre serveur DNS et ne contient que l'adresse."),
                    state: on(loc.pick("Always on", "Toujours actif")),
                    link: nil
                )
            }
        }
    }

    private var rowDivider: some View { Divider().overlay(Theme.Stroke.hairline) }

    // State glyphs: shape plus word. "On" is blue, not green: here it means data can leave.
    private func off(_ text: String) -> PrivacyLedgerRow.Status { (text, "circle", Theme.Ink.tertiary) }
    private func on(_ text: String) -> PrivacyLedgerRow.Status { (text, "checkmark.circle.fill", Theme.Semantic.info) }

    private var updateState: PrivacyLedgerRow.Status {
        guard settings.updateCheckEnabled else { return off(loc.pick("Off", "Désactivé")) }
        return on(settings.updateAutoCheck ? loc.pick("On, automatic", "Activé, automatique")
                                           : loc.pick("On", "Activé"))
    }

    /// The host the check contacts, once it is on and the feed URL is usable.
    private var updateHost: String? {
        settings.updateCheckEnabled ? SettingsView.validFeedURL(settings.updateFeedURL)?.host() : nil
    }

    /// No state until the rules are loaded: "No rule" would be a guess.
    private var webhookState: PrivacyLedgerRow.Status? {
        guard let count = webhookRuleCount else { return nil }
        switch count {
        case 0: return off(loc.pick("No rule", "Aucune règle"))
        case 1: return on(loc.pick("1 rule", "1 règle"))
        default: return on(loc.pick("\(count) rules", "\(count) règles"))
        }
    }

    // MARK: Stays on this Mac

    private var localTile: some View {
        ChartCard(title: loc.pick("Stays on this Mac", "Reste sur ce Mac")) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                localItem("internaldrive",
                          loc.pick("Read on this Mac", "Lu sur ce Mac"),
                          loc.pick("Sensors (IOKit, SMC) and system counters are read on the device itself.",
                                   "Les capteurs (IOKit, SMC) et les compteurs système sont lus sur l'appareil lui-même."))
                localItem("lock.doc",
                          loc.pick("Stored on this Mac", "Stocké sur ce Mac"),
                          Self.localStorageDescription(loc))
                rowDivider
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.pick("Location", "Emplacement"))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                    Text((Self.dataFolder.path as NSString).abbreviatingWithTildeInPath)
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.Ink.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(Self.dataFolder.path)
                }
                .accessibilityElement(children: .combine)
                paragraph(retention)
                if dataFolderExists {
                    Button(loc.pick("Show in Finder", "Afficher dans le Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([Self.dataFolder])
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    /// From the store's own policy, so the sentence follows the code.
    private var retention: String {
        let tiers = RetentionPolicy.default.tiers
        guard let first = tiers.first, let last = tiers.last else { return "" }
        let hours = Int(first.retentionSeconds / 3600)
        let days = Int(last.retentionSeconds / 86_400)
        return loc.pick("Measurements are kept minute by minute for \(hours) hours, then as averages for up to \(days) days.",
                        "Les mesures sont conservées minute par minute pendant \(hours) heures, puis sous forme de moyennes jusqu'à \(days) jours.")
    }

    private func localItem(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.Ink.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Typo.body.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                paragraph(text)
            }
        }
    }

    /// Body text at a readable measure, whatever the tile's width.
    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typo.callout)
            .foregroundStyle(Theme.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 560, alignment: .leading)
    }
}

/// One connection Sano can make: what it sends, whether it is on, where to change it.
private struct PrivacyLedgerRow: View {
    typealias Status = (text: String, symbol: String, tint: Color)

    struct Link {
        let title: String
        let action: () -> Void
    }

    let symbol: String
    let title: String
    let text: String
    var extra: String? = nil
    /// nil while the state is not known yet: no label rather than a guess.
    let state: Status?
    /// nil when there is nowhere to go from here: no dead control.
    let link: Link?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            Image(systemName: symbol)
                .foregroundStyle(Theme.Ink.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            // State and button follow the text block instead of sitting at the far
            // edge of a wide tile.
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(title)
                    .font(Theme.Typo.body.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                Group {
                    Text(text)
                    if let extra { Text(extra).monospacedDigit() }
                }
                .font(Theme.Typo.callout)
                .foregroundStyle(Theme.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: .leading)
                // After the description: VoiceOver reads title, description, state, button.
                if let state {
                    StatusLabel(state.text, systemImage: state.symbol, tint: state.tint)
                }
                if let link {
                    Button(link.title, action: link.action)
                        .controlSize(.small)
                        .padding(.top, Theme.Space.xs)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
