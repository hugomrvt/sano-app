import SwiftUI

/// One label/value pair. Capped at `Theme.Layout.rowMaxWidth` so label and value are
/// never a card's width apart; put rows in a fixed column or an adaptive grid.
/// A row whose reading is nil is not built (the caller's `if let`).
struct ValueRow: View {
    private let label: String
    private let value: String
    private let detail: String?
    private let symbol: String?
    private let symbolTint: Color
    private let symbolLabel: String?

    /// - symbol: optional marker before the label (a legend dot is `"circle.fill"`).
    /// - symbolLabel: what the marker means, for VoiceOver; nil hides the marker.
    init(_ label: String, value: String, detail: String? = nil,
         symbol: String? = nil, symbolTint: Color = Theme.Ink.tertiary, symbolLabel: String? = nil) {
        self.label = label
        self.value = value
        self.detail = detail
        self.symbol = symbol
        self.symbolTint = symbolTint
        self.symbolLabel = symbolLabel
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            if let symbol {
                Image(systemName: symbol)
                    .font(Theme.Typo.caption2)
                    .foregroundStyle(symbolTint)
                    .accessibilityLabel(symbolLabel ?? "")
                    .accessibilityHidden(symbolLabel == nil)
            }
            Text(label)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.Ink.secondary)
            Spacer(minLength: Theme.Space.m)
            Text(value)
                .font(Theme.Typo.body)
                .foregroundStyle(Theme.Ink.primary)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
            if let detail {
                Text(detail)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
            }
        }
        .frame(maxWidth: Theme.Layout.rowMaxWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
