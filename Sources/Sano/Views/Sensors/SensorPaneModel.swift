import SwiftUI
import SanoCore

@MainActor @Observable
final class SensorPaneModel {
    // The single dashboard recreates its detail view on navigation. Keep the rings
    // across visits; only the mounted Sensors pane feeds them.
    static let shared = SensorPaneModel()

    private(set) var session = SensorSession()
    private(set) var temperatureRows: [SensorRow] = []
    private(set) var zones: [ThermalZone: SensorZoneStatistics] = [:]
    private(set) var zoneHistory: [ThermalZone: SensorHistory] = [:]

    func record(_ snapshot: ModuleSnapshot, seedingFrom recent: [ModuleSnapshot] = []) {
        guard session.record(snapshot, seedingFrom: recent, at: .now) else { return }
        temperatureRows = session.readings(.sensorTemperature).compactMap(SensorRow.init)
        let groups = Dictionary(grouping: temperatureRows, by: \.zone)
        zones = groups.compactMapValues { rows in
            SensorZoneStatistics(rows.map { ($0.id, $0.value) })
        }
        for zone in ThermalZone.allCases {
            zoneHistory[zone]?.expire(at: session.now)
            if let hottest = zones[zone]?.hottest {
                zoneHistory[zone, default: SensorHistory(duration: 60)].append(hottest, at: snapshot.timestamp)
            }
        }
    }

    func pause() {
        guard session.tick > 0 else { return }
        session.pause()
        temperatureRows.removeAll()
        zones.removeAll()
        zoneHistory.removeAll()
    }

    var hasReadings: Bool {
        !zones.isEmpty || !session.readings(.sensorFanRPM).isEmpty
            || SensorKind.allCases.contains { !session.readings($0.metric).isEmpty }
    }

    func rows(_ kind: SensorKind) -> [SensorRow] {
        kind == .temperature ? temperatureRows : session.readings(kind.metric).compactMap(SensorRow.init)
    }
}

enum SensorKind: String, CaseIterable {
    case temperature, voltage, current, power

    var metric: MetricKey {
        switch self {
        case .temperature: .sensorTemperature
        case .voltage: .sensorVoltage
        case .current: .sensorCurrent
        case .power: .sensorPower
        }
    }

    var title: LocKey {
        switch self {
        case .temperature: .sensorsTemperatureHeader
        case .voltage: .sensorsVoltageHeader
        case .current: .sensorsCurrentHeader
        case .power: .sensorsPowerHeader
        }
    }

    var unit: String {
        switch self {
        case .temperature: "°C"
        case .voltage: "V"
        case .current: "A"
        case .power: "W"
        }
    }

    var precision: Int { self == .voltage || self == .current ? 2 : 1 }
    @MainActor func number(_ value: Double) -> String { PaneFormat.decimal(value, fraction: precision) }
    @MainActor func reading(_ value: Double) -> String { PaneFormat.unit(number(value), unit) }
    @MainActor func tint(_ value: Double) -> Color {
        self == .temperature ? tempHeat(value) : Theme.Ink.primary
    }
}

struct SensorRow: Identifiable {
    let id: String
    let history: SensorHistory
    let value: Double
    let readAt: Date
    let identity: SMCSensorIdentity
    let zone: ThermalZone

    init?(_ series: SensorSession.Series) {
        guard let point = series.history.last else { return nil }
        id = series.id
        history = series.history
        value = point.value
        readAt = point.time
        identity = SMCSensorIdentity(key: id)
        zone = ThermalZone.from(smcKey: id)
    }
}

extension SMCSensorIdentity.Name {
    @MainActor func label(_ loc: Localization) -> String {
        switch self {
        case .air: loc.pick("Air temperature", "Température de l’air")
        case .palmRest: loc.pick("Palm rest", "Repose-poignets")
        case .battery: loc.pick("Battery temperature", "Température de la batterie")
        case .wifi: loc.pick("Wi-Fi module", "Module Wi-Fi")
        case .ssd: loc.pick("SSD", "SSD")
        case .performanceDie: loc.pick("Performance core", "Cœur de performance")
        case .efficiencyDie: loc.pick("Efficiency core", "Cœur économe")
        case .cpuDie: loc.pick("CPU die", "Puce CPU")
        case .gpu: loc.pick("GPU", "GPU")
        case .systemPower: loc.pick("System power", "Puissance système")
        case .dcInput: loc.pick("DC input", "Entrée CC")
        }
    }
}

extension SMCSensorIdentity.Confidence {
    @MainActor func label(_ loc: Localization) -> String {
        switch self {
        case .known: loc.pick("Known", "Connu")
        case .likely: loc.pick("Likely", "Probable")
        case .undocumented: loc.pick("Undocumented", "Non documenté")
        }
    }
}
