import Foundation

public struct OverviewTilePreferences: Equatable, Sendable {
    public static let modules: [ModuleID] = [.cpu, .memory, .gpu, .disk, .network, .battery, .power, .sensors]
    private static let key = "sano.overview.tiles"

    public var order: [ModuleID] = []
    public var hidden: Set<ModuleID>
    public var isCustomized: Bool { order != Self.modules || !hidden.isEmpty }

    public init(defaults: UserDefaults) {
        let saved = defaults.dictionary(forKey: Self.key)
        let previous = (saved?["order"] as? [String] ?? []).compactMap(ModuleID.init(rawValue:))
        // Keep the user's order, then append tiles introduced since it was saved.
        for module in previous + Self.modules where Self.modules.contains(module) && !order.contains(module) {
            order.append(module)
        }
        let hiddenIDs = saved?["hidden"] as? [String] ?? []
        hidden = Set(hiddenIDs.compactMap(ModuleID.init(rawValue:))).intersection(Self.modules)
    }

    public mutating func reset() {
        order = Self.modules
        hidden.removeAll()
    }

    /// Nil selects the standard layout, including when none of the chosen tiles can be shown.
    public func customTiles(showing isAvailable: (ModuleID) -> Bool) -> [ModuleID]? {
        guard isCustomized else { return nil }
        let visible = order.filter { !hidden.contains($0) && isAvailable($0) }
        return visible.isEmpty ? nil : visible
    }

    public static func rows(for visible: [ModuleID], columns: Int) -> [[ModuleID]] {
        var rows: [[ModuleID]] = []
        for module in visible {
            if let last = rows.last, last.count < columns, last.first != .sensors, module != .sensors {
                rows[rows.count - 1].append(module)
            } else {
                rows.append([module])
            }
        }
        return rows
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(["order": order.map(\.rawValue), "hidden": order.filter(hidden.contains).map(\.rawValue)],
                     forKey: Self.key)
    }
}
