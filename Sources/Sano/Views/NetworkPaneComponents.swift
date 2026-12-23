import SwiftUI
import SanoCore
import AppKit

// MARK: - Live throughput

/// The pane's answer: the two live rates, summed over the listed interfaces, above
/// the mirror chart of the same sum. The figures are always the live reading; a
/// hovered sample is read in the chart's own footer.
struct NetworkPrimaryCard: View {
    @Environment(\.localization) private var loc
    let down: Double?
    let up: Double?
    let points: [MirrorRatePoint]
    let window: TimeInterval
    let chartHeight: CGFloat

    var body: some View {
        // No title dot: the tinted arrows beside the figures are the chart's two legend keys.
        ChartCard(title: loc.pick("Live throughput", "Débit en direct")) {
            Text(loc.pick("All interfaces", "Toutes les interfaces"))
                .font(Theme.Typo.callout)
                .foregroundStyle(Theme.Ink.secondary)
                .help(loc.pick("Sum of the interfaces listed below. Loopback and virtual links are not counted.",
                               "Somme des interfaces listées ci-dessous. La boucle locale et les liens virtuels ne sont pas comptés."))
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(alignment: .top, spacing: Theme.Space.xxl) {
                    NetworkDirectionStat(direction: .down, parts: down.map(PaneFormat.rateParts))
                    NetworkDirectionStat(direction: .up, parts: up.map(PaneFormat.rateParts))
                }
                MirrorRateChart(
                    points: points,
                    window: window,
                    aboveLabel: loc[.networkReceived],
                    belowLabel: loc[.networkSent],
                    aboveColor: NetworkDirection.down.tint,
                    belowColor: NetworkDirection.up.tint,
                    accessibilityTitle: loc.pick("Throughput, last \(Int(window)) seconds",
                                                 "Débit, \(Int(window)) dernières secondes"),
                    height: chartHeight
                )
                .equatable()
            }
        }
    }
}

/// Received or sent: the arrow, its series colour and its label, in one place.
private enum NetworkDirection {
    case down, up

    var symbol: String { self == .down ? "arrow.down" : "arrow.up" }
    var tint: Color { Theme.metricColor(self == .down ? .netDownBytesPerSec : .netUpBytesPerSec) }
    var labelKey: LocKey { self == .down ? .networkReceived : .networkSent }
}

/// Arrow and direction label over a `StatBlock`. The arrow carries the direction, so
/// it never rests on the colour; the figure is in ink.
private struct NetworkDirectionStat: View {
    @Environment(\.localization) private var loc
    let direction: NetworkDirection
    let parts: (value: String, unit: String)?
    var size: StatBlock.Size = .display

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: direction.symbol)
                    .font(Theme.Typo.caption2.weight(.bold))
                    .foregroundStyle(direction.tint)
                Text(loc[direction.labelKey])
                    .font(Theme.Typo.eyebrow)
                    .textCase(.uppercase)
                    .tracking(Theme.Tracking.eyebrow)
                    .foregroundStyle(Theme.Ink.secondary)
            }
            // No reading yet (the first sample carries totals only): the figure keeps its
            // place so nothing reflows a second later, and draws nothing in the meantime.
            // The first reading gets a fresh identity, so it appears rather than rolls up from "0".
            StatBlock(value: parts?.value ?? "0", unit: parts?.unit, animatesValue: parts != nil, size: size)
                .id(parts == nil)
                .opacity(parts == nil ? 0 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc[direction.labelKey])
        .accessibilityValue(parts.map { "\($0.value) \($0.unit)" } ?? loc[.collectingTitle])
    }
}

// MARK: - Session total

struct NetworkTotalsCard: View {
    @Environment(\.localization) private var loc
    let down: Double?
    let up: Double?

    var body: some View {
        ChartCard(title: loc.pick("Session total", "Cumul de la session")) {
            HStack(alignment: .top, spacing: Theme.Space.l) {
                NetworkDirectionStat(direction: .down, parts: down.map(PaneFormat.byteParts), size: .figure)
                    .frame(maxWidth: .infinity, alignment: .leading)
                NetworkDirectionStat(direction: .up, parts: up.map(PaneFormat.byteParts), size: .figure)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Fills the row's height when the tile sits beside the Wi-Fi tile.
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

// MARK: - Interfaces

/// One aligned row per interface: name, copyable address, live rates and, when there
/// is room, the totals. Interfaces that never carried anything are folded away.
struct NetworkInterfacesCard: View {
    @Environment(\.localization) private var loc
    let readings: [InterfaceReading]
    let showsTotals: Bool

    @State private var showsUnused = false

    /// Six columns do not get better past this width: the name would drift away from
    /// its figures.
    private static let maxGridWidth: CGFloat = 720
    /// Wide enough for "999 KB/s" and "99.9 GB", so a column does not breathe as values change.
    private static let rateWidth: CGFloat = 88
    private static let totalWidth: CGFloat = 72

    var body: some View {
        // No address and nothing ever carried. Totals only grow, so an interface
        // leaves this set once and never comes back to it.
        let unused = readings.filter { $0.ip == nil && ($0.downTotal ?? 0) == 0 && ($0.upTotal ?? 0) == 0 }
        let shown = showsUnused ? readings : readings.filter { reading in !unused.contains { $0.id == reading.id } }

        ChartCard(title: loc.pick("Interfaces", "Interfaces")) {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Grid(alignment: .leadingFirstTextBaseline,
                     horizontalSpacing: Theme.Space.l, verticalSpacing: Theme.Space.s) {
                    GridRow {
                        Text(loc.pick("Interface", "Interface"))
                        Text(loc.pick("Address", "Adresse"))
                        Text(loc.pick("Down", "Descendant")).gridColumnAlignment(.trailing)
                        Text(loc.pick("Up", "Montant")).gridColumnAlignment(.trailing)
                        if showsTotals {
                            Text(loc[.networkReceived]).gridColumnAlignment(.trailing)
                            Text(loc[.networkSent]).gridColumnAlignment(.trailing)
                        }
                    }
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .accessibilityHidden(true)

                    ForEach(shown) { reading in
                        Divider()
                        row(reading)
                    }
                }
                .frame(maxWidth: Self.maxGridWidth, alignment: .leading)

                if !unused.isEmpty {
                    Button(unusedTitle(unused.count)) { showsUnused.toggle() }
                        .buttonStyle(.link)
                }
            }
            .sanoAnimation(Theme.Motion.outQuick, value: showsUnused)
        }
    }

    private func row(_ reading: InterfaceReading) -> some View {
        GridRow {
            // The one flexible cell: the name takes the slack, the figures stay together.
            Text(reading.id)
                .font(Theme.Typo.body.weight(.medium))
                .foregroundStyle(Theme.Ink.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let ip = reading.ip {
                NetworkAddressButton(ip: ip)
            } else {
                emptyCell
            }
            cell(reading.down.map(PaneFormat.rate), direction: .down, width: Self.rateWidth,
                 label: "\(reading.id), \(loc.pick("down", "descendant"))")
            cell(reading.up.map(PaneFormat.rate), direction: .up, width: Self.rateWidth,
                 label: "\(reading.id), \(loc.pick("up", "montant"))")
            if showsTotals {
                cell(reading.downTotal.map(PaneFormat.bytes), direction: nil, width: Self.totalWidth,
                     label: "\(reading.id), \(loc[.networkReceived])")
                cell(reading.upTotal.map(PaneFormat.bytes), direction: nil, width: Self.totalWidth,
                     label: "\(reading.id), \(loc[.networkSent])")
            }
        }
    }

    /// A figure cell, or an empty one when the reading is missing: never a dash, never a zero.
    @ViewBuilder
    private func cell(_ text: String?, direction: NetworkDirection?, width: CGFloat, label: String) -> some View {
        if let text {
            HStack(spacing: Theme.Space.xs) {
                if let direction {
                    Image(systemName: direction.symbol)
                        .font(Theme.Typo.caption2.weight(.bold))
                        .foregroundStyle(direction.tint)
                }
                Text(text)
                    .font(Theme.Typo.callout)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
            }
            .frame(minWidth: width, alignment: .trailing)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(text)
        } else {
            emptyCell
        }
    }

    private var emptyCell: some View {
        Color.clear
            .gridCellUnsizedAxes([.horizontal, .vertical])
            .accessibilityHidden(true)
    }

    private func unusedTitle(_ count: Int) -> String {
        if showsUnused { return loc.pick("Hide unused interfaces", "Masquer les interfaces inutilisées") }
        return count == 1
            ? loc.pick("Show 1 unused interface", "Afficher 1 interface inutilisée")
            : loc.pick("Show \(count) unused interfaces", "Afficher \(count) interfaces inutilisées")
    }
}

// MARK: - Copyable address

/// The interface's IPv4 address as a native button: click copies it, and the glyph
/// confirms for a moment.
private struct NetworkAddressButton: View {
    @Environment(\.localization) private var loc
    let ip: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ip, forType: .string)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                copied = false
            }
        } label: {
            Label(ip, systemImage: copied ? "checkmark" : "doc.on.doc")
                .labelStyle(.titleAndIcon)
                .monospacedDigit()
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .sanoAnimation(Theme.Motion.outQuick, value: copied)
        .help(copied ? loc.pick("Address copied", "Adresse copiée")
                     : loc.pick("Copy IP address", "Copier l’adresse IP"))
        .accessibilityLabel(loc.pick("Copy IP address", "Copier l’adresse IP"))
        .accessibilityValue(copied ? loc.pick("Address copied", "Adresse copiée") : ip)
    }
}
