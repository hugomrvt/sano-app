import SwiftUI
import SanoCore

/// Native metric picker for the lanes. At least one series always stays selected:
/// the last one's toggle is disabled instead of silently snapping back.
struct AnalyticsMetricChips: View {
    @Environment(\.localization) private var loc
    @Binding var selected: Set<MetricKey>

    var body: some View {
        Menu {
            ForEach(AnalyticsMetricFormat.selectableKeys, id: \.self) { key in
                Toggle(AnalyticsMetricFormat.label(key, loc.language), isOn: binding(for: key))
                    .disabled(selected == [key])
            }
        } label: {
            Label(title, systemImage: "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private var title: String {
        let one = selected.count == 1
        return loc.pick(one ? "Metric (1)" : "Metrics (\(selected.count))",
                        one ? "Métrique (1)" : "Métriques (\(selected.count))")
    }

    private func binding(for key: MetricKey) -> Binding<Bool> {
        Binding(
            get: { selected.contains(key) },
            set: { isOn in
                if isOn {
                    selected.insert(key)
                } else if selected.count > 1 {
                    selected.remove(key)
                }
            }
        )
    }
}
