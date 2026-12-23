import SwiftUI
import SanoCore

/// Detail column of the multi-module window: maps the current `DetailRoute` onto
/// the matching pane. Each pane reads its data from the environment
/// (`DashboardModel` for the live modules + Analytics, `BatteryMonitor` for the
/// battery pane), both injected by `DashboardShell`.
///
/// The pane inits called here are frozen: every pane gets what else it needs from
/// the environment (`\.localization`, `\.sanoNavigate`).
struct DetailHost: View {
    @Environment(\.localization) private var loc

    let route: DetailRoute

    /// Incident currently driving Analytics replay. Owned by `DashboardShell`:
    /// the Alerts journal sets it (via `onReplayIncident`) and the Analytics view
    /// clears it on "Exit replay".
    let replaySelection: ReplaySelection

    /// Central navigation hook for interactive content inside a pane (Overview cards,
    /// future deep links). The sidebar and pane actions now update the same route owner.
    var onNavigate: (DetailRoute) -> Void

    /// Invoked when the Alerts journal requests replay for an incident: stores the
    /// incident and switches the window route to Analytics. Wired by `DashboardShell`.
    var onReplayIncident: (Incident) -> Void

    var body: some View {
        // No width cap here: `PaneScaffold` caps and centres every pane the same way.
        content
            .id(route)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.sanoNavigate, onNavigate)
            .navigationTitle(route.title(using: loc))
    }

    @ViewBuilder
    private var content: some View {
        switch route {
        case .overview:
            OverviewPane(onNavigate: onNavigate)
        case .module(let module):
            modulePane(module)
        case .connections:
            // Defensive network-security surface. Drives the on-demand
            // `NetworkInspector` (via `DashboardModel.inspectNetwork`) on appear +
            // manual Refresh, gated by `isOnScreen` so a closed window does zero
            // socket work. Never registered with the periodic loop.
            ConnectionsPane()
        case .analytics:
            AnalyticsView(replaySelection: replaySelection)
        case .insights:
            InsightsPane()
        case .alerts:
            AlertsPane(onReplay: onReplayIncident)
        case .fans:
            // Cooling / fan control. The pane drives the `CoolingRuleEngine` through
            // a `HostFanControlSurface` over `SystemMonitorHost`'s public cooling API.
            // The default backend is `DisabledFanBackend` (controlAvailable == false),
            // so the pane reads real fan RPM + lets the user author cooling rules, but
            // every SMC write is gated behind the "requires a signed build" banner and
            // the thermal-warranty acknowledgement.
            FanControlPane()
                .fanControl(HostFanControlSurface(host: AppServices.shared.system))
        case .thermalMap:
            ThermalMapView()
        case .privacy:
            PrivacyView()
        }
    }

    @ViewBuilder
    private func modulePane(_ module: ModuleID) -> some View {
        switch module {
        case .cpu:
            CPUDetailView()
        case .memory:
            MemoryDetailView()
        case .network:
            NetworkPane()
        case .sensors:
            SensorsPane()
        case .battery:
            BatteryDetailView()
        case .gpu:
            GPUPane()
        case .disk:
            DiskPane()
        case .process:
            ProcessPane()
        case .power:
            // IOReport-fed package power + DVFS frequency; self-handles its own
            // "unavailable on this Mac" empty state when IOReport is absent.
            PowerPane()
        case .system:
            // Static hardware/software identity + live thermal pressure.
            SystemPane()
        }
    }

}

private struct SanoNavigateKey: EnvironmentKey {
    // Computed: a stored `static let` of a non-Sendable closure does not compile in Swift 6.
    static var defaultValue: ((DetailRoute) -> Void)? { nil }
}

extension EnvironmentValues {
    /// Opens another pane from inside a pane. nil outside the dashboard window: do not build the control.
    var sanoNavigate: ((DetailRoute) -> Void)? {
        get { self[SanoNavigateKey.self] }
        set { self[SanoNavigateKey.self] = newValue }
    }
}
