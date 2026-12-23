import SwiftUI
import SanoCore

@main
struct SanoApp: App {
    @NSApplicationDelegateAdaptor(SanoAppDelegate.self) private var appDelegate

    private let settings = AppServices.shared.settings
    private let localization = Localization.shared
    @Environment(\.scenePhase) private var phase
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    init() {
        if AppServices.shared.settings.showsWelcome { MenuActions.shared.openMainWindow() }
    }

    var body: some Scene {
        Window("Sano", id: "main") {
            DashboardShell()
                .frame(minWidth: 820, minHeight: 600)
                .captureMenuActions()
                .environment(\.localization, localization)
                .environment(\.locale, localization.locale)
                .preferredColorScheme(settings.appearance.preferredColorScheme)
        }
        .onChange(of: phase, initial: true) {
            // The status item can be used before either SwiftUI window appears.
            guard MenuActions.shared.openWindowByID == nil else { return }
            MenuActions.shared.capture(openWindow: openWindow, openSettings: openSettings)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1120, height: 760)
        .commands {
            SidebarCommands()
            DashboardCommands(language: localization.language)
        }

        // Native Settings window (Cmd-,), also reachable from the contextual menu.
        Settings {
            SettingsView(settings: settings)
                .environment(\.localization, localization)
                .environment(\.locale, localization.locale)
                .preferredColorScheme(settings.appearance.preferredColorScheme)
        }
    }
}
