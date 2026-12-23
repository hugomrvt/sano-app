import SanoCore

extension DetailRoute {
    @MainActor
    func title(using loc: Localization) -> String {
        switch self {
        case .overview: loc[.overviewTitle]
        case .connections: loc[.connectionsTitle]
        case .analytics: loc.pick("Analytics", "Analytique")
        case .insights: loc.language == .fr ? "Éclairages" : "Insights"
        case .alerts: loc[.alertsTitle]
        case .fans: loc.pick("Fans", "Ventilateurs")
        case .thermalMap: loc[.thermalMapTitle]
        case .privacy: loc[.privacyTitle]
        case .module(let module):
            switch module {
            case .cpu: loc[.moduleCPU]
            case .memory: loc[.moduleMemory]
            case .gpu: loc[.moduleGPU]
            case .disk: loc[.moduleDisk]
            case .network: loc[.moduleNetwork]
            case .sensors: loc[.moduleSensors]
            case .battery: loc[.moduleBattery]
            case .power: loc[.modulePower]
            case .process: loc[.moduleProcess]
            case .system: loc[.moduleSystem]
            }
        }
    }
}
