import SwiftUI

/// Horizontal fill bar with an optional threshold marker (e.g. a hairline danger
/// line at 85 °C). `fraction` and `marker` are both normalised 0…1 positions.
struct ThresholdBar: View {
    let fraction: Double
    var tint: Color
    var marker: Double? = nil
    var height: CGFloat = 6

    @Environment(\.colorSchemeContrast) private var contrast

    private var clampedFraction: Double { min(max(fraction, 0), 1) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.Surface.well)
                    // A quaternary fill disappears under Increase Contrast.
                    .overlay { if contrast == .increased { Capsule().strokeBorder(Theme.Stroke.strong) } }

                Capsule()
                    .fill(tint)
                    .frame(width: max(0, geo.size.width * clampedFraction))
                    .sanoAnimation(Theme.Motion.outQuick, value: clampedFraction)

                if let marker {
                    let x = geo.size.width * min(max(marker, 0), 1)
                    Rectangle()
                        .fill(Theme.Semantic.danger)
                        .frame(width: 1.5, height: height + 4)
                        .position(x: x, y: geo.size.height / 2)
                }
            }
        }
        .frame(height: height)
    }
}
