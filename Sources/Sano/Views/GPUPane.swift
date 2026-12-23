import Charts
import SwiftUI
import SanoCore

/// Graphics pane, the sibling of the Processor pane and built on the same skeleton:
/// one hero tile (device utilization, its renderer / tiler rows and a two-minute
/// chart), then graphics memory. Each reading appears once.
///
/// Shows exactly what `GPUProvider` emits: a reading that is absent hides its
/// element, and nothing is drawn as zero.
struct GPUPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    /// The pane's one hue, for marks and bars only.
    private var accent: Color { Theme.color(for: .gpu) }

    private enum Phase { case collecting, unavailable, live }

    var body: some View {
        let utilization = dashboard.value(.gpuUtilization)
        let inUse = dashboard.value(.gpuMemoryInUse)
        let allocated = dashboard.value(.gpuMemoryAllocated)
        let temperature = dashboard.value(.gpuTemperature)
        // The engine publishes a snapshot on every sample, empty when the accelerator
        // had nothing to report: that is what tells "not sampled yet" from "nothing readable".
        let phase: Phase = dashboard.snapshot(.gpu) == nil ? .collecting
            : utilization == nil && inUse == nil && allocated == nil && temperature == nil ? .unavailable
            : .live

        PaneScaffold { metrics in
            if phase == .live {
                VStack(spacing: Theme.Layout.gap) {
                    if let utilization {
                        utilizationCard(utilization, widthClass: metrics.widthClass)
                    }
                    if inUse != nil || allocated != nil {
                        GPUMemoryCard(inUse: inUse, allocated: allocated, accent: accent,
                                      compact: metrics.widthClass == .compact)
                    }
                    HistoryRangeChart(title: loc.pick("GPU utilization history", "Historique de la charge GPU"),
                                      metrics: [.gpuUtilization], formatValue: { PaneFormat.percent($0) })
                        .chartYScale(domain: 0...100)
                        .chartForegroundStyleScale(range: [accent])
                    if temperature != nil {
                        HistoryRangeChart(title: loc.pick("GPU temperature history", "Historique de la température GPU"),
                                          metrics: [.gpuTemperature], formatValue: { PaneFormat.celsius($0) })
                            .chartForegroundStyleScale(range: [accent])
                    }
                }
            } else {
                placeholder(phase)
                    .frame(maxWidth: .infinity, minHeight: max(0, metrics.height - 2 * Theme.Layout.margin))
                    .transition(.opacity)
            }
        }
        .sanoAnimation(Theme.Motion.outQuick, value: phase)
    }

    @ViewBuilder private func placeholder(_ phase: Phase) -> some View {
        if phase == .collecting {
            CollectingState(title: loc[.gpuEmptyTitle], message: loc[.gpuEmptyBody], systemImage: "cpu.fill")
        } else {
            // Present tense: also true for a single failed read, which shows until the next sample.
            ContentUnavailableView(
                loc.pick("No GPU statistics", "Aucune statistique GPU"),
                systemImage: "questionmark.square.dashed",
                description: Text(loc.pick(
                    "This Mac's graphics accelerator isn't reporting utilization or memory. The rest of Sano is unaffected.",
                    "Le processeur graphique de ce Mac ne communique ni son utilisation ni sa mémoire. Le reste de Sano n'est pas affecté.")))
        }
    }

    // MARK: Utilization hero

    /// One point per real GPU sample (the provider's own cadence, not the engine tick).
    private var utilizationSamples: [LiveLoadSample] {
        dashboard.recent(.gpu, within: LiveLoadChart.window).compactMap { snapshot in
            snapshot.value(.gpuUtilization).map { LiveLoadSample(id: snapshot.timestamp, parts: [$0]) }
        }
    }

    private func utilizationCard(_ utilization: Double, widthClass: PaneWidth) -> some View {
        ChartCard(title: loc[.gpuUtilizationHeader], accent: accent) {
            acceleratorName
        } content: {
            LiveLoadHero(
                compact: widthClass == .compact,
                chart: LiveLoadChart(
                    samples: utilizationSamples,
                    series: [.init(label: loc[.gpuUtilizationHeader], color: accent)],
                    lineColor: accent,
                    accessibilityTitle: loc.pick("GPU utilization, last 2 minutes",
                                                 "Utilisation du GPU, 2 dernières minutes"),
                    height: widthClass.value(compact: 160, regular: 220, wide: 260))
            ) {
                StatBlock(value: PaneFormat.decimal(utilization, fraction: 0), unit: "%")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loc[.gpuUtilizationHeader])
                    .accessibilityValue(PaneFormat.percent(utilization))
            } rows: {
                VStack(spacing: Theme.Space.m) {
                    if let renderer = dashboard.value(.gpuRendererUtil) {
                        utilizationRow(loc[.gpuRendererLabel], renderer)
                    }
                    if let tiler = dashboard.value(.gpuTilerUtil) {
                        utilizationRow(loc[.gpuTilerLabel], tiler)
                    }
                }
            }
        }
    }

    private func utilizationRow(_ label: String, _ percent: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ValueRow(label, value: PaneFormat.percent(percent))
            ThresholdBar(fraction: percent / 100, tint: accent, height: 6)
        }
    }

    /// The accelerator's registry name, as reported: it labels the thing being measured.
    @ViewBuilder private var acceleratorName: some View {
        if let name = dashboard.samples(.gpuUtilization).first?.labels["device"], !name.isEmpty {
            let title = loc.pick("Graphics accelerator", "Accélérateur graphique")
            Text(verbatim: name)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(loc.pick("Graphics accelerator: \(name)", "Accélérateur graphique : \(name)"))
                .accessibilityLabel(title)
                .accessibilityValue(name)
        }
    }
}

// MARK: - Graphics memory

/// In-use graphics memory as one figure, against what graphics has reserved when both
/// readings exist. Split on the same vertical edge as the hero above it.
private struct GPUMemoryCard: View {
    @Environment(\.localization) private var loc
    let inUse: Double?
    let allocated: Double?
    let accent: Color
    let compact: Bool

    /// "of 6.2 GB allocated": only when the bar has both of its readings.
    private var ofAllocated: String? {
        guard inUse != nil, let allocated, allocated > 0 else { return nil }
        let total = PaneFormat.memory(allocated)
        return loc.pick("of \(total) allocated", "sur \(total) alloués")
    }

    var body: some View {
        ChartCard(title: loc.pick("Graphics memory", "Mémoire graphique")) {
            let layout = compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.m))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.xl))
            layout {
                figure
                    .frame(width: compact ? nil : LiveLoadChart.readoutWidth, alignment: .leading)
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    if let inUse, let allocated, let ofAllocated {
                        // The figure's accessibility value already says "… of … allocated".
                        ThresholdBar(fraction: inUse / allocated, tint: accent, height: 8)
                        Text(ofAllocated)
                            .font(Theme.Typo.caption)
                            .monospacedDigit()
                            .foregroundStyle(Theme.Ink.secondary)
                            .accessibilityHidden(true)
                    }
                    #if arch(arm64)
                    // Only true of Apple silicon: an Intel Mac can have dedicated video memory.
                    Text(loc.pick(
                        "Apple silicon shares one pool of memory between the processor and graphics. “Allocated” is what graphics has reserved right now, not a fixed amount of video memory.",
                        "Sur une puce Apple, le processeur et le processeur graphique partagent la même mémoire. « Allouée » correspond à ce que le processeur graphique a réservé à cet instant, pas à une quantité fixe de mémoire vidéo."))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 560, alignment: .leading)
                    #endif
                }
            }
        }
    }

    /// In use when it is known, else what is allocated: one figure, never both.
    @ViewBuilder private var figure: some View {
        if let bytes = inUse ?? allocated {
            let parts = PaneFormat.memoryParts(bytes)
            StatBlock(value: parts.value, unit: parts.unit,
                      caption: loc[inUse != nil ? .gpuVRAMInUse : .gpuVRAMAllocated], size: .figure)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(inUse != nil
                    ? loc.pick("Graphics memory in use", "Mémoire graphique utilisée")
                    : loc.pick("Graphics memory allocated", "Mémoire graphique allouée"))
                .accessibilityValue([PaneFormat.memory(bytes), ofAllocated].compactMap { $0 }.joined(separator: " "))
        }
    }
}
