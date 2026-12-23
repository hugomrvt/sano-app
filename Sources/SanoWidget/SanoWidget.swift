import AppIntents
import Charts
import SanoCore
import SwiftUI
import WidgetKit

private enum GlancePreferences {
    static var useFahrenheit: Bool {
        get { defaults.bool(forKey: "glance.useFahrenheit") }
        set { defaults.set(newValue, forKey: "glance.useFahrenheit") }
    }

    private static var defaults: UserDefaults {
        UserDefaults(suiteName: SnapshotBridge.appGroupID) ?? .standard
    }
}

struct ToggleTemperatureUnitIntent: AppIntent {
    static let title: LocalizedStringResource = "Change temperature unit"
    static let description = IntentDescription("Switch between Celsius and Fahrenheit.")

    func perform() async throws -> some IntentResult {
        GlancePreferences.useFahrenheit.toggle()
        return .result()
    }
}

enum WidgetMetric: String, AppEnum {
    case cpu, memory, temperature, battery, network

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Metric"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .cpu: "CPU", .memory: "Memory", .temperature: "Temperature",
        .battery: "Battery", .network: "Network",
    ]

    var module: ModuleID {
        switch self {
        case .cpu: .cpu
        case .memory: .memory
        case .temperature: .sensors
        case .battery: .battery
        case .network: .network
        }
    }
}

struct GlanceConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "System metric"

    @Parameter(title: "Metric", default: .cpu)
    var metric: WidgetMetric
}

struct GlanceEntry: TimelineEntry {
    var date: Date
    let snapshot: GlanceSnapshot
    let primary: ModuleID
    let useFahrenheit: Bool

    var locale: Locale { snapshot.widgetLocale() }
    var isStale: Bool { date >= snapshot.staleDate }
}

struct GlanceProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> GlanceEntry {
        GlanceEntry(date: GlanceSnapshot.placeholder.timestamp, snapshot: .placeholder, primary: .cpu, useFahrenheit: false)
    }

    func snapshot(for configuration: GlanceConfigurationIntent, in context: Context) async -> GlanceEntry {
        var snapshot = SnapshotBridge.read()
        if context.isPreview {
            let language = snapshot.languageCode
            snapshot = .placeholder
            snapshot.timestamp = .now
            snapshot.languageCode = language
        }
        return GlanceEntry(date: .now, snapshot: snapshot, primary: configuration.metric.module,
                           useFahrenheit: GlancePreferences.useFahrenheit)
    }

    func timeline(for configuration: GlanceConfigurationIntent, in context: Context) async -> Timeline<GlanceEntry> {
        let entry = await snapshot(for: configuration, in: context)
        var entries = [entry]
        if !entry.isStale {
            var stale = entry
            stale.date = entry.snapshot.staleDate
            entries.append(stale)
        }
        return Timeline(entries: entries, policy: .after(entry.date.addingTimeInterval(15 * 60)))
    }
}

struct SanoGlanceView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceEntry

    private var snap: GlanceSnapshot { entry.snapshot }

    var body: some View {
        let small = family == .systemSmall
        let large = family == .systemLarge
        let modules = snap.widgetModules(primary: entry.primary, size: small ? .small : (large ? .large : .medium))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Sano", systemImage: "waveform.path.ecg.rectangle.fill")
                    .font(.headline)
                Spacer()
                if !entry.isStale, modules.contains(.sensors) {
                    Button(intent: ToggleTemperatureUnitIntent()) {
                        Text(verbatim: entry.useFahrenheit ? "°F" : "°C")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Change temperature unit")
                }
            }

            Spacer(minLength: 0)
            if entry.isStale {
                Text("Open Sano")
            } else if small {
                tile(modules[0])
            } else {
                row(modules.prefix(2))
                if large { row(modules.dropFirst(2)) }
            }
            if !entry.isStale, large, let history = snap.cpuHistory, history.count >= 2 {
                Spacer(minLength: 0)
                Text("CPU · Last 10 min").font(.caption).foregroundStyle(.secondary)
                Chart(Array(history.enumerated()), id: \.offset) { point in
                    LineMark(x: .value("Sample", point.offset), y: .value("CPU", point.element))
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartYScale(domain: 0...100)
                .frame(height: 44)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(.fill.tertiary, for: .widget)
        .environment(\.locale, entry.locale)
        .widgetURL(paneURL(modules[0]))
    }

    private func paneURL(_ module: ModuleID) -> URL? {
        URL(string: "sano://pane/\(DetailRoute.module(module).id)")
    }

    private func row(_ modules: ArraySlice<ModuleID>) -> some View {
        HStack(spacing: 16) {
            ForEach(modules, id: \.self) { module in
                if let url = paneURL(module) {
                    Link(destination: url) { tile(module) }
                }
            }
        }
    }

    @ViewBuilder private func tile(_ module: ModuleID) -> some View {
        switch module {
        case .cpu:
            stat("CPU", icon: "cpu", value: percent(snap.cpuLoad))
        case .memory:
            stat("Memory", icon: "memorychip", value: bytes(snap.memoryUsedBytes))
        case .sensors:
            let value = snap.topTemperatureC.map { celsius in
                let degrees = entry.useFahrenheit ? celsius * 9 / 5 + 32 : celsius
                return degrees.formatted(.number.precision(.fractionLength(0)).locale(entry.locale))
                    + (entry.useFahrenheit ? "°F" : "°C")
            }
            stat("Temperature", icon: "thermometer.medium", value: value ?? "—")
        case .battery:
            let icon = snap.batteryPercent == nil ? nil : (snap.isCharging ? "battery.100.bolt" : "battery.50")
            stat("Battery", icon: icon, value: percent(snap.batteryPercent))
        case .network:
            stat("Network", icon: "network", value: "↓ \(rate(snap.netDownBytesPerSec))\n↑ \(rate(snap.netUpBytesPerSec))")
        default:
            EmptyView()
        }
    }

    private func stat(_ label: LocalizedStringKey, icon: String?, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).accessibilityHidden(true) }
                Text(label)
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.system(family == .systemSmall ? .title : .title3, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .minimumScaleFactor(0.65)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func percent(_ value: Double?) -> String {
        value.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0)).locale(entry.locale)) } ?? "—"
    }

    private func bytes(_ value: Double?) -> String {
        guard let value, let count = Int64(exactly: value.rounded()), count >= 0 else { return "—" }
        return count.formatted(.byteCount(style: .memory, spellsOutZero: false).locale(entry.locale))
    }

    private func rate(_ value: Double?) -> String {
        guard let value else { return "—" }
        return bytes(value) + "/s"
    }
}

struct SanoGlanceWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: SnapshotBridge.widgetKind, intent: GlanceConfigurationIntent.self,
                               provider: GlanceProvider()) { entry in
            SanoGlanceView(entry: entry)
        }
        .configurationDisplayName("Sano")
        .description("A quick look at system status.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct SanoWidgetBundle: WidgetBundle {
    var body: some Widget {
        SanoGlanceWidget()
    }
}
