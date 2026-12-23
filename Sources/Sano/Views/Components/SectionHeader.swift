import SwiftUI

/// Native section title with an optional telemetry colour and trailing control.
struct SectionHeader<Accessory: View>: View {
    private let title: String
    private let dot: Color?
    private let accessory: Accessory

    init(title: String, dot: Color? = nil, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.dot = dot
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Theme.Space.s)
            accessory
        }
    }
}

extension SectionHeader where Accessory == EmptyView {
    init(title: String, dot: Color? = nil) {
        self.init(title: title, dot: dot) { EmptyView() }
    }
}
