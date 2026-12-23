import SwiftUI
import SanoCore

/// A native sidebar label with an optional live reading, count badge or availability
/// note. Selection, tinting, focus and disabled appearance are left to the sidebar `List`.
struct SidebarRow: View {
    @Environment(\.localization) private var loc

    let route: DetailRoute
    /// Live reading at the trailing edge (e.g. "23%"), so the sidebar doubles as a
    /// glanceable summary. It does not animate: nine numbers rolling at the edge of
    /// vision would be noise.
    var value: String? = nil
    /// What the value or the badge measures, e.g. "Write rate, all disks".
    var valueCaption: String? = nil
    /// Recent incidents (Alerts row). Zero draws nothing.
    var badge = 0
    var comingSoon = false

    var body: some View {
        // Not `.help("")`: a row with nothing to explain gets no tooltip at all. The
        // branch only flips when a first reading arrives or the incident count leaves
        // zero, and the row holds no state to lose.
        if let valueCaption { row.help(valueCaption) } else { row }
    }

    private var row: some View {
        HStack {
            Label(route.title(using: loc), systemImage: route.symbol)
                .lineLimit(1)

            Spacer()

            if comingSoon {
                Text(loc[.comingSoon])
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else if let value {
                Text(value)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .contentShape(Rectangle())
        .badge(badge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(route.title(using: loc))
        .accessibilityValue(spokenValue)
        .accessibilityHint(comingSoon ? loc[.comingSoon] : "")
    }

    private var spokenValue: String {
        if badge > 0 { return loc.pick("\(badge) recent incidents", "\(badge) incidents récents") }
        guard !comingSoon, let value else { return "" }
        return [valueCaption, value].compactMap { $0 }.joined(separator: ", ")
    }
}
