import SwiftUI
import SanoCore

/// Reports the hottest temperature sensor in whole degrees, the reading curve steps
/// are driven by (`sensorKey: nil`, worst series). Only this leaf re-evaluates on a
/// tick; the curve card redraws when the rounded value changes.
private struct FanHottestSensorWatch: View {
    @Environment(DashboardModel.self) private var dashboard
    let onChange: (Double?) -> Void

    var body: some View {
        // Down, not to nearest: with whole-degree thresholds `floor(t) >= n` matches the
        // engine's `t >= n`, so the step reported is the step that runs.
        Color.clear.onChange(of: dashboard.samples(.sensorTemperature).map(\.value).max()?.rounded(.down), initial: true) { _, hottest in
            onChange(hottest)
        }
    }
}

// MARK: - Fan curve card

struct FanCurveCard: View, Equatable {
    @Environment(\.localization) private var loc
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let fans: [FanInfo]
    let applied: FanCurve?
    let hasCurveRules: Bool
    let locked: Bool
    let chartHeight: CGFloat
    let compactInspector: Bool
    let onApply: (FanCurve, Double?) -> Void
    let onRemoveApplied: () -> Void

    private static let defaultsKey = "sano.fans.curve"

    @State private var curve = FanCurve.defaultRamp()
    @State private var liveTempC: Double?

    /// The editor reads only the fans' speed bands, and `applied` is rebuilt with fresh
    /// point ids on every pane pass: compare those by value so an RPM tick does not
    /// rebuild the chart. The closures read the pane's live state when called.
    nonisolated static func == (lhs: FanCurveCard, rhs: FanCurveCard) -> Bool {
        lhs.fans.elementsEqual(rhs.fans) {
            $0.id == $1.id && $0.minRPM == $1.minRPM && $0.safeRPM == $1.safeRPM && $0.maxRPM == $1.maxRPM
        }
            && (lhs.applied.map { $0.sameShape(as: rhs.applied) } ?? (rhs.applied == nil))
            && lhs.hasCurveRules == rhs.hasCurveRules && lhs.locked == rhs.locked
            && lhs.chartHeight == rhs.chartHeight && lhs.compactInspector == rhs.compactInspector
    }

    var body: some View {
        let isApplied = curve.sameShape(as: applied)
        ChartCard(title: loc.pick("Fan curve", "Courbe ventilateur"), accent: Theme.metricColor(.sensorFanRPM)) {
            HStack(spacing: Theme.Space.s) {
                if isApplied {
                    Button(loc.pick("Applied", "Appliquée"), systemImage: "checkmark") {}
                        .disabled(true)
                } else {
                    Button(loc.pick("Apply curve", "Appliquer la courbe")) { onApply(curve, liveTempC) }
                        .buttonStyle(.borderedProminent)
                }
                Menu {
                    Button(loc.pick("Revert to applied curve", "Revenir à la courbe appliquée")) {
                        if let applied { replace(with: applied) }
                    }
                    .disabled(applied == nil || isApplied)
                    Button(loc.pick("Reset to default", "Rétablir la courbe par défaut")) { replace(with: .defaultRamp()) }
                    Divider()
                    // No dialog: it hands control back toward the firmware.
                    Button(loc.pick("Remove curve steps from rules", "Retirer les paliers de courbe des règles"),
                           role: .destructive, action: onRemoveApplied)
                        .disabled(!hasCurveRules)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(loc.pick("Curve options", "Options de la courbe"))
                .help(loc.pick("Curve options", "Options de la courbe"))
            }
            .controlSize(.small)
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                FanCurveEditor(curve: $curve, fans: fans, liveTempC: liveTempC, chartHeight: chartHeight,
                               compactInspector: compactInspector, onCommit: persist)
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    caption(loc.pick("Drag a point, or select it and use the arrow keys. Double-click the chart to add a point.",
                                     "Faites glisser un point, ou sélectionnez-le et utilisez les flèches. Double-cliquez sur le graphique pour ajouter un point."))
                    let hold = Int(FanCurve.holdSeconds)
                    caption(loc.pick("Applies to all fans, from the hottest sensor. Each step engages after a \(hold)-second hold. Below the first point the firmware stays in charge.",
                                     "S'applique à tous les ventilateurs, selon le capteur le plus chaud. Chaque palier s'engage après \(hold) secondes de maintien. Sous le premier point, le firmware garde la main."))
                    if isApplied && locked {
                        caption(loc.pick("Saved as rules. Enforced once fan control is unlocked.",
                                         "Enregistrée en règles. Appliquée une fois le contrôle des ventilateurs déverrouillé."))
                    }
                }
            }
        }
        .background(FanHottestSensorWatch { hottest in
            if hottest != liveTempC { liveTempC = hottest }
        })
        .onAppear {
            if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
               let saved = try? JSONDecoder().decode(FanCurve.self, from: data) {
                curve = saved
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typo.caption2)
            .foregroundStyle(Theme.Ink.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func replace(with newCurve: FanCurve) {
        withAnimation(reduceMotion ? nil : Theme.Motion.selectSpring) { curve = newCurve }
        persist(newCurve)
    }

    /// Once per finished edit, never per drag frame.
    private func persist(_ curve: FanCurve) {
        if let data = try? JSONEncoder().encode(curve) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
