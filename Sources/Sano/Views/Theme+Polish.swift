import SwiftUI
import AppKit
import Charts
import SanoCore

// MARK: - Native macOS design tokens

extension Theme {

    /// Semantic AppKit colours preserve contrast across appearance, increased
    /// contrast and accent-colour changes without app-owned light/dark palettes.
    enum Surface {
        static let base     = Color(nsColor: .windowBackgroundColor)
        static let well     = Color(nsColor: .quaternarySystemFill)
        static let overlay  = Color(nsColor: .windowBackgroundColor)
        /// Content card fill: Apple's translucent grey fill, so a card reads as a
        /// recessed tile on any backdrop instead of an opaque box.
        static let card = Color.adaptive(light: Color(hex: 0x787880, opacity: 0.09),
                                         dark: Color(hex: 0x787880, opacity: 0.19))
        static let cardHover = Color.adaptive(light: Color(hex: 0x787880, opacity: 0.15),
                                              dark: Color(hex: 0x787880, opacity: 0.30))
    }

    enum Stroke {
        static let hairline = Color(nsColor: .separatorColor)
        static let regular  = Color(nsColor: .gridColor)
        static let strong   = Color(nsColor: .tertiaryLabelColor)
    }

    enum Ink {
        static let primary    = Color(nsColor: .labelColor)
        static let secondary  = Color(nsColor: .secondaryLabelColor)
        static let tertiary   = Color(nsColor: .tertiaryLabelColor)
        static let quaternary = Color(nsColor: .quaternaryLabelColor)
    }

    enum Semantic {
        static let brand: Color = .accentColor
        static let ok: Color = .green
        static let warn: Color = .orange
        static let danger: Color = .red
        static let info: Color = .blue
    }

    enum Module {
        static func onChart(_ module: ModuleID) -> Color { Theme.color(for: module) }
    }

    enum Backdrop {
        /// Panes are transparent: the window backdrop (`VerreBackdrop`) shows through.
        static let canvas = Color.clear
    }

    /// Tracking is size-specific: a 40 pt numeral reads too loose and an 11 pt
    /// all-caps label too tight; body text keeps the system font's own table.
    enum Tracking {
        static let label: CGFloat = 0
        /// For `Typo.display` only (-0.015 em at 40 pt).
        static let display: CGFloat = -0.6
        /// For uppercase `Typo.eyebrow` text.
        static let eyebrow: CGFloat = 0.4
    }

    /// How a pane uses the detail column. One set of numbers for the whole app.
    enum Layout {
        static let margin: CGFloat = Theme.Space.xl          // 20
        static let gap: CGFloat = Theme.Space.l              // 16
        static let maxContentWidth: CGFloat = 1440
        static let regular: CGFloat = 780
        static let wide: CGFloat = 1180
        static let secondaryColumn: CGFloat = 320
        static let minPrimary: CGFloat = 444                 // regular - gap - secondaryColumn
        static let rowMaxWidth: CGFloat = 368                // 400 (widest fixed secondary column) - 2 x 16
    }

    enum Chart {
        /// The dashed gridline of every chart in the app.
        static let gridStroke = StrokeStyle(lineWidth: 1, dash: [2, 3])
    }

    /// Extra corner radii beyond the legacy `Radius` set.
    enum RadiusX {
        static let bar: CGFloat   = 3
    }

    enum Gauge {
        static let size: CGFloat = 132
    }

    // MARK: Motion tokens

    /// Event-driven motion only. Every duration is short enough to feel native and
    /// is gated on Reduce Motion + the product's <1.5% CPU budget — there is
    /// deliberately NO infinite / repeatForever animation here.
    enum Motion {
        static let micro    = 0.12
        static let quick    = 0.18

        static let outQuick     = Animation.easeOut(duration: quick)
        /// A value retargeted by data: a critically damped spring continues from the
        /// on-screen value with its velocity, where a timing curve restarts from rest
        /// and hitches when a reading lands mid-flight.
        static let value        = Animation.smooth(duration: 0.30)
        static let selectSpring = value

        /// Returns `nil` (no animation) when Reduce Motion is on.
        static func gated(_ a: Animation?, reduce: Bool) -> Animation? {
            reduce ? nil : a
        }
    }
}

// MARK: - Reduce-motion-aware animation modifier

/// Applies `a` to changes of `value`, automatically dropping it under Reduce
/// Motion so views never each have to read the accessibility flag themselves.
extension View {
    func sanoAnimation<V: Equatable>(_ a: Animation?, value: V) -> some View {
        modifier(_SanoAnim(a: a, value: value))
    }
}

private struct _SanoAnim<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let a: Animation?
    let value: V
    func body(content: Content) -> some View {
        content.animation(reduce ? nil : a, value: value)
    }
}

// MARK: - Dataviz helpers

/// The shared area-fill gradient: a soft top-down fade from the series colour to
/// transparent. Every `AreaMark` in the app uses this so fills stay consistent.
func areaGradient(_ c: Color) -> LinearGradient {
    LinearGradient(
        colors: [c.opacity(0.28), c.opacity(0.10), c.opacity(0)],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// Continuous load → heat colour ramp for the CPU core grid (and any 0…1 load).
/// `t` is a normalized fraction (0 = idle, 1 = saturated); it lerps ok→warn for
/// the lower half then warn→danger for the upper half, so there are no hard
/// bucket edges. Values are clamped to 0…1.
func loadHeat(_ t: Double) -> Color {
    let x = min(max(t, 0), 1)
    let dark = _heatRGB(x,
                        low: (0x30 / 255, 0xD1 / 255, 0x58 / 255),
                        mid: (0xFF / 255, 0x9F / 255, 0x0A / 255),
                        high: (0xFF / 255, 0x45 / 255, 0x3A / 255))
    let light = _heatRGB(x,
                         low: (0x16 / 255, 0x73 / 255, 0x3A / 255),
                         mid: (0x8A / 255, 0x4B / 255, 0x00 / 255),
                         high: (0xB4 / 255, 0x23 / 255, 0x18 / 255))
    return Color.adaptive(light: _rgbColor(light), dark: _rgbColor(dark))
}

private func _heatRGB(_ x: Double,
                      low: (Double, Double, Double),
                      mid: (Double, Double, Double),
                      high: (Double, Double, Double)) -> (Double, Double, Double) {
    x < 0.5 ? _mixRGB(low, mid, x / 0.5) : _mixRGB(mid, high, (x - 0.5) / 0.5)
}

private func _rgbColor(_ c: (Double, Double, Double)) -> Color {
    Color(.sRGB, red: c.0, green: c.1, blue: c.2)
}

// MARK: - Epic 2 viz primitives (GROUND TRUTH for the advanced-viz authors)

/// Small RGB tuple lerp shared by the heat ramps below.
private func _mixRGB(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ k: Double) -> (Double, Double, Double) {
    let t = min(max(k, 0), 1)
    return (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, a.2 + (b.2 - a.2) * t)
}

/// Temperature → heat colour for the THERMAL MAP and any absolute-°C surface.
/// Maps a Celsius reading across a perceptual cool→hot ramp:
/// blue (≤`minC`) → teal → green → amber → red (≥`maxC`). Defaults span the band
/// SMC sensors realistically report on Apple Silicon (20 °C idle … 95 °C hot).
/// Use this — not `loadHeat` — whenever the input is an absolute temperature; use
/// `loadHeat` only for 0…1 normalized load.
func tempHeat(_ celsius: Double, minC: Double = 20, maxC: Double = 95) -> Color {
    let span = max(maxC - minC, 0.001)
    let x = min(max((celsius - minC) / span, 0), 1)

    let darkStops: [(Double, Double, Double)] = [
        (0x0A / 255, 0x84 / 255, 0xFF / 255),
        (0x40 / 255, 0xDD / 255, 0xCB / 255),
        (0x30 / 255, 0xD1 / 255, 0x58 / 255),
        (0xFF / 255, 0x9F / 255, 0x0A / 255),
        (0xFF / 255, 0x45 / 255, 0x3A / 255),
    ]
    let lightStops: [(Double, Double, Double)] = [
        (0x15 / 255, 0x57 / 255, 0xA0 / 255),
        (0x00 / 255, 0x69 / 255, 0x5C / 255),
        (0x16 / 255, 0x73 / 255, 0x3A / 255),
        (0x8A / 255, 0x4B / 255, 0x00 / 255),
        (0xB4 / 255, 0x23 / 255, 0x18 / 255),
    ]
    func sample(_ stops: [(Double, Double, Double)]) -> Color {
        let segment = x * Double(stops.count - 1)
        let index = min(Int(segment), stops.count - 2)
        return _rgbColor(_mixRGB(stops[index], stops[index + 1], segment - Double(index)))
    }
    return Color.adaptive(light: sample(lightStops), dark: sample(darkStops))
}

/// Correlation coefficient (−1…+1) → diverging colour for the CORRELATION HEATMAP.
/// Negative = info-blue, zero = neutral surface, positive = warm/danger, so sign is
/// readable at a glance and magnitude reads as saturation. Input is clamped.
func correlationHeat(_ r: Double) -> Color {
    let x = min(max(r, -1), 1)
    func sample(neutral: (Double, Double, Double),
                negative: (Double, Double, Double),
                positive: (Double, Double, Double)) -> Color {
        _rgbColor(x < 0 ? _mixRGB(neutral, negative, -x) : _mixRGB(neutral, positive, x))
    }
    return Color.adaptive(
        light: sample(neutral: (0xF3 / 255, 0xF6 / 255, 0xFB / 255),
                      negative: (0x15 / 255, 0x57 / 255, 0xA0 / 255),
                      positive: (0xB4 / 255, 0x23 / 255, 0x18 / 255)),
        dark: sample(neutral: (0x1A / 255, 0x1E / 255, 0x26 / 255),
                     negative: (0x0A / 255, 0x84 / 255, 0xFF / 255),
                     positive: (0xFF / 255, 0x45 / 255, 0x3A / 255))
    )
}

extension ThermalZone {
    /// Display-name `LocKey` for this zone.
    var localizedKey: LocKey {
        switch self {
        case .cpu:      .zoneCPU
        case .gpu:      .zoneGPU
        case .battery:  .zoneBattery
        case .palmRest: .zonePalmRest
        case .memory:   .zoneMemory
        case .power:    .zonePower
        case .airflow:  .zoneAirflow
        case .other:    .zoneOther
        }
    }
}

// MARK: - Shared chart chrome

extension View {
    /// One chart grammar for the whole app: hairline gridlines, tertiary ticks /
    /// labels, hidden domain border. Pass `showY: false` for sparklines and the
    /// dual-direction network chart where the Y axis is suppressed.
    func sanoChartChrome(showY: Bool = true) -> some View {
        modifier(_SanoChartChrome(showY: showY))
    }
}

private struct _SanoChartChrome: ViewModifier {
    let showY: Bool

    func body(content: Content) -> some View {
        if showY {
            content
                .chartXAxis { xMarks }
                .chartYAxis { yMarks }
                .chartPlotStyle { $0.border(Color.clear) }
        } else {
            content
                .chartXAxis { xMarks }
                .chartYAxis(.hidden)
                .chartPlotStyle { $0.border(Color.clear) }
        }
    }

    private static let grid = Theme.Chart.gridStroke

    private var xMarks: some AxisContent {
        AxisMarks { _ in
            AxisGridLine(stroke: Self.grid).foregroundStyle(Theme.Stroke.hairline)
            AxisTick().foregroundStyle(Theme.Ink.tertiary)
            AxisValueLabel()
                .font(Theme.Typo.caption2)
                .foregroundStyle(Theme.Ink.tertiary)
        }
    }

    private var yMarks: some AxisContent {
        AxisMarks { _ in
            AxisGridLine(stroke: Self.grid).foregroundStyle(Theme.Stroke.hairline)
            AxisTick().foregroundStyle(Theme.Ink.tertiary)
            AxisValueLabel()
                .font(Theme.Typo.caption2)
                .foregroundStyle(Theme.Ink.tertiary)
        }
    }
}
