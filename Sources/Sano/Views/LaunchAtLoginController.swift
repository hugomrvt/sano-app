import Observation
import ServiceManagement

/// Observable view-model for macOS' native launch-at-login registration.
/// `SMAppService` remains the only source of truth; no preference is mirrored locally.
@MainActor
@Observable
final class LaunchAtLoginController {

    enum Status: Equatable {
        case notRegistered
        case enabled
        case requiresApproval
        case unavailable
    }

    private(set) var status: Status
    private(set) var isChanging = false
    private(set) var errorMessage: String?

    private let service: SMAppService

    init(service: SMAppService = .mainApp) {
        self.service = service
        self.status = Self.status(for: service.status)
    }

    /// Registration is still present while macOS is waiting for approval, so keeping
    /// the switch on lets the user explicitly unregister it again.
    var isRegistered: Bool {
        status == .enabled || status == .requiresApproval
    }

    var requiresApproval: Bool { status == .requiresApproval }

    func refresh() {
        let refreshed = Self.status(for: service.status)
        if refreshed != status { errorMessage = nil }
        status = refreshed
    }

    func setEnabled(_ enabled: Bool) async {
        guard !isChanging else { return }
        refresh()
        guard enabled != isRegistered else { return }

        isChanging = true
        errorMessage = nil
        defer {
            refresh()
            isChanging = false
        }

        do {
            if enabled {
                try service.register()
            } else {
                try await service.unregister()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private static func status(for serviceStatus: SMAppService.Status) -> Status {
        switch serviceStatus {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .unavailable
        @unknown default: .unavailable
        }
    }
}
