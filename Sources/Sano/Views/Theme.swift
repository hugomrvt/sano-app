import SwiftUI
import AppKit
import SanoCore

/// Shared visual tokens so colours stay consistent across menu bar and window.
enum Theme {
    /// SF Symbol that mirrors macOS battery glyphs.
    static func symbol(for snapshot: BatterySnapshot?) -> String {
        guard let snapshot else { return "battery.0percent" }
        if snapshot.isCharging || snapshot.externalConnected {
            return "battery.100percent.bolt"
        }
        switch snapshot.percent {
        case ...10: return "battery.0percent"
        case ...35: return "battery.25percent"
        case ...60: return "battery.50percent"
        case ...85: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    /// Native system colours keep telemetry distinct while respecting the current
    /// macOS appearance and accessibility settings.
    static func color(for module: ModuleID) -> Color {
        switch module {
        case .cpu:     .green
        case .memory:  .purple
        case .gpu:     .pink
        case .disk:    .brown
        case .network: .blue
        case .sensors: .red
        case .battery: .mint
        case .process: .indigo
        case .power:   .orange
        case .system:  .secondary
        }
    }

    /// Colour for a metric series in the Analytics overlay, independent of its
    /// owning module so co-plotted metrics stay visually distinct.
    static func metricColor(_ key: MetricKey) -> Color {
        switch key {
        case .cpuTotalLoad, .cpuUserLoad, .cpuSystemLoad:
            Theme.Module.onChart(.cpu)
        case .sensorTemperature, .batTemperature:
            Theme.Module.onChart(.sensors)
        case .sensorFanRPM:
            .cyan
        case .netDownBytesPerSec:
            Theme.Module.onChart(.network)
        case .netUpBytesPerSec:
            Theme.Module.onChart(.memory)
        case .memUsed:
            Theme.Module.onChart(.memory)
        case .batPercent:
            Theme.Module.onChart(.battery)
        case .gpuUtilization:
            Theme.Module.onChart(.gpu)
        default:
            Theme.Ink.secondary
        }
    }

    /// Compact macOS type ramp. Numeric values should additionally apply
    /// `.monospacedDigit()` at the call site so columns don't jitter.
    enum Typo {
        /// Hero figure: SF Rounded, the face Apple uses for widget numerals.
        static let display  = Font.system(size: 40, weight: .semibold, design: .rounded)
        /// Figure inside a widget tile or a ring gauge.
        static let figure   = Font.system(size: 30, weight: .semibold, design: .rounded)
        /// Figure inside a row, a gutter or a strip. A text style, so it follows the
        /// system text size (the two sizes above are fixed on purpose).
        static let metric   = Font.system(.title2, design: .rounded, weight: .semibold)
        /// Small uppercase widget heading.
        static let eyebrow  = Font.system(size: 11, weight: .semibold)
        static let title    = Font.system(.title2, design: .default, weight: .semibold)
        static let headline = Font.system(.headline, design: .default, weight: .semibold)
        static let body     = Font.system(.body)
        static let callout  = Font.system(.callout)
        static let caption  = Font.system(.caption)
        static let caption2 = Font.system(.caption2)
    }

    /// 4pt spacing grid.
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
    }

    /// Corner radii.
    enum Radius {
        static let card: CGFloat = 18
        static let widget: CGFloat = 22
        static let chip: CGFloat = 8
        static let tooltip: CGFloat = 12
    }
}

extension Color {
    /// 24-bit RGB hex literal, e.g. `Color(hex: 0x30D158)`. sRGB, fully opaque.
    init(hex: UInt32, opacity: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: opacity
        )
    }

    /// A colorScheme-adaptive colour: resolves to `dark` under a dark appearance and
    /// `light` otherwise. Implemented with an `NSColor` dynamic provider so the
    /// resulting `Color` re-resolves whenever the effective `NSAppearance` changes
    /// (which SwiftUI drives from `colorScheme` / scene-root `preferredColorScheme`).
    /// Keeping the result a plain `Color` lets all call sites use it as a normal style.
    static func adaptive(light: Color, dark: Color) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(isDark ? dark : light)
        })
    }
}
