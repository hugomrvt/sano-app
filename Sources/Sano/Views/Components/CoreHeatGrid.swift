import SwiftUI
import SanoCore

/// Per-core load as vertical meters, grouped by efficiency / performance cluster.
/// A meter's length carries the load, so nothing rests on colour and no fill reads
/// as an alarm; the index sits under the meter, where it stays legible.
/// Reads `.cpuCoreLoad` samples (labels: `core`, `cluster`).
struct CPUCoreLoadGrid: View {
    @Environment(\.localization) private var loc

    let samples: [MetricSample]
    /// "E" / "P" → mean MHz. A cluster the Mac reports no frequency for is absent.
    var frequencyMHz: [String: Double] = [:]
    /// True in the wide class.
    var clustersSideBySide = false

    /// The one hover channel: the hovered core's reading replaces its cluster's readout.
    @State private var hoveredCore: Int?

    private struct Core: Identifiable {
        let id: Int           // logical core index
        let load: Double      // 0…100
    }

    private struct Cluster: Identifiable {
        let id: String        // "E" / "P"
        let cores: [Core]
        var meanLoad: Double { cores.reduce(0) { $0 + $1.load } / Double(cores.count) }
    }

    private static let columns = [GridItem(.adaptive(minimum: 28, maximum: 40), spacing: 6)]

    /// Efficiency first, as the cores are numbered. A core without an "E" label is a
    /// performance core, which is also the single group of an Intel Mac.
    private var clusters: [Cluster] {
        ["E", "P"].compactMap { key in
            let cores = samples.compactMap { sample -> Core? in
                guard (sample.labels["cluster"] == "E") == (key == "E"),
                      let index = sample.labels["core"].flatMap(Int.init) else { return nil }
                return Core(id: index, load: sample.value)
            }
            .sorted { $0.id < $1.id }
            return cores.isEmpty ? nil : Cluster(id: key, cores: cores)
        }
    }

    var body: some View {
        let clusters = clusters
        let named = clusters.count > 1
        let layout = clustersSideBySide && named
            ? AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Space.xl))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.m))
        layout {
            ForEach(clusters) { cluster in
                let name = named ? loc[cluster.id == "E" ? .systemEfficiencyCores : .systemPerformanceCores] : nil
                VStack(alignment: .leading, spacing: Theme.Space.s) {
                    header(cluster, name: name)
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: Theme.Space.s) {
                        ForEach(cluster.cores) { core in
                            CoreMeter(index: core.id, load: core.load,
                                      hovered: hoveredCore == core.id, clusterName: name)
                                .onHover { inside in
                                    if inside { hoveredCore = core.id } else if hoveredCore == core.id { hoveredCore = nil }
                                }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(accessibilityLabel(cluster, name: name))
                .accessibilityValue(accessibilityValue(cluster))
            }
        }
    }

    /// Name and count, then the readout right beside them: a readout pinned to the
    /// tile's far edge would be a tile's width away from the cluster it describes.
    private func header(_ cluster: Cluster, name: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            if let name {
                Text(verbatim: "\(name) · \(cluster.cores.count)")
                    .font(Theme.Typo.eyebrow)
                    .textCase(.uppercase)
                    .tracking(Theme.Tracking.eyebrow)
            }
            Text(readout(cluster))
                .font(Theme.Typo.caption)
                .monospacedDigit()
        }
        .foregroundStyle(Theme.Ink.secondary)
        .lineLimit(1)
        // The cluster element's own label and value say the same thing.
        .accessibilityHidden(true)
    }

    private func readout(_ cluster: Cluster) -> String {
        if let core = cluster.cores.first(where: { $0.id == hoveredCore }) {
            let load = PaneFormat.percent(core.load)
            return loc.pick("Core \(core.id) · \(load)", "Cœur \(core.id) · \(load)")
        }
        let mean = PaneFormat.percent(cluster.meanLoad)
        let average = loc.pick("avg \(mean)", "moy. \(mean)")
        guard let megahertz = frequencyMHz[cluster.id] else { return average }
        return "\(average) · \(PaneFormat.gigahertz(megahertz))"
    }

    private func accessibilityLabel(_ cluster: Cluster, name: String?) -> String {
        let count = cluster.cores.count
        let cores = loc.string(count == 1 ? .cpuCoresCountOne : .cpuCoresCountOther, count)
        return name.map { "\($0), \(cores)" } ?? cores
    }

    private func accessibilityValue(_ cluster: Cluster) -> String {
        let mean = PaneFormat.percent(cluster.meanLoad)
        let average = loc.pick("average \(mean)", "moyenne \(mean)")
        guard let megahertz = frequencyMHz[cluster.id] else { return average }
        return "\(average), \(PaneFormat.gigahertz(megahertz))"
    }

    /// One core: a track with a fill rising from the bottom, the index below.
    private struct CoreMeter: View {
        @Environment(\.localization) private var loc
        @Environment(\.colorSchemeContrast) private var contrast

        let index: Int
        let load: Double          // 0…100
        let hovered: Bool
        let clusterName: String?  // nil when the Mac has a single cluster

        var body: some View {
            let fraction = min(max(load, 0), 100) / 100
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            let core = loc.pick("Core \(index)", "Cœur \(index)")
            VStack(spacing: 2) {
                Theme.Surface.well
                    .overlay {
                        // A transform, not a frame: a new sample never re-lays-out the grid.
                        // Short eased curve, no spring: a meter must not sit past its value.
                        Theme.Module.onChart(.cpu)
                            .scaleEffect(x: 1, y: fraction, anchor: .bottom)
                            .sanoAnimation(Theme.Motion.outQuick, value: fraction)
                    }
                    .frame(height: 56)
                    .clipShape(shape)
                    .overlay {
                        // The quaternary track disappears under Increase Contrast.
                        if hovered || contrast == .increased {
                            shape.strokeBorder(Theme.Stroke.strong, lineWidth: hovered && contrast == .increased ? 2 : 1)
                        }
                    }
                Text(verbatim: "\(index)")
                    .font(Theme.Typo.caption2)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(clusterName.map { "\(core), \($0)" } ?? core)
            .accessibilityValue(PaneFormat.percent(load))
        }
    }
}
