import SwiftUI
import SanoCore

// MARK: - Security signals

/// The posture summary, worst first. Only as many rows as leave the table its height;
/// the rest is one click away in a popover.
struct SecuritySignalsCard: View {
    @Environment(\.localization) private var loc
    let signals: [SecuritySignal]
    let width: PaneWidth
    /// A short pane: one line of rows, details clipped to two lines.
    let short: Bool

    @State private var showsAll = false

    var body: some View {
        // Worst first: `NetSignalSeverity` is `Comparable`, so critical > warning > info.
        let ordered = signals.sorted { $0.severity > $1.severity }
        // Informational signals are listed, never counted as something to review.
        let toReview = ordered.filter { $0.severity >= .warning }
        let columns = width.value(compact: 1, regular: 2, wide: 3)
        let cap = columns * (short ? 1 : 2)

        // No title dot: this tile has no series.
        ChartCard(title: loc[.connectionsSectionSignals]) {
            if let worst = toReview.first {
                StatusLabel(loc.pick("\(toReview.count) to review", "\(toReview.count) à examiner"),
                            systemImage: connectionsSeverityIcon(worst.severity),
                            tint: connectionsSeverityColor(worst.severity))
            }
        } content: {
            if ordered.isEmpty {
                StatusLabel(loc[.connectionsSignalsEmpty], systemImage: "checkmark.shield",
                            tint: Theme.Semantic.ok)
            } else {
                VStack(alignment: .leading, spacing: Theme.Space.m) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.l, alignment: .topLeading),
                                       count: columns),
                        alignment: .leading, spacing: Theme.Space.m
                    ) {
                        ForEach(ordered.prefix(cap)) { signal in
                            ConnectionsSignalRow(signal: signal, detailLineLimit: short ? 2 : nil)
                        }
                    }
                    if ordered.count > cap || short {
                        Button(loc.pick("Show all (\(ordered.count))", "Tout afficher (\(ordered.count))")) {
                            showsAll = true
                        }
                        .buttonStyle(.link)
                        .popover(isPresented: $showsAll, arrowEdge: .bottom) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: Theme.Space.m) {
                                    ForEach(ordered) { ConnectionsSignalRow(signal: $0) }
                                }
                                .padding(Theme.Space.l)
                            }
                            .frame(width: 420)
                            .frame(maxHeight: 480)
                        }
                    }
                }
            }
        }
        // A scan that changes the signals resizes the tile; keyed on the titles, since
        // the ids are new on every scan.
        .sanoAnimation(Theme.Motion.outQuick, value: ordered.map(\.title))
    }
}

/// Severity glyph (its shape says the level), title, detail.
private struct ConnectionsSignalRow: View {
    @Environment(\.localization) private var loc
    let signal: SecuritySignal
    /// Nil shows the whole detail; a limit keeps the full text in the tooltip.
    var detailLineLimit: Int? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Image(systemName: connectionsSeverityIcon(signal.severity))
                .font(Theme.Typo.body.weight(.semibold))
                .foregroundStyle(connectionsSeverityColor(signal.severity))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(signal.title)
                    .font(Theme.Typo.body.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                Text(signal.detail)
                    .font(Theme.Typo.callout)
                    .foregroundStyle(Theme.Ink.secondary)
                    .lineLimit(detailLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(detailLineLimit == nil ? "" : signal.detail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        // The glyph is hidden, so the level is said in words.
        .accessibilityValue(severityWord)
    }

    private var severityWord: String {
        switch signal.severity {
        case .info:     loc.pick("Information", "Information")
        case .warning:  loc.pick("Warning", "Avertissement")
        case .critical: loc.pick("Critical", "Critique")
        }
    }
}

private func connectionsSeverityIcon(_ severity: NetSignalSeverity) -> String {
    switch severity {
    case .info:     "info.circle.fill"
    case .warning:  "exclamationmark.triangle.fill"
    case .critical: "exclamationmark.octagon.fill"
    }
}

private func connectionsSeverityColor(_ severity: NetSignalSeverity) -> Color {
    switch severity {
    case .info:     Theme.Semantic.info
    case .warning:  Theme.Semantic.warn
    case .critical: Theme.Semantic.danger
    }
}

// MARK: - Footnote

/// Pinned under the table on every section: the last action's result, when there is
/// one, and the limit of what Sano can see without elevated privileges.
struct ConnectionsFootnote: View {
    @Environment(\.localization) private var loc
    let notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if let notice {
                Text(notice)
                    .foregroundStyle(Theme.Ink.primary)
            }
            Label(loc[.connectionsNoRootNote], systemImage: "info.circle")
                .foregroundStyle(Theme.Ink.secondary)
        }
        .font(Theme.Typo.caption)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
