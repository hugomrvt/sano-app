import SwiftUI
import SanoCore

/// Timeline notes: add one at the pinned time (or now), list the notes in range, pin
/// the chart at a note, delete one. The draft text and the pin belong to the pane,
/// so a resize across the column threshold loses neither.
struct AnalyticsNotesCard: View {
    @Environment(\.localization) private var loc

    let annotations: [TimelineAnnotation]
    /// Span of the window on screen: picks clock time or date and time.
    let span: TimeInterval
    @Binding var text: String
    @Binding var pinned: Date?
    let onAdd: () -> Void
    let onDelete: (TimelineAnnotation) -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(spacing: Theme.Space.s) {
                    TextField(prompt, text: $text)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button(loc.pick("Add", "Ajouter"), action: add)
                        .disabled(draft.isEmpty)
                }

                if let pinned {
                    HStack(spacing: Theme.Space.xs) {
                        Label(loc.pick("Pinned at \(stamp(pinned))", "Épinglé à \(stamp(pinned))"),
                              systemImage: "pin.fill")
                        Spacer(minLength: Theme.Space.s)
                        Button {
                            self.pinned = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill").imageScale(.small)
                        }
                        .buttonStyle(.borderless)
                        .help(loc.pick("Clear pinned time", "Retirer l’épingle"))
                        .accessibilityLabel(loc.pick("Clear pinned time", "Retirer l’épingle"))
                    }
                    .font(Theme.Typo.caption)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                } else if !annotations.isEmpty {
                    hint(loc.pick("Click the chart to choose a time.",
                                  "Cliquez sur le graphique pour choisir une heure."))
                }

                if annotations.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text(loc.pick("No notes in this range.", "Aucune note sur cette période."))
                            .font(Theme.Typo.callout)
                            .foregroundStyle(Theme.Ink.secondary)
                        hint(loc.pick("Click the chart to choose a time, then type a note.",
                                      "Cliquez sur le graphique pour choisir une heure, puis saisissez une note."))
                    }
                } else {
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(annotations) { note in
                            NoteRow(note: note, time: stamp(note.date),
                                    onPin: { pinned = note.date }, onDelete: { onDelete(note) })
                                .transition(.opacity)
                        }
                    }
                    .sanoAnimation(Theme.Motion.outQuick, value: annotations.map(\.id))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            SectionHeader(title: loc.pick("Notes", "Notes"))
        }
    }

    private var draft: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var prompt: String {
        guard let pinned else { return loc.pick("Note at the current time", "Note à l’heure actuelle") }
        return loc.pick("Note at \(stamp(pinned))", "Note à \(stamp(pinned))")
    }

    private func add() {
        guard !draft.isEmpty else { return }
        onAdd()
    }

    private func stamp(_ date: Date) -> String { AnalyticsLanes.stamp(date, span: span, loc) }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typo.caption)
            .foregroundStyle(Theme.Ink.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A note is a button that pins the chart at its time; the trash shows on hover or
/// keyboard focus and is also in the context menu.
private struct NoteRow: View {
    @Environment(\.localization) private var loc
    @State private var hovering = false
    @FocusState private var trashFocused: Bool
    let note: TimelineAnnotation
    let time: String
    let onPin: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            Button(action: onPin) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(time)
                        .font(Theme.Typo.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.tertiary)
                    Text(note.text)
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Ink.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .buttonStyle(VerreRowButtonStyle())
            .accessibilityLabel("\(time), \(note.text)")
            .accessibilityHint(loc.pick("Pins the chart at this time", "Épingle le graphique à cette heure"))

            Button(action: onDelete) {
                Image(systemName: "trash").imageScale(.small)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.Ink.secondary)
            .focused($trashFocused)
            .opacity(hovering || trashFocused ? 1 : 0)
            .help(loc.pick("Delete note", "Supprimer la note"))
            .accessibilityLabel(loc.pick("Delete note", "Supprimer la note"))
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button(loc.pick("Delete Note", "Supprimer la note"), role: .destructive, action: onDelete)
        }
    }
}
