import SwiftUI
import SanoCore

/// A shared, time-aware status so an old sample never stays labelled as live.
struct TelemetryStatusView: View {
    @Environment(\.localization) private var loc

    let lastTick: Date?
    var showsTimestamp = false
    var compact = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let freshness = TelemetryFreshness(lastTick: lastTick, now: context.date)
            HStack(spacing: Theme.Space.xs) {
                Circle()
                    .fill(color(for: freshness))
                    .frame(width: compact ? 6 : 7, height: compact ? 6 : 7)
                Text(label(for: freshness))
                    .font(compact ? Theme.Typo.caption2 : Theme.Typo.caption)
                    .monospacedDigit()
                    // Secondary, not tertiary: this sits on the popover material.
                    .foregroundStyle(Theme.Ink.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loc.pick("Data status", "État des données"))
            .accessibilityValue(label(for: freshness))
        }
    }

    private func color(for freshness: TelemetryFreshness) -> Color {
        switch freshness {
        case .collecting: Theme.Ink.quaternary
        case .live: Theme.Semantic.ok
        case .stale: Theme.Semantic.warn
        }
    }

    private func label(for freshness: TelemetryFreshness) -> String {
        switch freshness {
        case .collecting:
            return loc[.collectingTitle]
        case .live:
            guard showsTimestamp, let lastTick else {
                return loc.language == .fr ? "En direct" : "Live"
            }
            let time = lastTick.formatted(
                Date.FormatStyle(date: .omitted, time: .shortened).locale(loc.locale)
            )
            return loc.language == .fr ? "À jour, \(time)" : "Live, \(time)"
        case .stale:
            return loc.language == .fr ? "Données en pause" : "Data paused"
        }
    }
}
