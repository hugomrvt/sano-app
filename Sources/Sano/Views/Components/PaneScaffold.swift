import SwiftUI

/// Width class of a pane, from its content width. Boundaries are shared by every pane.
enum PaneWidth: Comparable, Sendable {
    case compact, regular, wide

    /// From the content width (`PaneMetrics.width`).
    init(_ contentWidth: CGFloat) {
        self = contentWidth >= Theme.Layout.wide ? .wide
            : contentWidth >= Theme.Layout.regular ? .regular
            : .compact
    }

    /// One value per class: `metrics.widthClass.value(compact: 160, regular: 220, wide: 260)`.
    func value<T>(compact: T, regular: T, wide: T) -> T {
        switch self {
        case .compact: compact
        case .regular: regular
        case .wide: wide
        }
    }
}

struct PaneMetrics: Equatable, Sendable {
    /// Content width: the detail column minus both margins, capped by the scaffold.
    let width: CGFloat
    /// Height of the detail viewport, margins included.
    let height: CGFloat

    var widthClass: PaneWidth { PaneWidth(width) }

    /// True when a fixed `secondaryWidth` column fits beside a primary region of at least `minPrimary`.
    func fitsSecondary(_ secondaryWidth: CGFloat = Theme.Layout.secondaryColumn,
                       minPrimary: CGFloat = Theme.Layout.minPrimary) -> Bool {
        width - Theme.Layout.gap - secondaryWidth >= minPrimary
    }
}

extension PaneMetrics {
    /// What the scaffold hands to a pane for a detail column of `size`. In an
    /// extension so the memberwise init stays, and out of the view so it can be checked.
    init(detail size: CGSize) {
        self.init(width: max(0, min(size.width - 2 * Theme.Layout.margin, Theme.Layout.maxContentWidth)),
                  height: size.height)
    }
}

/// Root of every pane: one margin, one gap, one content cap, centred. The pane gets
/// its content width and the viewport height, and owns no `GeometryReader`,
/// `ScrollView` or `maxWidth` of its own.
struct PaneScaffold<Content: View>: View {
    private let fillsHeightFrom: PaneWidth?
    private let content: (PaneMetrics) -> Content

    /// - fillsHeightFrom: from this class up the pane does not scroll and its content gets the
    ///   viewport height (a table that fills the window). `nil`: the pane always scrolls.
    /// There is no width argument: the cap is `Theme.Layout.maxContentWidth` for every pane.
    init(fillsHeightFrom: PaneWidth? = nil,
         @ViewBuilder content: @escaping (PaneMetrics) -> Content) {
        self.fillsHeightFrom = fillsHeightFrom
        self.content = content
    }

    var body: some View {
        GeometryReader { proxy in
            let metrics = PaneMetrics(detail: proxy.size)
            if let fillsHeightFrom, metrics.widthClass >= fillsHeightFrom {
                content(metrics)
                    .frame(width: metrics.width, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.vertical, Theme.Layout.margin)
                    .frame(maxWidth: .infinity)          // centres the block; the side margins are at least 20
            } else {
                ScrollView {
                    content(metrics)
                        .frame(width: metrics.width, alignment: .topLeading)
                        .padding(.vertical, Theme.Layout.margin)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// Primary region (flexible) and a fixed secondary column: side by side when the
/// primary keeps its minimum width, else stacked, primary first. Never animated.
struct PaneSplit<Primary: View, Secondary: View>: View {
    private let sideBySide: Bool
    private let secondaryWidth: CGFloat
    private let primary: Primary
    private let secondary: Secondary

    init(_ metrics: PaneMetrics,
         secondaryWidth: CGFloat = Theme.Layout.secondaryColumn,
         minPrimary: CGFloat = Theme.Layout.minPrimary,
         @ViewBuilder primary: () -> Primary,
         @ViewBuilder secondary: () -> Secondary) {
        sideBySide = metrics.fitsSecondary(secondaryWidth, minPrimary: minPrimary)
        self.secondaryWidth = secondaryWidth
        self.primary = primary()
        self.secondary = secondary()
    }

    var body: some View {
        // No `if` around a child: the same two views sit in an `AnyLayout` and the frames
        // switch through nil arguments, which keeps their identity (selection, focus,
        // scroll position, `@State`) across the switch.
        let layout = sideBySide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Layout.gap))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Layout.gap))
        layout {
            primary
                .frame(maxWidth: .infinity, alignment: .topLeading)
            secondary
                .frame(width: sideBySide ? secondaryWidth : nil, alignment: .topLeading)
                .frame(maxWidth: sideBySide ? nil : .infinity, alignment: .topLeading)
        }
    }
}
