import SwiftUI
import SanoCore

struct OnboardingView: View {
    @Bindable var settings: AppSettings
    @Environment(\.localization) private var loc
    @Environment(\.dismiss) private var dismiss
    @State private var selectedModule = MenuBarPreferences.suggestedModule

    var body: some View {
        @Bindable var localization = loc
        VStack(alignment: .leading, spacing: 0) {
            Text(loc.pick("Welcome to Sano", "Bienvenue dans Sano"))
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
                .padding()
            Divider()
            Form {
                Picker(loc.pick("Interface language", "Langue de l’interface"), selection: $localization.language) {
                    ForEach(AppLanguage.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)

                Section(loc.pick("Stays on this Mac", "Reste sur ce Mac")) {
                    Text(PrivacyView.localStorageDescription(loc))
                    Text(loc.pick("Public IP lookups, software update checks and alert webhooks are opt-in. Host name lookups can use your DNS server.",
                                  "La recherche d’IP publiques, la vérification des mises à jour et les webhooks d’alerte sont facultatifs. La résolution des noms d’hôte peut utiliser votre serveur DNS."))
                }

                Section {
                    MenuBarModePicker(settings: settings)
                    Picker(loc.pick("Choose a module", "Choisir un module"), selection: $selectedModule) {
                        ForEach(Array(settings.menuBar.order.enumerated()), id: \.element) { index, module in
                            Text("\(index + 1). \(module.menuBarTitle(loc))").tag(module)
                        }
                    }
                    MenuBarModuleRow(settings: settings, module: selectedModule)
                } header: {
                    Text(loc.pick("Menu bar", "Barre des menus"))
                } footer: {
                    let visible = settings.menuBar.visible.map { $0.menuBarTitle(loc) }
                    Text(visible.isEmpty
                         ? loc.pick("The Sano icon stays in the menu bar.", "L’icône de Sano reste dans la barre des menus.")
                         : loc.pick("Shown in order", "Ordre d’affichage") + " · " + visible.joined(separator: ", "))
                }

                LaunchAtLoginSection()

                Section(loc.pick("Network access", "Accès au réseau")) {
                    Toggle(isOn: $settings.publicIPLookupEnabled) {
                        Text(loc.pick("Look up remote public IPs", "Rechercher les IP publiques distantes"))
                        Text(loc[.connectionsGeoToggleHint])
                    }
                    Toggle(isOn: $settings.updateCheckEnabled) {
                        Text(loc[.updatesEnable])
                        Text(loc.pick("Set a feed URL in Settings → Updates first. Update checks send no measurements.",
                                      "Saisissez d’abord l’URL du flux dans Réglages → Mises à jour. La vérification n’envoie aucune mesure."))
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button(loc.pick("Done", "Terminé")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 520, height: 500)
    }
}
