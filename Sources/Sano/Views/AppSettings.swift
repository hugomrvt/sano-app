import Foundation
import Observation
import SwiftUI
import SanoCore

/// User-selectable app appearance (R-THEME). `System` follows macOS; `light` /
/// `dark` force a scheme at the scene root via `preferredColorScheme`.
public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    /// The SwiftUI scheme to force, or `nil` to follow the system appearance.
    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light:  .light
        case .dark:   .dark
        }
    }

    /// `LocKey` for the segmented-control label.
    public var localizedKey: LocKey {
        switch self {
        case .system: .appearanceSystem
        case .light:  .appearanceLight
        case .dark:   .appearanceDark
        }
    }
}

/// Persisted, observable app preferences for the native menu-bar surfaces.
///
/// Changes persist synchronously to UserDefaults. The menu bar preferences also
/// migrate the legacy selection the first time they load.
@MainActor
@Observable
final class AppSettings {

    private let defaults: UserDefaults

    private enum Keys {
        static let networkWatchEnabled = "sano.networkWatch.enabled"
        static let networkWatchInterval = "sano.networkWatch.intervalSeconds"
        static let appearance = "sano.appearance"
        static let openDashboardHotkeyEnabled = "sano.hotkey.openDashboard.enabled"
        static let openDashboardHotkeyKeyCode = "sano.hotkey.openDashboard.keyCode"
        static let openDashboardHotkeyModifiers = "sano.hotkey.openDashboard.modifiers"
        static let updateCheckEnabled = "sano.update.checkEnabled"
        static let updateAutoCheck = "sano.update.autoCheck"
        static let updateFeedURL = "sano.update.feedURL"
        static let lastUpdateCheck = "sano.update.lastCheck"
        static let publicIPLookupEnabled = "sano.connections.publicIPLookup"
    }

    /// The minimum + default scan interval (seconds) for the background network
    /// watcher. The default of 45 s keeps the window-closed average CPU near zero; the
    /// floor prevents a user setting it so low it stops being "cheap".
    static let networkWatchIntervalDefault: Double = 45
    static let networkWatchIntervalMinimum: Double = 15

    var menuBar: MenuBarPreferences {
        didSet { menuBar.save(to: defaults) }
    }

    func removeMenuBarItem(at slot: Int?) {
        // Calling a mutating method on menuBar publishes even when it returns early.
        guard menuBar.isInserted(at: slot) else { return }
        menuBar.removeItem(at: slot)
    }

    var showsWelcome: Bool

    func welcomeDismissed() {
        WelcomePreference.markSeen(in: defaults)
    }

    var overviewTiles: OverviewTilePreferences {
        didSet { overviewTiles.save(to: defaults) }
    }

    var publicIPLookupEnabled: Bool {
        didSet { defaults.set(publicIPLookupEnabled, forKey: Keys.publicIPLookupEnabled) }
    }

    /// Whether the continuous lightweight background network watcher runs. This is the
    /// ONLY Sano piece that runs with the window closed; it is cheap and fully local
    /// (no network egress from the watcher). Default ENABLED so the user is warned of
    /// suspicious network changes even when not looking; can be turned off here.
    var networkWatchEnabled: Bool = true {
        didSet { defaults.set(networkWatchEnabled, forKey: Keys.networkWatchEnabled) }
    }

    /// Seconds between background network scans. Default 45 s (see
    /// `networkWatchIntervalDefault`); clamped to `networkWatchIntervalMinimum` so it
    /// stays cheap. Persisted on change.
    var networkWatchIntervalSeconds: Double = AppSettings.networkWatchIntervalDefault {
        didSet {
            let clamped = max(networkWatchIntervalSeconds, Self.networkWatchIntervalMinimum)
            if clamped != networkWatchIntervalSeconds {
                networkWatchIntervalSeconds = clamped
                return  // the re-assignment re-enters didSet, which persists.
            }
            defaults.set(networkWatchIntervalSeconds, forKey: Keys.networkWatchInterval)
        }
    }

    /// App appearance (R-THEME). Drives the scene-root `preferredColorScheme`.
    /// Default `.system` so a fresh install follows macOS. Persisted on change.
    var appearance: AppAppearance = .system {
        didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    /// Whether the global "open dashboard" hotkey is registered (R-HOTKEY). Default
    /// `false` — global shortcuts are opt-in so the app never silently grabs a key
    /// combo. Persisted on change.
    var openDashboardHotkeyEnabled: Bool = false {
        didSet { defaults.set(openDashboardHotkeyEnabled, forKey: Keys.openDashboardHotkeyEnabled) }
    }

    /// The key combo bound to "open dashboard". Persisted as its raw keyCode +
    /// Carbon modifier mask so it round-trips without a Codable blob.
    var openDashboardHotkey: HotkeyShortcut = .defaultOpenDashboard {
        didSet {
            defaults.set(Int(openDashboardHotkey.keyCode), forKey: Keys.openDashboardHotkeyKeyCode)
            defaults.set(Int(openDashboardHotkey.modifiers), forKey: Keys.openDashboardHotkeyModifiers)
        }
    }

    @ObservationIgnored var updatePreferencesChanged: (() -> Void)?

    /// Opt-in permission to contact the configured update feed.
    var updateCheckEnabled: Bool = false {
        didSet {
            defaults.set(updateCheckEnabled, forKey: Keys.updateCheckEnabled)
            updatePreferencesChanged?()
        }
    }

    /// Whether the app may check for updates automatically (on an opt-in timer / at
    /// launch) rather than only when the user clicks "Check for updates". Default
    /// `false`. Gated by `updateCheckEnabled`; never runs in the periodic monitor loop.
    /// Persisted on change.
    var updateAutoCheck: Bool = false {
        didSet {
            defaults.set(updateAutoCheck, forKey: Keys.updateAutoCheck)
            updatePreferencesChanged?()
        }
    }

    /// The appcast feed URL the checker fetches (`AppcastEntry` JSON). Configurable so
    /// the distribution channel can move without an app update. Default empty — there is
    /// no built-in feed, so a fresh install has nothing to contact even if enabled.
    /// Persisted on change.
    var updateFeedURL: String = "" {
        didSet {
            defaults.set(updateFeedURL, forKey: Keys.updateFeedURL)
            updatePreferencesChanged?()
        }
    }

    /// Timestamp of the last completed update check, surfaced in Settings ("Last
    /// checked …"). `nil` until the first check. Persisted on change.
    var lastUpdateCheck: Date? = nil {
        didSet { defaults.set(lastUpdateCheck, forKey: Keys.lastUpdateCheck) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let showsWelcome = WelcomePreference.shouldShowAtLaunch(in: defaults)
        self.showsWelcome = showsWelcome
        self.menuBar = MenuBarPreferences(defaults: defaults,
                                          defaultModule: showsWelcome ? MenuBarPreferences.suggestedModule : .battery)
        self.overviewTiles = OverviewTilePreferences(defaults: defaults)
        self.publicIPLookupEnabled = defaults.bool(forKey: Keys.publicIPLookupEnabled)

        // Network watcher: default ENABLED + 45 s when never set. `object(forKey:)`
        // distinguishes "absent" (use the default) from a persisted `false` / value.
        if defaults.object(forKey: Keys.networkWatchEnabled) != nil {
            self.networkWatchEnabled = defaults.bool(forKey: Keys.networkWatchEnabled)
        } else {
            self.networkWatchEnabled = true
        }
        let storedInterval = defaults.object(forKey: Keys.networkWatchInterval) as? Double
        self.networkWatchIntervalSeconds = max(storedInterval ?? Self.networkWatchIntervalDefault,
                                               Self.networkWatchIntervalMinimum)

        // Appearance: default `.system` when absent or unrecognized.
        self.appearance = AppAppearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system

        // Hotkey: default OFF + the sensible default combo when never set.
        self.openDashboardHotkeyEnabled = defaults.bool(forKey: Keys.openDashboardHotkeyEnabled)
        if defaults.object(forKey: Keys.openDashboardHotkeyKeyCode) != nil {
            let code = UInt32(defaults.integer(forKey: Keys.openDashboardHotkeyKeyCode))
            let mods = UInt32(defaults.integer(forKey: Keys.openDashboardHotkeyModifiers))
            self.openDashboardHotkey = HotkeyShortcut(keyCode: code, modifiers: mods)
        } else {
            self.openDashboardHotkey = .defaultOpenDashboard
        }

        // Updates: all OFF / empty when never set (opt-in network egress per R-PRIV).
        // `bool(forKey:)` already returns `false` for absent keys, matching the defaults.
        self.updateCheckEnabled = defaults.bool(forKey: Keys.updateCheckEnabled)
        self.updateAutoCheck = defaults.bool(forKey: Keys.updateAutoCheck)
        self.updateFeedURL = defaults.string(forKey: Keys.updateFeedURL) ?? ""
        self.lastUpdateCheck = defaults.object(forKey: Keys.lastUpdateCheck) as? Date
    }
}
