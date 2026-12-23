import Foundation

public struct MenuBarPreferences: Equatable, Sendable {
    public enum Mode: String, Sendable { case combined, separate }
    public enum Style: String, Sendable { case number, sparkline, both }

    public static let modules: [ModuleID] = [.cpu, .memory, .gpu, .sensors, .network, .disk, .battery]
    public static let suggestedModule: ModuleID = {
        let battery = IOKitBatteryReader().read()
        let installed = battery?.bool("BatteryInstalled") ?? (battery != nil)
        return installed ? .battery : .cpu
    }()
    private static let key = "sano.menuBar"

    public var mode: Mode
    public private(set) var order: [ModuleID] = []
    public var enabled: Set<ModuleID>
    public var styles: [ModuleID: Style] = [:]

    // Native status items grow in from the right. Keep occupied positions together
    // so settings can reorder the labels even when only some modules are enabled.
    private var slots = Array(modules.indices)
    private var iconSlot: Int?

    public var visible: [ModuleID] { order.filter(enabled.contains) }

    public func showsReading(hasValue: Bool) -> Bool {
        hasValue || mode == .separate || visible.count == 1
    }

    /// An empty module list keeps the fallback icon in the menu bar.
    public var insertedSlots: [Int?: [ModuleID]] {
        let modules = visible
        if mode == .combined || modules.isEmpty { return [iconSlot: modules] }
        return Dictionary(uniqueKeysWithValues: zip(slots, modules.reversed()).map { ($0, [$1]) })
    }

    public func separateModule(at slot: Int) -> ModuleID? {
        mode == .separate ? insertedSlots[slot]?.first : nil
    }

    /// The combined item and fallback icon normally use the unnumbered scene.
    public func isInserted(at slot: Int?) -> Bool {
        insertedSlots[slot] != nil
    }

    /// macOS writes false when an item is dragged out of the bar. Let that exact
    /// scene disappear, even when it held the last item or the fallback icon itself.
    public mutating func removeItem(at slot: Int?) {
        guard isInserted(at: slot) else { return }
        if let slot, let module = separateModule(at: slot) {
            enabled.remove(module)
            slots.removeAll { $0 == slot }
            slots.append(slot)
        }
        if mode == .combined || visible.isEmpty { iconSlot = slot == nil ? 0 : nil }
    }

    public init(defaults: UserDefaults, defaultModule: ModuleID = .battery) {
        let saved = defaults.dictionary(forKey: Self.key)
        mode = (saved?["mode"] as? String).flatMap(Mode.init(rawValue:)) ?? .combined
        let storedOrder = (saved?["order"] as? [String] ?? []).compactMap(ModuleID.init(rawValue:))
        for module in storedOrder + Self.modules where Self.modules.contains(module) && !order.contains(module) {
            order.append(module)
        }
        if let selected = saved?["enabled"] as? [String] {
            enabled = Set(selected.compactMap(ModuleID.init(rawValue:))).intersection(Self.modules)
        } else if defaults.bool(forKey: "sano.combinedMenuBarEnabled") {
            let hidden = defaults.stringArray(forKey: "sano.hiddenMenuBarModules") ?? []
            enabled = Set([ModuleID.cpu, .sensors, .battery].filter { !hidden.contains($0.rawValue) })
        } else {
            // Existing installs keep the legacy battery-only label.
            enabled = [defaultModule]
        }
        let storedStyles = saved?["styles"] as? [String: String] ?? [:]
        for module in order {
            styles[module] = storedStyles[module.rawValue].flatMap(Style.init(rawValue:))
        }
        if let stored = saved?["slots"] as? [Int], stored.sorted() == slots {
            slots = stored
        }
        if let stored = saved?["iconSlot"] as? Int, slots.contains(stored) {
            iconSlot = stored
        }
        if saved == nil { save(to: defaults) }
    }

    public mutating func move(_ module: ModuleID, up: Bool) {
        guard let index = order.firstIndex(of: module) else { return }
        let neighbor = up ? index - 1 : index + 1
        guard order.indices.contains(neighbor) else { return }
        order.swapAt(index, neighbor)
    }

    public func save(to defaults: UserDefaults) {
        var saved: [String: Any] = [
            "mode": mode.rawValue,
            "order": order.map(\.rawValue),
            "enabled": visible.map(\.rawValue),
            "styles": Dictionary(uniqueKeysWithValues: styles.map { ($0.key.rawValue, $0.value.rawValue) }),
            "slots": slots
        ]
        saved["iconSlot"] = iconSlot
        defaults.set(saved, forKey: Self.key)
    }
}
