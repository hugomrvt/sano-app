import SwiftUI
import SanoCore

struct FanCurvePointSteppers: View {
    @Environment(\.localization) private var loc
    @Binding var curve: FanCurve
    let point: FanCurvePoint
    let commit: (FanCurve) -> Void

    var body: some View {
        let domain = FanCurve.temperatureDomain
        HStack(spacing: Theme.Space.l) {
            Stepper(value: Binding(get: { point.tempC },
                                   set: { commit(curve.moving(point.id, tempC: $0.rounded(), dutyPercent: nil, in: domain)) }),
                    in: curve.temperatureBounds(of: point.id, in: domain), step: 1) {
                stepperLabel(loc.pick("Temperature", "Température"), PaneFormat.celsius(point.tempC, fraction: 0))
            }
            .accessibilityLabel(loc.pick("Point temperature", "Température du point"))
            .accessibilityValue(loc.pick("\(Int(point.tempC.rounded())) degrees Celsius",
                                         "\(Int(point.tempC.rounded())) degrés Celsius"))

            Stepper(value: Binding(get: { point.dutyPercent },
                                   set: { commit(curve.moving(point.id, tempC: nil, dutyPercent: $0.rounded(), in: domain)) }),
                    in: 0...100, step: 1) {
                stepperLabel(loc.pick("Fan", "Ventilation"), PaneFormat.percent(point.dutyPercent))
            }
            .accessibilityLabel(loc.pick("Fan duty", "Niveau de ventilation"))
            .accessibilityValue(loc.pick("\(Int(point.dutyPercent.rounded())) percent",
                                         "\(Int(point.dutyPercent.rounded())) pour cent"))
        }
    }

    private func stepperLabel(_ label: String, _ value: String) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Text(label).foregroundStyle(Theme.Ink.secondary)
            Text(value).monospacedDigit().foregroundStyle(Theme.Ink.primary)
        }
    }
}
