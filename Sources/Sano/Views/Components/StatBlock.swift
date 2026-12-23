import SwiftUI

/// Direction of a delta, carrying its formatted magnitude for `.up`/`.down`.
enum Trend: Equatable {
    case up(String)
    case down(String)
    case flat
}

/// Small pill summarising a delta: a direction glyph plus its signed magnitude.
/// Neutral on purpose: "up" is good for a battery and bad for a temperature, so
/// the arrow and the number carry the direction, not a status colour.
struct TrendBadge: View {
    let trend: Trend

    var body: some View {
        let symbol: String
        let text: String?
        switch trend {
        case .up(let s):   symbol = "arrow.up.right";   text = s
        case .down(let s): symbol = "arrow.down.right"; text = s
        case .flat:        symbol = "minus";            text = nil
        }
        return HStack(spacing: 2) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            if let text {
                Text(text).font(Theme.Typo.caption2).monospacedDigit()
            }
        }
        .foregroundStyle(Theme.Ink.secondary)
        .padding(.horizontal, Theme.Space.xs)
        .padding(.vertical, 2)
        .background(Theme.Surface.well, in: .capsule)
    }
}

/// Hero figure: a large rounded numeral with a demoted unit and an optional uppercase
/// caption. The digits roll on change only (never on a clock) and not at all under
/// Reduce Motion.
struct StatBlock: View {
    /// 40 pt figure with a 24 pt unit (the pane's answer), or 30 pt with 17 pt (a second tile).
    enum Size { case display, figure }

    let value: String
    var unit: String? = nil
    var caption: String? = nil
    var valueColor: Color = Theme.Ink.primary
    var animatesValue: Bool = true
    var size: Size = .display

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.xs) {
                Text(value)
                    .font(size == .display ? Theme.Typo.display : Theme.Typo.figure)
                    .tracking(size == .display ? Theme.Tracking.display : 0)
                    .monospacedDigit()
                    .foregroundStyle(valueColor)
                    .contentTransition(animatesValue ? .numericText() : .identity)
                    // Without an animation in the transaction the content transition never plays.
                    .sanoAnimation(animatesValue ? Theme.Motion.value : nil, value: value)
                if let unit {
                    Text(unit)
                        .font(.system(size: size == .display ? 24 : 17, weight: .regular, design: .rounded))
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }
            if let caption {
                Text(caption)
                    .font(Theme.Typo.caption)
                    .textCase(.uppercase)
                    .tracking(Theme.Tracking.label)
                    .foregroundStyle(Theme.Ink.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
