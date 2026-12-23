import SwiftUI

/// Native macOS group box used for titled telemetry sections.
struct ChartCard<Content: View, Accessory: View>: View {
    private let title: String
    private let accent: Color?
    private let accessory: Accessory
    private let content: Content

    init(
        title: String,
        accent: Color? = nil,
        @ViewBuilder accessory: () -> Accessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.accent = accent
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        GroupBox {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            SectionHeader(title: title, dot: accent) { accessory }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// No-accessory overload: `ChartCard(title:) { … }`.
extension ChartCard where Accessory == EmptyView {
    init(title: String, accent: Color? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, accent: accent, accessory: { EmptyView() }, content: content)
    }
}
