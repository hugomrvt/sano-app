import SwiftUI

/// Horizontal proportional bar (CPU user/system/idle split, memory breakdown…).
/// Slice widths are scaled to the running total so the bar always fills its width.
struct SegmentedBar: View {
    /// One coloured slice. `value` is in the caller's own unit (only the ratio
    /// between slices matters); `label` is optional legend text.
    struct Segment: Identifiable {
        let id = UUID()
        let value: Double
        let color: Color
        var label: String?

        init(value: Double, color: Color, label: String? = nil) {
            self.value = value
            self.color = color
            self.label = label
        }
    }

    let segments: [Segment]
    var height: CGFloat = 12
    var animates: Bool = false

    @Environment(\.colorSchemeContrast) private var contrast

    private var total: Double {
        max(segments.reduce(0) { $0 + max($1.value, 0) }, 0.0001)
    }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                // By offset: `Segment.id` is a fresh UUID on every render, so keyed on it
                // each slice was a new view and its width could not interpolate.
                ForEach(Array(segments.enumerated()), id: \.offset) { _, seg in
                    seg.color
                        .frame(width: max(0, geo.size.width * CGFloat(max(seg.value, 0) / total)))
                }
            }
            .frame(height: height)
            .clipShape(.rect(cornerRadius: height / 2))
            // Makes a quaternary slice ("Available") visible under Increase Contrast.
            .overlay { if contrast == .increased { Capsule().strokeBorder(Theme.Stroke.strong) } }
        }
        .frame(height: height)
        .sanoAnimation(animates ? Theme.Motion.outQuick : nil, value: segments.map(\.value))
    }
}
