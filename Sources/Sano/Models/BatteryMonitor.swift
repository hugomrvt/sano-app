import Foundation
import Observation

/// The single source of truth for the UI. Polls the battery, maintains the
/// live snapshot, the in-memory history, and any threshold alerts.
@MainActor
@Observable
public final class BatteryMonitor {
    public private(set) var current: BatterySnapshot?
    public private(set) var history: [BatterySnapshot] = []
    public private(set) var lastUpdated: Date?

    /// User-tunable refresh cadence in seconds.
    public var refreshInterval: TimeInterval = 5

    private let service = BatteryService()
    private let store = BatteryHistoryStore()
    private var pollTask: Task<Void, Never>?
    private var lastPersist: Date = .distantPast
    private let persistEvery: TimeInterval = 60  // log to history once a minute

    public init() {}

    public var storageURL: URL { get async { await store.storageURL } }

    public func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            guard let self else { return }
            self.history = await self.store.load()
            await self.tick()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(self.refreshInterval))
                if Task.isCancelled { break }
                await self.tick()
            }
        }
    }

    public func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func refreshNow() {
        Task { await tick() }
    }

    /// Returns whether the persisted history was actually removed. The visible
    /// history is cleared only on success so it stays truthful across relaunches.
    @discardableResult
    public func clearHistory() async -> Bool {
        let didClear = await store.clear()
        if didClear {
            history = []
        }
        return didClear
    }

    private func tick() async {
        guard let snapshot = service.snapshot() else { return }
        current = snapshot
        lastUpdated = .now

        // Persist at most once per minute to keep the history readable.
        if Date.now.timeIntervalSince(lastPersist) >= persistEvery {
            history = await store.append(snapshot)
            lastPersist = .now
        }
    }

    // MARK: - Derived history for charts

    public func points(in window: HistoryWindow, metric: ChartMetric) -> [HistoryPoint] {
        let cutoff: Date? = window.seconds.map { Date.now.addingTimeInterval(-$0) }
        return history
            .filter { cutoff == nil || $0.timestamp >= cutoff! }
            .compactMap { snap in
                guard let value = metric.value(from: snap) else { return nil }
                return HistoryPoint(timestamp: snap.timestamp, value: value)
            }
    }
}

public struct HistoryPoint: Identifiable {
    public var id: Date { timestamp }
    public let timestamp: Date
    public let value: Double

    public init(timestamp: Date, value: Double) {
        self.timestamp = timestamp
        self.value = value
    }
}

extension HistoryWindow {
    public var seconds: TimeInterval? {
        switch self {
        case .hour: 3_600
        case .sixHours: 21_600
        case .day: 86_400
        case .week: 604_800
        case .all: nil
        }
    }
}

extension ChartMetric {
    public func value(from snap: BatterySnapshot) -> Double? {
        switch self {
        case .percent: Double(snap.percent)
        case .power: snap.powerWatts
        case .amperage: snap.amperage
        case .temperature: snap.temperatureCelsius
        case .voltage: snap.voltage
        }
    }
}
