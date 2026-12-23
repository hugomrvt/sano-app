import SwiftUI
import SanoCore

/// Battery pane: how much charge, how long it will last, and whether the battery is healthy.
///
/// Charge is the one hero; History sits under it, Health, Cells and accessories in a
/// secondary column. In one column the order is Charge, Health, History: Health is
/// short and answers the last part of the question. The two orders interleave the
/// regions, so the pane branches by hand instead of using `PaneSplit`.
///
/// PERF: `BatteryMonitor` is not gated like `DashboardModel`, so the window re-renders
/// this pane on every tick even off screen. `\.batteryAnimationsLive` drops every
/// value animation there, and the history card does not build its chart.
struct BatteryDetailView: View {
    @Environment(BatteryMonitor.self) private var monitor
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    /// Bumped by Refresh so the Bluetooth section re-reads too.
    @State private var refreshCount = 0
    /// Here, not in the card: the one- and two-column layouts are different views.
    @State private var historyMetric: ChartMetric = .percent
    @State private var historyWindow: HistoryWindow = .hour

    var body: some View {
        PaneScaffold { metrics in
            content(metrics)
        }
        .environment(\.batteryAnimationsLive, dashboard.isOnScreen)
        .paneRefresh(strings.refresh, help: strings.refreshHelp) {
            monitor.refreshNow()
            refreshCount += 1
        }
    }

    // MARK: Routed content

    @ViewBuilder
    private func content(_ metrics: PaneMetrics) -> some View {
        if let snapshot = monitor.current {
            layout(snapshot, metrics: metrics)
        } else if monitor.lastUpdated != nil {
            // Read, and no battery: a desktop or an AC-only Mac. Accessories can still
            // report a level (a Magic Mouse on a Mac mini).
            VStack(spacing: Theme.Layout.gap) {
                NoBatteryState(strings: strings)
                BluetoothBatterySection(refreshID: refreshCount)
            }
        } else {
            CollectingState(
                title: strings.loadingTitle,
                message: strings.loadingMessage,
                systemImage: "battery.100percent.bolt"
            )
            .frame(minHeight: 360)
        }
    }

    @ViewBuilder
    private func layout(_ snapshot: BatterySnapshot, metrics: PaneMetrics) -> some View {
        let layout = PowerPaneLayout(metrics)
        let history = BatteryHistoryCard(metric: $historyMetric, window: $historyWindow,
                                         plotHeight: layout.chartHeight)

        if layout.twoColumns {
            HStack(alignment: .top, spacing: Theme.Layout.gap) {
                VStack(spacing: Theme.Layout.gap) {
                    BatteryHeroCard(snapshot: snapshot, roomy: layout.roomy)
                    history
                }
                .frame(maxWidth: .infinity)
                secondary(snapshot)
                    .frame(width: layout.secondaryWidth)
            }
        } else {
            VStack(spacing: Theme.Layout.gap) {
                BatteryHeroCard(snapshot: snapshot, roomy: layout.roomy)
                BatteryHealthCard(snapshot: snapshot)
                history
                BatteryCellsCard(snapshot: snapshot)
                BluetoothBatterySection(refreshID: refreshCount)
            }
        }
    }

    private func secondary(_ snapshot: BatterySnapshot) -> some View {
        // Cells and Bluetooth omit themselves when they have nothing to show.
        VStack(spacing: Theme.Layout.gap) {
            BatteryHealthCard(snapshot: snapshot)
            BatteryCellsCard(snapshot: snapshot)
            BluetoothBatterySection(refreshID: refreshCount)
        }
    }

    private var strings: BatteryStrings { BatteryStrings(language: loc.language) }
}

// MARK: - No-battery state

/// Shown once `BatteryMonitor` has read but found no battery. Never fabricated values.
struct NoBatteryState: View {
    let strings: BatteryStrings

    var body: some View {
        ContentUnavailableView {
            Label(strings.noBatteryTitle, systemImage: "bolt.slash")
        } description: {
            Text(strings.noBatteryBody)
                .foregroundStyle(Theme.Ink.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 360)
        .foregroundStyle(Theme.Ink.secondary)
    }
}

// MARK: - Localized strings

struct BatteryStrings {
    let language: AppLanguage

    private var isFR: Bool { language == .fr }

    var refresh: String      { isFR ? "Actualiser" : "Refresh" }
    var refreshHelp: String  { isFR ? "Relire les capteurs maintenant" : "Re-read the sensors now" }
    var loadingTitle: String { isFR ? "Lecture de la batterie…" : "Reading the battery…" }
    var loadingMessage: String {
        isFR ? "Récupération des capteurs IOKit et SMC." : "Reading the IOKit and SMC sensors."
    }
    var noBatteryTitle: String { isFR ? "Aucune batterie" : "No battery present" }
    var noBatteryBody: String {
        isFR ? "Ce Mac fonctionne uniquement sur secteur." : "This Mac runs on AC power only."
    }
}

// MARK: - Off-screen animation gate (environment)

/// Whether the battery pane's value animations run: `false` while no dashboard window
/// is on screen, since `BatteryMonitor` keeps mutating there. Defaults to `true` so the
/// cards animate in isolation (previews).
private struct BatteryAnimationsLiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var batteryAnimationsLive: Bool {
        get { self[BatteryAnimationsLiveKey.self] }
        set { self[BatteryAnimationsLiveKey.self] = newValue }
    }
}
