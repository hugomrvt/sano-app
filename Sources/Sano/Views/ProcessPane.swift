import SwiftUI
import AppKit
import SanoCore

/// Sano's own pid: never a Terminate target.
private let ownPID = ProcessInfo.processInfo.processIdentifier

/// Samples inspectable processes while the pane is visible. Rows are identified by PID.
struct ProcessPane: View {
    @Environment(DashboardModel.self) private var dashboard
    @Environment(\.localization) private var loc

    @State private var rows: [ProcessRow] = []
    @State private var apps: [pid_t: (bundleID: String?, icon: NSImage?)] = [:]
    @State private var history = ProcessCPUHistory()
    @State private var query = ""
    @State private var isPaused = false
    @State private var waitingForExit: pid_t?
    @State private var sampledAt: Date?
    @State private var selection: ProcessRow.ID?
    @State private var killTarget: TerminateTarget?
    /// The process a Terminate could not reach; cleared when the selection changes.
    @State private var failedTarget: TerminateTarget?
    @State private var isSampling = false
    /// `true` once a sample has completed: tells "no sample yet" from "nothing returned".
    @State private var hasSampled = false

    var body: some View {
        let visible = visibleRows
        PaneScaffold(fillsHeightFrom: .regular) { metrics in
            VStack(alignment: .leading, spacing: Theme.Layout.gap) {
                PaneHeader(status: stamp) {
                    Toggle(loc.pick("Pause auto-refresh", "Suspendre l’actualisation automatique"), isOn: $isPaused)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                if rows.isEmpty {
                    GroupBox { emptyState }
                } else {
                    PaneSplit(metrics) {
                        tableTile(visible, height: metrics.fitsSecondary() ? nil : max(260, metrics.height - 160))
                    } secondary: {
                        focusCard(visible)
                    }
                }
            }
        }
        .paneRefresh(loc[.processRefresh],
                     help: loc.pick("Sample the processes again (⌘R)", "Échantillonner à nouveau les processus (⌘R)"),
                     isBusy: isSampling || waitingForExit != nil) {
            Task { await refresh() }
        }
        // LaunchServices fetches processIdentifier synchronously. Only walk the list when it changes.
        .task {
            for await running in NSWorkspace.shared.publisher(for: \.runningApplications).values {
                var current: [pid_t: (bundleID: String?, icon: NSImage?)] = [:]
                for app in running {
                    let pid = app.processIdentifier
                    guard pid > 0 else { continue }
                    current[pid] = (app.bundleIdentifier, app.icon)
                }
                apps = current
            }
        }
        .task(id: autoRefresh) {
            guard autoRefresh else { return }
            let clock = ContinuousClock()
            while !Task.isCancelled {
                // Reordering the live table triggers AppKit row measurement on every sample.
                let next = clock.now.advanced(by: .seconds(5))
                if waitingForExit == nil { await refresh() }
                do { try await clock.sleep(until: next) } catch { return }
            }
        }
        .onChange(of: selection) { failedTarget = nil }
        .terminateConfirmation($killTarget) { target, delivered in
            if delivered {
                failedTarget = nil
                waitingForExit = target.pid
            } else {
                failedTarget = target
            }
        }
        .task(id: waitingForExit) { [pid = waitingForExit] in
            guard let pid else { return }
            defer { if waitingForExit == pid { waitingForExit = nil } }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(3))
            // A sample already in progress may have seen the PID before SIGTERM.
            while clock.now < deadline && (isSampling || kill(pid, 0) == 0 || errno != ESRCH) {
                let nextPoll = min(deadline, clock.now.advanced(by: .milliseconds(100)))
                do { try await clock.sleep(until: nextPoll) } catch { return }
            }
            await refresh()
        }
    }

    private var autoRefresh: Bool { dashboard.isOnScreen && !isPaused }

    private var visibleRows: [ProcessRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? rows : rows.filter { processMatches(term, name: $0.name, pid: $0.pid, bundleID: $0.bundleID) }
    }

    /// "Sampling…" while a sample is in flight, else the time of the sample on screen.
    private var stamp: String? {
        if isSampling { return loc[.processSampling] }
        guard let sampledAt else { return nil }
        let time = PaneFormat.clock(sampledAt, seconds: true)
        return loc.pick("Last sample · \(time)", "Dernier échantillon · \(time)")
    }

    // MARK: Tiles

    private var emptyState: some View {
        CollectingState(
            title: hasSampled ? loc.pick("No process data", "Aucune donnée de processus") : loc[.processSampling],
            message: hasSampled
                ? loc.pick("No processes were returned. Try again in a moment.",
                           "Aucun processus n’a été retourné. Réessayez dans quelques instants.")
                : loc[.processEmptyBody],
            systemImage: hasSampled ? "list.bullet.rectangle" : "hourglass"
        )
        .frame(maxWidth: .infinity, minHeight: 260)
    }

    private func tableTile(_ visible: [ProcessRow], height: CGFloat?) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                HStack {
                    PaneFilterField(text: $query, prompt: loc.pick("Name, PID or bundle ID", "Nom, PID ou identifiant de bundle"))
                    Text(loc.pick("\(visible.count) of \(rows.count)", "\(visible.count) sur \(rows.count)"))
                        .font(Theme.Typo.caption)
                        .monospacedDigit()
                }
                ProcessTable(rows: visible, history: history, selection: $selection, onTerminate: requestTerminate)
                    .frame(minHeight: height ?? 240, maxHeight: height ?? .infinity)
                Text(loc.pick(
                    "CPU is per core: 100% means one fully used core. Disk I/O is the total since each process started. Only processes macOS lets Sano inspect are listed, so system processes may be missing.",
                    "Le processeur est exprimé par cœur : 100 % correspond à un cœur entièrement utilisé. Les E/S disque sont le total depuis le lancement de chaque processus. Seuls les processus que macOS laisse Sano inspecter sont listés : des processus système peuvent manquer."))
                    .font(Theme.Typo.caption)
                    .foregroundStyle(Theme.Ink.secondary)
                    .frame(maxWidth: 560, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func focusCard(_ visible: [ProcessRow]) -> some View {
        // The user's selection if it is still listed, else the heaviest process.
        let selected = selection.flatMap { id in visible.first { $0.id == id } }
        if let subject = selected ?? visible.first {
            ProcessFocusCard(
                row: subject,
                icon: subject.icon,
                isSelection: selected != nil,
                isOwnProcess: subject.pid == ownPID,
                failedName: failedTarget?.pid == subject.pid ? failedTarget?.name : nil
            ) {
                requestTerminate(subject.pid)
            }
        }
    }

    // MARK: Actions

    /// Asks for confirmation; the signal itself is only ever sent from that dialog.
    private func requestTerminate(_ pid: pid_t) {
        guard pid > 0, pid != ownPID, let row = rows.first(where: { $0.pid == pid }) else { return }
        killTarget = TerminateTarget(pid: pid, name: row.name)
    }

    /// One on-demand `.process` sample. Guarded so an in-flight sample is never doubled.
    @MainActor
    private func refresh() async {
        guard dashboard.isOnScreen, !Task.isCancelled, !isSampling else { return }
        isSampling = true
        defer { isSampling = false }
        let samples = await dashboard.sampleOnDemand(.process)
        guard !Task.isCancelled, dashboard.isOnScreen else { return }
        apply(samples)
    }

    private func apply(_ samples: [MetricSample]) {
        var byPID: [pid_t: ProcessRow] = [:]
        for sample in samples {
            guard let pidString = sample.labels["pid"], let pid = pid_t(pidString) else { continue }
            var row = byPID[pid] ?? ProcessRow(pid: pid, name: sample.labels["name"] ?? pidString,
                                               bundleID: sample.labels["bundleID"])
            switch sample.metric {
            case .procCPU:            row.cpu = sample.value
            case .procResidentBytes:  row.memory = sample.value
            case .procDiskReadBytes:  row.diskRead = sample.value
            case .procDiskWriteBytes: row.diskWrite = sample.value
            default:                  break
            }
            byPID[pid] = row
        }
        guard !byPID.isEmpty || rows.isEmpty else { return }
        for (pid, app) in apps {
            guard var row = byPID[pid] else { continue }
            row.bundleID = row.bundleID ?? app.bundleID
            row.icon = app.icon
            byPID[pid] = row
        }
        history.record(byPID.compactMapValues { row in row.cpu.map { (row.name, $0) } })
        rows = byPID.values.sorted(using: ProcessComparator.cpuDescending)
        sampledAt = samples.first?.timestamp
        if let selection, byPID[selection] == nil { self.selection = nil }
        if let target = killTarget, byPID[target.pid]?.name != target.name { killTarget = nil }
        hasSampled = true
    }
}

// MARK: - Row value type

/// One process's folded readings. A reading the provider did not emit is `nil`.
private struct ProcessRow: Identifiable, Equatable {
    let pid: pid_t
    let name: String
    var bundleID: String?
    var icon: NSImage?
    var cpu: Double?         // percent of one core (may exceed 100)
    var memory: Double?      // resident bytes
    var diskRead: Double?    // cumulative bytes
    var diskWrite: Double?   // cumulative bytes

    var id: pid_t { pid }
    /// Read + written, for the single "Disk I/O" column; nil unless both are known.
    var diskIO: Double? {
        guard let diskRead, let diskWrite else { return nil }
        return diskRead + diskWrite
    }
}

// MARK: - Sort model

private enum SortField: Hashable, Sendable {
    case name, pid, cpu, memory, io
}

private struct ProcessComparator: SortComparator {
    static let cpuDescending = Self(field: .cpu, order: .reverse)
    let field: SortField
    var order: SortOrder

    func compare(_ lhs: ProcessRow, _ rhs: ProcessRow) -> ComparisonResult {
        let result: ComparisonResult
        switch field {
        case .name:   result = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        case .pid:    result = compareValues(lhs.pid, rhs.pid)
        case .cpu, .memory, .io:
            let (a, b): (Double?, Double?) = field == .cpu ? (lhs.cpu, rhs.cpu)
                : field == .memory ? (lhs.memory, rhs.memory) : (lhs.diskIO, rhs.diskIO)
            // A missing reading sorts after every real one in both directions,
            // so it is decided before `order` flips the comparison.
            switch (a, b) {
            case let (a?, b?): result = compareValues(a, b)
            case (nil, _?):    return .orderedDescending
            case (_?, nil):    return .orderedAscending
            case (nil, nil):   result = .orderedSame
            }
        }
        if result != .orderedSame {
            return order == .forward ? result : result.reversed
        }
        return compareValues(lhs.pid, rhs.pid)
    }

    private func compareValues<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs < rhs { return .orderedAscending }
        if lhs > rhs { return .orderedDescending }
        return .orderedSame
    }
}

private extension ComparisonResult {
    var reversed: ComparisonResult {
        switch self {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }
}

// MARK: - Table

private struct ProcessTable: View {
    @Environment(\.localization) private var loc

    let rows: [ProcessRow]
    let history: ProcessCPUHistory
    @Binding var selection: ProcessRow.ID?
    /// Asks the pane to confirm a Terminate for this pid.
    let onTerminate: (pid_t) -> Void

    @State private var sortOrder = [ProcessComparator.cpuDescending]

    private var displayedRows: [ProcessRow] {
        // The pane ranks each sample once. Filtering and sampling-status updates keep that order.
        guard let comparator = sortOrder.first, comparator != .cpuDescending else { return rows }
        return rows.sorted { comparator.compare($0, $1) == .orderedAscending }
    }

    var body: some View {
        Table(displayedRows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(loc[.processName], sortUsing: ProcessComparator(field: .name, order: .forward)) { row in
                HStack(spacing: 6) {
                    // Blank slot when the process has no app icon, like Activity Monitor.
                    Group {
                        if let icon = row.icon {
                            Image(nsImage: icon).resizable()
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                    Text(row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.name)
                }
            }
            .width(min: 100, ideal: 300)

            TableColumn(loc[.processCPU], sortUsing: ProcessComparator(field: .cpu, order: .reverse)) { row in
                if let cpu = row.cpu {
                    HStack(spacing: Theme.Space.s) {
                        let values = history[row.pid]
                        if values.count >= 2 {
                            Sparkline(values: values, showTerminalDot: false)
                                .frame(width: 40, height: 16)
                        }
                        Text(PaneFormat.percent(cpu, fraction: 1))
                            .monospacedDigit()
                            .lineLimit(1)
                            .frame(minWidth: 52, alignment: .trailing)
                    }
                }
            }
            .width(min: 108, ideal: 120, max: 140)
            .alignment(.numeric)

            TableColumn(loc[.processMemory], sortUsing: ProcessComparator(field: .memory, order: .reverse)) { row in
                valueCell(row.memory.map { PaneFormat.memory($0) })
            }
            .width(min: 72, ideal: 96, max: 120)
            .alignment(.numeric)

            TableColumn(loc[.processIO], sortUsing: ProcessComparator(field: .io, order: .reverse)) { row in
                valueCell(row.diskIO.map { PaneFormat.bytes($0) })
            }
            .width(min: 72, ideal: 96, max: 120)
            .alignment(.numeric)

            // Last: the pid only tells two processes of the same name apart.
            TableColumn(loc[.processPID], sortUsing: ProcessComparator(field: .pid, order: .reverse)) { row in
                valueCell(String(row.pid))
            }
            .width(min: 52, ideal: 64, max: 80)
            .alignment(.numeric)
        }
        .verreTable()
        // No primary action on purpose: Return and double-click do nothing, so
        // Terminate is only reachable through an explicit command.
        .contextMenu(forSelectionType: ProcessRow.ID.self) { ids in
            if let pid = ids.first {
                Button(role: .destructive) {
                    onTerminate(pid)
                } label: {
                    Label(loc.pick("Terminate process…", "Terminer le processus…"), systemImage: "xmark.octagon")
                }
                .disabled(pid == ownPID)
            }
        }
        .accessibilityLabel(loc.pick("Processes", "Processus"))
    }

    /// A secondary figure; blank when the reading is missing.
    @ViewBuilder
    private func valueCell(_ text: String?) -> some View {
        if let text {
            Text(text)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

// MARK: - Focus card

/// The pane's hero: the selected process, or the one using the most CPU. Terminate is
/// offered for an explicit selection only: the automatic subject changes with every
/// sample, and the action must never target a process the user did not pick.
private struct ProcessFocusCard: View {
    @Environment(\.localization) private var loc

    let row: ProcessRow
    let icon: NSImage?
    let isSelection: Bool
    let isOwnProcess: Bool
    /// Name of the process the last Terminate could not reach, if any.
    let failedName: String?
    let onTerminate: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(isSelection
                     ? loc.pick("Selected process", "Processus sélectionné")
                     : loc.pick("Highest CPU", "Plus forte charge processeur"))
                    .font(Theme.Typo.eyebrow)
                    .textCase(.uppercase)
                    .tracking(Theme.Tracking.eyebrow)
                    .foregroundStyle(Theme.Ink.secondary)
                    .accessibilityAddTraits(.isHeader)

                HStack(spacing: Theme.Space.s) {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 28, height: 28)
                            .accessibilityHidden(true)
                    }
                    Text(row.name)
                        .font(Theme.Typo.headline)
                        .foregroundStyle(Theme.Ink.primary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }

                if let cpu = row.cpu {
                    StatBlock(value: PaneFormat.decimal(cpu, fraction: 1), unit: "%", caption: loc[.processCPU], animatesValue: false)
                        .help(loc.pick("100% means one fully used CPU core.",
                                       "100 % correspond à un cœur de processeur entièrement utilisé."))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(loc[.processCPU])
                        .accessibilityValue(PaneFormat.percent(cpu, fraction: 1))
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: Theme.Space.xl)],
                          alignment: .leading, spacing: Theme.Space.s) {
                    if let memory = row.memory {
                        ValueRow(loc[.processMemory], value: PaneFormat.memory(memory))
                    }
                    // Read and written apart here; the table shows their sum.
                    if let read = row.diskRead {
                        ValueRow(loc.pick("Disk read", "Lecture disque"), value: PaneFormat.bytes(read))
                    }
                    if let written = row.diskWrite {
                        ValueRow(loc.pick("Disk written", "Écriture disque"), value: PaneFormat.bytes(written))
                    }
                    ValueRow(loc[.processPID], value: String(row.pid))
                }

                action

                if let failedName {
                    Label {
                        Text(loc.pick(
                            "Couldn’t terminate \(failedName). It may have already quit, or it belongs to another user.",
                            "Impossible de terminer \(failedName). Il s’est peut-être déjà fermé, ou il appartient à un autre utilisateur."))
                            .foregroundStyle(Theme.Ink.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(Theme.Semantic.danger)
                    }
                    .font(Theme.Typo.caption)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .sanoAnimation(Theme.Motion.outQuick, value: failedName)
        }
    }

    @ViewBuilder
    private var action: some View {
        if isSelection {
            // No key equivalent on purpose: the button only opens the confirmation.
            Button(loc.pick("Terminate process…", "Terminer le processus…"), role: .destructive, action: onTerminate)
                .buttonStyle(.bordered)
                .disabled(isOwnProcess)
                .accessibilityLabel(loc.pick("Terminate \(row.name)", "Terminer \(row.name)"))
        }
        if !isSelection || isOwnProcess {
            Text(isOwnProcess && isSelection
                 ? loc.pick("Sano can’t terminate itself from this list.",
                            "Sano ne peut pas se terminer lui-même depuis cette liste.")
                 : loc.pick("Select a process in the list to terminate it.",
                            "Sélectionnez un processus dans la liste pour le terminer."))
                .font(Theme.Typo.caption)
                .foregroundStyle(Theme.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
