import SwiftUI
import Charts
import SanoCore

/// **Memory** pane: is this Mac short on memory right now, and what is holding it.
///
/// One verdict tile (ring, used figure, pressure state, composition), swap and the
/// kernel's page states beside it, and the recorded history below. Everything is a
/// real reading of the `.memory` snapshot or of the history store; the only derived
/// values are the two identities documented where they are computed. A reading that
/// is missing hides its element.
struct MemoryDetailView: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @Environment(\.sanoNavigate) private var navigate

    var body: some View {
        PaneScaffold { metrics in
            if dashboard.hasLiveData(.memory) {
                content(metrics)
            } else {
                Group {
                    if dashboard.snapshot(.memory) == nil {
                        CollectingState(title: loc[.collectingTitle], message: loc[.memoryCollecting],
                                        systemImage: "memorychip")
                    } else {
                        ContentUnavailableView {
                            Label(loc.pick("Memory isn’t reporting", "La mémoire ne renvoie aucune mesure"),
                                  systemImage: "memorychip")
                        } description: {
                            Text(loc.pick("macOS isn’t returning memory statistics right now.",
                                          "macOS ne renvoie pas de statistiques mémoire pour le moment."))
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: max(0, metrics.height - 2 * Theme.Layout.margin))
            }
        }
    }

    @ViewBuilder
    private func content(_ metrics: PaneMetrics) -> some View {
        let swap = showsSwap, pages = showsPageStates
        VStack(spacing: Theme.Layout.gap) {
            if swap || pages {
                // Beside the verdict from `regular` up (a column); under it in `compact` (a row).
                let side = metrics.fitsSecondary()
                let stack = side
                    ? AnyLayout(VStackLayout(spacing: Theme.Layout.gap))
                    : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Layout.gap))
                PaneSplit(metrics) {
                    verdictCard(metrics.widthClass)
                } secondary: {
                    stack {
                        // The last card of the column absorbs the height difference with the verdict.
                        if swap { swapCard(stretches: !side || !pages) }
                        if pages { pageStatesCard }
                    }
                    .fixedSize(horizontal: false, vertical: !side)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                verdictCard(metrics.widthClass)
            }
            if let total {
                HistoryRangeChart(title: loc.pick("Memory history", "Historique de la mémoire"), metrics: [.memUsed],
                                  formatValue: { "\(Self.historyGB($0)) · \(PaneFormat.percent($0 / total * 100))" },
                                  formatAxis: Self.historyGB,
                                  height: metrics.widthClass.value(compact: 160, regular: 220, wide: 260),
                                  highlight: pressureHighlight)
                    .id(total)
                    .chartYScale(domain: 0...total)
                    .chartForegroundStyleScale(range: [Theme.Module.onChart(.memory)])
            }
        }
    }

    private static func historyGB(_ bytes: Double) -> String {
        PaneFormat.unit(PaneFormat.decimal(bytes / 1_073_741_824, fraction: 1), PaneFormat.gigabyteUnit)
    }

    // MARK: Readings

    private var used: Double? { dashboard.value(.memUsed) }
    private var available: Double? { dashboard.value(.memAvailable) }

    /// There is no total-RAM key: the provider emits `available = installed − used`,
    /// so the sum is the installed memory, exactly.
    private var total: Double? {
        guard let used, let available, used + available > 0 else { return nil }
        return used + available
    }

    private var pressure: MemoryPressure? {
        dashboard.value(.memPressure).map(MemoryPressure.init(level:))
    }

    private var pressureHighlight: HistoryRangeChart.HighlightSource {
        .init(metric: .memPressure,
              legend: loc.pick("Shading shows elevated memory pressure.",
                               "Les zones teintées indiquent une pression mémoire élevée.")) { peak in
            guard peak >= 2 else { return nil }
            let state: MemoryPressure = peak >= 4 ? .critical : .warning
            return ("\(loc[.memoryCardPressure]) · \(state.label(loc))", state.tint)
        }
    }

    // MARK: Verdict tile

    private func verdictCard(_ widthClass: PaneWidth) -> some View {
        ChartCard(title: loc[.memoryCardUsed], accent: Theme.Module.onChart(.memory)) {
            if let pressure {
                StatusLabel("\(loc[.memoryCardPressure]) · \(pressure.label(loc))",
                            systemImage: pressure.symbol, tint: pressure.tint, style: .chip)
                    .contentTransition(.symbolEffect(.replace))
                    .sanoAnimation(Theme.Motion.outQuick, value: pressure)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loc[.memoryCardPressure])
                    .accessibilityValue(pressure.label(loc))
            }
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if let used {
                    let wide = widthClass == .wide
                    let layout = wide
                        ? AnyLayout(HStackLayout(alignment: .center, spacing: Theme.Space.xxl))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.l))
                    layout {
                        usedFigure(used, ringSize: widthClass == .compact ? 112 : 132)
                            .fixedSize()
                        compositionBlock
                    }
                } else {
                    // The Mach call failed: no figure, no ring, no composition.
                    Text(loc[.collectingTitle])
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.tertiary)
                }
                if let hint = pressure?.hint(loc) {
                    Text(hint)
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if let navigate {
                    // The second half of the pane's question: what is holding the memory.
                    Button(loc.pick("Show processes", "Afficher les processus")) { navigate(.module(.process)) }
                        .buttonStyle(.link)
                        .controlSize(.small)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func usedFigure(_ used: Double, ringSize: CGFloat) -> some View {
        let figure = PaneFormat.memoryParts(used)
        return HStack(spacing: Theme.Space.xl) {
            if let total {
                let percent = used / total * 100
                RadialGauge(value: percent, range: 0...100,
                            centerLabel: PaneFormat.decimal(percent, fraction: 0),
                            tint: Theme.Module.onChart(.memory), size: ringSize, caption: "%")
                    .accessibilityLabel(loc[.memoryCardUsed])
            }
            StatBlock(value: figure.value, unit: figure.unit,
                      caption: total.map { total in
                          let text = PaneFormat.memory(total, fraction: 0)
                          return loc.pick("of \(text)", "sur \(text)")
                      })
        }
    }

    /// What the used figure is made of, then what is left. Bar order is legend order,
    /// so a segment is identified by its position as well as by its colour.
    private var composition: [SegmentedBar.Segment] {
        var out: [SegmentedBar.Segment] = []
        func add(_ label: String, _ value: Double?, _ color: Color) {
            if let value, value > 0 { out.append(.init(value: value, color: color, label: label)) }
        }
        // App memory is the inverse of the provider's own `used = wired + compressed + app`.
        if let used, let wired = dashboard.value(.memWired), let compressed = dashboard.value(.memCompressed),
           used - wired - compressed > 0 {
            add(loc.pick("App memory", "Mémoire des apps"), used - wired - compressed, Theme.Module.onChart(.memory))
            // Teal sits next to purple on purpose: purple next to blue is the pair
            // red-green colour-blind readers confuse.
            add(loc[.memorySegmentWired], wired, .teal)
            add(loc[.memorySegmentCompressed], compressed, .blue)
        } else {
            add(loc[.memoryCardUsed], used, Theme.Module.onChart(.memory))
        }
        add(loc.pick("Available", "Disponible"), available, Theme.Ink.quaternary)
        return out
    }

    @ViewBuilder private var compositionBlock: some View {
        let segments = composition
        if !segments.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                SegmentedBar(segments: segments, height: 12)
                    .accessibilityHidden(true)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Space.xl), GridItem(.flexible())],
                          alignment: .leading, spacing: Theme.Space.s) {
                    // By offset: `Segment.id` is a fresh UUID on every render.
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                        ValueRow(segment.label ?? "", value: PaneFormat.memory(segment.value),
                                 symbol: "circle.fill", symbolTint: segment.color)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
            }
        }
    }

    // MARK: Swap

    private var showsSwap: Bool {
        dashboard.value(.memSwapUsed) != nil || dashboard.value(.memSwapTotal) != nil
    }

    private func swapCard(stretches: Bool) -> some View {
        let swapUsed = dashboard.value(.memSwapUsed)
        let swapTotal = dashboard.value(.memSwapTotal)
        return ChartCard(title: loc[.memoryCardSwap]) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if swapTotal == 0 {
                    // A real reading: macOS has no swap file allocated.
                    Text(loc.pick("Swap is not in use.", "Le swap n’est pas utilisé."))
                        .font(Theme.Typo.body)
                        .foregroundStyle(Theme.Ink.secondary)
                } else {
                    if let swapUsed, let swapTotal {
                        ThresholdBar(fraction: swapUsed / swapTotal, tint: Theme.Module.onChart(.memory), height: 6)
                            .accessibilityHidden(true)
                    }
                    if let swapUsed {
                        ValueRow(loc[.memorySwapUsed], value: PaneFormat.memory(swapUsed))
                    }
                    if let swapTotal {
                        ValueRow(loc[.memorySwapTotal], value: PaneFormat.memory(swapTotal))
                    }
                }
            }
            .frame(maxHeight: stretches ? .infinity : nil, alignment: .topLeading)
        }
    }

    // MARK: Page states

    private var pageStates: [(label: String, value: Double)] {
        [(loc[.memorySegmentActive], MetricKey.memActive),
         (loc[.memorySegmentInactive], .memInactive),
         (loc[.memorySegmentFree], .memFree)]
            .compactMap { label, key in dashboard.value(key).map { (label, $0) } }
    }

    private var showsPageStates: Bool { !pageStates.isEmpty }

    private var pageStatesCard: some View {
        ChartCard(title: loc.pick("Page states", "États des pages")) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                ForEach(pageStates, id: \.label) { state in
                    ValueRow(state.label, value: PaneFormat.memory(state.value))
                }
                // Always visible, not a tooltip: reachable by keyboard and VoiceOver.
                Text(loc.pick(
                    "Active and inactive pages include cached files that macOS can reclaim, so they overlap the split above.",
                    "Les pages actives et inactives incluent des fichiers en cache que macOS peut récupérer ; elles recoupent donc la répartition ci-dessus."))
                    .font(Theme.Typo.caption2)
                    .foregroundStyle(Theme.Ink.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: - Pressure

/// The kernel's memory-pressure level. Glyph shape and word carry the state; the
/// colour is for the glyph and chart bands only.
private enum MemoryPressure: Equatable {
    case unknown, normal, warning, critical

    /// 1 normal, 2 warning, 4 critical; any other reading is unknown.
    init(level: Double) {
        switch Int(level) {
        case 1: self = .normal
        case 2: self = .warning
        case 4: self = .critical
        default: self = .unknown
        }
    }

    var symbol: String {
        switch self {
        case .unknown: "questionmark.circle"
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .unknown: Theme.Ink.tertiary
        case .normal: Theme.Semantic.ok
        case .warning: Theme.Semantic.warn
        case .critical: Theme.Semantic.danger
        }
    }

    @MainActor func label(_ loc: Localization) -> String {
        switch self {
        case .unknown: loc[.memoryPressureUnknown]
        case .normal: loc[.memoryPressureNormal]
        case .warning: loc[.memoryPressureWarning]
        case .critical: loc[.memoryPressureCritical]
        }
    }

    /// One explaining sentence, only when the pressure is elevated.
    @MainActor func hint(_ loc: Localization) -> String? {
        switch self {
        case .warning:
            loc.pick("macOS is under memory pressure and is reclaiming memory from apps.",
                     "macOS manque de mémoire et en récupère auprès des apps.")
        case .critical:
            loc.pick("macOS is critically low on memory. Quitting apps you are not using will help.",
                     "macOS est à court de mémoire. Quitter les apps inutilisées aidera.")
        case .unknown, .normal:
            nil
        }
    }
}
