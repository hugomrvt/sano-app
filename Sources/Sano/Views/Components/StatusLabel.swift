import SwiftUI

/// A state as glyph plus word. The colour is on the glyph only: the word is in ink,
/// so the state never depends on colour and a "Normal" is not a green pill.
struct StatusLabel: View {
    /// `.inline` for table cells, ledger rows and card accessories; `.chip` for the
    /// one headline state of a tile (memory pressure, SMART, battery condition).
    enum Style { case inline, chip }

    @Environment(\.colorSchemeContrast) private var contrast
    private let text: String
    private let systemImage: String
    private let tint: Color
    private let style: Style
    private let emphasized: Bool

    /// - emphasized: primary ink for the state that deserves the eye (`.inline` only;
    ///   a chip is always primary).
    init(_ text: String, systemImage: String, tint: Color = Theme.Ink.tertiary,
         style: Style = .inline, emphasized: Bool = false) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
        self.style = style
        self.emphasized = emphasized
    }

    var body: some View {
        let chip = style == .chip
        Label {
            Text(text).foregroundStyle(chip || emphasized ? Theme.Ink.primary : Theme.Ink.secondary)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
        .font(chip ? Theme.Typo.callout : Theme.Typo.caption)
        .padding(.horizontal, chip ? Theme.Space.s : 0)
        .padding(.vertical, chip ? Theme.Space.xs : 0)
        .background {
            if chip {
                Capsule().fill(Theme.Surface.well)
                Capsule().strokeBorder(contrast == .increased ? Theme.Stroke.strong : Theme.Stroke.hairline)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
