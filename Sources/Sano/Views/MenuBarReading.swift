import SwiftUI
import SanoCore

extension ModuleID {
    @MainActor
    func menuBarTitle(_ loc: Localization) -> String {
        self == .sensors ? loc.pick("Temperature", "Température") : loc[nameKey]
    }
}

/// One projection for the status item, panel row and VoiceOver value.
@MainActor
struct MenuBarReading: Identifiable, Equatable {
    let id: ModuleID
    let title: String
    let symbol: String
    let hasValue: Bool
    let value: String
    var secondValue: String?
    let spoken: String
    var trend: [Double] = []
    var secondTrend: [Double] = []

    init(_ module: ModuleID, history: MenuBarHistory, battery: BatterySnapshot?,
         loc: Localization, includeTrend: Bool) {
        id = module
        title = module.menuBarTitle(loc)
        let latest = history.samples.last
        symbol = module == .battery ? battery.map(Theme.symbol(for:)) ?? latest?.glance.batterySymbol ?? module.symbol : module.symbol
        var raw = latest?.value(for: module)
        if module == .battery, let battery { raw = Double(battery.percent) }
        let second = latest?.secondValue(for: module)
        hasValue = raw != nil || second != nil
        if includeTrend {
            trend = module == .sensors ? history.temperatureTrend : history.samples.compactMap { $0.value(for: module) }
        }
        switch module {
        case .network, .disk:
            let network = module == .network
            let firstRate = raw.map(PaneFormat.rate) ?? "—"
            let secondRate = second.map(PaneFormat.rate) ?? "—"
            value = (network ? "↓ " : loc.pick("R ", "L ")) + firstRate
            secondValue = (network ? "↑ " : loc.pick("W ", "É ")) + secondRate
            let firstName = network ? loc.pick("Download", "Réception") : loc.pick("Read", "Lecture")
            let secondName = network ? loc.pick("Upload", "Envoi") : loc.pick("Write", "Écriture")
            spoken = "\(firstName) \(firstRate), \(secondName) \(secondRate)"
            if includeTrend { secondTrend = history.samples.compactMap { $0.secondValue(for: module) } }
        case .sensors:
            value = raw.map { PaneFormat.celsius($0, fraction: 0) } ?? "—"
            spoken = value
        default:
            value = raw.map { PaneFormat.percent($0) } ?? "—"
            spoken = value
        }
    }
}

/// Both rate traces use the same vertical scale so opposite directions are comparable.
struct MenuBarTrends: View {
    let reading: MenuBarReading
    var color: Color = Theme.Semantic.brand

    var body: some View {
        let peak = max(reading.trend.max() ?? 0, reading.secondTrend.max() ?? 0)
        let domain: ClosedRange<Double>? = reading.secondValue == nil ? nil : 0...max(1, peak)
        VStack(spacing: 1) {
            line(reading.trend, domain: domain)
            if reading.secondValue != nil { line(reading.secondTrend, domain: domain) }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func line(_ values: [Double], domain: ClosedRange<Double>?) -> some View {
        if values.count >= 2 {
            Sparkline(values: values, color: color, yDomain: domain, showTerminalDot: false)
        } else {
            Text(verbatim: "—").font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
