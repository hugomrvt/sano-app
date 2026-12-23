import AppKit
import SanoCore

/// Single owner of the app-lifetime services shared by the app's SwiftUI scenes.
///
/// A `@MainActor` singleton so both the SwiftUI `App` (via `@State` references) and
/// the `NSApplicationDelegate` can reach the *same* instances.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let settings = AppSettings()
    let system = SystemMonitorHost()
    let battery = BatteryMonitor()
    let launchAtLogin = LaunchAtLoginController()
    let updateChecker = UpdateChecker()

    /// App-lifetime owner of the global Carbon hotkey (R-HOTKEY). Held here so the
    /// registration survives for the whole process and both launch and Settings
    /// changes route through the same instance via `applyHotkeys()`.
    let hotkeys = HotkeyManager()

    /// The SINGLE shared telemetry view-model. Both the menu-bar quick panel and the
    /// dashboard window bind to this one instance, so there is exactly one live stream
    /// subscriber for the UI (not one per scene) and the window-visibility observer
    /// can pause/resume it via `setLive` for the whole app.
    let dashboard: DashboardModel
    private let notifier = AlertNotifier()
    private var menuBarStarted = false

    private init() {
        dashboard = DashboardModel(host: system, notifier: notifier)
    }

    func startNotifications() {
        notifier.start()
    }

    /// Apply persisted background preferences and start monitoring. Called once
    /// from the app delegate; `bootstrap()` is idempotent.
    func startMenuBar() {
        guard !menuBarStarted else { return }
        menuBarStarted = true
        updateChecker.onCheckCompleted = { [settings] in settings.lastUpdateCheck = $0 }
        settings.updatePreferencesChanged = { [weak self] in self?.applyUpdatePreferences() }
        applyUpdatePreferences()
        battery.start()
        system.onGlance = { [weak dashboard, battery] glance, snapshots in
            dashboard?.updateMenuBar(glance, snapshots: snapshots, battery: battery.current)
        }
        // Honor the user's persisted network-watch preferences AT LAUNCH. The Settings
        // window is lazy and only pushes on `.onChange`, so a persisted `disabled` (or a
        // custom interval) would otherwise be ignored until the user opens Settings —
        // the host defaults (ENABLED / 45 s) would win. `setNetworkWatch` stores the
        // values on the host even before `bootstrap()`, so sequencing it first makes
        // `bootstrap()` configure the monitor's watcher tier from the persisted state.
        Task {
            await system.setNetworkWatch(
                enabled: settings.networkWatchEnabled,
                intervalSeconds: settings.networkWatchIntervalSeconds
            )
            await dashboard.start()
            await dashboard.startAlerts()
        }

        // Register the global hotkey from the persisted preference AT LAUNCH so an
        // opted-in user's combo works before they ever open Settings.
        applyHotkeys()
    }

    private func applyUpdatePreferences() {
        updateChecker.configure(enabled: settings.updateCheckEnabled, automatic: settings.updateAutoCheck,
                                feedURL: settings.updateFeedURL)
    }

    /// Reconcile the global hotkey registration with the current `AppSettings`.
    /// Idempotent: call it on launch and on every settings change. Registers the
    /// "open dashboard" combo when enabled, unregisters it when disabled.
    func applyHotkeys() {
        if settings.openDashboardHotkeyEnabled {
            hotkeys.register(.openDashboard, shortcut: settings.openDashboardHotkey) { [weak self] in
                self?.openDashboard()
            }
        } else {
            hotkeys.unregister(.openDashboard)
        }
    }

    private func openDashboard() {
        NSApp.activate(ignoringOtherApps: true)
        MenuActions.shared.openWindowByID?("main")
    }
}
