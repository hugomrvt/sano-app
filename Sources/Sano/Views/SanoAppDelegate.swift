import AppKit
import SanoCore

/// Minimal app delegate that starts background services and tracks real dashboard
/// visibility. Installed via `@NSApplicationDelegateAdaptor`.
///
/// `applicationDidFinishLaunching(_:)` runs on the main actor, so it can touch the
/// `@MainActor` `AppServices` directly. Doing this here (rather than in a SwiftUI
/// `.task`) guarantees monitoring starts before any SwiftUI scene appears.
///
/// The monitor uses its foreground cadence while the app is active and the
/// dashboard is key or remains main after it has been key.
@MainActor
final class SanoAppDelegate: NSObject, NSApplicationDelegate {

    private let shownWindows = NSHashTable<NSWindow>(options: [.weakMemory, .objectPointerPersonality])
    private lazy var statusItems = MenuBarItems { [weak self] window in
        self?.isUserVisible(window) ?? false
    }

    // Panel activation can make the eager dashboard main before it has ever been key.
    func isUserVisible(_ window: NSWindow) -> Bool {
        window.isKeyWindow || (window.isMainWindow && shownWindows.contains(window))
    }

    /// Sano is a menu-bar app: closing the dashboard must leave its status item and
    /// background services running. The explicit Quit actions still call
    /// `NSApp.terminate(_:)` and therefore terminate normally.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Finder/Dock reopen events can arrive while another Sano surface (for example
    /// Settings) is visible, so the generic `hasVisibleWindows` flag is not enough.
    /// Discover the dashboard itself and ask the existing SwiftUI window coordinator
    /// to bring it forward when it is absent/off-screen.
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard !isDashboardOnScreen() else { return true }
        sender.activate(ignoringOtherApps: true)
        MenuActions.shared.openWindowByID?("main")
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let link = urls.reversed().lazy.compactMap(DeepLink.init(url:)).first {
            MenuActions.shared.open(link)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        installWindowVisibilityObservers()
        AppServices.shared.startNotifications()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItems.observeChanges()
        AppServices.shared.startMenuBar()
        recomputeContext(notification)
        // Let the shared DashboardModel consult real window state when a transient
        // surface (the menu-bar dropdown) closes, so it only drops to paused when no
        // dashboard window is also on screen.
        AppServices.shared.dashboard.dashboardWindowVisible = { [weak self] in
            self?.isDashboardOnScreen() ?? false
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        statusItems.refresh()
    }

    private func isDashboardOnScreen() -> Bool {
        NSApp.isActive && NSApp.windows.contains { w in
            isDashboardWindow(w) && isUserVisible(w)
        }
    }

    // MARK: - Window-visibility → power context

    /// Whether the dashboard is currently treated as on-screen (drives `.foreground`).
    private var dashboardForeground = false

    func installWindowVisibilityObservers() {
        let nc = NotificationCenter.default
        if let keyWindow = NSApp.keyWindow { shownWindows.add(keyWindow) }
        for name in [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didResignMainNotification,
            NSWindow.willCloseNotification,
        ] {
            nc.addObserver(self, selector: #selector(recomputeContext(_:)),
                           name: name, object: nil)
        }
        // App-activation edges: returning from another app re-keys the dashboard.
        nc.addObserver(self, selector: #selector(recomputeContext(_:)),
                       name: NSApplication.didResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(recomputeContext(_:)),
                       name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    /// Identify the multi-module dashboard window. The SwiftUI `Window("Sano",
    /// id:"main")` carries the identifier "main" / the title "Sano"; the 296pt
    /// menu-bar panel and the Settings window do not.
    func isDashboardWindow(_ window: NSWindow) -> Bool {
        if let id = window.identifier, !id.rawValue.isEmpty { return id.rawValue.hasPrefix("main") }
        return window.title == "Sano" && window.styleMask.contains(.titled)
    }

    @objc private func recomputeContext(_ note: Notification) {
        if let window = note.object as? NSWindow {
            if note.name == NSWindow.didBecomeKeyNotification {
                shownWindows.add(window)
            } else if note.name == NSWindow.willCloseNotification {
                shownWindows.remove(window)
                if isDashboardWindow(window) { MenuActions.shared.pendingJumpUntil = nil }
            }
        }
        let onScreenDashboard = isDashboardOnScreen()
        guard onScreenDashboard != dashboardForeground else { return }
        dashboardForeground = onScreenDashboard
        let context: SystemMonitor.PowerContext = onScreenDashboard ? .foreground : .background
        // Pause live SwiftUI updates when no dashboard is on screen so the eagerly
        // instantiated (off-screen) Window content and the closed menu-bar panel stop
        // re-rendering on every tick — the dominant window-closed CPU cost.
        AppServices.shared.dashboard.setLive(onScreenDashboard)
        Task { await AppServices.shared.system.setPowerContext(context) }
    }
}
