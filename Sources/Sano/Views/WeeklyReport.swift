import SwiftUI
import Charts
import SanoCore

// MARK: - Weekly report (R-REPORT)

/// Everything the one-page weekly PDF needs, gathered up-front so the report
/// view itself is a pure function of value data (ImageRenderer renders it
/// off-window, where environment objects and async loads are unavailable).
struct WeeklyReportData {
    struct MetricSummary: Identifiable {
        var id: MetricKey { metric }
        let metric: MetricKey
        let points: [AggregatedPoint]
        let average: Double
        let peak: Double
    }

    let generatedAt: Date
    let range: ClosedRange<Date>
    let summaries: [MetricSummary]
    let incidents: [Incident]
    let annotations: [TimelineAnnotation]
    let batteryCycleCount: Double?
    let batteryMaxCapacity: Double?

    /// The fixed metric set the report tracks — the machine-health essentials.
    static let metrics: [MetricKey] = [.cpuTotalLoad, .memUsed, .sensorTemperature, .batPercent]

    @MainActor
    static func gather(dashboard: DashboardModel, now: Date = .now) async -> WeeklyReportData {
        let range = now.addingTimeInterval(-7 * 86_400)...now
        var summaries: [MetricSummary] = []
        for metric in metrics {
            // One value per instant (hottest sensor, mean otherwise), as in Analytics: an
            // un-reduced multi-sensor series zig-zags and its mean is a mean over sensors.
            let points = AnalyticsMetricFormat.reduce(await dashboard.series(metric, range: range), for: metric)
            guard !points.isEmpty else { continue }
            let avg = points.map(\.avg).reduce(0, +) / Double(points.count)
            let peak = points.map(\.avg).max() ?? avg
            summaries.append(MetricSummary(metric: metric, points: points, average: avg, peak: peak))
        }
        let battery = await dashboard.series(.batCycleCount, range: range)
        let capacity = await dashboard.series(.batMaxCapacityPct, range: range)
        return WeeklyReportData(
            generatedAt: now,
            range: range,
            summaries: summaries,
            incidents: dashboard.incidents.filter { range.contains($0.firedAt) },
            annotations: await dashboard.annotations(in: range),
            batteryCycleCount: battery.last?.avg,
            batteryMaxCapacity: capacity.last?.avg
        )
    }
}

/// The printable page. Fixed 820 pt width (A4-ish at 96 dpi), light-mode
/// colors only — a PDF is a document, not a themed surface.
struct WeeklyReportPage: View {
    let data: WeeklyReportData
    let language: AppLanguage

    private var fr: Bool { language == .fr }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Divider()
            summaryGrid
            incidentBlock
            if !data.annotations.isEmpty { annotationBlock }
            footer
        }
        .padding(36)
        .frame(width: 820, alignment: .leading)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(fr ? "Sano — Rapport hebdomadaire" : "Sano — Weekly report")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.black)
            Text("\(dateLabel(data.range.lowerBound)) → \(dateLabel(data.range.upperBound))")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    private var summaryGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            if data.summaries.isEmpty {
                Text(fr ? "Pas assez d’historique cette semaine." : "Not enough history this week.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            ForEach(data.summaries) { summary in
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AnalyticsMetricFormat.label(summary.metric, language))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.black)
                        Text((fr ? "moyenne " : "avg ")
                             + AnalyticsMetricFormat.string(summary.average, for: summary.metric, language: language))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text((fr ? "pic " : "peak ")
                             + AnalyticsMetricFormat.string(summary.peak, for: summary.metric, language: language))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 170, alignment: .leading)

                    sparkChart(summary)
                        .frame(height: 56)
                        .frame(maxWidth: .infinity)
                }
            }

            if data.batteryCycleCount != nil || data.batteryMaxCapacity != nil {
                HStack(spacing: 24) {
                    if let cycles = data.batteryCycleCount {
                        Text((fr ? "Cycles batterie : " : "Battery cycles: ") + String(Int(cycles)))
                    }
                    if let capacity = data.batteryMaxCapacity {
                        Text((fr ? "Capacité max : " : "Max capacity: ") + String(format: "%.0f %%", capacity))
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
    }

    private func sparkChart(_ summary: WeeklyReportData.MetricSummary) -> some View {
        Chart(summary.points) { point in
            LineMark(x: .value("t", point.timestamp), y: .value("v", point.avg))
                .lineStyle(StrokeStyle(lineWidth: 1.2))
                .foregroundStyle(Color.blue)
            AreaMark(x: .value("t", point.timestamp), y: .value("v", point.avg))
                .foregroundStyle(Color.blue.opacity(0.12))
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.abbreviated).locale(language.locale))
                    .font(.system(size: 8))
            }
        }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(AnalyticsMetricFormat.string(v, for: summary.metric, language: language))
                            .font(.system(size: 8))
                    }
                }
            }
        }
    }

    private var incidentBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(fr ? "Incidents (\(data.incidents.count))" : "Incidents (\(data.incidents.count))")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.black)
            if data.incidents.isEmpty {
                Text(fr ? "Aucune alerte déclenchée cette semaine."
                        : "No alerts fired this week.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(data.incidents.prefix(12)) { incident in
                    HStack(spacing: 10) {
                        Text(dateTimeLabel(incident.firedAt))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        Text(title(incident))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.black)
                        Spacer()
                        // A network incident's value is inert: no figure.
                        if incident.capturedSnapshot.networkContext == nil {
                            Text(AnalyticsMetricFormat.incidentValue(incident.triggeringValue,
                                                                     incident: incident, language: language))
                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.black)
                        }
                    }
                }
                if data.incidents.count > 12 {
                    Text(fr ? "… et \(data.incidents.count - 12) de plus"
                            : "… and \(data.incidents.count - 12) more")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var annotationBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Annotations")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.black)
            ForEach(data.annotations.prefix(8)) { note in
                HStack(spacing: 10) {
                    Text(dateTimeLabel(note.date))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 110, alignment: .leading)
                    Text(note.text)
                        .font(.system(size: 11))
                        .foregroundStyle(.black)
                }
            }
        }
    }

    private var footer: some View {
        Text((fr ? "Généré par Sano le " : "Generated by Sano on ") + dateTimeLabel(data.generatedAt)
             + (fr ? " — données 100 % locales." : " — all data local."))
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
    }

    private func dateLabel(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().locale(language.locale))
    }

    private func dateTimeLabel(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(language.locale))
    }

    /// A network incident's `ruleName` is a raw kind token, not copy. Same wording as
    /// LocKey.networkIncidentNew*: the page renders in `language`, not the app's `loc`.
    private func title(_ incident: Incident) -> String {
        guard let context = incident.capturedSnapshot.networkContext else { return incident.ruleName }
        return context.kind == .newListener
            ? (fr ? "Nouveau service en écoute" : "New listener")
            : (fr ? "Connexion vers un nouvel hôte" : "Outbound to new host")
    }
}

/// Renders `WeeklyReportPage` into a single-page PDF via `ImageRenderer`.
enum WeeklyReportRenderer {
    /// Write the PDF to a temp file and return its URL, or nil on render failure.
    @MainActor
    static func makePDF(data: WeeklyReportData, language: AppLanguage) -> URL? {
        let renderer = ImageRenderer(content: WeeklyReportPage(data: data, language: language))
        renderer.proposedSize = .init(width: 820, height: nil)

        let url = FileManager.default.temporaryDirectory
            .appending(path: "sano-weekly-\(Int(data.generatedAt.timeIntervalSince1970)).pdf")
        var succeeded = false
        renderer.render { size, renderInContext in
            var mediaBox = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(url: url as CFURL),
                  let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return }
            context.beginPDFPage(nil)
            renderInContext(context)
            context.endPDFPage()
            context.closePDF()
            succeeded = true
        }
        return succeeded ? url : nil
    }
}
