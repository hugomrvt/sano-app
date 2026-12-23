/// Sano's fallback conditions. The original raw values identify series in the history database.
public enum BatteryHealthCondition: String {
    case unknown = "Inconnue"
    case normal = "Normal"
    case check = "Vérifier la batterie"

    public func label(in loc: AppLanguage) -> String {
        switch self {
        case .unknown: loc.pick("Unknown", "Inconnue")
        case .normal:  loc.pick("Normal", "Normale")
        case .check:   loc.pick("Check battery", "Vérifier la batterie")
        }
    }
}

// The picker raw values are public identifiers. Only their labels follow the app language.
public enum HistoryWindow: String, CaseIterable, Identifiable {
    case hour = "1 h"
    case sixHours = "6 h"
    case day = "24 h"
    case week = "7 j"
    case all = "Tout"

    public var id: String { rawValue }

    public func label(in loc: AppLanguage) -> String {
        switch self {
        case .hour:     "1 h"
        case .sixHours: "6 h"
        case .day:      "24 h"
        case .week:     loc.pick("7 d", "7 j")
        case .all:      loc.pick("All", "Tout")
        }
    }
}

public enum ChartMetric: String, CaseIterable, Identifiable {
    case percent = "Charge %"
    case power = "Puissance W"
    case amperage = "Courant A"
    case temperature = "Température °C"
    case voltage = "Tension V"

    public var id: String { rawValue }

    public func label(in loc: AppLanguage) -> String {
        switch self {
        case .percent:     "Charge"
        case .power:       loc.pick("Power", "Puissance")
        case .amperage:    loc.pick("Current", "Courant")
        case .voltage:     loc.pick("Voltage", "Tension")
        case .temperature: "Temp."
        }
    }
}
