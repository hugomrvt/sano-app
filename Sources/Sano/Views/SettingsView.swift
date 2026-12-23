import SwiftUI
import SanoCore
import Carbon.HIToolbox

/// The native Settings window (Cmd-,): four tabs, each a grouped form that sizes the
/// window to its own content.
///
/// Localization: the EN/FR `Picker` is bound straight to the injected
/// `Localization` service, so flipping it persists the choice (UserDefaults
/// `sano.language`) and re-renders every observing view live. Every other label
/// is language-aware too, via the local `s(_:_:)` helper that reads `loc.language`.
struct SettingsView: View {
    @Bindable var settings: AppSettings
    @Environment(\.localization) private var loc
    @Environment(\.openURL) private var openURL

    private let updateChecker = AppServices.shared.updateChecker

    /// Runtime health readout, refreshed while the window is open. Read-only
    /// mirror of `Diagnostics.shared` — the single place persistence failures
    /// and degraded capabilities become visible instead of dying in the log.
    @State private var health = Diagnostics.shared.snapshot()

    /// The four tabs. Persisted so another surface (the Privacy pane's "Open Settings…")
    /// can ask for one before opening the window, or switch it while it is open.
    enum Pane: String {
        case general, menuBar, updates, advanced

        static let defaultsKey = "sano.settings.pane"

        static func show(_ pane: Pane) {
            UserDefaults.standard.set(pane.rawValue, forKey: defaultsKey)
        }
    }

    @AppStorage(Pane.defaultsKey) private var pane = Pane.general

    var body: some View {
        TabView(selection: $pane) {
            generalSettings
                .tabItem { Label(s("General", "Général"), systemImage: "gearshape") }
                .tag(Pane.general)

            menuBarSettings
                .tabItem { Label(s("Menu Bar", "Barre des menus"), systemImage: "menubar.rectangle") }
                .tag(Pane.menuBar)

            updatesSettings
                .tabItem { Label(s("Updates", "Mises à jour"), systemImage: "arrow.down.circle") }
                .tag(Pane.updates)

            advancedSettings
                .tabItem { Label(s("Advanced", "Avancé"), systemImage: "wrench.and.screwdriver") }
                .tag(Pane.advanced)
        }
        // Width only: each tab's form takes its own height, so the window resizes
        // between tabs like a macOS Settings window.
        .frame(width: 560)
        .captureMenuActions()
        // Mirror the user's watcher preferences into the running host (same pattern as
        // the app delegate's `setPowerContext` push). The host stores the values even
        // before bootstrap and resets the watcher baseline on a fresh enable, so a
        // toggle here takes effect on the next scan without restarting the app.
        .onChange(of: settings.networkWatchEnabled) { _, enabled in
            pushNetworkWatch(enabled: enabled, interval: settings.networkWatchIntervalSeconds)
        }
        .onChange(of: settings.networkWatchIntervalSeconds) { _, interval in
            pushNetworkWatch(enabled: settings.networkWatchEnabled, interval: interval)
        }
    }

    private var generalSettings: some View {
        Form {
            Section {
                // `SanoApp` applies `settings.appearance` as `preferredColorScheme` at
                // each scene root, so the choice re-resolves the whole UI live.
                Picker(loc[.appearanceTitle], selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { mode in
                        Text(loc[mode.localizedKey]).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Picker(s("Interface language", "Langue de l’interface"), selection: languageBinding) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
            } footer: {
                Text(s("Applies immediately across the app.",
                       "S’applique immédiatement dans toute l’application."))
                    .font(.caption)
                    .foregroundStyle(Theme.Ink.secondary)
            }

            LaunchAtLoginSection()

            hotkeySection

            Section {
                Button(loc.pick("Show welcome again", "Revoir l’accueil")) {
                    settings.showsWelcome = true
                    MenuActions.shared.openMainWindow()
                }
            }

        }
        .settingsForm()
    }

    private var menuBarSettings: some View {
        Form {
            Section {
                MenuBarModePicker(settings: settings)
            }

            Section {
                ForEach(settings.menuBar.order, id: \.self) { module in
                    MenuBarModuleRow(settings: settings, module: module)
                }
            } header: {
                Text(loc.pick("Modules", "Modules"))
            } footer: {
                if settings.menuBar.visible.isEmpty {
                    Text(loc.pick("The Sano icon stays in the menu bar.", "L’icône de Sano reste dans la barre des menus."))
                }
            }
        }
        .settingsForm()
    }

    private var updatesSettings: some View {
        Form { updatesSection }
            .settingsForm()
    }

    private var advancedSettings: some View {
        Form {
            networkWatchSection
            healthSection
        }
        .settingsForm()
    }

    // MARK: Internal health (A2)

    /// Human label for a degraded capability, with the user-facing consequence.
    private func degradedLabel(_ capability: DegradedCapability) -> (title: String, detail: String) {
        switch capability {
        case .appGroupUnavailable:
            (s("Widget bridge unavailable", "Pont widget indisponible"),
             s("App Group not provisioned — the widget shows placeholder data.",
               "App Group non provisionné — le widget affiche des données factices."))
        case .ioReportUnavailable:
            (s("Power telemetry unavailable", "Télémétrie énergie indisponible"),
             s("IOReport is missing on this system — package power and cluster frequencies are not collected.",
               "IOReport absent sur ce système — puissance package et fréquences de clusters non collectées."))
        case .fanControlUnavailable:
            (s("Fan control inactive", "Contrôle ventilateurs inactif"),
             s("No signed helper — fan writes are safely disabled.",
               "Pas de helper signé — les écritures ventilateurs sont désactivées."))
        }
    }

    private func subsystemLabel(_ subsystem: DiagnosticsSubsystem) -> String {
        switch subsystem {
        case .history:      s("History database", "Base historique")
        case .glanceBridge: s("Widget bridge", "Pont widget")
        case .alerts:       s("Alert rules", "Règles d’alerte")
        case .cooling:      s("Cooling rules", "Règles de refroidissement")
        case .incidents:    s("Incident journal", "Journal d’incidents")
        }
    }

    private var healthSection: some View {
        Section {
            if health.isHealthy {
                Label {
                    Text(s("All subsystems nominal", "Tous les sous-systèmes nominaux"))
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            ForEach(DegradedCapability.allCases.filter { health.degraded.contains($0) }, id: \.rawValue) { capability in
                let label = degradedLabel(capability)
                Label {
                    Text(label.title)
                    Text(label.detail)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            }
            ForEach(DiagnosticsSubsystem.allCases.filter { health.failures[$0] != nil }, id: \.rawValue) { subsystem in
                if let failure = health.failures[subsystem] {
                    Label {
                        Text("\(subsystemLabel(subsystem)) — \(failure.count)×")
                        Text(failure.lastMessage)
                            .lineLimit(2)
                    } icon: {
                        Image(systemName: "xmark.octagon.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
        } header: {
            Text(s("Internal health", "Santé interne"))
        } footer: {
            Text(s("Persistence or engine failures are counted here and logged under the “at.mourlev.sano” subsystem.",
                   "Les échecs de persistance ou de moteurs sont comptés ici et journalisés sous le sous-système « at.mourlev.sano »."))
                .font(.caption)
                .foregroundStyle(Theme.Ink.secondary)
        }
        .task {
            while !Task.isCancelled {
                health = Diagnostics.shared.snapshot()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: Network watch

    /// The background network-watch controls: the enable toggle, the scan-interval
    /// stepper, and the one-line note that this is the only background-running piece
    /// (cheap + local, no network egress). Bound straight to `AppSettings`; the
    /// `.onChange` handlers above forward each edit to the host.
    private var networkWatchSection: some View {
        Section {
            Toggle(isOn: $settings.networkWatchEnabled) {
                Text(loc[.networkWatchToggle])
            }

            HStack {
                Text(loc[.networkWatchInterval])
                Spacer(minLength: Theme.Space.m)
                Text(loc.string(.networkWatchIntervalUnit,
                                Int(settings.networkWatchIntervalSeconds.rounded())))
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                Stepper(
                    loc[.networkWatchInterval],
                    value: $settings.networkWatchIntervalSeconds,
                    in: AppSettings.networkWatchIntervalMinimum...300,
                    step: 15
                )
                .labelsHidden()
                // The visible value sits beside the stepper; speak it with its unit.
                .accessibilityValue(loc.string(.networkWatchIntervalUnit,
                                               Int(settings.networkWatchIntervalSeconds.rounded())))
                .disabled(!settings.networkWatchEnabled)
            }
        } header: {
            Text(loc[.networkWatchTitle])
        } footer: {
            Text(loc[.networkWatchNote])
                .font(.caption)
                .foregroundStyle(Theme.Ink.secondary)
        }
    }

    private func pushNetworkWatch(enabled: Bool, interval: Double) {
        Task {
            await AppServices.shared.system.setNetworkWatch(
                enabled: enabled,
                intervalSeconds: interval
            )
        }
    }

    // MARK: Global hotkey (R-HOTKEY)

    /// Sensible combos the user can pick for "open dashboard". The persisted default
    /// (⌘⇧D) leads so the picker always shows a selected value on a fresh install.
    /// Carbon registers whichever is chosen; the toggle gates it (default OFF).
    private static let hotkeyPresets: [HotkeyShortcut] = [
        .defaultOpenDashboard,                                                  // ⌘⇧D
        HotkeyShortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(optionKey | cmdKey)),  // ⌥⌘D
        HotkeyShortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(optionKey | cmdKey)),  // ⌥⌘S
        HotkeyShortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | cmdKey)), // ⌃⌘D
    ]

    /// The "open dashboard" global-shortcut controls: an enable toggle (default OFF
    /// so nothing is grabbed until opted in) and a menu to change the combo. Both
    /// edits are forwarded to the shared `HotkeyManager` via `applyHotkeys()`, so the
    /// registration updates live without restarting the app.
    private var hotkeySection: some View {
        Section {
            Toggle(isOn: $settings.openDashboardHotkeyEnabled) {
                Text(loc[.hotkeyOpenDashboard])
            }

            Picker(loc[.hotkeyShortcut], selection: $settings.openDashboardHotkey) {
                ForEach(Self.hotkeyPresets, id: \.self) { shortcut in
                    Text(shortcut.displayString)
                        .monospaced()
                        .tag(shortcut)
                }
            }
            .disabled(!settings.openDashboardHotkeyEnabled)
        } header: {
            Text(loc[.hotkeyTitle])
        } footer: {
            Text(loc[.hotkeyNote])
                .font(.caption)
                .foregroundStyle(Theme.Ink.secondary)
        }
        // Reconcile the Carbon registration with each edit (enable flip or new combo).
        .onChange(of: settings.openDashboardHotkeyEnabled) { _, _ in
            AppServices.shared.applyHotkeys()
        }
        .onChange(of: settings.openDashboardHotkey) { _, _ in
            AppServices.shared.applyHotkeys()
        }
    }

    // MARK: Software updates (in-app, Sparkle-free, opt-in network egress per R-PRIV)

    /// The feed URL when it is one the checker would fetch: http or https, with a
    /// host (the checker itself tests the scheme; a host is asked for on top).
    static func validFeedURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host() != nil else { return nil }
        return url
    }

    /// Whether the "Check now" button can fire: the master opt-in is on, the feed URL
    /// is usable, and no check is already in flight.
    private var canCheckNow: Bool {
        settings.updateCheckEnabled
            && Self.validFeedURL(settings.updateFeedURL) != nil
            && updateChecker.state != .checking
    }

    /// The Updates tab: master opt-in with what it does right under it, auto-check
    /// toggle, feed URL with the reason "Check now" is unavailable, a "Check now"
    /// button with live status, and a download row when a newer build is advertised.
    private var updatesSection: some View {
        Section {
            Toggle(isOn: $settings.updateCheckEnabled) {
                Text(loc[.updatesEnable])
                // Not `.updatesPrivacyNote`: that key claims this is Sano's single
                // connection, which the Privacy pane's ledger contradicts.
                Text(s("Off by default. When on, Sano contacts the feed URL below to compare version numbers. It sends no measurements.",
                       "Désactivé par défaut. Une fois activé, Sano contacte l’URL du flux ci-dessous pour comparer les numéros de version. Aucune mesure n’est envoyée."))
            }

            Toggle(isOn: $settings.updateAutoCheck) {
                Text(loc[.updatesAutoCheck])
            }
            .disabled(!settings.updateCheckEnabled)

            LabeledContent(loc[.updatesFeedURL]) {
                TextField(loc[.updatesFeedURL], text: $settings.updateFeedURL, prompt: Text(verbatim: "https://…"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .frame(maxWidth: 220)
                    .disabled(!settings.updateCheckEnabled)
            }

            if settings.updateCheckEnabled, Self.validFeedURL(settings.updateFeedURL) == nil {
                if settings.updateFeedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(s("Enter a feed URL to check for updates.",
                           "Saisissez l’URL d’un flux pour rechercher des mises à jour."))
                        .font(.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                } else {
                    Label {
                        Text(s("Enter a web address starting with https:// or http://.",
                               "Saisissez une adresse web commençant par https:// ou http://."))
                            .foregroundStyle(Theme.Ink.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.yellow)
                    }
                    .font(.caption)
                }
            }

            HStack {
                Button(loc[.updatesCheckNow]) {
                    Task { await updateChecker.checkNow() }
                }
                .disabled(!canCheckNow)

                Spacer(minLength: Theme.Space.m)
                updatesStatusView
            }

            if case .updateAvailable(let entry) = updateChecker.state {
                updatesAvailableRow(entry)
            }
        } footer: {
            Text(loc[.updatesFeedURLHint])
                .font(.caption)
                .foregroundStyle(Theme.Ink.secondary)
        }
    }

    /// The compact status shown next to "Check now": a spinner while checking, the
    /// up-to-date / failure line, or the last-checked timestamp when idle. The
    /// "update available" case is rendered by its own download row, so it shows nothing
    /// here.
    @ViewBuilder
    private var updatesStatusView: some View {
        switch updateChecker.state {
        case .checking:
            HStack(spacing: Theme.Space.xs) {
                ProgressView().controlSize(.small)
                Text(loc[.updatesChecking])
                    .foregroundStyle(Theme.Ink.secondary)
            }
        case .upToDate:
            Text(loc[.updatesUpToDate])
                .foregroundStyle(Theme.Ink.secondary)
        case .failed(let reason):
            Text(loc.string(.updatesFailed, reason))
                .foregroundStyle(.red)
                .lineLimit(2)
        case .updateAvailable:
            EmptyView()
        case .idle:
            Text(lastCheckedLabel)
                .foregroundStyle(Theme.Ink.secondary)
        }
    }

    /// The "Version X is available — Download" row, plus an optional release-notes affordance
    /// (a link when `notes` is a URL, inline text otherwise). Download opens `entry.url`.
    @ViewBuilder
    private func updatesAvailableRow(_ entry: AppcastEntry) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(loc.string(.updatesAvailable, entry.shortVersion))
                if let notes = entry.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !notes.isEmpty {
                    if let notesURL = releaseNotesURL(notes) {
                        Button(loc[.updatesReleaseNotes]) { openURL(notesURL) }
                            .buttonStyle(.link)
                            .font(.caption)
                    } else {
                        Text(notes)
                            .font(.caption)
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                }
            }
            Spacer(minLength: Theme.Space.m)
            Button(loc[.updatesDownload]) { openURL(entry.url) }
                .buttonStyle(.borderedProminent)
        }
    }

    /// "Last checked …" using the persisted timestamp, or "Never checked" when absent.
    private var lastCheckedLabel: String {
        guard let date = settings.lastUpdateCheck else { return loc[.updatesNeverChecked] }
        let formatted = date.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened).locale(loc.locale)
        )
        return loc.string(.updatesLastChecked, formatted)
    }

    /// A release-notes URL when `notes` is an `http`/`https` link; `nil` when it is plain
    /// text (shown inline instead).
    private func releaseNotesURL(_ notes: String) -> URL? {
        guard let url = URL(string: notes),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return url
    }

    // MARK: Bindings

    /// Bound to the `Localization` reference itself: writing it persists the choice
    /// and triggers the observed re-render across the whole app.
    private var languageBinding: Binding<AppLanguage> {
        Binding(get: { loc.language }, set: { loc.language = $0 })
    }

    // MARK: Localization helpers

    /// Language-aware string for copy not in the shared deck. Reads the observed
    /// `loc.language` so labels update live with the picker.
    private func s(_ en: String, _ fr: String) -> String {
        loc.language == .fr ? fr : en
    }
}

private extension View {
    /// Grouped form at its content height, so the Settings scene resizes per tab.
    // ponytail: relies on a grouped `Form` reporting its content height as its ideal
    // height. If a tab collapses or scrolls on some macOS, give that tab a fixed
    // `.frame(height:)` here instead (General 430, Menu Bar 400, Updates 420, Advanced 440).
    func settingsForm() -> some View {
        formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
    }
}
