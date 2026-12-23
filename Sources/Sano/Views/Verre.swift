import SwiftUI

// The "Verre" look: glass belongs to the navigation layer (sidebar, toolbar, popovers —
// macOS draws those), content sits in translucent grey tiles with continuous corners.
// Everything here is static styling: no timers, no per-frame work.

// MARK: - Content card

/// Applied once at the window root, so every `GroupBox` / `ChartCard` in the app
/// renders as a Verre tile.
struct VerreCardStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        VerreCard(label: configuration.label, content: configuration.content)
    }
}

extension GroupBoxStyle where Self == VerreCardStyle {
    static var verre: VerreCardStyle { VerreCardStyle() }
}

private struct VerreCard<Label: View, Content: View>: View {
    let label: Label
    let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            label
            content
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.vertical, 14)
        .verreTile(radius: Theme.Radius.card)
    }
}

extension View {
    /// Translucent tile background. Outlined under Increase Contrast and opaque under
    /// Reduce Transparency without the caller reading either setting; `outlined`
    /// forces the border.
    func verreTile(radius: CGFloat, fill: Color = Theme.Surface.card, outlined: Bool = false) -> some View {
        modifier(VerreTile(radius: radius, fill: fill, outlined: outlined))
    }

    /// The one table-in-tile treatment.
    func verreTable() -> some View {
        tableStyle(.inset(alternatesRowBackgrounds: true))
            .scrollContentBackground(.hidden)
            // Also the fallback: a `Table` that keeps its own background on macOS 14
            // is still one rounded surface.
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
    }
}

private struct VerreTile: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat
    let fill: Color
    let outlined: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(fill, in: shape)
            // The window colour under the translucent fill keeps the tile's tone.
            // The control background would not: it is darker than the window in dark mode.
            .background(reduceTransparency ? Theme.Surface.base : .clear, in: shape)
            .overlay { if outlined || contrast == .increased { shape.strokeBorder(Theme.Stroke.strong) } }
    }
}

// MARK: - Window backdrop

/// Soft accent glow behind the sidebar, so the system glass has colour to refract.
/// Flat window colour under Reduce Transparency.
struct VerreBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Theme.Surface.base
            if !reduceTransparency {
                RadialGradient(colors: [Color.accentColor.opacity(0.26), .clear],
                               center: UnitPoint(x: 0.08, y: 0.2), startRadius: 0, endRadius: 340)
                RadialGradient(colors: [Color.purple.opacity(0.18), .clear],
                               center: UnitPoint(x: 0.12, y: 0.82), startRadius: 0, endRadius: 300)
            }
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// Installs `VerreBackdrop` as the window background.
    @ViewBuilder
    func verreWindowBackdrop() -> some View {
        if #available(macOS 15.0, *) {
            containerBackground(for: .window) { VerreBackdrop() }
        } else {
            background(VerreBackdrop())
        }
    }
}

// MARK: - Press feedback

/// Tile button: responds on press (scale + stronger fill), like a Home Screen widget.
struct VerreTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        VerreTilePress(isPressed: configuration.isPressed, label: configuration.label)
    }
}

private struct VerreTilePress<Label: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    let isPressed: Bool
    let label: Label

    var body: some View {
        label
            .verreTile(radius: Theme.Radius.widget,
                       fill: hovering || isPressed ? Theme.Surface.cardHover : Theme.Surface.card)
            // The keyboard focus ring follows the tile, not its bounding box.
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: Theme.Radius.widget, style: .continuous))
            .scaleEffect(isPressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: Theme.Motion.micro), value: isPressed)
            .onHover { hovering = $0 }
    }
}

/// Hover and press feedback for a clickable row inside a tile or on a popover material.
/// The highlight reaches 8 pt into the surrounding padding on each side, so the row's
/// text stays aligned with the tile's other content, like a list row on macOS.
struct VerreRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        VerreRowPress(isPressed: configuration.isPressed, label: configuration.label)
    }
}

private struct VerreRowPress<Label: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false
    let isPressed: Bool
    let label: Label

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
        let highlighted = isPressed || (hovering && isEnabled)
        label
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The row is built in the highlight's frame and pulled back at the end, so the
            // fill, the focus ring, the hit area and the hover area are one shape while the
            // text stays aligned with the tile's other content.
            .padding(.horizontal, Theme.Space.s)
            .background {
                shape
                    .fill(isPressed ? Theme.Surface.cardHover : highlighted ? Theme.Surface.well : .clear)
                    .overlay { if highlighted && contrast == .increased { shape.strokeBorder(Theme.Stroke.strong) } }
            }
            // The whole row is the target, empty space included.
            .contentShape([.interaction, .focusEffect], shape)
            // Pointer-down is tracked (no animation); only the release eases.
            .animation(reduceMotion || isPressed ? nil : .easeOut(duration: Theme.Motion.micro), value: isPressed)
            .onHover { hovering = $0 }
            .padding(.horizontal, -Theme.Space.s)
    }
}
