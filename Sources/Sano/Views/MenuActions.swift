import SwiftUI
import SanoCore

/// A main-actor holder for SwiftUI window/settings actions used by app-lifetime
/// lifecycle and hotkey code.
///
/// SwiftUI's `openWindow` / `openSettings` are only reachable from an
/// `EnvironmentValues`. We capture them from a live SwiftUI view via
/// `captureMenuActions()` and stash them here; a captured `OpenWindowAction`
/// dispatches into the app-level coordinator and keeps working after the
/// capturing view goes away.
@MainActor
@Observable
final class MenuActions {
    static let shared = MenuActions()

    var openWindowByID: ((String) -> Void)? {
        didSet { openRequestedWindow() }
    }
    var openSettings: (() -> Void)?
    @ObservationIgnored var dismissMenuBarPanel: (() -> Void)?
    // A live window consumes each request immediately, even between SwiftUI update passes.
    @ObservationIgnored var navigate: ((DeepLink) -> Void)?
    @ObservationIgnored var navigationOwner: UUID?
    var pendingRoute: DeepLink?
    var pendingJumpUntil: ContinuousClock.Instant?
    private var needsMainWindow = false

    func open(_ link: DeepLink) {
        pendingJumpUntil = nil
        if let navigate { navigate(link) } else { pendingRoute = link }
        openMainWindow()
    }

    func openJumpField() {
        pendingRoute = nil
        let deadline = ContinuousClock.now + .seconds(2)
        pendingJumpUntil = deadline
        Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            if pendingJumpUntil == deadline { pendingJumpUntil = nil }
        }
        openMainWindow()
    }

    func openMainWindow() {
        dismissMenuBarPanel?()
        needsMainWindow = true
        openRequestedWindow()
    }

    func capture(openWindow: OpenWindowAction, openSettings: OpenSettingsAction) {
        self.openSettings = { openSettings() }
        openWindowByID = {
            openWindow(id: $0)
            NSApp.activate()
        }
    }

    // A cold-launch URL can precede the first scene action capture.
    private func openRequestedWindow() {
        guard needsMainWindow, let openWindowByID else { return }
        needsMainWindow = false
        openWindowByID("main")
    }

    private init() {}
}

private struct CaptureMenuActionsModifier: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.onAppear {
            MenuActions.shared.capture(openWindow: openWindow, openSettings: openSettings)
        }
    }
}

extension View {
    /// Capture SwiftUI's window/settings actions into `MenuActions.shared`. Safe to
    /// attach to several views; last appearance
    /// wins and every captured action targets the same app coordinator.
    func captureMenuActions() -> some View {
        modifier(CaptureMenuActionsModifier())
    }
}
