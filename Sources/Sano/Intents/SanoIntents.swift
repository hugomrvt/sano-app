import AppIntents
import AppKit
import SanoCore

@MainActor
private func snapshotReply(_ format: (GlanceSnapshot, Localization) -> String?)
    -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    let loc = Localization.shared
    let text = SnapshotBridge.readLive().flatMap { format($0, loc) }
        ?? loc.pick("No recent Sano data.", "Aucune donnée récente de Sano.")
    return .result(value: text, dialog: "\(text)")
}

struct CPULoadIntent: AppIntent {
    static let title: LocalizedStringResource = "Sano CPU load"

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        snapshotReply { snapshot, loc in
            snapshot.cpuLoad.map { "\(loc[.zoneCPU]) \(PaneFormat.percent($0))" }
        }
    }
}

struct HottestSensorIntent: AppIntent {
    static let title: LocalizedStringResource = "Hottest sensor"

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        snapshotReply { snapshot, loc in
            guard let sensor = snapshot.hottestSensor else { return nil }
            let zone = ThermalZone.from(smcKey: sensor.label)
            return "\(sensor.label) · \(loc[zone.localizedKey]) · \(PaneFormat.celsius(sensor.value))"
        }
    }
}

struct TopProcessesIntent: AppIntent {
    static let title: LocalizedStringResource = "Top processes"

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        snapshotReply { snapshot, loc in
            guard let processes = snapshot.topProcesses, !processes.isEmpty, let date = snapshot.processesSampledAt else {
                return loc.pick("Open the Processes pane in Sano to collect a sample.",
                                "Ouvrez le volet Processus de Sano pour recueillir un échantillon.")
            }
            let time = date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: loc.locale))
            let heading = loc.pick("Top processes at \(time)", "Principaux processus le \(time)")
            let rows = processes.map { "\($0.name) (\($0.pid)) · \(PaneFormat.percent($0.cpuPercent))" }
            return ([heading] + rows).joined(separator: "\n")
        }
    }
}

struct BatteryHealthIntent: AppIntent {
    static let title: LocalizedStringResource = "Battery health"

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        snapshotReply { snapshot, loc in
            if snapshot.hasBattery == false { return loc.pick("No battery", "Aucune batterie") }
            guard let percent = snapshot.batteryPercent else { return nil }
            let charge = PaneFormat.percent(percent)
            let health = snapshot.batteryHealthPercent.map { PaneFormat.percent($0) } ?? "—"
            let cycles = snapshot.batteryCycles.map { PaneFormat.decimal($0, fraction: 0) } ?? "—"
            return loc.pick("Charge \(charge), health \(health), cycles \(cycles)",
                            "Charge \(charge), santé \(health), cycles \(cycles)")
        }
    }
}

enum SanoPane: String, AppEnum {
    case overview, cpu, memory, gpu, disk, network, sensors, battery, processes, power, system
    case connections, analytics, insights, alerts, fans, thermalMap = "thermal-map", privacy

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Pane"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .overview: "Overview", .cpu: "CPU", .memory: "Memory", .gpu: "GPU", .disk: "Disk",
        .network: "Network", .sensors: "Sensors", .battery: "Battery", .processes: "Processes",
        .power: "Power", .system: "System", .connections: "Connections", .analytics: "Analytics",
        .insights: "Insights", .alerts: "Alerts", .fans: "Fans", .thermalMap: "Thermal map", .privacy: "Privacy",
    ]
}

struct OpenSanoPaneIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Sano pane"
    @Parameter(title: "Pane") var pane: SanoPane

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let loc = Localization.shared
        guard let url = DeepLink.paneURL(id: pane.rawValue),
              case .pane(let route) = DeepLink(url: url), NSWorkspace.shared.open(url) else {
            throw NSError(domain: "Sano.OpenPane", code: 1, userInfo: [
                NSLocalizedDescriptionKey: loc.pick("Could not open the Sano pane.", "Impossible d’ouvrir le volet de Sano.")
            ])
        }
        let name = route.title(using: loc)
        let text = loc.pick("Opened \(name).", "Volet \(name) ouvert.")
        return .result(dialog: "\(text)")
    }
}

struct SanoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CPULoadIntent(), phrases: ["\(.applicationName) CPU load"],
                    shortTitle: "Sano CPU load", systemImageName: "cpu")
        AppShortcut(intent: HottestSensorIntent(), phrases: ["Hottest sensor in \(.applicationName)"],
                    shortTitle: "Hottest sensor", systemImageName: "thermometer.medium")
        AppShortcut(intent: TopProcessesIntent(), phrases: ["Top processes in \(.applicationName)"],
                    shortTitle: "Top processes", systemImageName: "list.number")
        AppShortcut(intent: BatteryHealthIntent(), phrases: ["Battery health in \(.applicationName)"],
                    shortTitle: "Battery health", systemImageName: "battery.100")
        AppShortcut(intent: OpenSanoPaneIntent(), phrases: ["Open \(.applicationName) pane", "Open \(\.$pane) in \(.applicationName)"],
                    shortTitle: "Open Sano pane", systemImageName: "macwindow")
    }
}
