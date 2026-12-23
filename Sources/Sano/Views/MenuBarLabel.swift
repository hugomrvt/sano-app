import SwiftUI
import SanoCore

extension GlanceSnapshot {
    /// Battery glyph for the glance reading; nil when there is no battery reading
    /// (a Mac without a battery never gets an empty-battery glyph).
    var batterySymbol: String? {
        guard let batteryPercent else { return nil }
        if isCharging { return "battery.100percent.bolt" }
        switch batteryPercent {
        case ...10: return "battery.0percent"
        case ...35: return "battery.25percent"
        case ...60: return "battery.50percent"
        case ...85: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

/// Live status buttons are owned by AppKit. A sample can update their images
/// without changing the SwiftUI scene list or its main-menu commands.
@MainActor
final class MenuBarItems: NSObject, NSPopoverDelegate {
    private let isUserVisible: (NSWindow) -> Bool
    private let settings = AppServices.shared.settings
    private let dashboard = AppServices.shared.dashboard
    private let loc = Localization.shared
    private var slots: [Int?: Slot] = [:]
    private var popover: NSPopover?
    private weak var anchor: Slot?
    private var previousApplication: NSRunningApplication?

    init(isUserVisible: @escaping (NSWindow) -> Bool) {
        self.isUserVisible = isUserVisible
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(backingChanged(_:)),
                                               name: NSWindow.didChangeBackingPropertiesNotification, object: nil)
    }

    @objc private func backingChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              slots.values.contains(where: { $0.item.button?.window === window }) else { return }
        refresh()
    }

    func observeChanges() {
        withObservationTracking {
            _ = loc.language
            _ = settings.menuBar
            _ = dashboard.menuBarHistory
        } onChange: {
            // Observation fires before the write. Read the committed values on the next turn.
            Task { @MainActor in self.observeChanges() }
        }
        refresh()
    }

    func refresh() {
        let preferences = settings.menuBar
        let insertedSlots = preferences.insertedSlots
        let history = dashboard.menuBarHistory
        for index in [nil] + MenuBarPreferences.modules.indices.map(Optional.some) {
            guard let modules = insertedSlots[index] else {
                if let slot = slots.removeValue(forKey: index) {
                    if anchor === slot { popover?.close() }
                    slot.visibility?.invalidate()
                    NSStatusBar.system.removeStatusItem(slot.item)
                }
                continue
            }
            let slot = slots[index] ?? insert(at: index)
            let readings = modules.compactMap { module -> MenuBarReading? in
                let reading = MenuBarReading(module, history: history, battery: dashboard.menuBarBattery,
                                             loc: loc, includeTrend: preferences.styles[module, default: .number] != .number)
                return preferences.showsReading(hasValue: reading.hasValue) ? reading : nil
            }
            slot.update(readings: readings, preferences: preferences)
        }
    }

    private func insert(at index: Int?) -> Slot {
        let slot = Slot()
        slots[index] = slot
        // Match the eight existing SwiftUI slot names so macOS can restore their positions.
        slot.item.autosaveName = "Item-\((index ?? -1) + 1)"
        slot.item.behavior = .removalAllowed
        slot.item.isVisible = true
        slot.item.button?.target = self
        slot.item.button?.action = #selector(togglePanel(_:))
        slot.item.button?.sendAction(on: .leftMouseDown)
        // isVisible=false, including from System Settings › Menu Bar, removes the separate module from preferences.
        slot.visibility = slot.item.observe(\.isVisible, options: [.new]) { [weak self, weak slot] _, change in
            guard change.newValue == false else { return }
            Task { @MainActor in
                guard let self, let slot, self.slots[index] === slot, !slot.item.isVisible else { return }
                self.settings.removeMenuBarItem(at: index)
            }
        }
        return slot
    }

    @objc private func togglePanel(_ sender: NSStatusBarButton) {
        guard let (index, slot) = slots.first(where: { $0.value.item.button === sender }) else { return }
        if let lastClose = slot.lastClose, .now - lastClose < .milliseconds(200) { return }
        if popover?.isShown == true && anchor === slot {
            popover?.close()
            return
        }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let restoreTo = frontmost == .current ? previousApplication : frontmost
        MenuActions.shared.dismissMenuBarPanel?()
        anchor?.item.button?.highlight(false)
        let panel = NSPopover()
        panel.behavior = .transient
        panel.delegate = self
        panel.appearance = switch settings.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        MenuActions.shared.dismissMenuBarPanel = { [weak self, weak panel] in
            // Explicit dismissals skip focus restoration because every panel command opens a window or quits.
            self?.previousApplication = nil
            MenuActions.shared.dismissMenuBarPanel = nil
            panel?.close()
        }
        let controller = NSHostingController(rootView: CombinedMenuBarPanel(settings: settings, slot: index) {
            MenuActions.shared.dismissMenuBarPanel?()
        })
        controller.sizingOptions = .preferredContentSize
        panel.contentViewController = controller
        popover = panel
        anchor = slot
        previousApplication = restoreTo
        NSApp.activate()
        panel.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        controller.view.window?.makeKey()
        sender.highlight(true)
        DispatchQueue.main.async {
            guard self.popover === panel, panel.isShown else { return }
            sender.highlight(true)
        }
    }

    func popoverWillClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPopover, panel === popover else { return }
        anchor?.lastClose = .now
    }

    func popoverDidClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPopover else { return }
        panel.contentViewController = nil
        if panel === popover {
            anchor?.item.button?.highlight(false)
            popover = nil
            anchor = nil
            MenuActions.shared.dismissMenuBarPanel = nil
            let hasVisibleWindow = NSApp.windows.contains(where: isUserVisible)
            if let app = previousApplication, NSApp.isActive, !hasVisibleWindow {
                NSApp.yieldActivation(to: app)
                app.activate(from: .current, options: [])
            }
            previousApplication = nil
        }
    }

    @MainActor
    private final class Slot {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        var lastClose: ContinuousClock.Instant?
        var visibility: NSKeyValueObservation?
        private var renderer = StatusItemImage()

        func update(readings: [MenuBarReading], preferences: MenuBarPreferences) {
            guard let button = item.button else { return }
            let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
            if let image = renderer.changedImage(for: readings, styles: preferences.styles, scale: scale) {
                button.image = image
            }
            let separate = preferences.mode == .separate ? readings.first : nil
            let label = separate?.title ?? "Sano"
            let value = separate?.spoken ?? readings.map { "\($0.title), \($0.spoken)" }.joined(separator: ", ")
            if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }
            if button.accessibilityValue() as? String != value { button.setAccessibilityValue(value) }
        }
    }
}

@MainActor
struct StatusItemImage {
    private var images: [NSImage]?

    mutating func changedImage(for readings: [MenuBarReading], styles: [ModuleID: MenuBarPreferences.Style],
                               scale: CGFloat) -> NSImage? {
        let next = readings.compactMap { Self.moduleImage($0, style: styles[$0.id, default: .number], scale: scale) }
        guard images?.elementsEqual(next, by: { $0 === $1 }) != true else { return nil }
        images = next
        return Self.combined(next) ?? NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: nil)
    }

    private struct ImageKey: Equatable {
        let style: MenuBarPreferences.Style
        let scale: CGFloat
        let symbol: String
        let value: String?
        let secondValue: String?
        let trend: [Double]
        let secondTrend: [Double]
    }

    private static var cache: [ModuleID: (key: ImageKey, pixels: CFData?, image: NSImage)] = [:]

    private static func combined(_ images: [NSImage]) -> NSImage? {
        guard images.count > 1 else { return images.first }
        let spacing: CGFloat = 7
        let width = images.reduce(0) { $0 + $1.size.width } + spacing * CGFloat(images.count - 1)
        let height = images.map(\.size.height).max() ?? 0
        let combined = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for image in images {
                image.draw(at: NSPoint(x: x, y: (height - image.size.height) / 2),
                           from: .zero, operation: .sourceOver, fraction: 1)
                x += image.size.width + spacing
            }
            return true
        }
        combined.isTemplate = true
        return combined
    }

    private static func moduleImage(_ reading: MenuBarReading, style: MenuBarPreferences.Style, scale: CGFloat) -> NSImage? {
        let key = ImageKey(style: style, scale: scale, symbol: reading.symbol,
                           value: style == .sparkline ? nil : reading.value,
                           secondValue: style == .sparkline ? nil : reading.secondValue,
                           trend: reading.trend, secondTrend: reading.secondTrend)
        if let cached = Self.cache[reading.id], cached.key == key { return cached.image }
        let label = HStack(spacing: 2) {
            Image(systemName: reading.symbol)
                .font(.system(size: 12))
                .frame(width: reading.id == .battery ? 23 : 15)
            if style != .sparkline {
                if let second = reading.secondValue {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: reading.value)
                        Text(verbatim: second)
                    }
                    .font(.system(size: 8, weight: .medium))
                    .frame(width: 65, alignment: .leading)
                } else {
                    Text(verbatim: reading.value)
                        .font(.system(size: 12))
                        .frame(width: reading.id == .sensors ? 44 : 37, alignment: .trailing)
                }
            }
            if style != .number {
                MenuBarTrends(reading: reading, color: .black)
                    .frame(width: 29, height: 16)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .foregroundStyle(.black)
        .fixedSize()
        let renderer = ImageRenderer(content: label)
        renderer.scale = scale
        guard let bitmap = renderer.cgImage else { return nil }
        let size = NSSize(width: CGFloat(bitmap.width) / scale, height: CGFloat(bitmap.height) / scale)
        let pixels = bitmap.dataProvider?.data
        // Short or flat trends can draw the same pixels from different samples.
        if var cached = cache[reading.id], cached.key.scale == scale, cached.image.size == size,
           let previous = cached.pixels, let pixels, CFEqual(previous, pixels) {
            cached.key = key
            cache[reading.id] = cached
            return cached.image
        }
        let image = NSImage(cgImage: bitmap, size: size)
        image.isTemplate = true
        cache[reading.id] = (key, pixels, image)
        return image
    }
}
