import SwiftUI
import Charts
import SanoCore

// MARK: - Editor

/// The curve as the engine runs it, and the handles that shape it.
///
/// The chart is a staircase: a point's duty holds from its temperature up to the
/// next point, and left of the first point no step applies (the firmware zone).
/// A handle is dragged, nudged with the arrow keys, or set with the steppers under
/// the chart; every path goes through `FanCurve.moving`, so the result is always
/// sorted and monotonic. `onCommit` fires once per finished edit (a released drag, a
/// key press, a stepper click), never per drag frame.
struct FanCurveEditor: View {
    @Environment(\.localization) private var loc
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    @Binding var curve: FanCurve
    /// The fans the curve drives, for the speed a duty maps to. Empty hides every RPM.
    let fans: [FanInfo]
    /// The hottest sensor right now, the reading curve steps are driven by. `nil`
    /// hides the marker and the Now row: nothing stands in for a missing reading.
    let liveTempC: Double?
    let chartHeight: CGFloat
    /// Steppers above the RPM read-back and the add / remove buttons, instead of beside.
    let compactInspector: Bool
    let onCommit: (FanCurve) -> Void

    private let temperatureDomain = FanCurve.temperatureDomain

    @State private var selectedPointID: UUID?
    @State private var hoveredID: UUID?
    /// The curve as it was at pointer-down; every drag frame is recomputed from it.
    @State private var dragOrigin: FanCurve?
    /// Resets when the drag ends and when it is cancelled.
    @GestureState private var draggingID: UUID?
    @FocusState private var focusedPoint: UUID?

    private static let plotSpace = "fanCurvePlot"
    private static let dutyTicks: [Double] = [0, 25, 50, 75, 100]
    private static let editKeys: Set<KeyEquivalent> = [.leftArrow, .rightArrow, .upArrow, .downArrow, .delete, .deleteForward]
    /// Closes the last step at the right edge of the plot.
    private static let endPointID = UUID()
    /// The app's fan-series colour. For the line, the area and resting handles only.
    private static let curveColor = Theme.metricColor(.sensorFanRPM)

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            chart
            if let liveTempC {
                Text(nowText(liveTempC))
                    .font(Theme.Typo.callout)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let point = selectedPoint {
                Divider()
                inspector(point)
            }
        }
        .onChange(of: draggingID) { _, dragging in
            // Ended or cancelled: settle on whole units, then commit once.
            guard dragging == nil, dragOrigin != nil else { return }
            dragOrigin = nil
            commit(curve.rounded())
        }
        .onChange(of: focusedPoint) { _, focused in
            if let focused { selectedPointID = focused }
        }
    }

    /// The steppers always have a subject: the selection, else the first point.
    private var selectedPoint: FanCurvePoint? {
        curve.points.first { $0.id == selectedPointID } ?? curve.points.first
    }

    // MARK: Chart

    private var chart: some View {
        let axisFan = sharedEnvelopeFan
        return Chart {
            if let first = curve.points.first {
                // Left of the first point no step applies: the firmware's zone.
                RectangleMark(xStart: .value("From", temperatureDomain.lowerBound), xEnd: .value("To", first.tempC),
                              yStart: .value("Low", 0), yEnd: .value("High", 100))
                    .foregroundStyle(Theme.Surface.well)
                if contrast == .increased {
                    RuleMark(x: .value("First point", first.tempC))
                        .foregroundStyle(Theme.Stroke.strong)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            // `.stepStart`: each point starts its step, so its duty holds up to the
            // next point. That is the engine's behaviour (highest engaged rule wins).
            ForEach(stepPoints) { point in
                AreaMark(x: .value("Temperature", point.tempC), y: .value("Duty", point.dutyPercent))
                    .foregroundStyle(areaGradient(Self.curveColor))
                    .interpolationMethod(.stepStart)
            }
            ForEach(stepPoints) { point in
                LineMark(x: .value("Temperature", point.tempC), y: .value("Duty", point.dutyPercent))
                    .foregroundStyle(Self.curveColor)
                    .interpolationMethod(.stepStart)
                    .lineStyle(StrokeStyle(lineWidth: contrast == .increased ? 3 : 2, lineCap: .round, lineJoin: .round))
            }
        }
        .chartXScale(domain: temperatureDomain)
        .chartYScale(domain: 0...100)
        .chartXAxis {
            AxisMarks(values: .stride(by: 10)) { value in
                AxisGridLine(stroke: Theme.Chart.gridStroke).foregroundStyle(Theme.Stroke.hairline)
                AxisValueLabel {
                    if let degrees = value.as(Double.self) { axisText("\(Int(degrees.rounded()))°") }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: Self.dutyTicks) { value in
                AxisGridLine(stroke: Theme.Chart.gridStroke).foregroundStyle(Theme.Stroke.hairline)
                AxisValueLabel {
                    if let duty = value.as(Double.self) { axisText(PaneFormat.percent(duty)) }
                }
            }
            // "Percent of what": the same ticks as speeds, when every fan agrees on them.
            AxisMarks(position: .leading, values: axisFan == nil ? [] : Self.dutyTicks) { value in
                AxisValueLabel {
                    if let axisFan, let duty = value.as(Double.self) {
                        axisText(grouped(axisFan.rpm(forPercent: duty)))
                    }
                }
            }
        }
        .chartXAxisLabel(position: .bottom, alignment: .center) {
            axisText(loc.pick("Hottest sensor (°C)", "Capteur le plus chaud (°C)"))
        }
        .chartYAxisLabel(position: .top, alignment: .leading) {
            if axisFan != nil { axisText(loc.pick("RPM", "tr/min")) }
        }
        .chartPlotStyle { $0.border(Color.clear) }
        // Hides the generated mark elements only: the overlay below is the editor
        // VoiceOver uses, one element per handle.
        .accessibilityHidden(true)
        .chartOverlay { proxy in overlay(proxy) }
        .frame(height: chartHeight)
    }

    private func axisText(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typo.caption2)
            .monospacedDigit()
            .foregroundStyle(Theme.Ink.tertiary)
    }

    /// The points plus one at the right edge, so the last step reaches it.
    private var stepPoints: [FanCurvePoint] {
        guard let last = curve.points.last else { return [] }
        return curve.points + [FanCurvePoint(id: Self.endPointID, tempC: temperatureDomain.upperBound,
                                             dutyPercent: last.dutyPercent)]
    }

    /// A fan standing for all of them, when they share one known envelope.
    private var sharedEnvelopeFan: FanInfo? {
        guard let first = fans.first, first.maxRPM > first.effectiveFloor,
              fans.allSatisfy({ $0.effectiveFloor == first.effectiveFloor && $0.maxRPM == first.maxRPM })
        else { return nil }
        return first
    }

    // MARK: Overlay: handles, live marker, read-out

    /// Linear map between curve values and overlay points, taken from the chart's own
    /// scale. A drag is converted with it rather than with `proxy.value(atX:)`, which
    /// gives up once the pointer leaves the plot.
    private struct PlotScale {
        let plot: CGRect
        /// Overlay position of (domain lower bound, 0 %).
        let origin: CGPoint
        let perDegree: CGFloat
        let perPercent: CGFloat
        let coolest: Double

        init?(_ proxy: ChartProxy, plot: CGRect, domain: ClosedRange<Double>) {
            guard let x0 = proxy.position(forX: domain.lowerBound), let x1 = proxy.position(forX: domain.upperBound),
                  let y0 = proxy.position(forY: 0.0), let y1 = proxy.position(forY: 100.0),
                  x1 > x0, y0 > y1 else { return nil }
            self.plot = plot
            origin = CGPoint(x: plot.minX + x0, y: plot.minY + y0)
            perDegree = (x1 - x0) / (domain.upperBound - domain.lowerBound)
            perPercent = (y0 - y1) / 100
            coolest = domain.lowerBound
        }

        func point(tempC: Double, duty: Double) -> CGPoint {
            CGPoint(x: origin.x + (tempC - coolest) * perDegree, y: origin.y - duty * perPercent)
        }
        func tempC(atX x: CGFloat) -> Double { coolest + (x - origin.x) / perDegree }
        func duty(atY y: CGFloat) -> Double { (origin.y - y) / perPercent }
    }

    @ViewBuilder
    private func overlay(_ proxy: ChartProxy) -> some View {
        GeometryReader { geo in
            if let frame = proxy.plotFrame, let scale = PlotScale(proxy, plot: geo[frame], domain: temperatureDomain) {
                ZStack {
                    // Under the handles: a double-click on the plot adds a point there.
                    // The plot has no single-click action, so this costs no delay.
                    Color.clear
                        .contentShape(Rectangle())
                        .frame(width: scale.plot.width, height: scale.plot.height)
                        .position(x: scale.plot.midX, y: scale.plot.midY)
                        .gesture(SpatialTapGesture(count: 2, coordinateSpace: .named(Self.plotSpace)).onEnded { tap in
                            insert(tempC: scale.tempC(atX: tap.location.x), dutyPercent: scale.duty(atY: tap.location.y))
                        })
                        .accessibilityHidden(true)
                    firmwareLabel(scale)
                    liveMarker(scale)
                    ForEach(Array(curve.points.enumerated()), id: \.element.id) { index, point in
                        handle(point, index: index, scale: scale)
                    }
                    readout(scale)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // A stable space for the drag: measured in the handle's own (moving)
                // space, the translation would feed back on itself.
                .coordinateSpace(.named(Self.plotSpace))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(loc.pick("Fan curve editor", "Éditeur de courbe ventilateur"))
                .accessibilityValue(summary)
            }
        }
    }

    private var summary: String {
        let count = curve.points.count
        let low = Int((curve.points.first?.tempC ?? temperatureDomain.lowerBound).rounded())
        let high = Int((curve.points.last?.tempC ?? temperatureDomain.upperBound).rounded())
        return loc.pick("\(count) points, from \(low) to \(high) degrees Celsius",
                        "\(count) points, de \(low) à \(high) degrés Celsius")
    }

    /// Names the shaded zone when it is wide enough to hold the words; the caption
    /// under the card explains it at any width.
    @ViewBuilder
    private func firmwareLabel(_ scale: PlotScale) -> some View {
        if let first = curve.points.first {
            let width = (first.tempC - temperatureDomain.lowerBound) * scale.perDegree
            if width >= 84 {
                Text(loc.pick("Firmware auto", "Auto (firmware)"))
                    .font(Theme.Typo.caption2)
                    .foregroundStyle(Theme.Ink.tertiary)
                    .frame(width: width - 12, height: scale.plot.height - 12, alignment: .bottomLeading)
                    .position(x: scale.origin.x + width / 2, y: scale.plot.midY)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Where the Mac is on the curve right now. Decoration: the Now row says it in words.
    @ViewBuilder
    private func liveMarker(_ scale: PlotScale) -> some View {
        if let liveTempC, temperatureDomain.contains(liveTempC) {
            let x = scale.point(tempC: liveTempC, duty: 0).x
            ZStack {
                Rectangle()
                    .fill(Theme.Stroke.strong)
                    .frame(width: 1, height: scale.plot.height)
                    .position(x: x, y: scale.plot.midY)
                // No dot in the firmware zone: no step applies there, and a dot on the
                // baseline would read as "0 %".
                if let duty = curve.stepDuty(at: liveTempC) {
                    Circle()
                        .fill(Theme.Ink.primary)
                        .frame(width: 8, height: 8)
                        .position(scale.point(tempC: liveTempC, duty: duty))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .sanoAnimation(Theme.Motion.outQuick, value: liveTempC)
        }
    }

    private func handle(_ point: FanCurvePoint, index: Int, scale: PlotScale) -> some View {
        let isSelected = selectedPoint?.id == point.id
        let isDragging = draggingID == point.id
        // Selection is never colour alone: the selected handle is also larger, in every
        // setting. Growing under the pointer is motion, and goes with Reduce Motion.
        let lifted = !reduceMotion && (isDragging || hoveredID == point.id)
        let grow: CGFloat = isDragging && lifted ? 1.4 : (lifted || isSelected) ? 1.2 : 1
        return Circle()
            .fill(isSelected ? Theme.Ink.primary : Self.curveColor)
            .overlay { Circle().strokeBorder(contrast == .increased ? Theme.Ink.primary : Theme.Surface.base, lineWidth: 2) }
            .frame(width: 12, height: 12)
            .scaleEffect(grow)
            .animation(reduceMotion ? nil : .easeOut(duration: Theme.Motion.micro), value: grow)
            // 12 pt drawn, 24 pt to hit: 6 pt of slop on each side.
            .frame(width: 24, height: 24)
            .contentShape(Circle())
            .contentShape(.focusEffect, Circle())
            .focusable(interactions: .edit)
            .focused($focusedPoint, equals: point.id)
            .onKeyPress(keys: Self.editKeys, phases: [.down, .repeat]) { press in
                let step: Double = press.modifiers.contains(.shift) ? 5 : 1
                switch press.key {
                case .leftArrow:  nudge(point.id, temp: -step)
                case .rightArrow: nudge(point.id, temp: step)
                case .upArrow:    nudge(point.id, duty: step)
                case .downArrow:  nudge(point.id, duty: -step)
                default:          remove(point.id)     // Delete, the only other keys asked for
                }
                return .handled
            }
            .onHover { inside in
                // Leaving one handle may arrive after entering the next: only clear our own.
                if inside { hoveredID = point.id } else if hoveredID == point.id { hoveredID = nil }
            }
            .fanCurveGrabCursor(active: isDragging)
            .gesture(drag(point.id, scale: scale))
            .accessibilityElement()
            .accessibilityLabel(loc.pick("Point \(index + 1) of \(curve.points.count)",
                                         "Point \(index + 1) sur \(curve.points.count)"))
            .accessibilityValue(spokenValue(point))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAdjustableAction { direction in
                nudge(point.id, duty: direction == .increment ? 1 : -1)
            }
            .accessibilityAction(named: loc.pick("Increase temperature", "Augmenter la température")) { nudge(point.id, temp: 1) }
            .accessibilityAction(named: loc.pick("Decrease temperature", "Diminuer la température")) { nudge(point.id, temp: -1) }
            .accessibilityAction(named: loc.pick("Remove point", "Supprimer le point")) { remove(point.id) }
            .zIndex(isSelected ? 1 : 0)
            .position(scale.point(tempC: point.tempC, duty: point.dutyPercent))
    }

    /// Direct manipulation. Feedback starts on pointer-down (no minimum distance: no
    /// other gesture competes on a handle). The target is the handle's position at
    /// pointer-down plus the translation, so the grab offset is kept, a click without
    /// movement changes nothing, and neighbours pushed on the way up come back on the
    /// way down. Nothing is animated or persisted while the pointer is down.
    private func drag(_ id: UUID, scale: PlotScale) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.plotSpace))
            .updating($draggingID) { _, dragging, _ in dragging = id }
            .onChanged { value in
                let origin = dragOrigin ?? curve
                if dragOrigin == nil {
                    dragOrigin = curve
                    selectedPointID = id
                    // Explicit: the zero-distance drag swallows the click that would focus it.
                    focusedPoint = id
                }
                guard let start = origin.points.first(where: { $0.id == id }) else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    curve = origin.moving(id,
                                          tempC: start.tempC + value.translation.width / scale.perDegree,
                                          dutyPercent: start.dutyPercent - value.translation.height / scale.perPercent,
                                          in: temperatureDomain)
                }
            }
    }

    /// The value at the source, while a handle is dragged, hovered or focused. The one
    /// floating read-out in the app: it belongs to a handle, not to a plot.
    @ViewBuilder
    private func readout(_ scale: PlotScale) -> some View {
        if let id = draggingID ?? hoveredID ?? focusedPoint, let point = curve.points.first(where: { $0.id == id }) {
            let anchor = scale.point(tempC: point.tempC, duty: point.dutyPercent)
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.tooltip, style: .continuous)
            Text(valueText(point))
                .font(Theme.Typo.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.primary)
                .padding(.horizontal, Theme.Space.s)
                .padding(.vertical, Theme.Space.xs)
                .background(Theme.Surface.overlay, in: shape)
                .overlay { shape.strokeBorder(Theme.Stroke.strong) }
                .fixedSize()
                // Kept off the card's edge; under the handle when there is no room above.
                .position(x: min(max(anchor.x, scale.plot.minX + 64), max(scale.plot.minX + 64, scale.plot.maxX - 64)),
                          y: anchor.y + (anchor.y - scale.plot.minY >= 44 ? -28 : 28))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Inspector

    private func inspector(_ point: FanCurvePoint) -> some View {
        let layout = compactInspector
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s))
            : AnyLayout(HStackLayout(spacing: Theme.Space.l))
        let atMax = curve.points.count >= FanCurve.maxPoints
        let atMin = curve.points.count <= 2
        return layout {
            FanCurvePointSteppers(curve: $curve, point: point, commit: commit)
            HStack(spacing: Theme.Space.s) {
                if let rpm = rpmText(point.dutyPercent) {
                    Text(rpm)
                        .font(Theme.Typo.callout)
                        .monospacedDigit()
                        .foregroundStyle(Theme.Ink.tertiary)
                }
                Spacer(minLength: Theme.Space.s)
                Button(loc.pick("Add point", "Ajouter un point"), systemImage: "plus", action: addNearSelection)
                    .disabled(additionNearSelection == nil)
                    .help(atMax ? loc.pick("A curve can have up to \(FanCurve.maxPoints) points.",
                                           "Une courbe peut comporter jusqu'à \(FanCurve.maxPoints) points.")
                                : loc.pick("Add point", "Ajouter un point"))
                Button(loc.pick("Remove point", "Supprimer le point"), systemImage: "minus") { remove(point.id) }
                    .disabled(atMin)
                    .help(atMin ? loc.pick("A curve needs at least 2 points.", "Une courbe doit comporter au moins 2 points.")
                                : loc.pick("Remove point", "Supprimer le point"))
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    // MARK: Edits

    /// A finished edit: springs to its place, then is handed to the owner once.
    private func commit(_ edited: FanCurve) {
        withAnimation(reduceMotion ? nil : Theme.Motion.selectSpring) { curve = edited }
        onCommit(edited)
    }

    private func nudge(_ id: UUID, temp: Double = 0, duty: Double = 0) {
        guard let point = curve.points.first(where: { $0.id == id }) else { return }
        commit(curve.moving(id,
                            tempC: temp == 0 ? nil : (point.tempC + temp).rounded(),
                            dutyPercent: duty == 0 ? nil : (point.dutyPercent + duty).rounded(),
                            in: temperatureDomain))
    }

    private func insert(tempC: Double, dutyPercent: Double) {
        guard let added = curve.inserting(tempC: tempC, dutyPercent: dutyPercent, in: temperatureDomain) else { return }
        commit(added.curve)
        select(added.id)
    }

    /// Midway to the hotter neighbour (the cooler one from the last point), at the
    /// selected point's duty. `nil` when the curve is full or there is no room.
    private var additionNearSelection: (curve: FanCurve, id: UUID)? {
        let points = curve.points
        guard points.count > 1, let selected = selectedPoint,
              let index = points.firstIndex(where: { $0.id == selected.id }) else { return nil }
        let neighbour = index < points.count - 1 ? points[index + 1] : points[index - 1]
        return curve.inserting(tempC: (selected.tempC + neighbour.tempC) / 2, dutyPercent: selected.dutyPercent,
                               in: temperatureDomain)
    }

    private func addNearSelection() {
        guard let added = additionNearSelection else { return }
        commit(added.curve)
        select(added.id)
    }

    private func remove(_ id: UUID) {
        guard let index = curve.points.firstIndex(where: { $0.id == id }), let shorter = curve.removing(id) else { return }
        commit(shorter)
        select(shorter.points[min(index, shorter.points.count - 1)].id)
    }

    private func select(_ id: UUID) {
        selectedPointID = id
        // After this update: a handle that does not exist yet cannot take focus.
        Task { focusedPoint = id }
    }

    // MARK: Text

    private func grouped(_ rpm: Double) -> String {
        Int(rpm.rounded()).formatted(.number.locale(loc.locale))
    }

    private func rpmText(_ duty: Double) -> String? {
        FanRuleFormat.rpm(forPercent: duty.rounded(), fans: fans, loc)
    }

    /// "62° · 48% · 4,480 RPM", in whole units even mid-drag.
    private func valueText(_ point: FanCurvePoint) -> String {
        ["\(Int(point.tempC.rounded()))°", PaneFormat.percent(point.dutyPercent.rounded()), rpmText(point.dutyPercent)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    private func spokenValue(_ point: FanCurvePoint) -> String {
        let degrees = Int(point.tempC.rounded()), percent = Int(point.dutyPercent.rounded())
        return [loc.pick("\(degrees) degrees Celsius", "\(degrees) degrés Celsius"),
                loc.pick("\(percent) percent", "\(percent) pour cent"),
                rpmText(point.dutyPercent)]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    /// "Curve asks", not "fans run at": the hold and other rules can differ.
    private func nowText(_ tempC: Double) -> String {
        let degrees = Int(tempC.rounded())
        guard let duty = curve.stepDuty(at: tempC) else {
            return loc.pick("Now \(degrees)° → below the first point, firmware auto",
                            "Maintenant \(degrees)° → sous le premier point, auto (firmware)")
        }
        let asks = [PaneFormat.percent(duty.rounded()), rpmText(duty)].compactMap { $0 }.joined(separator: " · ")
        return loc.pick("Now \(degrees)° → curve asks \(asks)", "Maintenant \(degrees)° → la courbe demande \(asks)")
    }
}

private extension View {
    /// The grab hand over a curve handle. macOS 14 has no pointer-style API: it keeps the arrow.
    @ViewBuilder
    func fanCurveGrabCursor(active: Bool) -> some View {
        if #available(macOS 15, *) {
            pointerStyle(active ? .grabActive : .grabIdle)
        } else {
            self
        }
    }
}

// MARK: - Previews

#if DEBUG
private struct FanCurveEditorPreviewHost: View {
    @State private var curve = FanCurve.defaultRamp()
    let fans: [FanInfo]
    let liveTempC: Double?

    var body: some View {
        FanCurveEditor(curve: $curve, fans: fans, liveTempC: liveTempC, chartHeight: 280,
                       compactInspector: true, onCommit: { _ in })
            .padding()
            .frame(width: 460)
            .localization(Localization.shared)
    }
}

#Preview("Curve: two fans, live reading") {
    FanCurveEditorPreviewHost(
        fans: [FanInfo(id: 0, currentRPM: 2305, minRPM: 2317, maxRPM: 6800, safeRPM: 0, targetRPM: 2317),
               FanInfo(id: 1, currentRPM: 2527, minRPM: 2317, maxRPM: 6800, safeRPM: 0, targetRPM: 2502)],
        liveTempC: 68)
}

#Preview("Curve: one fan, no sensor reading") {
    FanCurveEditorPreviewHost(
        fans: [FanInfo(id: 0, currentRPM: 2200, minRPM: 1200, maxRPM: 6000, safeRPM: 1200)],
        liveTempC: nil)
}
#endif
