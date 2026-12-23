import SwiftUI

/// Status line at the top of a pane: what is shown and how fresh it is. Not a title
/// (the window toolbar has it) and not a description of the pane. Renders nothing
/// when there is no status and no trailing accessory, so the first tile starts at
/// the top margin.
struct PaneHeader<Trailing: View>: View {
    private let status: String?
    private let trailing: Trailing

    init(status: String?, @ViewBuilder trailing: () -> Trailing) {
        self.status = status
        self.trailing = trailing()
    }

    var body: some View {
        let text = status.flatMap { $0.isEmpty ? nil : $0 }
        if text != nil || Trailing.self != EmptyView.self {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                if let text {
                    Text(text)
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Ink.secondary)
                        .monospacedDigit()
                        .lineLimit(2)
                }
                Spacer(minLength: Theme.Space.s)
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension PaneHeader where Trailing == EmptyView {
    init(status: String?) {
        self.init(status: status) { EmptyView() }
    }
}

extension View {
    /// Adds the pane's Refresh command to the window toolbar, with ⌘R.
    func paneRefresh(_ title: String, help: String, isBusy: Bool = false,
                     action: @escaping () -> Void) -> some View {
        modifier(PaneRefresh(title: title, help: help, isBusy: isBusy, action: action))
    }
}

private struct PaneRefresh: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presses = 0
    let title: String
    let help: String
    let isBusy: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    // The count is gated, not the effect's value: a value that depended on
                    // the setting would bounce once when Reduce Motion itself is toggled.
                    if !reduceMotion { presses += 1 }
                    action()
                } label: {
                    // One-shot bounce: the press feedback of a command whose result may be
                    // invisible (a re-read that returns the same values).
                    Label(title, systemImage: "arrow.clockwise")
                        .symbolEffect(.bounce, value: presses)
                }
                .keyboardShortcut("r", modifiers: .command)
                .help(help)
                .disabled(isBusy)
            }
        }
    }
}
