import SwiftUI

/// Ring gauge in the Apple widget idiom: a faint full track, a rounded progress arc
/// starting at 12 o'clock, and the value in SF Rounded at the centre.
struct RadialGauge: View {
    let value: Double
    let range: ClosedRange<Double>
    let centerLabel: String
    var tint: Color
    var size: CGFloat = Theme.Gauge.size
    /// Small unit or caption under the value (e.g. "%", "GB").
    var caption: String? = nil
    var animatesValue = true

    @Environment(\.colorSchemeContrast) private var contrast

    private var fraction: Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        return min(max((value - range.lowerBound) / span, 0), 1)
    }

    private var lineWidth: CGFloat { max(6, size * 0.107) }

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.2), lineWidth: lineWidth)
            if contrast == .increased {
                // A 20 % tint disappears under Increase Contrast: outline the track.
                Circle().strokeBorder(Theme.Stroke.strong, lineWidth: 1).padding(-lineWidth / 2)
                Circle().strokeBorder(Theme.Stroke.strong, lineWidth: 1).padding(lineWidth / 2)
            }
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .sanoAnimation(animatesValue ? Theme.Motion.value : nil, value: fraction)
            VStack(spacing: 1) {
                // Same token as the arc, so numeral and arc land on the same frame.
                Text(centerLabel)
                    .font(.system(size: min(size * 0.25, 26), weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(animatesValue ? .numericText() : .identity)
                    .sanoAnimation(animatesValue ? Theme.Motion.value : nil, value: centerLabel)
                if let caption {
                    Text(caption)
                        .font(.system(size: max(10, size * 0.125), weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, lineWidth + 4)
        }
        .padding(lineWidth / 2)
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityValue([centerLabel, caption].compactMap { $0 }.joined(separator: " "))
    }
}
