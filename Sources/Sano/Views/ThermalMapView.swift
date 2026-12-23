import SwiftUI
import SanoCore

/// THERMAL MAP: the schematic of this Mac's own chassis (`ChassisSchematic`, picked
/// from `hw.model` via `MacChassis`) with the SMC temperature zones placed on it and
/// coloured on the absolute-°C heat ramp (`tempHeat`).
///
/// The pane opens with the macOS thermal state, the only authoritative "is this Mac
/// hot" signal. The drawing and the zone list then show raw readings as raw readings:
/// each zone's value is its hottest sensor (`DashboardModel.thermalMapZoneSummaries()`),
/// and the zones the drawing has no place for are listed apart.
///
/// The history below the map shows the highest recorded reading across all sensors in each bucket.
struct ThermalMapView: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    /// The list row under the pointer; its spot is ringed on the drawing.
    @State private var hovered: ThermalZone?

    /// Min/max of the colour ramp: `tempHeat`'s Apple-Silicon defaults, shared by the
    /// drawing, the scale, the zone swatches and the Sensors table's bars.
    static let minC: Double = 20
    static let maxC: Double = 95

    /// Read once: the machine never changes under the app.
    static let modelIdentifier = MacChassis.sysctlString("hw.model") ?? ""
    static let chassis = MacChassis.from(modelIdentifier: modelIdentifier)
    /// "Apple M2 Max" → "M2 Max"; empty on Intel/unknown brand strings.
    static let chip = (MacChassis.sysctlString("machdep.cpu.brand_string") ?? "")
        .replacingOccurrences(of: "Apple ", with: "")

    var body: some View {
        // Read here, not in a child: this body re-runs with the telemetry, and a view
        // that read `ProcessInfo` itself would have nothing to make it refresh.
        let level = ThermalLevel(ProcessInfo.processInfo.thermalState)
        let sampled = dashboard.snapshot(.sensors) != nil
        let zones = dashboard.thermalMapZoneSummaries()
        let fans = dashboard.sensorsFanReadings()
        let isOnScreen = dashboard.isOnScreen

        PaneScaffold { metrics in
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                ThermalStateLine(level: level, stacked: metrics.widthClass == .compact)
                    .padding(.horizontal, Theme.Space.xs)

                if !sampled {
                    CollectingState(
                        title: loc[.thermalMapEmptyTitle],
                        message: loc[.thermalMapEmptyBody],
                        systemImage: "thermometer.sun"
                    )
                    .frame(minHeight: 280)
                } else if zones.isEmpty {
                    ContentUnavailableView(
                        loc.pick("The SMC isn’t reporting any temperature", "Le SMC ne renvoie aucune température"),
                        systemImage: "thermometer.medium.slash",
                        description: Text(loc.pick("Without SMC temperatures there is nothing to place on the drawing.",
                                                   "Sans températures SMC, il n’y a rien à placer sur le schéma."))
                    )
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    // 660: below that, a drawing sharing the row with the zone column
                    // would be smaller than the stacked one.
                    let sideBySide = metrics.fitsSecondary(minPrimary: 660)
                    PaneSplit(metrics, minPrimary: 660) {
                        ChartCard(title: loc[.thermalMapTitle]) {
                            VStack(spacing: Theme.Space.m) {
                                ChassisSchematic(
                                    chassis: Self.chassis,
                                    modelIdentifier: Self.modelIdentifier,
                                    chip: Self.chip,
                                    heat: Dictionary(uniqueKeysWithValues: zones.map { ($0.zone, $0.hottest) }),
                                    fans: fans,
                                    isOnScreen: isOnScreen,
                                    minC: Self.minC,
                                    maxC: Self.maxC,
                                    highlight: hovered
                                )
                                // The drawing is the one content that gets better when larger: it grows
                                // with the viewport, never below the 400 pt it had before. Stacked, the
                                // bound leaves the top of the Zones card in the first viewport.
                                .frame(maxWidth: 900, maxHeight: max(400, metrics.height - (sideBySide ? 250 : 310)))
                                .frame(maxWidth: .infinity)

                                scale
                            }
                            .padding(.vertical, Theme.Space.s)
                        }
                    } secondary: {
                        ThermalMapZoneList(zones: zones,
                                           placed: ChassisSchematic.placedZones(for: Self.chassis),
                                           hovered: $hovered)
                    }
                }
                HistoryRangeChart(title: loc.pick("Hottest sensor over time", "Historique du capteur le plus chaud"),
                                  metrics: [.sensorTemperature], formatValue: { PaneFormat.celsius($0) },
                                  peakAcrossLabels: true)
            }
        }
    }

    // MARK: Scale

    /// The key of the drawing, next to what it explains. The ≤ / ≥ signs state the
    /// clamp: everything at or beyond an end has that end's colour.
    private var scale: some View {
        // Sampled from `tempHeat`, so the bar always matches the spots.
        let stops = stride(from: 0.0, through: 1.0, by: 0.1).map {
            tempHeat(Self.minC + (Self.maxC - Self.minC) * $0, minC: Self.minC, maxC: Self.maxC)
        }
        let cool = PaneFormat.celsius(Self.minC, fraction: 0)
        let hot = PaneFormat.celsius(Self.maxC, fraction: 0)
        let bar = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return HStack(spacing: Theme.Space.s) {
            // The end labels keep their size; the bar is what shrinks in a narrow card.
            Text("\(loc[.thermalMapLegendCool]) ≤ \(cool)").fixedSize()
            bar.fill(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
                .overlay { bar.strokeBorder(Theme.Stroke.hairline, lineWidth: 1) }
                .frame(maxWidth: 320)
                .frame(height: 8)
            Text("≥ \(hot) \(loc[.thermalMapLegendHot])").fixedSize()
        }
        .font(Theme.Typo.caption2)
        .monospacedDigit()
        .foregroundStyle(Theme.Ink.secondary)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loc.pick("Colour scale", "Échelle de couleurs"))
        .accessibilityValue(loc.pick("\(cool) or cooler to \(hot) or hotter", "de \(cool) ou moins à \(hot) ou plus"))
    }
}

// MARK: - Zones card (Thermal map and Sensors)

/// One row per zone that has a reading, in `ThermalZone.allCases` order and never
/// re-sorted: a zone keeps its place, so nothing jumps under the pointer and the
/// doubtful Airflow / Other keys sit at the bottom instead of the top.
struct ThermalMapZoneList: View {
    @Environment(\.localization) private var loc
    @Environment(\.colorSchemeContrast) private var contrast

    let zones: [ThermalMapZoneSummary]
    /// Zones the pane's drawing places. nil: no drawing in this pane, one flat group.
    var placed: Set<ThermalZone>? = nil
    /// Sensors: every row is a button that toggles the table's zone filter.
    var selection: Binding<ThermalZone?>? = nil
    /// VoiceOver hint of those buttons.
    var selectionHint = ""
    /// Thermal map: receives the placed row under the pointer, to ring its spot.
    var hovered: Binding<ThermalZone?>? = nil

    var body: some View {
        ChartCard(title: loc.pick("Zones", "Zones"), accessory: {
            // The column heading of the right-hand numbers.
            Text(loc.pick("Hottest sensor", "Capteur le plus chaud"))
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
        }) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if let placed {
                    group(loc.pick("On the drawing", "Sur le schéma"), zones.filter { placed.contains($0.zone) }, onDrawing: true)
                    group(loc.pick("Not on the drawing", "Hors schéma"), zones.filter { !placed.contains($0.zone) }, onDrawing: false)
                } else {
                    grid(zones, onDrawing: true)
                }
                Text(loc.pick("Zones group raw SMC keys by prefix. A single key can misread.",
                              "Les zones regroupent les clés SMC brutes par préfixe. Une clé isolée peut être erronée."))
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ zones: [ThermalMapZoneSummary], onDrawing: Bool) -> some View {
        if !zones.isEmpty {
            Text(title)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .accessibilityAddTraits(.isHeader)
            grid(zones, onDrawing: onDrawing)
        }
    }

    private func grid(_ zones: [ThermalMapZoneSummary], onDrawing: Bool) -> some View {
        // One column in a secondary column, two or three when the card is full width.
        // The column gap leaves room for the row highlights, which reach 8 pt past each row.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Theme.Space.xl)], spacing: 2) {
            ForEach(zones) { row($0, onDrawing: onDrawing) }
        }
    }

    @ViewBuilder
    private func row(_ summary: ThermalMapZoneSummary, onDrawing: Bool) -> some View {
        let name = loc[summary.zone.localizedKey]
        let value = PaneFormat.celsius(summary.hottest)
        let median = PaneFormat.celsius(summary.median)
        let spoken = summary.count > 1
            ? loc.pick("\(value), hottest sensor \(summary.hottestKey), median \(median), \(summary.count) sensors",
                       "\(value), capteur le plus chaud \(summary.hottestKey), médiane \(median), \(summary.count) capteurs")
            : loc.pick("\(value), sensor \(summary.hottestKey)", "\(value), capteur \(summary.hottestKey)")

        if let selection {
            let isSelected = selection.wrappedValue == summary.zone
            Button {
                selection.wrappedValue = isSelected ? nil : summary.zone
            } label: {
                label(summary, name: name, value: value, median: median, onDrawing: onDrawing, isSelected: isSelected)
                    // Same shape as the style's hover fill: 6 pt above and below the label.
                    .background { if isSelected { highlight(Theme.Surface.cardHover).padding(.vertical, -6) } }
            }
            .buttonStyle(VerreRowButtonStyle())
            .accessibilityLabel(name)
            .accessibilityValue(spoken)
            .accessibilityHint(selectionHint)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            let isHovered = hovered?.wrappedValue == summary.zone
            label(summary, name: name, value: value, median: median, onDrawing: onDrawing, isSelected: false)
                .padding(.vertical, 6)
                .background { if isHovered { highlight(Theme.Surface.well) } }
                .onHover { inside in
                    // Only a placed zone has a spot to ring. Leaving clears the binding only if
                    // it is still this row's: the next row's enter can arrive first.
                    guard onDrawing, let hovered else { return }
                    if inside {
                        hovered.wrappedValue = summary.zone
                    } else if hovered.wrappedValue == summary.zone {
                        hovered.wrappedValue = nil
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
                .accessibilityValue(spoken)
        }
    }

    /// Row highlight, reaching 8 pt into the card's padding on each side like
    /// `VerreRowButtonStyle`'s, so the row's text stays aligned with the card's content.
    private func highlight(_ fill: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
        return shape.fill(fill)
            .overlay { if contrast == .increased { shape.strokeBorder(Theme.Stroke.strong) } }
            .padding(.horizontal, -Theme.Space.s)
    }

    private func label(_ summary: ThermalMapZoneSummary, name: String, value: String, median: String,
                       onDrawing: Bool, isSelected: Bool) -> some View {
        let heat = tempHeat(summary.hottest, minC: ThermalMapView.minC, maxC: ThermalMapView.maxC)
        let swatch = RoundedRectangle(cornerRadius: 3, style: .continuous)
        let detail = summary.count > 1
            ? loc.pick(" · \(summary.count) sensors · median \(median)", " · \(summary.count) capteurs · médiane \(median)")
            : loc.pick(" · 1 sensor", " · 1 capteur")
        return HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
            // Outlined, not filled, for a zone the drawing does not show: shape, not colour, tells them apart.
            Group { if onDrawing { swatch.fill(heat) } else { swatch.strokeBorder(heat, lineWidth: 1.5) } }
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text(name)
                        .font(Theme.Typo.body)
                        .foregroundStyle(onDrawing ? Theme.Ink.primary : Theme.Ink.secondary)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(Theme.Typo.caption.weight(.semibold))
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                    // A row value: tabular digits keep it still, it does not roll.
                    Text(value)
                        .font(Theme.Typo.body.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.primary)
                }
                Text("\(Text(summary.hottestKey).monospaced())\(detail)")
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .lineLimit(1)
            }
        }
    }
}
