import SwiftUI
import AppKit
import SanoCore

@MainActor
@Observable
final class ReplaySelection {
    var incident: Incident?
}

/// Root of the multi-module detailed window: a `NavigationSplitView` pairing the
/// module `SidebarView` with the routed `DetailHost`. Replaces the former
/// battery-only dashboard as the window's content.
///
/// INTEGRATOR: point the `Window("…", id: "main")` scene at `DashboardShell()`
/// with no extra wiring — this view owns its engines and environment. Drop the
/// previous per-view `.environment(monitor)` / `.task { monitor.start() }` /
/// `.task { await system.bootstrap() }` modifiers from the Window; the shell sets
/// `.environment` for both `DashboardModel` and `BatteryMonitor` and starts the
/// engines below. The `.frame(minWidth:minHeight:)`, `.captureMenuActions()`,
/// `.windowResizability`, and the appearance-driven `.preferredColorScheme`
/// (R-THEME — System/Light/Dark from `AppSettings`, applied at the scene root in
/// `SanoApp`) stay on the Window. The shell no longer hard-codes the dark scheme,
/// so a Light appearance resolves every adaptive `Theme` token correctly.
struct DashboardShell: View {
    /// View model over the generalized telemetry engine (CPU / Mémoire / Réseau /
    /// Capteurs / Batterie history + Analytics). Bound to the shared host so it
    /// observes the same engine as the menu-bar surfaces.
    @State private var dashboard = AppServices.shared.dashboard

    /// Battery snapshot/history source reused by the Batterie pane's existing cards.
    @State private var batteryMonitor = AppServices.shared.battery

    /// Current sidebar destination. Default = Overview / Vue d'ensemble — the
    /// at-a-glance home (cockpit + small-multiples) is the first thing shown.
    @State private var route: DetailRoute = .overview
    @State private var navigationID = UUID()

    /// Incident driving Analytics replay, lifted to the shell so the Alerts journal
    /// and the Analytics surface share it: tapping "Replay" in the journal sets it
    /// and routes to Analytics; "Exit replay" in Analytics clears it.
    @State private var replaySelection = ReplaySelection()
    @State private var pendingIncidentID: UUID?

    @Environment(\.localization) private var loc
    @Environment(\.controlActiveState) private var controlActiveState
    @Bindable private var settings = AppServices.shared.settings

    /// Toolbar "Jump to" field (⌘K): type a section name or a keyword, Return opens it.
    @State private var jumpQuery = ""
    @FocusState private var jumpFocused: Bool

    private var destinations: [DetailRoute] {
        SidebarSection.allRoutes.filter { route in
            if case .module(let module) = route { return dashboard.availability(module) != .comingSoon }
            return true
        }
    }

    private var jumpMatches: [DetailRoute] {
        let query = jumpQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return destinations }
        return destinations.filter { route in
            route.title(using: loc).localizedStandardContains(query)
                || route.jumpKeywords.contains { $0.localizedStandardContains(query) }
        }
    }

    private func jump(to destination: DetailRoute) {
        route = destination
        jumpQuery = ""
        jumpFocused = false
    }

    private func replay(_ incident: Incident) {
        replaySelection.incident = incident
        route = .analytics
    }

    private func drainPendingRoute() {
        let actions = MenuActions.shared
        guard let link = actions.pendingRoute else { return }
        actions.pendingRoute = nil
        open(link)
    }

    private func open(_ link: DeepLink) {
        replaySelection.incident = nil
        jump(to: link.destination(in: destinations))
        if case .incident(let id) = link {
            pendingIncidentID = id
        } else {
            pendingIncidentID = nil
        }
    }

    // On cold launch the URL can arrive before bootstrap opens the journal.
    private var replayRequest: UUID? {
        guard route == .alerts, AppServices.shared.system.incidentStore != nil else { return nil }
        return pendingIncidentID
    }

    private func focusJump() {
        if #available(macOS 15.0, *) {
            jumpFocused = true
        } else {
            // ponytail: on macOS 14 `searchFocused` does not exist; SwiftUI's toolbar search
            // field is expected to be an NSSearchToolbarItem. If the cast fails ⌘K does nothing.
            (NSApp.keyWindow?.toolbar?.items.first { $0 is NSSearchToolbarItem } as? NSSearchToolbarItem)?
                .beginSearchInteraction()
        }
    }

    var body: some View {
        let matches = jumpMatches
        NavigationSplitView {
            SidebarView(selection: $route)
                .navigationSplitViewColumnWidth(min: 200, ideal: 228, max: 280)
        } detail: {
            DetailHost(
                route: route,
                replaySelection: replaySelection,
                onNavigate: { route = $0 },
                onReplayIncident: replay
            )
            .navigationSplitViewColumnWidth(min: 500, ideal: 780)
            // The app's single "paused" cue, for every pane: values freeze by design
            // while the window is not key. No pane sets its own subtitle.
            .navigationSubtitle(dashboard.isOnScreen ? "" : loc.pick("Paused in background", "En pause en arrière-plan"))
        }
        .groupBoxStyle(.verre)
        .verreWindowBackdrop()
        .searchable(text: $jumpQuery, placement: .toolbar,
                    prompt: Text(loc.pick("Jump to…", "Aller à…")))
        .searchSuggestions {
            ForEach(matches, id: \.self) { destination in
                let title = destination.title(using: loc)
                Label(title, systemImage: destination.symbol).searchCompletion(title)
            }
            // Without a completion the row is displayed but cannot be chosen.
            if matches.isEmpty {
                Text(loc.pick("No matching section", "Aucune section ne correspond"))
                    .foregroundStyle(.secondary)
            }
        }
        .onSubmit(of: .search) {
            if let first = jumpMatches.first { jump(to: first) }
        }
        // Picking a suggestion completes the text to an exact title: open it.
        .onChange(of: jumpQuery) { _, query in
            if let exact = destinations.first(where: { $0.title(using: loc) == query }) { jump(to: exact) }
        }
        .jumpFocus($jumpFocused)
        .sheet(isPresented: $settings.showsWelcome, onDismiss: settings.welcomeDismissed) {
            OnboardingView(settings: settings)
        }
        .onChange(of: controlActiveState == .key ? MenuActions.shared.pendingJumpUntil : nil, initial: true) { _, deadline in
            guard let deadline else { return }
            MenuActions.shared.pendingJumpUntil = nil
            if .now < deadline { focusJump() }
        }
        .onAppear {
            let actions = MenuActions.shared
            actions.navigationOwner = navigationID
            actions.navigate = open
            drainPendingRoute()
        }
        .onChange(of: MenuActions.shared.pendingRoute) { drainPendingRoute() }
        .onDisappear {
            let actions = MenuActions.shared
            guard actions.navigationOwner == navigationID else { return }
            actions.navigate = nil
            actions.navigationOwner = nil
        }
        .onChange(of: route) { _, pane in
            if pane != .alerts { pendingIncidentID = nil }
        }
        .task(id: replayRequest) {
            guard let id = replayRequest else { return }
            let incident = await dashboard.incident(id: id)
            guard !Task.isCancelled, replayRequest == id else { return }
            pendingIncidentID = nil
            if let incident { replay(incident) }
        }
        .environment(dashboard)
        .environment(batteryMonitor)
        .task { await dashboard.start() }
        .task { batteryMonitor.start() }
        .task { await AppServices.shared.system.bootstrap() }
    }
}

private extension View {
    /// Binds the toolbar search field's focus where the API exists (macOS 15+).
    @ViewBuilder
    func jumpFocus(_ focus: FocusState<Bool>.Binding) -> some View {
        if #available(macOS 15.0, *) { searchFocused(focus) } else { self }
    }
}

// MARK: - Go menu

/// Go follows sidebar order. MenuActions reopens the dashboard for every command.
struct DashboardCommands: Commands {
    /// Passed by `SanoApp`, whose body already observes `localization`: a language
    /// switch rebuilds the menu.
    let language: AppLanguage

    var body: some Commands {
        CommandMenu(language == .fr ? "Aller" : "Go") {
            GoMenuItems(shortcuts: true)
        }
    }
}

/// Also reachable from the status item when Sano runs as a menu-bar-only app.
struct GoMenuItems: View {
    private let loc = Localization.shared
    let shortcuts: Bool
    var onDismiss: () -> Void = {}

    var body: some View {
        Button(loc.pick("Jump to…", "Aller à…")) {
            onDismiss()
            MenuActions.shared.openJumpField()
        }
        .keyboardShortcut(shortcuts ? KeyboardShortcut("k", modifiers: .command) : nil)
        Divider()
        item(.overview)
        ForEach(SidebarSection.all) { section in
            Divider()
            ForEach(section.routes) { item($0) }
        }
    }

    @ViewBuilder
    private func item(_ destination: DetailRoute) -> some View {
        let button = Button(destination.title(using: loc)) {
            onDismiss()
            MenuActions.shared.open(.pane(destination))
        }
        if shortcuts, let index = SidebarSection.allRoutes.firstIndex(of: destination), index < 18 {
            button.keyboardShortcut(KeyEquivalent(Character("\(index % 9 + 1)")),
                                    modifiers: index < 9 ? .command : [.option, .command])
        } else {
            button
        }
    }
}
