import SwiftUI
import SanoCore

// Connected Bluetooth accessories (AirPods, mouse, trackpad, keyboard) and their
// battery levels, read from the IORegistry by `BluetoothBatteryProvider`. Real data
// only: when no accessory reports a level (the common case) the card omits itself.

// MARK: - Polling model

/// Owns the accessory snapshot for the section; the IOKit read hops off the main actor.
@MainActor
@Observable
final class BluetoothBatteryModel {
    /// Connected accessories that report a level. Empty until the first read lands.
    private(set) var devices: [BluetoothDeviceBattery] = []

    private let provider = BluetoothBatteryProvider()

    func refresh() async {
        devices = await Task.detached(priority: .utility) { [provider] in
            provider.devices()
        }.value
    }
}

// MARK: - Section

/// The Battery pane's "Bluetooth devices" card: one row per accessory.
struct BluetoothBatterySection: View {
    @Environment(\.localization) private var loc
    @Environment(DashboardModel.self) private var dashboard
    @State private var model = BluetoothBatteryModel()
    /// Bumped by the pane's Refresh command: re-reads at once.
    let refreshID: Int

    var body: some View {
        Group {
            if !model.devices.isEmpty {
                // No dot: the levels are bars, not a chart series.
                ChartCard(title: loc[.btBatteryHeader]) {
                    VStack(spacing: Theme.Space.m) {
                        ForEach(model.devices) { device in
                            BluetoothDeviceRow(device: device)
                            if device.id != model.devices.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
        // Coming back on screen and Refresh both re-read at once.
        .task(id: "\(refreshID)-\(dashboard.isOnScreen)") {
            guard dashboard.isOnScreen else { return }   // no IOKit reads while the window is off screen
            await model.refresh()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                await model.refresh()
            }
        }
    }
}

// MARK: - Device row

/// One accessory: glyph, name, level, then a bar, or one bar per part for AirPods.
private struct BluetoothDeviceRow: View {
    @Environment(\.localization) private var loc
    let device: BluetoothDeviceBattery

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: glyph)
                    .font(Theme.Typo.headline)
                    .foregroundStyle(Theme.Ink.secondary)
                    .frame(width: 22)
                    .accessibilityHidden(true)

                Text(device.name)
                    .font(Theme.Typo.body)
                    .foregroundStyle(Theme.Ink.primary)
                    .lineLimit(1)

                if device.isCharging == true {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.Semantic.ok)
                        .accessibilityLabel(loc.pick("Charging", "En charge"))
                }

                Spacer(minLength: Theme.Space.m)

                level(device.percent, font: Theme.Typo.body)
            }

            if device.hasComponents {
                VStack(spacing: Theme.Space.xs) {
                    if let left = device.leftPercent {
                        componentBar(label: loc[.btBatteryLeft], percent: left)
                    }
                    if let right = device.rightPercent {
                        componentBar(label: loc[.btBatteryRight], percent: right)
                    }
                    if let casePercent = device.casePercent {
                        componentBar(label: loc[.btBatteryCase], percent: casePercent)
                    }
                }
            } else {
                ThresholdBar(fraction: Double(device.percent) / 100, tint: levelTint(device.percent), height: 6)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func componentBar(label: String, percent: Int) -> some View {
        HStack(spacing: Theme.Space.s) {
            Text(label)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .frame(width: 56, alignment: .leading)
            ThresholdBar(fraction: Double(percent) / 100, tint: levelTint(percent), height: 5)
            level(percent, font: Theme.Typo.caption)
                .frame(minWidth: 56, alignment: .trailing)
        }
    }

    /// The level in ink; a low level adds a glyph, so it never rests on colour.
    private func level(_ percent: Int, font: Font) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Text(PaneFormat.percent(Double(percent)))
                .font(font)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.primary)
            if percent <= 20 {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(percent <= 10 ? Theme.Semantic.danger : Theme.Semantic.warn)
                    .accessibilityLabel(loc.pick("Low battery", "Batterie faible"))
            }
        }
    }

    private func levelTint(_ percent: Int) -> Color {
        switch percent {
        case ...10: Theme.Semantic.danger
        case ...20: Theme.Semantic.warn
        default:    Theme.Module.onChart(.battery)
        }
    }

    /// SF Symbols available on macOS 14.
    private var glyph: String {
        switch device.kind {
        case .headphones: "headphones"
        case .mouse:      "computermouse.fill"
        case .trackpad:   "rectangle.and.hand.point.up.left.fill"
        case .keyboard:   "keyboard.fill"
        case .other:      "dot.radiowaves.left.and.right"
        }
    }
}
