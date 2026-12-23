import SwiftUI

/// Whole-pane placeholder shown while a live module has not yet produced its first
/// non-empty snapshot. Per the empty-data rule this replaces fabricated zeros; the
/// optional `liveStrip` slot can surface whatever REAL current values already exist.
///
/// Intentionally static — no shimmer / spinner / repeatForever — so it stays inside
/// the CPU budget. Live values replace it on the first capture tick (~1 s).
struct CollectingState<Strip: View>: View {
    // No default title: the usual one is `loc[.collectingTitle]`, and a literal here
    // would be in one language only.
    let title: String
    let message: String
    var systemImage: String = "hourglass"
    private let liveStrip: Strip

    init(
        title: String,
        message: String,
        systemImage: String = "hourglass",
        @ViewBuilder liveStrip: () -> Strip
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.liveStrip = liveStrip()
    }

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                Text(message)
                    .foregroundStyle(Theme.Ink.secondary)
            }
            liveStrip
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// No-strip overload: `CollectingState(title:message:)`.
extension CollectingState where Strip == EmptyView {
    init(title: String, message: String, systemImage: String = "hourglass") {
        self.init(title: title, message: message, systemImage: systemImage) { EmptyView() }
    }
}
