import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SanoCore

/// Analytics: what happened on this Mac over a period, and what moved with what.
///
/// The mode switch (Timeline · Compare · Correlation · Activity) sits in the window
/// toolbar; one filter row opens the content. Replay is not a mode: when the host
/// hands in an incident it takes over the pane until the user exits it.
///
/// One load instant per reload (`loadedAt`) bounds every query, sets the x-domain and
/// is the "Updated" time, so the charts never drift from the data they were given.
/// Nothing here reads live telemetry: the collecting lanes' figures do, in leaf views.
struct AnalyticsView: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc
    @Environment(\.undoManager) private var undoManager

    /// Set by the host (the alert journal's "Replay"); cleared here on "Exit replay".
    let replaySelection: ReplaySelection

    @State private var mode: AnalyticsMode = .overlay
    @State private var selected: Set<MetricKey> = [.cpuTotalLoad, .sensorTemperature, .sensorFanRPM]
    /// One range for Timeline, Compare and Correlation: switching mode keeps the window.
    @State private var preset: AnalyticsRange = .h6
    @State private var baseline: AnalyticsCompareBaseline = .previous
    @State private var customA: AnalyticsPeriod?
    @State private var customB: AnalyticsPeriod?
    @State private var activityMetric: MetricKey = .cpuTotalLoad
    @State private var activitySpan: ActivitySpan = .week

    @State private var loadedAt: Date?
    @State private var reloadEpoch = 0
    /// Reduced: one point per timestamp. Period A in Compare, the window in replay.
    @State private var data: [MetricKey: [AggregatedPoint]] = [:]
    /// Compare's Period B, shifted onto A's axis by `referenceOffset`.
    @State private var reference: [MetricKey: [AggregatedPoint]] = [:]
    @State private var referenceOffset: TimeInterval = 0
    @State private var domain: ClosedRange<Date>?
    @State private var replayLoading = false

    @State private var pinned: Date?
    @State private var annotations: [TimelineAnnotation] = []
    @State private var newNoteText = ""
    @State private var isExporting = false
    @State private var exportError: String?

    /// Half-width of the replay window either side of `firedAt`.
    private static let replayHalfWindow: TimeInterval = 1_800

    var body: some View {
        PaneScaffold { metrics in
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                if let incident = replaySelection.incident {
                    replaySurface(incident, metrics)
                } else {
                    filterRow(metrics)
                    modeContent(metrics)
                }
            }
        }
        .toolbar {
            if replaySelection.incident == nil {
                ToolbarItem(placement: .principal) {
                    Picker(loc.pick("Analysis mode", "Mode d’analyse"), selection: modeBinding) {
                        ForEach(AnalyticsMode.allCases) { Text($0.label(loc)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                ToolbarItem(placement: .primaryAction) { exportMenu }
            }
        }
        .paneRefresh(loc.pick("Refresh", "Actualiser"),
                     help: loc.pick("Read the history again (⌘R)", "Relire l’historique (⌘R)")) {
            reloadEpoch += 1
        }
        .task(id: ReloadKey(mode: mode, preset: preset, keys: AnalyticsMetricFormat.ordered(selected),
                            baseline: baseline, customA: customA, customB: customB,
                            replay: replaySelection.incident?.id, epoch: reloadEpoch, onScreen: dashboard.isOnScreen)) {
            guard dashboard.isOnScreen else { return }
            await reload()
            // First launch: a fine bucket is a minute, so two points exist after about
            // two. Re-read while nothing is plottable, a bounded number of times; the
            // task ends with the pane or when the app leaves the foreground.
            guard mode == .overlay || mode == .compare || replaySelection.incident != nil else { return }
            for _ in 0..<10 where !hasPlottable {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, dashboard.isOnScreen else { return }
                await reload()
            }
        }
        .onChange(of: preset) {
            if baseline != .custom, baseline.offset(for: preset.span) == nil { baseline = .previous }
        }
        .alert(loc.pick("Export failed", "Échec de l’export"),
               isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    // MARK: - Filter row

    @ViewBuilder
    private func filterRow(_ metrics: PaneMetrics) -> some View {
        let compact = metrics.widthClass == .compact
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            if compact {
                leadingControl
                HStack(spacing: Theme.Space.m) { secondaryControls; Spacer(minLength: 0); updated }
            } else {
                HStack(spacing: Theme.Space.m) { leadingControl; secondaryControls; Spacer(minLength: 0); updated }
            }
            if mode == .compare, baseline == .custom {
                customRangeFields(compact: compact)
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private var leadingControl: some View {
        if mode == .activity {
            HStack(spacing: Theme.Space.m) {
                Picker(loc[.activityMetric], selection: $activityMetric) {
                    ForEach(AnalyticsMetricFormat.selectableKeys, id: \.self) { key in
                        Text(AnalyticsMetricFormat.label(key, loc.language)).tag(key)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                Picker(loc.pick("Span", "Durée"), selection: $activitySpan) {
                    ForEach(ActivitySpan.allCases) { Text($0.label(loc.language)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        } else {
            Picker(loc.pick("Time range", "Plage de temps"), selection: $preset) {
                ForEach(AnalyticsRange.allCases) { Text($0.label(loc.language)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(mode == .compare && baseline == .custom)
        }
    }

    @ViewBuilder
    private var secondaryControls: some View {
        if mode == .compare {
            HStack(spacing: Theme.Space.xs) {
                Text(loc.pick("vs", "vs")).foregroundStyle(Theme.Ink.secondary)
                Picker(loc.pick("Baseline", "Référence"), selection: baselineBinding) {
                    // An option that would overlap the current window is left out.
                    ForEach(AnalyticsCompareBaseline.allCases.filter { $0 == .custom || $0.offset(for: preset.span) != nil },
                            id: \.self) { Text($0.label(loc.language)).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
        }
        if mode == .overlay || mode == .compare {
            AnalyticsMetricChips(selected: $selected)
        }
    }

    @ViewBuilder
    private var updated: some View {
        if let loadedAt {
            let time = PaneFormat.clock(loadedAt)
            Text(loc.pick("Updated \(time)", "Mis à jour à \(time)"))
                .font(Theme.Typo.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.Ink.tertiary)
        }
    }

    /// Picking "Custom ranges…" starts from the two windows on screen.
    private var baselineBinding: Binding<AnalyticsCompareBaseline> {
        Binding(get: { baseline }, set: { new in
            if new == .custom, baseline != .custom {
                let (a, b) = compareRanges(loadedAt ?? .now)
                customA = AnalyticsPeriod(a)
                customB = AnalyticsPeriod(b)
            }
            baseline = new
        })
    }

    /// Both periods side by side are ~650 pt, wider than a compact content width.
    private func customRangeFields(compact: Bool) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.s))
                             : AnyLayout(HStackLayout(spacing: Theme.Space.l))
        return layout {
            periodFields("A", period: $customA)
            periodFields("B", period: $customB)
        }
        .datePickerStyle(.compact)
    }

    private func periodFields(_ name: String, period: Binding<AnalyticsPeriod?>) -> some View {
        let value = period.wrappedValue ?? AnalyticsPeriod(preset.range(endingAt: loadedAt ?? .now))
        return HStack(spacing: Theme.Space.xs) {
            Text(name).font(Theme.Typo.callout.weight(.semibold)).foregroundStyle(Theme.Ink.secondary)
            DatePicker(loc.pick("Period \(name) start", "Début de la période \(name)"),
                       selection: Binding(get: { value.start }, set: { period.wrappedValue?.start = $0 }),
                       in: ...value.end, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
            Text("→").foregroundStyle(Theme.Ink.tertiary).accessibilityHidden(true)
            DatePicker(loc.pick("Period \(name) end", "Fin de la période \(name)"),
                       selection: Binding(get: { value.end }, set: { period.wrappedValue?.end = $0 }),
                       in: value.start...Date.now, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
        }
    }

    // MARK: - Modes

    @ViewBuilder
    private func modeContent(_ metrics: PaneMetrics) -> some View {
        switch mode {
        case .overlay:
            PaneSplit(metrics, minPrimary: 660) {
                GroupBox { lanes(metrics) }
            } secondary: {
                AnalyticsNotesCard(annotations: annotations, span: span, text: $newNoteText, pinned: $pinned,
                                   onAdd: addNote, onDelete: deleteNote)
            }
        case .compare:
            GroupBox {
                if hasPlottable || reference.values.contains(where: { $0.count >= 2 }) || loadedAt == nil {
                    lanes(metrics)
                } else {
                    Text(loc[.compareNoData])
                        .font(Theme.Typo.callout)
                        .foregroundStyle(Theme.Ink.secondary)
                        .frame(maxWidth: .infinity, minHeight: 160)
                }
            }
        case .correlation:
            if let loadedAt {
                CorrelationHeatmapView(range: preset.range(endingAt: loadedAt), metrics: metrics) { a, b in
                    selected = [a, b]
                    pinned = nil
                    mode = .overlay
                }
            }
        case .activity:
            if let loadedAt {
                ActivityHeatmapView(metric: $activityMetric, span: $activitySpan, asOf: loadedAt,
                                    compact: metrics.widthClass == .compact)
            }
        }
    }

    private func lanes(_ metrics: PaneMetrics, keys: [MetricKey]? = nil, incident: Incident? = nil) -> some View {
        let domain = domain ?? preset.range(endingAt: loadedAt ?? .now)
        let comparing = mode == .compare && incident == nil
        let thresholdLane = incident.flatMap { $0.kind == .threshold && !isNetwork($0) ? ($0.metric, $0.threshold) : nil }
        return AnalyticsLanes(
            keys: keys ?? AnalyticsMetricFormat.ordered(selected),
            data: data,
            domain: domain,
            reference: comparing ? reference : nil,
            referenceOffset: referenceOffset,
            legend: comparing ? compareLegend : nil,
            annotations: incident == nil && !comparing ? annotations.filter { domain.contains($0.date) } : [],
            trigger: incident?.firedAt,
            threshold: thresholdLane.map { (key: $0.0, value: $0.1) },
            live: incident == nil && !(comparing && baseline == .custom),
            compact: metrics.widthClass == .compact,
            clearsPinOnEscape: incident == nil,
            pinned: $pinned,
            onHide: incident == nil ? { key in if selected.count > 1 { selected.remove(key) } } : nil
        )
    }

    private var compareLegend: (a: String, b: String) {
        guard baseline == .custom, let customA, let customB else {
            return ("A · \(preset.phrase(loc.language))", "B · \(baseline.label(loc.language))")
        }
        return ("A · \(rangeText(customA.range))", "B · \(rangeText(customB.range))")
    }

    private func rangeText(_ range: ClosedRange<Date>) -> String {
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated).hour().minute().locale(loc.locale)
        return "\(range.lowerBound.formatted(style)) – \(range.upperBound.formatted(style))"
    }

    private var span: TimeInterval {
        domain.map { $0.upperBound.timeIntervalSince($0.lowerBound) } ?? preset.span
    }

    /// Switching mode clears the pin: it belongs to the chart it was set on.
    private var modeBinding: Binding<AnalyticsMode> {
        Binding(get: { mode }, set: { new in
            guard new != mode else { return }
            pinned = nil
            mode = new
        })
    }

    // MARK: - Replay

    @ViewBuilder
    private func replaySurface(_ incident: Incident, _ metrics: PaneMetrics) -> some View {
        AnalyticsReplayBanner(incident: incident, compact: metrics.widthClass == .compact, exitReplay: exitReplay)
        HStack { AnalyticsMetricChips(selected: $selected) }.controlSize(.small)
        let card = GroupBox {
            if replayLoading && data.isEmpty {
                Text(loc[.replayWindowLoading])
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                lanes(metrics, keys: replayKeys(incident), incident: incident)
            }
        }
        let snapshot = incident.capturedSnapshot
        if snapshot.readings.isEmpty && snapshot.processes.isEmpty {
            card
        } else {
            PaneSplit(metrics, minPrimary: 660) { card } secondary: { AnalyticsReplayPanel(incident: incident) }
        }
    }

    private func isNetwork(_ incident: Incident) -> Bool { incident.capturedSnapshot.networkContext != nil }

    /// The incident's metric first (not for a network incident, whose metric is
    /// inert), then the user's selection.
    private func replayKeys(_ incident: Incident) -> [MetricKey] {
        let own = isNetwork(incident) ? [] : [incident.metric]
        return own + AnalyticsMetricFormat.ordered(selected).filter { !own.contains($0) }
    }

    private func exitReplay() {
        replaySelection.incident = nil
        pinned = nil
    }

    // MARK: - Loading

    private var hasPlottable: Bool { data.values.contains { $0.count >= 2 } }

    private func reload() async {
        let now = Date.now
        loadedAt = now
        if let incident = replaySelection.incident {
            let keys = replayKeys(incident)
            let range = incident.firedAt.addingTimeInterval(-Self.replayHalfWindow)...incident.firedAt
                .addingTimeInterval(Self.replayHalfWindow)
            replayLoading = true
            defer { replayLoading = false }
            let series = await dashboard.series(keys, range: range)
            guard !Task.isCancelled else { return }
            data = Self.reduced(series)
            domain = range
            if pinned == nil || !range.contains(pinned!) { pinned = incident.firedAt }
            return
        }
        let keys = AnalyticsMetricFormat.ordered(selected)
        switch mode {
        case .overlay:
            let range = preset.range(endingAt: now)
            async let series = dashboard.series(keys, range: range)
            async let notes = dashboard.annotations(in: range)
            let (s, n) = await (series, notes)
            guard !Task.isCancelled else { return }
            data = Self.reduced(s)
            annotations = n
            settle(on: range)
        case .compare:
            let (a, b) = compareRanges(now)
            async let seriesA = dashboard.series(keys, range: a)
            async let seriesB = dashboard.series(keys, range: b)
            let (sa, sb) = await (seriesA, seriesB)
            guard !Task.isCancelled else { return }
            let offset = a.lowerBound.timeIntervalSince(b.lowerBound)
            data = Self.reduced(sa)
            reference = Self.reduced(sb).mapValues { points in
                points.map { AggregatedPoint(timestamp: $0.timestamp.addingTimeInterval(offset),
                                             avg: $0.avg, min: $0.min, max: $0.max) }
            }
            referenceOffset = offset
            let spanA = a.upperBound.timeIntervalSince(a.lowerBound)
            let spanB = b.upperBound.timeIntervalSince(b.lowerBound)
            settle(on: a.lowerBound...a.lowerBound.addingTimeInterval(max(spanA, spanB)))
        case .correlation, .activity:
            // They fetch for themselves, keyed on `loadedAt`.
            break
        }
    }

    /// A pin outside the new window would put a note where nobody can see it.
    private func settle(on range: ClosedRange<Date>) {
        domain = range
        if let pinned, !range.contains(pinned) { self.pinned = nil }
    }

    private func compareRanges(_ now: Date) -> (ClosedRange<Date>, ClosedRange<Date>) {
        if baseline == .custom, let customA, let customB { return (customA.range, customB.range) }
        let a = preset.range(endingAt: now)
        let offset = baseline.offset(for: preset.span) ?? preset.span
        return (a, a.lowerBound.addingTimeInterval(-offset)...a.upperBound.addingTimeInterval(-offset))
    }

    private static func reduced(_ series: [MetricKey: [AggregatedPoint]]) -> [MetricKey: [AggregatedPoint]] {
        Dictionary(uniqueKeysWithValues: series.map { ($0.key, AnalyticsMetricFormat.reduce($0.value, for: $0.key)) })
    }

    // MARK: - Notes

    private func addNote() {
        let text = newNoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let note = TimelineAnnotation(date: pinned ?? .now, text: text)
        newNoteText = ""
        Task {
            await dashboard.addAnnotation(note)
            await reloadNotes()
        }
    }

    private func deleteNote(_ note: TimelineAnnotation) {
        Task {
            await dashboard.deleteAnnotation(id: note.id)
            await reloadNotes()
        }
        // ⌘Z puts the same note back, same id.
        undoManager?.registerUndo(withTarget: dashboard) { model in
            Task { @MainActor in
                await model.addAnnotation(note)
                await reloadNotes()
            }
        }
        undoManager?.setActionName(loc.pick("Delete Note", "Supprimer la note"))
    }

    /// Up to now, not to the load instant: a note added at "now" must appear in the list.
    private func reloadNotes() async {
        let lower = domain?.lowerBound ?? preset.range(endingAt: .now).lowerBound
        annotations = await dashboard.annotations(in: lower...max(lower, Date.now))
    }

    // MARK: - Export

    private var exportMenu: some View {
        Menu {
            if mode == .overlay {
                let keys = AnalyticsMetricFormat.ordered(selected)
                Section(keys.map { AnalyticsMetricFormat.label($0, loc.language) }.joined(separator: ", ")
                        + " · " + preset.phrase(loc.language)) {
                    ForEach(ExportFormat.allCases, id: \.self) { format in
                        let name = format.rawValue.uppercased()
                        Button(loc.pick("Export as \(name)…", "Exporter en \(name)…")) { export(format) }
                    }
                }
            }
            Section(loc.pick("Past 7 days", "7 derniers jours")) {
                Button(loc.pick("Weekly report (PDF)…", "Rapport hebdo (PDF)…")) { exportWeeklyReport() }
            }
        } label: {
            Label(loc.pick("Export", "Exporter"), systemImage: "square.and.arrow.up")
        }
        .help(loc.pick("Export", "Exporter"))
        .disabled(isExporting)
    }

    private func export(_ format: ExportFormat) {
        let metrics = AnalyticsMetricFormat.ordered(selected)
        let range = domain ?? preset.range(endingAt: .now)
        isExporting = true
        Task { @MainActor in
            defer { isExporting = false }
            do {
                let url = try await dashboard.export(metrics: metrics, range: range, format: format)
                presentSavePanel(sourceURL: url, format: format)
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    /// Gather 7 days of history, incidents and notes, render the one-page PDF, then
    /// hand it to the standard save panel.
    private func exportWeeklyReport() {
        isExporting = true
        Task { @MainActor in
            defer { isExporting = false }
            let data = await WeeklyReportData.gather(dashboard: dashboard)
            guard let url = WeeklyReportRenderer.makePDF(data: data, language: loc.language) else {
                exportError = loc.pick("The PDF report could not be generated.",
                                       "Le rapport PDF n’a pas pu être généré.")
                return
            }
            let panel = NSSavePanel()
            panel.title = loc.pick("Save report", "Enregistrer le rapport")
            panel.nameFieldStringValue = "sano-weekly-report.pdf"
            panel.allowedContentTypes = [.pdf]
            panel.isExtensionHidden = false
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            save(sourceURL: url, to: destination)
        }
    }

    private func presentSavePanel(sourceURL: URL, format: ExportFormat) {
        let panel = NSSavePanel()
        panel.title = loc.pick("Export history", "Exporter l'historique")
        panel.nameFieldStringValue = "sano-analytics.\(format.rawValue)"
        panel.allowedContentTypes = [Self.contentType(for: format)]
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        save(sourceURL: sourceURL, to: destination)
    }

    /// Atomic write preserves an existing destination if reading or writing fails.
    private func save(sourceURL: URL, to destination: URL) {
        do {
            try Data(contentsOf: sourceURL).write(to: destination, options: .atomic)
        } catch {
            exportError = error.localizedDescription
        }
    }

    /// Parquet has no system UTType, so it is derived from the extension.
    private static func contentType(for format: ExportFormat) -> UTType {
        switch format {
        case .csv:     .commaSeparatedText
        case .json:    .json
        case .parquet: UTType(filenameExtension: "parquet") ?? .data
        }
    }
}

/// The analysis surface. Replay is not a mode: it overrides any of them.
enum AnalyticsMode: String, CaseIterable, Identifiable, Hashable {
    case overlay, compare, correlation, activity

    var id: String { rawValue }

    @MainActor
    func label(_ loc: Localization) -> String {
        switch self {
        case .overlay:     loc.pick("Timeline", "Chronologie")
        case .compare:     loc[.compareEnable]
        case .correlation: loc[.correlationTitle]
        case .activity:    loc[.activityTitle]
        }
    }
}

private extension AnalyticsView {
    /// Everything a reload depends on. The epoch is ⌘R; `onScreen` reloads once when
    /// the app comes back to the foreground.
    struct ReloadKey: Hashable {
        let mode: AnalyticsMode
        let preset: AnalyticsRange
        let keys: [MetricKey]
        let baseline: AnalyticsCompareBaseline
        let customA: AnalyticsPeriod?
        let customB: AnalyticsPeriod?
        let replay: UUID?
        let epoch: Int
        let onScreen: Bool
    }
}
