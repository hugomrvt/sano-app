import Foundation
import XCTest
@testable import SanoCore

final class MenuBarPreferencesTests: XCTestCase {
    func testInsertedSlotsFollowModeChangesAndRemoval() {
        let suite = "MenuBarTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var prefs = MenuBarPreferences(defaults: defaults)
        prefs.enabled = [.cpu, .memory, .gpu]
        XCTAssertEqual(prefs.insertedSlots, [nil: [.cpu, .memory, .gpu]])
        prefs.mode = .separate
        XCTAssertEqual(prefs.insertedSlots, [0: [.gpu], 1: [.memory], 2: [.cpu]])
        prefs.removeItem(at: 1)
        XCTAssertEqual(prefs.insertedSlots, [0: [.gpu], 2: [.cpu]])
        prefs.mode = .combined
        XCTAssertEqual(prefs.insertedSlots, [nil: [.cpu, .gpu]])
        prefs.removeItem(at: nil)
        XCTAssertEqual(prefs.insertedSlots, [0: [.cpu, .gpu]])
        prefs.enabled.removeAll()
        prefs.mode = .separate
        XCTAssertEqual(prefs.insertedSlots, [0: []])
    }

    func testMigrationOrderingStylesAndFallback() {
        let suite = "MenuBarTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(["battery", "sensors"], forKey: "sano.hiddenMenuBarModules")
        XCTAssertEqual(MenuBarPreferences(defaults: defaults).visible, [.battery])
        defaults.set(true, forKey: "sano.combinedMenuBarEnabled")
        XCTAssertEqual(MenuBarPreferences(defaults: defaults).visible, [.battery], "Migration runs once")

        defaults.removePersistentDomain(forName: suite)
        defaults.set(true, forKey: "sano.combinedMenuBarEnabled")
        defaults.set(["battery"], forKey: "sano.hiddenMenuBarModules")
        var prefs = MenuBarPreferences(defaults: defaults)
        XCTAssertEqual(prefs.visible, [.cpu, .sensors])
        XCTAssertFalse(prefs.showsReading(hasValue: false))
        let selection = prefs.enabled
        prefs.removeItem(at: nil)
        XCTAssertEqual(prefs.enabled, selection)
        XCTAssertFalse(prefs.isInserted(at: nil))
        XCTAssertTrue(prefs.isInserted(at: 0))
        prefs.save(to: defaults)
        prefs = MenuBarPreferences(defaults: defaults)
        XCTAssertEqual(prefs.enabled, selection)
        XCTAssertTrue(prefs.isInserted(at: 0))
        prefs.removeItem(at: 0)
        XCTAssertEqual(prefs.enabled, selection)
        XCTAssertTrue(prefs.isInserted(at: nil))
        prefs.enabled.insert(.memory)
        prefs.move(.memory, up: true)
        prefs.styles[.network] = .both
        prefs.mode = .separate
        XCTAssertTrue(prefs.showsReading(hasValue: false))
        XCTAssertEqual(prefs.visible, [.memory, .cpu, .sensors])
        prefs.save(to: defaults)
        XCTAssertEqual(MenuBarPreferences(defaults: defaults), prefs)

        let modules = MenuBarPreferences.modules
        for mask in 0..<(1 << modules.count) {
            prefs.enabled = Set(modules.indices.filter { mask & (1 << $0) != 0 }.map { modules[$0] })
            for mode in [MenuBarPreferences.Mode.combined, .separate] {
                prefs.mode = mode
                XCTAssertEqual(prefs.showsReading(hasValue: false), mode == .separate || prefs.enabled.count == 1)
                XCTAssertTrue(prefs.showsReading(hasValue: true))
                let slots = modules.indices.filter { prefs.isInserted(at: $0) }
                let shared = prefs.isInserted(at: nil)
                XCTAssertEqual(slots.count + (shared ? 1 : 0), mode == .combined ? 1 : max(1, prefs.enabled.count))
                XCTAssertEqual(slots.reversed().compactMap(prefs.separateModule), mode == .separate ? prefs.visible : [])
            }
        }

        // Removing a native item hides its exact scene, including the last item.
        for slot in modules.indices {
            prefs.removeItem(at: slot)
            XCTAssertFalse(prefs.isInserted(at: slot))
            prefs.save(to: defaults)
            XCTAssertEqual(MenuBarPreferences(defaults: defaults), prefs)
        }
        XCTAssertTrue(prefs.isInserted(at: nil))
        prefs.removeItem(at: nil)
        XCTAssertFalse(prefs.isInserted(at: nil))
        XCTAssertTrue(prefs.isInserted(at: 0))
        prefs.save(to: defaults)
        let empty = MenuBarPreferences(defaults: defaults)
        XCTAssertTrue(empty.visible.isEmpty)
        XCTAssertTrue(empty.isInserted(at: 0))
    }

    func testSharedGlanceCadenceAndTemperatureWindow() {
        var history = MenuBarHistory()
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        func glance(_ seconds: Double, temperature: Double?) -> GlanceSnapshot {
            GlanceSnapshot(topTemperatureC: temperature, timestamp: start.addingTimeInterval(seconds))
        }
        XCTAssertTrue(history.record(glance(0, temperature: 40)))
        XCTAssertFalse(history.record(glance(1.999, temperature: 90)))
        XCTAssertTrue(history.record(glance(2, temperature: nil)))
        for seconds in stride(from: 4, through: 60, by: 2) {
            XCTAssertTrue(history.record(glance(Double(seconds), temperature: 50)))
        }
        XCTAssertEqual(history.temperatureTrend, [40] + Array(repeating: 50, count: 29))
        XCTAssertTrue(history.record(glance(62, temperature: 51)))
        XCTAssertEqual(history.samples.count, 31)
        XCTAssertEqual(history.temperatureTrend, Array(repeating: 50, count: 29) + [51])
        XCTAssertTrue(history.record(glance(78, temperature: 45)))
        XCTAssertEqual(history.temperatureTrend, [45])
    }

    func testMenuBarSampleKeepsZeroAndDropsUnavailableReadings() throws {
        var history = MenuBarHistory()
        var glance = GlanceSnapshot(batteryPercent: 70, cpuLoad: 0, topTemperatureC: 42,
                                    netUpBytesPerSec: 8, netDownBytesPerSec: 12)
        let disk = ModuleSnapshot(module: .disk, timestamp: glance.timestamp, samples: [
            MetricSample(metric: .diskReadBytesPerSec, value: 10),
            MetricSample(metric: .diskReadBytesPerSec, value: 15),
            MetricSample(metric: .diskWriteBytesPerSec, value: 0)
        ])
        XCTAssertTrue(history.record(glance, memory: 55, gpu: 10, disk: disk))
        let sample = try XCTUnwrap(history.samples.last)
        XCTAssertEqual(MenuBarPreferences.modules.map(sample.value), [0, 55, 10, 42, 12, 25, 70])
        XCTAssertEqual(sample.secondValue(for: .network), 8)
        XCTAssertEqual(sample.secondValue(for: .disk), 0)
        glance.timestamp.addTimeInterval(2)
        glance.batteryPercent = nil
        XCTAssertTrue(history.record(glance))
        XCTAssertNil(history.samples.last?.value(for: .battery))
        XCTAssertNil(history.samples.last?.value(for: .disk))
        XCTAssertNil(history.samples.last?.secondValue(for: .disk))
    }
}
