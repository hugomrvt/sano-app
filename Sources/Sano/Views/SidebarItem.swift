import SanoCore

/// The one ordered list of destinations: the sidebar, the Jump field and the Go menu
/// all read it, so a pane has one name, one icon and one position everywhere.
struct SidebarSection: Identifiable {
    let id: String
    let en: String
    let fr: String
    let routes: [DetailRoute]

    @MainActor func title(_ loc: Localization) -> String { loc.pick(en, fr) }

    static let all: [SidebarSection] = [
        // Sensors, Fans and Thermal map are three views of the same SMC data: they end the group together.
        .init(id: "modules", en: "Modules", fr: "Modules", routes: [
            .module(.cpu), .module(.memory), .module(.gpu), .module(.disk), .module(.network),
            .connections, .module(.power), .module(.battery), .module(.sensors), .fans, .thermalMap]),
        .init(id: "analysis", en: "Analysis", fr: "Analyse", routes: [
            .analytics, .insights, .module(.process), .alerts]),
        .init(id: "system", en: "System", fr: "Système", routes: [.module(.system), .privacy]),
    ]

    /// Overview first, then every section in order: Jump order and ⌘1…⌘9 order.
    static let allRoutes: [DetailRoute] = [.overview] + all.flatMap(\.routes)
}

extension DetailRoute {
    var symbol: String {
        switch self {
        case .overview:           "square.grid.2x2"
        case .module(let module): module.symbol
        case .connections:        "shield.lefthalf.filled"
        case .analytics:          "chart.xyaxis.line"
        case .insights:           "sparkles"
        case .alerts:             "bell"
        case .fans:               "fanblades"
        case .thermalMap:         "thermometer.sun"
        case .privacy:            "hand.raised"
        }
    }

    /// Words the Jump field also matches: things the pane contains and its title does
    /// not say, both languages together. Never displayed.
    var jumpKeywords: [String] {
        switch self {
        case .overview:         []
        case .module(.cpu):     ["CPU", "cores", "cœurs"]
        case .module(.memory):  ["RAM", "swap", "pressure", "pression"]
        case .module(.gpu):     ["GPU", "VRAM"]
        case .module(.disk):    ["SSD", "storage", "stockage", "volume", "SMART"]
        case .module(.network): ["Wi-Fi", "wifi", "Ethernet", "download", "upload", "débit"]
        case .connections:      ["ports", "sockets", "listening", "écoute", "security", "sécurité"]
        case .module(.sensors): ["temperature", "température", "SMC", "voltage", "tension"]
        case .module(.power):   ["watts", "energy", "énergie", "frequency", "fréquence"]
        case .module(.battery): ["charge", "cycles", "health", "santé", "Bluetooth", "AirPods"]
        case .analytics:        ["history", "historique", "chart", "graphique", "correlation", "corrélation",
                                 "export", "compare", "comparer"]
        case .insights:         ["summary", "résumé", "Apple Intelligence"]
        case .module(.process): ["apps", "tasks", "tâches"]
        case .alerts:           ["rules", "règles", "incidents", "notifications", "journal"]
        case .module(.system):  ["macOS", "thermal pressure", "pression thermique"]
        case .fans:             ["RPM", "tr/min", "cooling", "refroidissement"]
        case .thermalMap:       ["heat", "chaleur", "schematic", "schéma", "chassis", "châssis"]
        case .privacy:          ["data", "données"]
        }
    }
}
