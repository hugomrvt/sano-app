import SwiftUI
import SanoCore

/// Sano measuring its own footprint and showing it, held against its budget of
/// 1.5 % of one core.
///
/// Reads `SelfMetricsProvider`'s output through `DashboardModel`: `.selfCPU` (% of one
/// core, as `top` counts it) and `.selfResidentBytes`. Nothing else is emitted about
/// Sano itself, so nothing else is shown.
struct SelfUsageCard: View {
    @Environment(\.localization) private var loc

    let model: DashboardModel

    /// Highest stored one-minute maximum of `.selfCPU` over the last 24 hours;
    /// nil when the store has no history yet.
    @State private var peak24h: Double?

    private let budgetPercent: Double = 1.5

    private var cpuPercent: Double? { model.value(.selfCPU) }
    private var residentBytes: Double? { model.value(.selfResidentBytes) }

    var body: some View {
        let cpu = cpuPercent
        let memory = residentBytes
        ChartCard(title: loc[.selfPerfHeader]) {
            // No verdict before a real reading.
            if let cpu {
                let within = cpu <= budgetPercent
                StatusLabel(within ? loc[.selfPerfWithinBudget] : loc[.selfPerfOverBudget],
                            systemImage: within ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            tint: within ? Theme.Semantic.ok : Theme.Semantic.warn,
                            emphasized: !within)
                    .contentTransition(.symbolEffect(.replace))
                    .sanoAnimation(Theme.Motion.outQuick, value: within)
            }
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if cpu == nil && memory == nil {
                    emptyState
                } else {
                    figures(cpu: cpu, memory: memory)
                    if let cpu { budget(cpu) }
                    Text(loc[.selfPerfTransparency])
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 560, alignment: .leading)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)   // equal height with the thermal tile
        }
        .task {
            let now = Date.now
            peak24h = await model.series(.selfCPU, range: now.addingTimeInterval(-86_400)...now)
                .map(\.max).max()
        }
    }

    // MARK: Sections

    /// A figure without a reading is left out, never shown as a dash or a zero.
    private func figures(cpu: Double?, memory: Double?) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.xl) {
            if let cpu {
                figure(loc[.selfPerfCPU], PaneFormat.percent(cpu, fraction: 2))
            }
            // The live reading is inside the 24 hours too, and may not be stored yet.
            if let peak24h {
                let peak = max(peak24h, cpu ?? peak24h)
                figure(loc.pick("24 h peak", "Pic sur 24 h"), PaneFormat.percent(peak, fraction: 2),
                       overBudget: peak > budgetPercent)
            }
            if let memory {
                figure(loc[.selfPerfMemory], PaneFormat.memory(memory))
            }
        }
    }

    private func figure(_ label: String, _ value: String, overBudget: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(label.uppercased(with: loc.locale))
                .font(Theme.Typo.eyebrow)
                .tracking(Theme.Tracking.eyebrow)
                .foregroundStyle(Theme.Ink.secondary)
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                if overBudget {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Semantic.warn)
                }
                Text(value)
                    .font(Theme.Typo.metric)
                    .foregroundStyle(Theme.Ink.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .contentTransition(.numericText())
                    .sanoAnimation(Theme.Motion.value, value: value)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(overBudget ? "\(value), \(loc[.selfPerfOverBudget])" : value)
    }

    private func budget(_ cpu: Double) -> some View {
        let within = cpu <= budgetPercent
        let share = PaneFormat.percent(cpu, fraction: 2)
        let limit = PaneFormat.percent(budgetPercent, fraction: 1)
        // Composed here: the deck's `.selfPerfBudget` format reads "% C" as a conversion.
        let sentence = loc.pick("\(share) of the \(limit) budget", "\(share) du budget de \(limit)")
        return VStack(alignment: .leading, spacing: Theme.Space.s) {
            ThresholdBar(fraction: cpu / budgetPercent,
                         tint: within ? Theme.Semantic.ok : Theme.Semantic.warn, height: 6)
                .frame(maxWidth: Theme.Layout.rowMaxWidth)
            Text(sentence)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc[.selfPerfBudgetLabel])
        .accessibilityValue(sentence)
    }

    /// Shown until the first self-measurement arrives (about 2 s).
    private var emptyState: some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: "hourglass")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.Ink.tertiary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(loc[.selfPerfEmptyTitle])
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.Ink.secondary)
                Text(loc[.selfPerfEmptyBody])
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Theme.Space.s)
    }
}
