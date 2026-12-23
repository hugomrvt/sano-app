import SwiftUI
import SanoCore

/// Left column of the multi-module window: the Overview row, then the sections of
/// `SidebarSection.all`. A module without a provider is disabled with a
/// "Coming soon / À venir" note, never faked; availability is read from
/// `DashboardModel` so the disabled state stays in lockstep with the engine.
struct SidebarView: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    /// Non-optional selection: the window always has a current route.
    @Binding var selection: DetailRoute

    var body: some View {
        List(selection: selectionBinding) {
            row(.overview)
            ForEach(SidebarSection.all) { section in
                Section(section.title(loc)) {
                    ForEach(section.routes, id: \.self) { row($0) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var selectionBinding: Binding<DetailRoute?> {
        Binding(
            get: { selection },
            set: { if let route = $0 { selection = route } }
        )
    }

    @ViewBuilder
    private func row(_ route: DetailRoute) -> some View {
        switch route {
        case .module(let module):
            let comingSoon = dashboard.availability(module) == .comingSoon
            let value = dashboard.headline(module)?.formatted
            SidebarRow(route: route, value: value,
                       // No reading, nothing to explain.
                       valueCaption: value == nil ? nil : module.headlineCaption(loc),
                       comingSoon: comingSoon)
                .tag(route)
                .disabled(comingSoon)
        case .alerts:
            let count = dashboard.recentIncidentCount
            SidebarRow(route: route,
                       valueCaption: count == 0 ? nil
                           : loc.pick("Incidents in the last 24 hours", "Incidents des dernières 24 heures"),
                       badge: count)
                .tag(route)
        default:
            SidebarRow(route: route).tag(route)
        }
    }
}
