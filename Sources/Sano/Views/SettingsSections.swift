import SwiftUI
import SanoCore

struct MenuBarModePicker: View {
    @Bindable var settings: AppSettings
    @Environment(\.localization) private var loc

    var body: some View {
        Picker(loc.pick("Menu bar items", "Éléments de la barre des menus"), selection: $settings.menuBar.mode) {
            Text(loc.pick("Combined", "Combinés")).tag(MenuBarPreferences.Mode.combined)
            Text(loc.pick("Separate", "Séparés")).tag(MenuBarPreferences.Mode.separate)
        }
        .pickerStyle(.segmented)
    }
}

struct MenuBarModuleRow: View {
    @Bindable var settings: AppSettings
    let module: ModuleID
    @Environment(\.localization) private var loc

    var body: some View {
        let title = module.menuBarTitle(loc)
        HStack {
            Toggle(title, isOn: Binding(
                get: { settings.menuBar.enabled.contains(module) },
                set: { enabled in
                    if enabled { settings.menuBar.enabled.insert(module) }
                    else { settings.menuBar.enabled.remove(module) }
                }
            ))
            .toggleStyle(.checkbox)
            Spacer()

            Picker(loc.pick("Style for \(title)", "Style de \(title)"),
                   selection: Binding(get: { settings.menuBar.styles[module, default: .number] },
                                      set: { settings.menuBar.styles[module] = $0 })) {
                Text(loc.pick("Number", "Valeur")).tag(MenuBarPreferences.Style.number)
                Text(loc.pick("Sparkline", "Courbe")).tag(MenuBarPreferences.Style.sparkline)
                Text(loc.pick("Both", "Les deux")).tag(MenuBarPreferences.Style.both)
            }
            .labelsHidden()
            .frame(width: 110)

            moveButton(up: true)
            moveButton(up: false)
        }
    }

    private func moveButton(up: Bool) -> some View {
        let title = module.menuBarTitle(loc)
        let label = up ? loc.pick("Move \(title) up", "Monter \(title)") : loc.pick("Move \(title) down", "Descendre \(title)")
        return Button {
            settings.menuBar.move(module, up: up)
        } label: {
            Image(systemName: up ? "chevron.up" : "chevron.down")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .help(label)
        .disabled(module == (up ? settings.menuBar.order.first : settings.menuBar.order.last))
    }
}

struct LaunchAtLoginSection: View {
    @Environment(\.localization) private var loc
    @Environment(\.scenePhase) private var scenePhase
    /// Thin observable façade over `SMAppService.mainApp`; macOS owns the value.
    @State private var launchAtLogin = AppServices.shared.launchAtLogin

    var body: some View {
        Section {
            Toggle(isOn: launchAtLoginBinding) {
                Text(loc.pick("Open Sano at login", "Ouvrir Sano à l’ouverture de session"))
                Text(loc.pick("Keeps Sano available in the menu bar after you sign in.",
                       "Garde Sano disponible dans la barre des menus après votre ouverture de session."))
            }
            .disabled(launchAtLogin.isChanging || launchAtLogin.status == .unavailable)

            if launchAtLogin.isChanging {
                HStack(spacing: Theme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text(loc.pick("Updating Login Items…", "Mise à jour des éléments d’ouverture…"))
                        .foregroundStyle(Theme.Ink.secondary)
                }
            }

            if launchAtLogin.requiresApproval {
                Label {
                    Text(loc.pick("Approval required", "Autorisation requise"))
                    Text(loc.pick("Allow Sano in Login Items before it can open automatically.",
                           "Autorisez Sano dans les éléments d’ouverture pour permettre son lancement automatique."))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
            }

            if launchAtLogin.status == .unavailable {
                Label {
                    Text(loc.pick("Login Item unavailable", "Élément d’ouverture indisponible"))
                    Text(loc.pick("Open Sano from Applications, then try again.",
                           "Ouvrez Sano depuis Applications, puis réessayez."))
                } icon: {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }

            if let message = launchAtLogin.errorMessage {
                Label {
                    Text(loc.pick("Couldn’t update Login Items", "Impossible de modifier les éléments d’ouverture"))
                    Text(message).lineLimit(2)
                } icon: {
                    Image(systemName: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }

            if launchAtLogin.requiresApproval
                || launchAtLogin.status == .unavailable
                || launchAtLogin.errorMessage != nil {
                Button(loc.pick("Open Login Items", "Ouvrir les réglages d’ouverture")) {
                    launchAtLogin.openLoginItemsSettings()
                }
            }
        } header: {
            Text(loc.pick("Startup", "Démarrage"))
        } footer: {
            Text(loc.pick("Managed by macOS in System Settings › General › Login Items & Extensions.",
                   "Géré par macOS dans Réglages Système › Général › Ouverture et extensions."))
                .font(.caption)
                .foregroundStyle(Theme.Ink.secondary)
        }
        .task { launchAtLogin.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { launchAtLogin.refresh() }
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin.isRegistered },
            set: { enabled in
                Task { await launchAtLogin.setEnabled(enabled) }
            }
        )
    }
}
