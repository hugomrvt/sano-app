import SwiftUI

/// The pane's filter field: ⌘F focuses it, Esc or the clear button empties it.
/// One per pane (two would fight over ⌘F). Filtering is the caller's.
struct PaneFilterField: View {
    @Environment(\.localization) private var loc
    @FocusState private var focused: Bool
    @Binding private var text: String
    private let prompt: String
    private let help: String?

    init(text: Binding<String>, prompt: String, help: String? = nil) {
        _text = text
        self.prompt = prompt
        self.help = help
    }

    var body: some View {
        TextField(prompt, text: $text)
            .textFieldStyle(.roundedBorder)
            .focused($focused)
            .onExitCommand { text = "" }
            // ponytail: the clear button sits over the field's trailing edge, so a query
            // longer than the field runs under it. Reserve the space if queries get long.
            .overlay(alignment: .trailing) {
                if !text.isEmpty {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .padding(.trailing, Theme.Space.xs)
                        .help(loc.pick("Clear filter", "Effacer le filtre"))
                        .accessibilityLabel(loc.pick("Clear filter", "Effacer le filtre"))
                }
            }
            .frame(minWidth: 120, idealWidth: 180, maxWidth: 220)
            .help(help ?? prompt)
            // A key equivalent needs a button in the view tree; this one is never seen.
            .background {
                Button("") { focused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }
}
