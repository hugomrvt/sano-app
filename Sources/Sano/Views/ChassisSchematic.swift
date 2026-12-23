import SwiftUI
import SanoCore

/// One live fan reading, from an SMC `F*Ac` key.
struct FanReading: Equatable {
    let key: String
    let rpm: Double
}

/// The temperature sensors of one zone, reduced to what the panes show.
struct ThermalMapZoneSummary: Identifiable {
    let zone: ThermalZone
    /// °C of the hottest sensor: the zone's value everywhere (drawing, lists, Overview),
    /// so the app never shows two numbers for one zone.
    let hottest: Double
    /// Raw SMC key of that sensor.
    let hottestKey: String
    /// Upper median, an actual reading: next to `hottest` it shows an outlier as one.
    let median: Double
    let count: Int
    var id: ThermalZone { zone }
}

extension DashboardModel {
    /// One entry per zone with at least one temperature sample, in `ThermalZone.allCases` order.
    func thermalMapZoneSummaries() -> [ThermalMapZoneSummary] {
        var buckets: [ThermalZone: [(key: String, value: Double)]] = [:]
        // The provider labels every sample with its SMC key; one without a key has no identity to show.
        for sample in samples(.sensorTemperature) {
            guard let key = sample.labels["key"] else { continue }
            buckets[ThermalZone.from(smcKey: key), default: []].append((key, sample.value))
        }
        return ThermalZone.allCases.compactMap { zone in
            // Key as tiebreak, so two sensors at the same value do not swap between ticks.
            guard let sorted = buckets[zone]?.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }),
                  let top = sorted.last else { return nil }
            return ThermalMapZoneSummary(zone: zone, hottest: top.value, hottestKey: top.key,
                                         median: sorted[sorted.count / 2].value, count: sorted.count)
        }
    }

    /// Fan readings sorted by SMC key (F0Ac, F1Ac…), so index n is fan n.
    func sensorsFanReadings() -> [FanReading] {
        samples(.sensorFanRPM)
            .compactMap { sample in sample.labels["key"].map { FanReading(key: $0, rpm: sample.value) } }
            .sorted { $0.key < $1.key }
    }
}

/// Thermal schematic of the Mac the app runs on: one drawing per `MacChassis`,
/// ported from the Verre prototype's `LAY` layouts (560 × 360 view box). Zone heat
/// spots are coloured by live temperatures; fan rotors spin only while the fan
/// reports RPM > 0, Reduce Motion is off and the dashboard is on screen.
///
/// The drawing only places parts. The number of fans drawn comes from the SMC
/// readings when there are any; the chassis default is used only without readings.
struct ChassisSchematic: View {
    @Environment(\.localization) private var loc
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let chassis: MacChassis
    let modelIdentifier: String
    let chip: String
    let heat: [ThermalZone: Double]
    let fans: [FanReading]
    let isOnScreen: Bool
    let minC: Double
    let maxC: Double
    /// Zone whose spot is ringed (the Thermal map's hovered list row). The drawing itself
    /// takes no pointer input: it also sits inside the Overview tile's button.
    var highlight: ThermalZone? = nil

    var body: some View {
        let lay = layout()
        VStack(spacing: Theme.Space.s) {
            GeometryReader { geo in
                let s = min(geo.size.width / 560, geo.size.height / 360)
                let ox = (geo.size.width - 560 * s) / 2
                let oy = (geo.size.height - 360 * s) / 2
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, _ in
                        ctx.translateBy(x: ox, y: oy)
                        ctx.scaleBy(x: s, y: s)
                        draw(lay, in: &ctx)
                    }
                    ForEach(lay.fans) { f in
                        FanRotor(spinning: rpm(f.id).map { $0 > 0 } == true && !reduceMotion && isOnScreen)
                            .frame(width: 2 * f.r * s, height: 2 * f.r * s)
                            .position(x: ox + f.x * s, y: oy + f.y * s)
                    }
                    if let highlight, heat[highlight] != nil, let spot = lay.spots[highlight] {
                        Circle()
                            .strokeBorder(Theme.Ink.primary, lineWidth: 1.5)
                            .frame(width: 1.8 * spot.r * s, height: 1.8 * spot.r * s)
                            .position(x: ox + spot.x * s, y: oy + spot.y * s)
                            .allowsHitTesting(false)
                            // One ring per zone: it fades in place instead of sliding to the next spot.
                            .id(highlight)
                            .transition(.opacity)
                    }
                }
                .sanoAnimation(Theme.Motion.outQuick, value: highlight)
            }
            .aspectRatio(560 / 360, contentMode: .fit)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary(lay))

            Text(caption)
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: Copy

    private var fanCount: Int { fans.isEmpty ? chassis.defaultFanCount : fans.count }

    private func rpm(_ index: Int) -> Double? { fans.indices.contains(index) ? fans[index].rpm : nil }

    private var caption: String {
        let top = loc.pick("top view, keyboard removed", "vue de dessus, clavier retiré")
        let side = loc.pick("side section", "coupe de côté")
        let parts: [String?]
        switch chassis {
        case .macBookPro16:
            parts = ["MacBook Pro 16″", top]
        case .macBookPro14:
            parts = ["MacBook Pro 14″ (Pro / Max)", top]
        case .macBookPro14Base:
            parts = [loc.pick("MacBook Pro 14″ (base chip)", "MacBook Pro 14″ (puce de base)"), top,
                     loc.pick("fan side unconfirmed", "côté du ventilateur à confirmer")]
        case .macBookAir:
            parts = ["MacBook Air", top, loc.pick("cell shapes simplified", "forme des cellules simplifiée")]
        case .macBookNeo:
            parts = ["MacBook Neo", top,
                     loc.pick("board position and cells unconfirmed", "position de la carte et cellules à confirmer")]
        case .iMac24:
            parts = ["iMac 24″", loc.pick("front view, display removed", "vue de face, écran retiré"),
                     loc.pick("layout verified on the 2021 model", "disposition vérifiée sur le modèle 2021")]
        case .macMini:
            parts = ["Mac mini", side, loc.pick("stack verified on the 2024 model", "empilement vérifié sur le modèle 2024")]
        case .macStudio:
            parts = ["Mac Studio", side,
                     loc.pick("stack verified on the 2022 generation", "empilement vérifié sur la génération 2022")]
        case .macPro:
            parts = ["Mac Pro", loc.pick("side view, panel removed", "vue de côté, panneau retiré"),
                     loc.pick("blower position unconfirmed", "emplacement de la soufflerie à confirmer")]
        case .undrawn:
            parts = [loc.pick("No chassis plan for this model yet", "Pas encore de plan de châssis pour ce modèle"),
                     loc.pick("logical schematic", "schéma logique"), modelIdentifier]
        case .unknown:
            parts = [loc.pick("Model not recognised", "Modèle non reconnu"),
                     loc.pick("logical schematic, no real position is claimed",
                       "schéma logique, aucune position réelle n’est affirmée"),
                     modelIdentifier.isEmpty ? nil : modelIdentifier]
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private func accessibilitySummary(_ lay: Layout) -> String {
        var items = [loc.pick("Thermal schematic", "Schéma thermique") + ", " + caption]
        for zone in ThermalZone.allCases where lay.spots[zone] != nil {
            if let c = heat[zone] { items.append("\(loc[zone.localizedKey]) \(PaneFormat.celsius(c, fraction: 0))") }
        }
        for (n, f) in fans.enumerated() {
            items.append(loc.pick("Fan", "Ventilateur") + " \(n + 1) \(Int(f.rpm.rounded())) " + loc.pick("RPM", "tr/min"))
        }
        return items.joined(separator: ", ")
    }

    // MARK: Layout model

    fileprivate enum Style { case chassis, part, dashed, heatsink, board, arrow }

    fileprivate enum Part {
        case shape(Path, Style)
        case label(CGPoint, String, UnitPoint)
    }

    fileprivate struct Fan: Identifiable {
        let id: Int
        let x, y, r: CGFloat
    }

    fileprivate struct Layout {
        var parts: [Part] = []
        var fans: [Fan] = []
        var spots: [ThermalZone: (x: CGFloat, y: CGFloat, r: CGFloat)] = [:]

        mutating func bx(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                         _ r: CGFloat = 7, _ style: Style = .part) {
            parts.append(.shape(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r), style))
        }

        /// SVG `text-anchor`: `.bottom` = middle, `.bottomLeading` = start, `.bottomTrailing` = end.
        mutating func tx(_ x: CGFloat, _ y: CGFloat, _ s: String, _ a: UnitPoint = .bottom) {
            parts.append(.label(CGPoint(x: x, y: y), s, a))
        }

        mutating func line(_ style: Style, _ points: [CGPoint], closed: Bool = false) {
            var p = Path()
            p.addLines(points)
            if closed { p.closeSubpath() }
            parts.append(.shape(p, style))
        }

        /// Fan ring + RPM label; blades and hub are drawn by `FanRotor`.
        mutating func fan(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ n: Int,
                          _ lx: CGFloat? = nil, _ ly: CGFloat? = nil) {
            parts.append(.shape(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), .part))
            fans.append(Fan(id: n, x: x, y: y, r: r))
            fanLabels.append((n, CGPoint(x: lx ?? x, y: ly ?? y + r + 19)))
        }
        var fanLabels: [(Int, CGPoint)] = []
    }

    private static func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    // MARK: Per-chassis drawings (ported from the prototype's LAY)

    /// Where each zone sits on a chassis drawing (x, y, radius in the 560 × 360 view box).
    /// It depends on the chassis only, so the panes can ask which zones a drawing places.
    fileprivate static func spots(for chassis: MacChassis) -> [ThermalZone: (x: CGFloat, y: CGFloat, r: CGFloat)] {
        switch chassis {
        case .macBookPro16, .macBookPro14, .macBookPro14Base:
            [.cpu: (252, 102, 60), .gpu: (318, 80, 40), .memory: (318, 124, 34),
             .power: (374, 100, 30), .battery: (280, 187, 44), .palmRest: (144, 300, 38)]
        case .macBookAir:
            [.cpu: (262, 65, 40), .gpu: (304, 65, 30), .power: (359, 65, 24),
             .battery: (280, 156, 46), .palmRest: (110, 292, 38)]
        case .macBookNeo:
            [.cpu: (280, 54, 36), .battery: (280, 152, 46), .palmRest: (110, 292, 38)]
        case .iMac24:
            [.cpu: (262, 277, 30), .gpu: (300, 277, 24)]
        case .macMini:
            [.cpu: (290, 151, 30), .power: (372, 151, 22)]
        case .macStudio:
            [.cpu: (290, 171, 30), .power: (370, 171, 22)]
        case .macPro:
            [.cpu: (276, 90, 40), .gpu: (332, 90, 32)]
        case .undrawn, .unknown:
            [.cpu: (110, 136, 44), .gpu: (196, 136, 36), .power: (335, 136, 32), .battery: (465, 136, 34)]
        }
    }

    /// The zones `chassis`'s drawing has a place for.
    static func placedZones(for chassis: MacChassis) -> Set<ThermalZone> {
        Set(spots(for: chassis).keys)
    }

    private func layout() -> Layout {
        var g = Layout()
        g.spots = Self.spots(for: chassis)
        let pt = Self.pt
        let chip = chip.uppercased()
        let battery = loc.pick("BATTERY", "BATTERIE")
        let board = loc.pick("LOGIC BOARD", "CARTE MÈRE")
        let psu = loc.pick("POWER SUPPLY", "ALIMENTATION")
        func trackpad() {
            g.bx(190, 214, 180, 118, 9, .dashed)
            g.tx(280, 277, "TRACKPAD")
        }

        switch chassis {
        case .macBookPro16, .macBookPro14, .macBookPro14Base:
            let two = fanCount > 1
            g.bx(8, 8, 544, 344, 24, .chassis)
            g.line(.board, two ? [pt(150, 72), pt(192, 50), pt(368, 50), pt(410, 72)]
                               : [pt(150, 72), pt(192, 50), pt(300, 50)])
            g.bx(166, 42, two ? 228 : 330, 112, 9)
            g.bx(218, 62, 126, 78, 8)
            g.bx(356, 68, 30, 26, 3)
            g.bx(356, 102, 30, 26, 3)
            g.tx(222, 57, chip, .bottomLeading)
            g.fan(108, 96, 45, 0)
            if two { g.fan(452, 96, 45, 1) }
            for x in [30, 108, 382, 460] as [CGFloat] { g.bx(x, 186, 70, 146) }
            g.bx(190, 170, 86, 34)
            g.bx(284, 170, 86, 34)
            g.tx(65, 202, battery)
            trackpad()

        case .macBookAir:
            g.bx(8, 8, 544, 344, 24, .chassis)
            for x in [36, 136, 334, 434] as [CGFloat] { g.bx(x, 17, 90, 11, 5) }
            g.tx(280, 26, loc.pick("SPEAKERS", "HAUT-PARLEURS"))
            g.bx(70, 38, 420, 54, 9)
            g.bx(232, 44, 96, 42, 7)
            g.bx(344, 50, 30, 30, 3)
            g.tx(84, 60, board, .bottomLeading)
            g.tx(84, 74, chip, .bottomLeading)
            g.bx(40, 108, 236, 96)
            g.bx(284, 108, 236, 96)
            g.bx(40, 214, 140, 122)
            g.bx(380, 214, 140, 122)
            g.tx(52, 124, battery, .bottomLeading)
            trackpad()

        case .macBookNeo:
            g.bx(8, 8, 544, 344, 24, .chassis)
            g.bx(150, 34, 260, 40, 9)
            g.bx(256, 40, 48, 28, 6)
            g.tx(164, 58, chip, .bottomLeading)
            g.bx(40, 96, 480, 104, 10)
            g.tx(52, 112, battery, .bottomLeading)
            trackpad()

        case .iMac24:
            let spk = loc.pick("SPK", "H.-P.")
            g.bx(60, 10, 440, 300, 16, .chassis)
            g.line(.chassis, [pt(228, 310), pt(332, 310), pt(348, 350), pt(212, 350)], closed: true)
            g.bx(74, 24, 412, 186, 8, .dashed)
            g.tx(280, 120, loc.pick("24″ DISPLAY", "ÉCRAN 24″"))
            g.bx(80, 258, 58, 38, 6)
            g.bx(422, 258, 58, 38, 6)
            g.tx(109, 280, spk)
            g.tx(451, 280, spk)
            g.line(.board, [pt(192, 262), pt(368, 262)])
            g.bx(214, 254, 132, 46, 7)
            g.bx(240, 260, 80, 34, 6)
            g.tx(280, 247, chip)
            g.fan(170, 277, 21, 0, 170, 232)
            if fanCount > 1 { g.fan(390, 277, 21, 1, 390, 232) }

        case .macMini:
            g.bx(130, 96, 300, 136, 30, .chassis)
            g.bx(200, 232, 160, 14, 7, .chassis)
            g.bx(150, 108, 260, 24, 6)
            g.tx(444, 124, psu, .bottomLeading)
            g.bx(150, 138, 260, 26, 6)
            g.bx(262, 142, 56, 18, 4)
            g.tx(444, 155, "\(board) · \(chip)", .bottomLeading)
            g.bx(150, 170, 260, 50, 8)
            g.bx(300, 178, 96, 34, 6, .heatsink)
            g.tx(444, 192, loc.pick("FAN", "VENTILATEUR"), .bottomLeading)
            g.tx(444, 204, loc.pick("AND HEATSINK", "ET DISSIPATEUR"), .bottomLeading)
            g.fan(232, 195, 19, 0, 66, 190)
            g.line(.arrow, [pt(236, 264), pt(236, 252)])
            g.line(.arrow, [pt(230, 258), pt(236, 252), pt(242, 258)])
            g.line(.arrow, [pt(324, 252), pt(324, 264)])
            g.line(.arrow, [pt(318, 258), pt(324, 264), pt(330, 258)])
            g.tx(280, 284, loc.pick("AIR IN AND OUT THROUGH THE BASE", "ENTRÉE ET SORTIE D’AIR PAR LA BASE"))

        case .macStudio:
            g.bx(140, 60, 280, 176, 30, .chassis)
            g.bx(196, 236, 168, 12, 6, .chassis)
            g.bx(160, 72, 240, 40, 8)
            g.fan(232, 92, 15, 0, 66, 82)
            g.fan(328, 92, 15, 1, 66, 122)
            g.tx(434, 96, loc.pick("2 FANS", "2 VENTILATEURS"), .bottomLeading)
            g.bx(160, 116, 240, 38, 6, .heatsink)
            g.tx(434, 139, loc.pick("HEATSINK", "DISSIPATEUR"), .bottomLeading)
            g.bx(160, 158, 240, 26, 6)
            g.bx(252, 162, 76, 18, 4)
            g.tx(434, 175, "\(board) · \(chip)", .bottomLeading)
            g.bx(160, 190, 240, 34, 8)
            g.tx(434, 211, psu, .bottomLeading)
            for x in [250, 310] as [CGFloat] {
                g.line(.arrow, [pt(x, 268), pt(x, 256)])
                g.line(.arrow, [pt(x - 6, 262), pt(x, 256), pt(x + 6, 262)])
            }
            g.line(.arrow, [pt(424, 76), pt(440, 76)])
            g.line(.arrow, [pt(434, 70), pt(440, 76), pt(434, 82)])
            g.tx(280, 288, loc.pick("AIR IN THROUGH THE BASE, OUT THE BACK", "ENTRÉE D’AIR PAR LA BASE, SORTIE À L’ARRIÈRE"))

        case .macPro:
            g.bx(120, 14, 320, 316, 14, .chassis)
            g.bx(150, 330, 40, 12, 4, .chassis)
            g.bx(370, 330, 40, 12, 4, .chassis)
            for n in 0..<3 {
                let dy = CGFloat(n) * 92
                g.fan(170, 72 + dy, 36, n, 62, 68 + dy)
            }
            g.bx(224, 28, 202, 288, 8)
            g.bx(244, 44, 120, 92, 8, .heatsink)
            g.tx(244, 151, chip + " · " + loc.pick("HEATSINK", "DISSIPATEUR"), .bottomLeading)
            for n in 0..<7 { g.bx(244, 162 + CGFloat(n) * 21, n == 6 ? 84 : 168, 13, 3) }
            g.tx(420, 311, loc.pick("7 PCIE SLOTS", "7 EMPLACEMENTS PCIE"), .bottomTrailing)
            g.fan(392, 82, 20, 3, 500, 78)
            g.tx(500, 108, loc.pick("BLOWER", "SOUFFLERIE"))

        case .undrawn, .unknown:
            g.tx(280, 42, loc.pick("LOGICAL SCHEMATIC · NO CHASSIS PLAN", "SCHÉMA LOGIQUE · AUCUN PLAN DE CHÂSSIS"))
            g.bx(40, 62, 220, 128, 14)
            g.tx(56, 82, loc.pick("CHIP", "PUCE"), .bottomLeading)
            g.bx(280, 62, 110, 128, 14)
            g.tx(296, 82, loc.pick("STORAGE", "STOCKAGE"), .bottomLeading)
            g.bx(410, 62, 110, 128, 14)
            g.tx(426, 82, battery, .bottomLeading)
            g.bx(40, 206, 480, 128, 14)
            g.tx(56, 226, loc.pick("FANS · COUNT READ FROM THE SMC", "VENTILATEURS · NOMBRE LU DANS LE SMC"), .bottomLeading)
            if fanCount > 0 { g.fan(200, 262, 28, 0) }
            if fanCount > 1 { g.fan(360, 262, 28, 1) }
        }
        return g
    }

    // MARK: Drawing

    private func draw(_ lay: Layout, in ctx: inout GraphicsContext) {
        for part in lay.parts {
            switch part {
            case let .shape(path, style):
                switch style {
                case .chassis:
                    ctx.fill(path, with: .color(Theme.Surface.well))
                    ctx.stroke(path, with: .color(Theme.Stroke.hairline), lineWidth: 1)
                case .part:
                    ctx.stroke(path, with: .color(Theme.Ink.tertiary), lineWidth: 1)
                case .dashed:
                    ctx.stroke(path, with: .color(Theme.Ink.tertiary), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                case .heatsink:
                    ctx.fill(path, with: .color(Theme.Surface.well))
                    ctx.stroke(path, with: .color(Theme.Ink.tertiary), lineWidth: 1)
                case .board:
                    ctx.stroke(path, with: .color(Theme.Ink.tertiary.opacity(0.6)), lineWidth: 4)
                case .arrow:
                    ctx.stroke(path, with: .color(Theme.Semantic.brand),
                               style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                }
            case let .label(p, s, a):
                ctx.draw(Self.partLabel(s), at: p, anchor: a)
            }
        }

        for (n, p) in lay.fanLabels {
            let value = rpm(n).map { "\(Int($0.rounded()))" } ?? "—"
            ctx.draw(Self.valueText(value), at: p, anchor: .bottom)
            let key = fans.indices.contains(n) ? fans[n].key : "F\(n)Ac"
            ctx.draw(Self.partLabel(loc.pick("RPM", "TR/MIN") + " · " + key), at: CGPoint(x: p.x, y: p.y + 12), anchor: .bottom)
        }

        for zone in ThermalZone.allCases {
            guard let spot = lay.spots[zone], let c = heat[zone] else { continue }
            let color = tempHeat(c, minC: minC, maxC: maxC)
            let rect = CGRect(x: spot.x - spot.r, y: spot.y - spot.r, width: 2 * spot.r, height: 2 * spot.r)
            let gradient = Gradient(stops: [
                .init(color: color.opacity(0.9), location: 0),
                .init(color: color.opacity(0.32), location: 0.55),
                .init(color: color.opacity(0), location: 1),
            ])
            ctx.fill(Path(ellipseIn: rect),
                     with: .radialGradient(gradient, center: CGPoint(x: spot.x, y: spot.y), startRadius: 0, endRadius: spot.r))
            if contrast == .increased {
                // A spot that fades to nothing has no edge; give it one at full colour.
                ctx.stroke(Path(ellipseIn: rect.insetBy(dx: 0.45 * spot.r, dy: 0.45 * spot.r)),
                           with: .color(color), lineWidth: 1.5)
            }
            ctx.draw(Self.valueText(PaneFormat.celsius(c, fraction: 0)), at: CGPoint(x: spot.x, y: spot.y + 6), anchor: .bottom)
            ctx.draw(Self.partLabel(loc[zone.localizedKey].uppercased()), at: CGPoint(x: spot.x, y: spot.y + 17), anchor: .bottom)
        }
    }

    /// Prototype `.pl`: 8.5 pt monospaced, secondary ink.
    private static func partLabel(_ s: String) -> Text {
        Text(s).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundColor(Theme.Ink.secondary)
    }

    /// Prototype `.pvv`: 15 pt rounded semibold, tabular digits.
    private static func valueText(_ s: String) -> Text {
        Text(s).font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundColor(Theme.Ink.primary)
    }
}

/// Seven-blade rotor (prototype `rotor`), drawn in a 43-unit box (fan radius 21.5).
/// The timeline is paused unless spinning, so a still fan costs no frames.
private struct FanRotor: View {
    let spinning: Bool

    private static let blade: Path = {
        var p = Path()
        p.move(to: CGPoint(x: 0, y: -4))
        p.addCurve(to: CGPoint(x: 3, y: -17), control1: CGPoint(x: 6, y: -8), control2: CGPoint(x: 8, y: -14))
        return p
    }()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 12, paused: !spinning)) { timeline in
            // Prototype: one turn per 1.1 s.
            let turn = spinning ? timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1 : 0
            Canvas { ctx, size in
                let k = size.width / 43
                ctx.translateBy(x: size.width / 2, y: size.height / 2)
                ctx.scaleBy(x: k, y: k)
                var rotor = ctx
                rotor.rotate(by: .degrees(turn * 360))
                for b in 0..<7 {
                    var c = rotor
                    c.rotate(by: .degrees(Double(b) * 51.43))
                    c.stroke(Self.blade, with: .color(Theme.Ink.secondary),
                             style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                }
                ctx.fill(Path(ellipseIn: CGRect(x: -2.8, y: -2.8, width: 5.6, height: 5.6)),
                         with: .color(Theme.Ink.secondary))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Live wrapper

/// The schematic fed straight from the live model, for surfaces that only need the
/// drawing (the Overview thermal tile). Each zone shows its hottest sensor.
struct LiveChassisSchematic: View {
    @Environment(DashboardModel.self) private var dashboard

    var body: some View {
        OverviewChassis(
            heat: Dictionary(uniqueKeysWithValues: dashboard.thermalMapZoneSummaries().map {
                ($0.zone, ($0.hottest * 2).rounded() / 2)
            }),
            fans: dashboard.sensorsFanReadings().map {
                FanReading(key: $0.key, rpm: ($0.rpm / 50).rounded() * 50)
            }
        ).equatable()
    }
}

// Unrelated dashboard ticks need not rebuild the paths or redraw the canvas.
private struct OverviewChassis: View, Equatable {
    let heat: [ThermalZone: Double]
    let fans: [FanReading]

    var body: some View {
        ChassisSchematic(
            chassis: ThermalMapView.chassis,
            modelIdentifier: ThermalMapView.modelIdentifier,
            chip: ThermalMapView.chip,
            heat: heat,
            fans: fans,
            // Rotors stay still here: the Overview is the home pane, and a running
            // timeline on it would run for as long as the window is open.
            isOnScreen: false,
            minC: ThermalMapView.minC,
            maxC: ThermalMapView.maxC
        )
    }
}
