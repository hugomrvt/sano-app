import XCTest
import SanoCore

final class DashboardPreferencesTests: XCTestCase {
    func testTileOrderAppendsNewTilesAndRoundTripsVisibility() {
        let suite = "OverviewTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        var standard = OverviewTilePreferences(defaults: defaults)
        XCTAssertFalse(standard.isCustomized)
        standard.hidden.insert(.cpu)
        XCTAssertTrue(standard.isCustomized)
        standard.hidden.remove(.cpu)
        XCTAssertFalse(standard.isCustomized)
        standard.order.swapAt(0, 1)
        XCTAssertTrue(standard.isCustomized)
        standard.order.swapAt(0, 1)
        XCTAssertFalse(standard.isCustomized)
        defaults.set(["order": ["network", "removed", "gpu", "network", "system"],
                      "hidden": ["gpu", "removed", "system"]], forKey: "sano.overview.tiles")
        var tiles = OverviewTilePreferences(defaults: defaults)
        XCTAssertTrue(tiles.isCustomized)
        XCTAssertEqual(tiles.order, [.network, .gpu] + OverviewTilePreferences.modules.filter { ![.network, .gpu].contains($0) })
        XCTAssertEqual(tiles.hidden, [.gpu])
        tiles.order.reverse()
        tiles.hidden = Set(tiles.order)
        tiles.save(to: defaults)
        XCTAssertEqual(OverviewTilePreferences(defaults: defaults), tiles)
        tiles.reset()
        tiles.save(to: defaults)
        XCTAssertEqual(OverviewTilePreferences(defaults: defaults), standard)
        XCTAssertFalse(OverviewTilePreferences(defaults: defaults).isCustomized)
    }

    func testEmptyOrUnavailableTileSelectionUsesTheDefaultLayout() {
        let suite = "OverviewTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var tiles = OverviewTilePreferences(defaults: defaults)
        XCTAssertNil(tiles.customTiles { _ in true })
        tiles.hidden = Set(tiles.order)
        tiles.save(to: defaults)
        tiles = OverviewTilePreferences(defaults: defaults)
        XCTAssertNil(tiles.customTiles { _ in true })
        tiles.hidden.remove(.gpu)
        XCTAssertNil(tiles.customTiles { $0 == .cpu })
        XCTAssertEqual(tiles.customTiles { $0 == .gpu }, [.gpu])
    }

    func testSensorsAlwaysOccupyTheirOwnRowInTileOrder() {
        let visible: [ModuleID] = [.gpu, .sensors, .cpu, .memory, .disk]
        XCTAssertEqual(OverviewTilePreferences.rows(for: visible, columns: 2),
                       [[.gpu], [.sensors], [.cpu, .memory], [.disk]])
        XCTAssertEqual(OverviewTilePreferences.rows(for: visible, columns: 1), visible.map { [$0] })
    }

    func testWelcomeOnlyOnFirstLaunchWithoutSanoSettings() {
        let suite = "WelcomeTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: "NSWindowRestoresWorkspaceAtLaunch")
        defaults.register(defaults: ["sano.update.checkEnabled": false])
        XCTAssertTrue(WelcomePreference.shouldShowAtLaunch(in: defaults, domain: suite))
        XCTAssertNil(defaults.object(forKey: "sano.welcome.seen"))
        let desktop = MenuBarPreferences(defaults: defaults, defaultModule: .cpu)
        XCTAssertEqual(desktop.visible, [.cpu])
        XCTAssertEqual(MenuBarPreferences(defaults: defaults).visible, [.cpu])
        XCTAssertTrue(WelcomePreference.shouldShowAtLaunch(in: defaults, domain: suite))
        WelcomePreference.markSeen(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: "sano.welcome.seen"))
        XCTAssertFalse(WelcomePreference.shouldShowAtLaunch(in: defaults, domain: suite))

        defaults.removePersistentDomain(forName: suite)
        _ = MenuBarPreferences(defaults: defaults) // Previous versions seed this even without user edits.
        XCTAssertFalse(WelcomePreference.shouldShowAtLaunch(in: defaults, domain: suite))
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "sano.combinedMenuBarEnabled")
        XCTAssertFalse(WelcomePreference.shouldShowAtLaunch(in: defaults, domain: suite))
        XCTAssertNil(defaults.object(forKey: "sano.welcome.seen"))
    }
}
