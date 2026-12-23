import SwiftUI
import AppKit

/// The process a pane asks to terminate. Setting it presents the confirmation.
struct TerminateTarget: Identifiable, Equatable, Sendable {
    let pid: Int32
    let name: String
    var id: Int32 { pid }
}

extension View {
    /// The one SIGTERM confirmation. On confirm it calls `DashboardModel.terminateProcess(pid:)`
    /// and reports whether the signal was delivered.
    ///
    /// For callers: the signal is only ever sent from inside this dialog, the control
    /// that sets the target is disabled for Sano's own pid, and Terminate gets no key equivalent.
    func terminateConfirmation(_ target: Binding<TerminateTarget?>,
                               onResult: @escaping (TerminateTarget, Bool) -> Void) -> some View {
        modifier(TerminateConfirmation(target: target, onResult: onResult))
    }
}

private struct TerminateConfirmation: ViewModifier {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @Binding var target: TerminateTarget?
    let onResult: (TerminateTarget, Bool) -> Void

    func body(content: Content) -> some View {
        let name = target?.name ?? ""
        let pid = target.map { String($0.pid) } ?? ""
        content.confirmationDialog(
            loc.pick("Terminate “\(name)” (PID \(pid))?", "Terminer « \(name) » (PID \(pid)) ?"),
            isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }),
            titleVisibility: .visible,
            presenting: target
        ) { target in
            Button(loc.pick("Terminate process", "Terminer le processus"), role: .destructive) {
                let delivered = dashboard.terminateProcess(pid: target.pid)
                // Audible at once; the visible line is the caller's, from `onResult`.
                if !delivered { NSSound.beep() }
                onResult(target, delivered)
            }
            Button(loc.pick("Cancel", "Annuler"), role: .cancel) {}
        } message: { _ in
            Text(loc.pick("Sends SIGTERM. Unsaved work in that process may be lost.",
                          "Envoie SIGTERM. Le travail non enregistré de ce processus peut être perdu."))
        }
    }
}
