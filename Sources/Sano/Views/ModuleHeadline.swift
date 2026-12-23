import SwiftUI
import SanoCore

/// One representative live reading per module — what the Overview tiles and the
/// sidebar show next to a module's name. Real readings only: `nil` until the module
/// has produced a sample.
struct ModuleHeadline {
    /// Unformatted value (drives sparklines and gauges).
    let raw: Double
    /// Localized number without its unit, e.g. "23" or "1.4".
    let number: String
    let unit: String
    /// Number and unit as the module's own pane prints them ("59%", "872 KB/s").
    let formatted: String
}

extension ModuleHeadline {
    /// The module's headline reading in `snapshot`, unformatted. One definition for
    /// the live figure and for every point of its sparkline.
    static func raw(in snapshot: ModuleSnapshot) -> Double? {
        func sum(_ key: MetricKey) -> Double? {
            let samples = snapshot.values(key)
            return samples.isEmpty ? nil : samples.reduce(0) { $0 + $1.value }
        }
        switch snapshot.module {
        case .cpu:
            return snapshot.value(.cpuTotalLoad)
        case .memory:
            guard let used = snapshot.value(.memUsed), let available = snapshot.value(.memAvailable),
                  used + available > 0 else { return nil }
            return used / (used + available) * 100
        case .gpu:
            return snapshot.value(.gpuUtilization)
        case .disk:
            // Write throughput summed across volumes — the liveliest disk signal.
            return sum(.diskWriteBytesPerSec)
        case .network:
            return sum(.netDownBytesPerSec)
        case .sensors:
            // The number the schematic prints on its CPU spot, not the maximum over every SMC key.
            return snapshot.values(.sensorTemperature)
                .filter { ThermalZone.from(smcKey: $0.labels["key"] ?? "") == .cpu }
                .map(\.value).max()
        case .battery:
            return snapshot.value(.batPercent)
        case .power:
            // Whole-SoC package power. Absent where IOReport is unavailable: the tile
            // then stays empty rather than showing battery flow under a "Power" label.
            return snapshot.value(.packagePowerTotal)
        case .process, .system:
            return nil
        }
    }
}

extension DashboardModel {
    func headline(_ module: ModuleID) -> ModuleHeadline? {
        guard let raw = snapshot(module).flatMap(ModuleHeadline.raw(in:)) else { return nil }
        switch module {
        case .cpu, .memory, .gpu, .battery:
            return ModuleHeadline(raw: raw, number: PaneFormat.decimal(raw, fraction: 0), unit: "%",
                                  formatted: PaneFormat.percent(raw))
        case .disk, .network:
            let parts = PaneFormat.rateParts(raw)
            return ModuleHeadline(raw: raw, number: parts.value, unit: parts.unit, formatted: PaneFormat.rate(raw))
        case .sensors:
            return ModuleHeadline(raw: raw, number: PaneFormat.decimal(raw, fraction: 0), unit: "°C",
                                  formatted: PaneFormat.celsius(raw, fraction: 0))
        case .power:
            return ModuleHeadline(raw: raw, number: PaneFormat.decimal(raw, fraction: 1), unit: "W",
                                  formatted: PaneFormat.watts(raw))
        case .process, .system:
            return nil
        }
    }

    /// Incidents fired in the last 24 hours (sidebar badge and Overview evidence).
    var recentIncidentCount: Int {
        let cutoff = Date().addingTimeInterval(-86_400)
        return incidents.lazy.filter { $0.firedAt >= cutoff }.count
    }
}

extension ModuleID {
    var nameKey: LocKey {
        switch self {
        case .cpu:     .moduleCPU
        case .memory:  .moduleMemory
        case .gpu:     .moduleGPU
        case .disk:    .moduleDisk
        case .network: .moduleNetwork
        case .sensors: .moduleSensors
        case .battery: .moduleBattery
        case .process: .moduleProcess
        case .power:   .modulePower
        case .system:  .moduleSystem
        }
    }

    var symbol: String {
        switch self {
        case .cpu:     "cpu"
        case .memory:  "memorychip"
        // Not "cpu.fill": at 16 pt it is the same chip as the Processor's.
        case .gpu:     "cube.transparent"
        case .disk:    "internaldrive"
        case .network: "network"
        case .sensors: "thermometer.medium"
        case .battery: "battery.100"
        case .process: "list.bullet.rectangle"
        case .power:   "bolt.fill"
        case .system:  "macwindow"
        }
    }

    /// What the module's headline measures: sidebar tooltip and VoiceOver value.
    @MainActor
    func headlineCaption(_ loc: Localization) -> String? {
        switch self {
        case .cpu:     loc.pick("Total load", "Charge totale")
        case .memory:  loc.pick("Memory used", "Mémoire utilisée")
        case .gpu:     loc.pick("GPU utilisation", "Utilisation du GPU")
        case .disk:    loc.pick("Write rate, all disks", "Débit d’écriture, tous les disques")
        case .network: loc.pick("Download rate", "Débit de réception")
        case .sensors: loc.pick("Hottest CPU sensor", "Capteur CPU le plus chaud")
        case .battery: loc.pick("Charge", "Charge")
        case .power:   loc.pick("Package power", "Puissance du SoC")
        case .process, .system: nil
        }
    }
}
