import SwiftUI
import SanoCore

/// **Disks** pane: how much space is left, and is the disk busy right now.
///
/// - **Volumes**: the largest volume as a ring with its free space (the pane's one
///   display figure), the other volumes as capacity bars, the SMART state when a
///   drive publishes one, and a link to Storage settings.
/// - **Throughput**: whole-disk read and write rates, summed across the physical
///   devices, over the shared live mirror chart.
///
/// Live readings come from the `.disk` snapshots the model keeps (`recent`).
/// Capacity is sampled on one disk tick in three, so the
/// volumes are read from the newest recent snapshot that carries them.
struct DiskPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @Environment(\.openURL) private var openURL

    /// Span of the live chart, and how far back a capacity reading is looked for.
    private static let window: TimeInterval = 300
    /// A gauge and three numbers do not get better when stretched: the chart takes the rest.
    private static let volumesWidth: CGFloat = 400

    var body: some View {
        PaneScaffold { metrics in
            if dashboard.hasLiveData(.disk) {
                VStack(spacing: Theme.Layout.gap) {
                    content(metrics)
                    HistoryRangeChart(title: loc.pick("Disk throughput history", "Historique des débits disque"),
                                      metrics: [.diskReadBytesPerSec, .diskWriteBytesPerSec], formatValue: PaneFormat.rate)
                }
            } else {
                Group {
                    if dashboard.snapshot(.disk) == nil {
                        CollectingState(title: loc[.diskEmptyTitle], message: loc[.diskEmptyBody],
                                        systemImage: "internaldrive")
                    } else {
                        ContentUnavailableView {
                            Label(loc.pick("Disks aren’t reporting", "Les disques ne renvoient aucune mesure"),
                                  systemImage: "internaldrive")
                        } description: {
                            Text(loc.pick("macOS isn’t returning volume or disk activity readings right now.",
                                          "macOS ne renvoie aucune mesure de volume ni d’activité disque pour le moment."))
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: max(0, metrics.height - 2 * Theme.Layout.margin))
            }
        }
    }

    private func content(_ metrics: PaneMetrics) -> some View {
        let compact = metrics.widthClass == .compact
        // Same two cards in both arrangements, so the chart keeps its state across a resize.
        let layout = compact
            ? AnyLayout(VStackLayout(spacing: Theme.Layout.gap))
            : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Layout.gap))
        return layout {
            // Capacity is near-static and sampled one tick in three: a reading from before
            // a short sleep is still the right one, so it is looked up across gaps.
            volumesCard(Self.volumes(in: dashboard.recent(.disk, within: Self.window, maxGap: Self.window)),
                        ringSize: compact ? 112 : 132)
                .frame(width: compact ? nil : Self.volumesWidth)
            throughputCard(points: dashboard.recent(.disk, within: Self.window).compactMap(Self.ratePoint),
                           height: metrics.widthClass.value(compact: 160, regular: 220, wide: 260))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Snapshot reads

    /// One row per volume, joined on the BSD node when DiskArbitration resolved it (two
    /// volumes named "Untitled" stay two rows), largest first so the boot volume leads.
    /// Nil while no capacity walk has run yet.
    private static func volumes(in recent: [ModuleSnapshot]) -> [DiskVolume]? {
        guard let snapshot = recent.last(where: { $0.samples.contains { $0.metric == .diskTotalBytes } })
        else { return nil }
        func joinKey(_ sample: MetricSample) -> String? { sample.labels["bsd"] ?? sample.labels["volume"] }

        var free: [String: Double] = [:]
        for sample in snapshot.values(.diskAvailableBytes) {
            if let key = joinKey(sample) { free[key] = sample.value }
        }
        var volumes: [String: DiskVolume] = [:]
        for sample in snapshot.values(.diskTotalBytes) {
            // A volume without both readings is not shown: its free space is unknown, not zero.
            guard sample.value > 0, let key = joinKey(sample), let available = free[key] else { continue }
            volumes[key] = DiskVolume(id: key, name: sample.labels["volume"] ?? key, bsd: sample.labels["bsd"],
                                      total: sample.value, available: available)
        }
        return volumes.values.sorted { lhs, rhs in
            if lhs.total != rhs.total { return lhs.total > rhs.total }
            return (lhs.name, lhs.id) < (rhs.name, rhs.id)   // stable order when equal
        }
    }

    /// Whole-disk rates of one snapshot, summed across the devices that report them.
    /// Nil for a snapshot without rates (the first sample has no baseline to diff).
    private static func ratePoint(_ snapshot: ModuleSnapshot) -> MirrorRatePoint? {
        let reads = snapshot.values(.diskReadBytesPerSec)
        let writes = snapshot.values(.diskWriteBytesPerSec)
        guard !reads.isEmpty, !writes.isEmpty else { return nil }
        return MirrorRatePoint(timestamp: snapshot.timestamp,
                               above: reads.reduce(0) { $0 + max($1.value, 0) },
                               below: writes.reduce(0) { $0 + max($1.value, 0) })
    }

    /// Live whole-disk rate for one direction; nil until a device reports it.
    private func liveRate(_ key: MetricKey) -> Double? {
        let samples = dashboard.samples(key)
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0) { $0 + max($1.value, 0) }
    }

    /// SMART state of every device that publishes one, by BSD node.
    private func smartReadings() -> [(bsd: String, verified: Bool)] {
        dashboard.samples(.diskSmartOK)
            .compactMap { sample in sample.labels["bsd"].map { (bsd: $0, verified: sample.value >= 1) } }
            .sorted { $0.bsd < $1.bsd }
    }

    // MARK: Volumes

    private func volumesCard(_ read: [DiskVolume]?, ringSize: CGFloat) -> some View {
        let volumes = read ?? []
        return ChartCard(title: loc[.diskVolumesHeader], accent: Theme.color(for: .disk)) {
            smartChip
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if let primary = volumes.first {
                    hero(primary, ringSize: ringSize)
                        .transition(.opacity)
                    if volumes.count > 1 {
                        Divider().overlay(Theme.Stroke.hairline)
                        ForEach(volumes.dropFirst()) { volumeRow($0) }
                    }
                } else {
                    // Nil: the first seconds after launch, the capacity walk has not run yet.
                    // Empty: it ran, but no volume returned both readings.
                    // Same height as the ring, so the card does not jump when the hero arrives.
                    Text(read == nil ? loc.pick("Reading volumes…", "Lecture des volumes…")
                                     : loc.pick("No volume readings", "Aucune mesure de volume"))
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .frame(maxWidth: .infinity, minHeight: ringSize, alignment: .leading)
                        .transition(.opacity)
                }
                // Next to what it acts on; not a toolbar gear, which would read as Sano's settings.
                Button(loc.pick("Storage Settings…", "Réglages de stockage…")) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { openURL(url) }
                }
                .buttonStyle(.link)
                .controlSize(.small)
                .help(loc.pick("Open Storage in System Settings", "Ouvrir Stockage dans Réglages Système"))
            }
            .sanoAnimation(Theme.Motion.outQuick, value: volumes.isEmpty)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func hero(_ volume: DiskVolume, ringSize: CGFloat) -> some View {
        let free = PaneFormat.byteParts(volume.available)
        let name = Label(volume.name, systemImage: "internaldrive")
            .font(Theme.Typo.body.weight(.medium))
            .foregroundStyle(Theme.Ink.secondary)
            .lineLimit(1)
        return HStack(alignment: .center, spacing: Theme.Space.xl) {
            // The caption says "used" because the figure beside the ring says "free".
            RadialGauge(value: volume.usedFraction * 100, range: 0...100,
                        centerLabel: PaneFormat.percent(volume.usedFraction * 100),
                        tint: diskCapacityColor(volume.usedFraction), size: ringSize,
                        caption: loc[.diskUsed].lowercased(with: loc.locale))
                .accessibilityLabel(volume.name)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                if let bsd = volume.bsd { name.help(bsd) } else { name }
                StatBlock(value: free.value, unit: free.unit, caption: loc[.diskFree])
                if let note = diskFullnessNote(volume.usedFraction, loc) {
                    StatusLabel(note, systemImage: "exclamationmark.triangle.fill",
                                tint: diskCapacityColor(volume.usedFraction), emphasized: true)
                }
                VStack(spacing: Theme.Space.xs) {
                    ValueRow(loc[.diskUsed], value: PaneFormat.bytes(volume.used))
                    ValueRow(loc[.diskTotal], value: PaneFormat.bytes(volume.total))
                }
                .frame(maxWidth: 260)
            }
        }
    }

    /// One other volume: name, free space, a capacity bar tinted by fill threshold,
    /// and the used-of-total caption.
    private func volumeRow(_ volume: DiskVolume) -> some View {
        let used = PaneFormat.bytes(volume.used), total = PaneFormat.bytes(volume.total)
        let free = PaneFormat.bytes(volume.available)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Theme.Space.s) {
                Text(volume.name)
                    .font(Theme.Typo.body.weight(.medium))
                    .foregroundStyle(Theme.Ink.primary)
                    .lineLimit(1)
                if let note = diskFullnessNote(volume.usedFraction, loc) {
                    // The glyph, not the tint, is what says the volume is filling up.
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Theme.Typo.caption)
                        .foregroundStyle(diskCapacityColor(volume.usedFraction))
                        .accessibilityLabel(note)
                        .help(note)
                }
                Spacer(minLength: Theme.Space.s)
                Text(loc.pick("\(loc[.diskFree]) \(free)", "\(free) \(loc[.diskFree].lowercased(with: loc.locale))"))
                    .font(Theme.Typo.callout)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Ink.secondary)
            }
            ThresholdBar(fraction: volume.usedFraction, tint: diskCapacityColor(volume.usedFraction), height: 8)
                .accessibilityHidden(true)
            Text(loc.pick("\(used) of \(total) used", "\(used) sur \(total) utilisés"))
                .font(Theme.Typo.caption2)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.tertiary)
        }
        .accessibilityElement(children: .combine)
    }

    /// Absent when no device publishes a status (most internal Apple silicon SSDs):
    /// nothing is claimed about a drive that says nothing.
    @ViewBuilder private var smartChip: some View {
        let readings = smartReadings()
        if !readings.isEmpty {
            let failing = readings.filter { !$0.verified }.map(\.bsd)
            let verified = failing.isEmpty
            let status = verified ? loc[.diskSmartOK] : loc[.diskSmartFail]
            let devices = (verified ? readings.map(\.bsd) : failing).joined(separator: ", ")
            StatusLabel(status, systemImage: verified ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                        tint: verified ? Theme.Semantic.ok : Theme.Semantic.danger, style: .chip)
                .help(verified
                      ? loc.pick("\(loc[.diskSmart]): \(devices)", "\(loc[.diskSmart]) : \(devices)")
                      : loc.pick("Not verified: \(devices)", "Non vérifié : \(devices)"))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(loc[.diskSmart])
                .accessibilityValue("\(status), \(devices)")
        }
    }

    // MARK: Throughput

    private func throughputCard(points: [MirrorRatePoint], height: CGFloat) -> some View {
        ChartCard(title: loc[.diskThroughputHeader], accent: DiskInk.read) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(alignment: .top, spacing: Theme.Space.xxl) {
                    rateStat("arrow.down", loc[.diskRead], liveRate(.diskReadBytesPerSec), DiskInk.read)
                    rateStat("arrow.up", loc[.diskWrite], liveRate(.diskWriteBytesPerSec), DiskInk.write)
                }
                MirrorRateChart(points: points, window: Self.window,
                                aboveLabel: loc[.diskRead], belowLabel: loc[.diskWrite],
                                aboveColor: DiskInk.read, belowColor: DiskInk.write,
                                accessibilityTitle: loc.pick("\(loc[.diskThroughputHeader]), last 5 minutes",
                                                             "\(loc[.diskThroughputHeader]), 5 dernières minutes"),
                                height: height)
                    .equatable()
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// Direction arrow and label over the live rate. The arrow, repeated in the chart's
    /// axis and readout, carries the direction; the colour only keys the series.
    private func rateStat(_ symbol: String, _ label: String, _ bytesPerSecond: Double?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.xs) {
                Image(systemName: symbol)
                    .font(Theme.Typo.caption.weight(.bold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(label)
                    .font(Theme.Typo.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.Ink.secondary)
            }
            if let bytesPerSecond {
                let rate = PaneFormat.rateParts(bytesPerSecond)
                StatBlock(value: rate.value, unit: rate.unit, size: .figure)
            } else {
                // No rate before the second disk sample. An unseen figure holds the
                // block's height so the card does not jump; no dash, no zero.
                StatBlock(value: "0", animatesValue: false, size: .figure)
                    .hidden()
                    .overlay(alignment: .leading) {
                        Text(loc[.collectingTitle])
                            .font(Theme.Typo.caption)
                            .foregroundStyle(Theme.Ink.tertiary)
                    }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Value types

/// One volume's capacity readings, from a single disk sample.
private struct DiskVolume: Identifiable {
    /// The BSD node when known, else the display name.
    let id: String
    let name: String
    let bsd: String?
    let total: Double
    let available: Double

    var used: Double { max(total - available, 0) }
    var usedFraction: Double { min(max(used / total, 0), 1) }
}

// MARK: - Series and threshold colours

private enum DiskInk {
    /// Disk identity hue, above the baseline.
    static let read = Theme.Module.onChart(.disk)
    /// The same hue stepped down, below the baseline: one hue per pane (foundation 1.5);
    /// the arrows in the axis, footer and stats carry the direction.
    static let write = Theme.Module.onChart(.disk).opacity(0.55)
}

/// Ring and bar tint for a volume's fill level: the disk hue while there is headroom,
/// warning from 75 %, danger from 90 %. Always paired with `diskFullnessNote`.
private func diskCapacityColor(_ usedFraction: Double) -> Color {
    switch usedFraction {
    case 0.90...: Theme.Semantic.danger
    case 0.75...: Theme.Semantic.warn
    default:      Theme.color(for: .disk)
    }
}

/// The words for the same thresholds, so the state never rests on the tint alone.
@MainActor private func diskFullnessNote(_ usedFraction: Double, _ loc: Localization) -> String? {
    switch usedFraction {
    case 0.90...: loc.pick("Almost full", "Presque plein")
    case 0.75...: loc.pick("Getting full", "Bientôt plein")
    default:      nil
    }
}
