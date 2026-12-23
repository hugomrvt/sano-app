import SwiftUI
import Charts
import SanoCore

/// Detail pane for the `.system` route: what Mac this is, whether it is throttling,
/// and what Sano itself costs.
///
/// The identity is read once per process by `SystemInfoService` (it cannot change
/// before a reboot). The thermal state is event-driven: the kernel posts
/// `thermalStateDidChangeNotification` on transitions only, so nothing polls. Its
/// 24-hour history is the persisted `.thermalPressure` series, not a view buffer.
/// No serial number or other stable identifier is read or shown.
struct SystemPane: View {
    @Environment(\.localization) private var loc
    @Environment(DashboardModel.self) private var dashboard

    private static let info = SystemInfoService().info

    /// Seeded here so there is no "unknown" first frame; the observer keeps it current.
    @State private var level = ThermalLevel(ProcessInfo.processInfo.thermalState)

    var body: some View {
        PaneScaffold { metrics in
            // One layout value instead of an `if`: the two tiles keep their identity
            // (and their fetched history) when a resize crosses the class boundary.
            let tiles = metrics.widthClass == .compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Layout.gap))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Theme.Layout.gap))
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                SystemIdentityTile(info: Self.info, width: metrics.widthClass)
                tiles {
                    SystemThermalTile(level: level)
                    SelfUsageCard(model: dashboard)
                }
                // With the stretch inside each card, this gives the pair one height.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
        ) { _ in
            let new = ThermalLevel(ProcessInfo.processInfo.thermalState)
            guard new != level else { return }
            level = new   // `ThermalStateLine` eases the swap itself
            AccessibilityNotification.Announcement(
                loc.pick("Thermal pressure: \(new.label(loc))", "Pression thermique : \(new.label(loc))")
            ).post()
        }
    }
}

// MARK: - This Mac

/// Family name and glyph for a model identifier, or nil when the family is not known
/// (the tile then shows the identifier alone: no guessed name, no guessed glyph).
// ponytail: the names repeat `ChassisSchematic`'s caption strings; a display name
// on `MacChassis` in Core would remove this table.
private func systemFamily(for id: String) -> (title: String, symbol: String)? {
    switch MacChassis.from(modelIdentifier: id) {
    case .macBookPro16: return ("MacBook Pro 16″", "laptopcomputer")
    case .macBookPro14, .macBookPro14Base: return ("MacBook Pro 14″", "laptopcomputer")
    case .macBookAir: return ("MacBook Air", "laptopcomputer")
    case .macBookNeo: return ("MacBook Neo", "laptopcomputer")
    case .iMac24: return ("iMac 24″", "desktopcomputer")
    case .macMini: return ("Mac mini", "macmini")
    case .macStudio: return ("Mac Studio", "macstudio")
    case .macPro: return ("Mac Pro", "macpro.gen3")
    case .undrawn, .unknown:
        // Pre-2021 identifiers name their family; "MacN,M" does not. Longest prefix first.
        let prefixes: [(String, String, String)] = [
            ("MacBookPro", "MacBook Pro", "laptopcomputer"),
            ("MacBookAir", "MacBook Air", "laptopcomputer"),
            ("MacBook", "MacBook", "laptopcomputer"),
            ("Macmini", "Mac mini", "macmini"),
            ("MacPro", "Mac Pro", "macpro.gen3"),
            ("iMacPro", "iMac Pro", "desktopcomputer"),
            ("iMac", "iMac", "desktopcomputer"),
        ]
        return prefixes.first { id.hasPrefix($0.0) }.map { ($0.1, $0.2) }
    }
}

/// One resolved fact of the tile. The same list feeds the view and Copy Specs, so
/// the pasteboard never carries something the pane does not show.
private struct SystemFactItem: Identifiable {
    let label: String
    let value: String
    var detail: String? = nil
    /// The untruncated value, for the tooltip and for Copy Specs.
    var full: String? = nil
    var id: String { label }

    var copyLine: String {
        "\(label): \(full ?? [value, detail.map { "(\($0))" }].compactMap { $0 }.joined(separator: " "))"
    }
}

private struct SystemIdentityTile: View {
    @Environment(\.localization) private var loc
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Read in the copy action only, never in `body`: this tile does not tick.
    @Environment(DashboardModel.self) private var dashboard

    let info: SystemInfo
    let width: PaneWidth

    @State private var copied = false
    /// The pending swap back, cancelled by the next press so each copy gets its full 1.5 s.
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                if width == .wide {
                    HStack(alignment: .top, spacing: Theme.Space.xl) {
                        nameBlock.frame(width: 280, alignment: .leading)
                        strip
                        copyButton
                    }
                } else {
                    HStack(alignment: .top, spacing: Theme.Space.m) {
                        nameBlock
                        Spacer(minLength: 0)
                        copyButton
                    }
                    strip
                }
                Divider().overlay(Theme.Stroke.hairline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), alignment: .topLeading)],
                          alignment: .leading, spacing: Theme.Space.m) {
                    SystemUptimeFact(bootTime: info.bootTime, since: bootedSince)
                    ForEach(detailFacts) { SystemFact(item: $0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Name block

    @ViewBuilder
    private var nameBlock: some View {
        if let id = info.modelIdentifier {
            let family = systemFamily(for: id)
            HStack(spacing: Theme.Space.m) {
                if let family {
                    Image(systemName: family.symbol)
                        .font(.largeTitle)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Theme.Ink.secondary)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(family?.title ?? id)
                        .font(Theme.Typo.title)
                        .foregroundStyle(Theme.Ink.primary)
                    if family != nil {
                        Text(id)
                            .font(Theme.Typo.callout)
                            .foregroundStyle(Theme.Ink.secondary)
                    }
                }
                .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    // MARK: Facts

    private var strip: some View {
        let columns = Array(repeating: GridItem(.flexible(), alignment: .topLeading),
                            count: width == .compact ? 2 : 4)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: Theme.Space.l) {
            ForEach(stripFacts) { SystemFact(item: $0, prominent: true) }
        }
    }

    /// A fact whose value did not resolve on this Mac is left out: no dash.
    private var stripFacts: [SystemFactItem] {
        var facts: [SystemFactItem] = []
        if let chip = info.chip {
            facts.append(.init(label: loc[.systemChip], value: chip))
        }
        if let cores = info.logicalCoreCount {
            var detail: String?
            if let p = info.performanceCoreCount, let e = info.efficiencyCoreCount {
                detail = loc.string(.systemCoresPECount, p, e)
            }
            facts.append(.init(label: loc[.systemCores], value: "\(cores)", detail: detail))
        }
        if let ram = info.totalRAMBytes {
            facts.append(.init(label: loc[.systemMemory], value: PaneFormat.memory(Double(ram), fraction: 0)))
        }
        if let os = info.osVersion {
            facts.append(.init(label: loc[.systemOS], value: os,
                               detail: info.osBuild.map { "\(loc[.systemOSBuild]) \($0)" }))
        }
        return facts
    }

    private var detailFacts: [SystemFactItem] {
        var facts: [SystemFactItem] = []
        if let host = info.hostname {
            facts.append(.init(label: loc[.systemHostname], value: host))
        }
        if let kernel = info.kernelVersion {
            // "Darwin Kernel Version 27.2.0: Tue … root:xnu-…" is cut at its first colon.
            facts.append(.init(label: loc[.systemKernel], value: String(kernel.prefix { $0 != ":" }), full: kernel))
        }
        return facts
    }

    private var bootedSince: String? {
        info.bootTime.map {
            let stamp = $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(loc.locale))
            return loc.pick("since \(stamp)", "depuis le \(stamp)")
        }
    }

    // MARK: Copy Specs

    private var copyButton: some View {
        Button(copied ? loc.pick("Copied", "Copié") : loc.pick("Copy Specs", "Copier la configuration"),
               systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(specsText, forType: .string)
            // One-shot confirmation; the label swaps back after 1.5 s.
            withAnimation(Theme.Motion.gated(Theme.Motion.outQuick, reduce: reduceMotion)) { copied = true }
            resetTask?.cancel()
            resetTask = Task {
                guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
                withAnimation(Theme.Motion.gated(Theme.Motion.outQuick, reduce: reduceMotion)) { copied = false }
            }
        }
        .contentTransition(.symbolEffect(.replace))
        .controlSize(.small)
        .keyboardShortcut("c", modifiers: [.command, .shift])
        .help(loc.pick("Copy this Mac's specifications as text (⇧⌘C)",
                       "Copier la configuration de ce Mac sous forme de texte (⇧⌘C)"))
    }

    /// One `Label: value` line per fact shown, in the order shown.
    private var specsText: String {
        var lines: [String] = []
        if let id = info.modelIdentifier {
            if let family = systemFamily(for: id) {
                lines.append("\(loc[.systemMarketingName]): \(family.title)")
            }
            lines.append("\(loc[.systemModel]): \(id)")
        }
        lines += stripFacts.map(\.copyLine)
        if let seconds = SystemUptimeFact.seconds(live: dashboard.value(.cpuUptime), bootTime: info.bootTime) {
            lines.append("\(loc[.systemUptime]): \(PaneFormat.uptime(seconds))")
        }
        lines += detailFacts.map(\.copyLine)
        return lines.joined(separator: "\n")
    }
}

/// Label directly above its value. `prominent` is the spec strip (eyebrow + figure).
private struct SystemFact: View {
    @Environment(\.localization) private var loc
    let item: SystemFactItem
    var prominent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(prominent ? item.label.uppercased(with: loc.locale) : item.label)
                .font(prominent ? Theme.Typo.eyebrow : Theme.Typo.caption)
                .tracking(prominent ? Theme.Tracking.eyebrow : 0)
                .foregroundStyle(Theme.Ink.secondary)
            Text(item.value)
                .font(prominent ? Theme.Typo.metric : Theme.Typo.body.weight(.medium))
                .foregroundStyle(Theme.Ink.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .textSelection(.enabled)
                .help(item.full ?? item.value)
            if let detail = item.detail {
                Text(detail)
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityValue([item.value, item.detail].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The only live part of the tile, kept in a leaf so a telemetry tick re-evaluates
/// this view and nothing else.
private struct SystemUptimeFact: View {
    @Environment(\.localization) private var loc
    @Environment(DashboardModel.self) private var dashboard
    let bootTime: Date?
    /// "since 14 Nov, 09:12", formatted by the parent so it is not rebuilt per tick.
    let since: String?

    /// The live reading, else the time since boot; nil when neither is known.
    static func seconds(live: Double?, bootTime: Date?) -> Double? {
        live ?? bootTime.map { Date.now.timeIntervalSince($0) }
    }

    var body: some View {
        if let seconds = Self.seconds(live: dashboard.value(.cpuUptime), bootTime: bootTime) {
            SystemFact(item: .init(label: loc[.systemUptime], value: PaneFormat.uptime(seconds), detail: since))
        }
    }
}

// MARK: - Thermal pressure

private extension ThermalLevel {
    /// A level from a stored `MetricKey.thermalPressure` reading (the provider emits
    /// 0 / 1 / 2 / 4, and a bucket's maximum sits on one of them).
    init(pressure: Double) {
        self = pressure < 0.5 ? .nominal : pressure < 1.5 ? .fair : pressure < 3 ? .serious : .critical
    }

    var isThrottling: Bool { self == .serious || self == .critical }
}

/// Consecutive history buckets at one level.
struct SystemThermalRun: Identifiable, Equatable {
    let start: Date
    var end: Date
    let level: ThermalLevel
    var id: Date { start }

    /// Merges consecutive buckets of the same level, oldest first. A gap longer than
    /// two buckets ends the run, and a run ends one bucket after its last point, so
    /// nothing is drawn over time Sano was not running.
    static func runs(from points: [AggregatedPoint], bucket: TimeInterval = 60) -> [SystemThermalRun] {
        var runs: [SystemThermalRun] = []
        var previous: Date?
        for point in points {
            let level = ThermalLevel(pressure: point.max)
            let end = point.timestamp.addingTimeInterval(bucket)
            if let previous, let last = runs.last, last.level == level,
               point.timestamp.timeIntervalSince(previous) <= 2 * bucket {
                runs[runs.count - 1].end = end
            } else {
                runs.append(SystemThermalRun(start: point.timestamp, end: end, level: level))
            }
            previous = point.timestamp
        }
        return runs
    }
}

private struct SystemThermalTile: View {
    @Environment(\.localization) private var loc
    /// Used for the history query only; nothing observed is read in `body`.
    @Environment(DashboardModel.self) private var dashboard

    let level: ThermalLevel

    /// nil until the first query returns.
    @State private var history: (runs: [SystemThermalRun], window: ClosedRange<Date>)?

    private static let chartHeight: CGFloat = 96
    private static let lanes: [ThermalLevel] = [.critical, .serious, .fair, .nominal]

    var body: some View {
        ChartCard(title: loc[.thermalPressureHeader]) {
            if history?.runs.isEmpty == false {
                Text(loc.pick("Last 24 hours", "Dernières 24 heures"))
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.tertiary)
            }
        } content: {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                ThermalStateLine(level: level, stacked: true, showsEyebrow: false)
                if let history, !history.runs.isEmpty {
                    let summary = summary(of: history.runs, upTo: history.window.upperBound)
                    chart(history.runs, window: history.window)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(loc.pick("Thermal pressure, last 24 hours",
                                                     "Pression thermique, dernières 24 heures"))
                        .accessibilityValue(summary)
                    Text(summary)
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityHidden(true)   // spoken as the chart's value
                } else {
                    // Same frame as the chart, so the tile does not jump when history arrives.
                    Text(history == nil ? "" : loc.pick("History appears after a few minutes of monitoring.",
                                                        "L'historique apparaît après quelques minutes de mesure."))
                        .font(Theme.Typo.caption)
                        .foregroundStyle(Theme.Ink.tertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: Self.chartHeight)
                        .accessibilityHidden(history == nil)
                }
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)   // equal height with the footprint tile
        }
        // Once on appear and again on a level change. No timer.
        .task(id: level) {
            // A new level reaches the store in the next 60 s bucket; re-query after it,
            // so the summary does not contradict the state line. The next change cancels this.
            if history != nil {
                guard (try? await Task.sleep(for: .seconds(65))) != nil else { return }
            }
            let now = Date.now
            let window = now.addingTimeInterval(-86_400)...now
            let points = await dashboard.series(.thermalPressure, range: window)
            history = (SystemThermalRun.runs(from: points), window)
        }
    }

    /// Swimlane: the four lanes are always present and labelled, so a level is read
    /// from its position and its name, never from colour alone.
    private func chart(_ runs: [SystemThermalRun], window: ClosedRange<Date>) -> some View {
        Chart(runs) { run in
            RectangleMark(xStart: .value("Start", run.start), xEnd: .value("End", run.end),
                          y: .value("State", run.level.label(loc)), height: .ratio(0.55))
                .foregroundStyle(run.level.color)
                .cornerRadius(2)
        }
        .chartXScale(domain: window)
        .chartYScale(domain: Self.lanes.map { $0.label(loc) })
        .sanoChartChrome()
        .frame(height: Self.chartHeight)
    }

    /// Exact statements only. No summed duration: a 60 s bucket whose maximum is
    /// "serious" does not prove 60 s of throttling.
    private func summary(of runs: [SystemThermalRun], upTo now: Date) -> String {
        let throttled = runs.filter(\.level.isThrottling)
        guard let last = throttled.max(by: { $0.end < $1.end }) else {
            return loc.pick("No throttling recorded in the last 24 hours.",
                            "Aucune limitation enregistrée ces dernières 24 heures.")
        }
        let peak: ThermalLevel = throttled.contains { $0.level == .critical } ? .critical : .serious
        // A run still open ends one bucket after its last point, which can be past "now".
        let time = min(last.end, now)
            .formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(loc.locale))
        return loc.pick("Last throttling recorded \(time) (24-hour peak: \(peak.label(loc))).",
                        "Dernière limitation enregistrée le \(time) (pic sur 24 h : \(peak.label(loc))).")
    }
}
