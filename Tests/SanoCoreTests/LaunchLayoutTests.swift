import SwiftUI
import XCTest
import SanoCore
@testable import SanoApp

final class LaunchLayoutTests: XCTestCase {
    @MainActor
    func testMainWindowOnScreenIsNotUserVisibleUntilItBecomesKey() {
        final class SceneWindow: NSWindow {
            var key = false
            var main = false
            override var isKeyWindow: Bool { key }
            override var isMainWindow: Bool { main }
        }

        _ = NSApplication.shared
        let rect = NSRect(origin: NSScreen.screens.first?.frame.origin ?? .zero, size: NSSize(width: 100, height: 100))
        let dashboard = SceneWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: true)
        let settings = SceneWindow(contentRect: rect, styleMask: .titled, backing: .buffered, defer: true)
        let delegate = SanoAppDelegate()
        dashboard.identifier = .init("main")
        XCTAssertTrue(delegate.isDashboardWindow(dashboard))
        settings.title = "Sano"
        settings.identifier = nil
        XCTAssertTrue(delegate.isDashboardWindow(settings))
        settings.identifier = .init("domain-settings")
        XCTAssertFalse(delegate.isDashboardWindow(settings))
        delegate.installWindowVisibilityObservers()

        dashboard.main = true
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: dashboard)
        XCTAssertFalse(delegate.isUserVisible(dashboard))

        settings.key = true
        XCTAssertTrue(delegate.isUserVisible(settings))
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: settings)
        XCTAssertFalse(delegate.isUserVisible(dashboard))
        settings.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: settings)
        XCTAssertFalse(delegate.isUserVisible(settings))
        dashboard.main = false
        settings.main = true
        XCTAssertTrue(delegate.isUserVisible(settings))

        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: settings)
        XCTAssertFalse(delegate.isUserVisible(settings))
    }

    @MainActor
    func testMenuRemovalOnlyInvalidatesAnInsertedSlot() throws {
        let suite = "LaunchLayoutTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)

        XCTAssertTrue(settings.menuBar.isInserted(at: nil))
        settings.removeMenuBarItem(at: nil)
        XCTAssertFalse(settings.menuBar.isInserted(at: nil))
        XCTAssertTrue(settings.menuBar.isInserted(at: 0))

        withObservationTracking {
            _ = settings.menuBar
        } onChange: {
            XCTFail("Writing back the same insertion state invalidated the scene again")
        }
        settings.removeMenuBarItem(at: nil)
    }

    @MainActor
    func testStatusImageUpdatesOnlyWhenDisplayedReadingsChange() throws {
        var renderer = StatusItemImage()
        var history = MenuBarHistory()
        let start = Date.now
        func readings(cpu: Double, after seconds: Double) -> [MenuBarReading] {
            _ = history.record(.init(cpuLoad: cpu, timestamp: start.addingTimeInterval(seconds)), memory: 42)
            return [ModuleID.cpu, .memory].map {
                MenuBarReading($0, history: history, battery: nil, loc: .shared, includeTrend: false)
            }
        }

        let first = try XCTUnwrap(renderer.changedImage(for: readings(cpu: 10, after: 0), styles: [:], scale: 2))
        XCTAssertTrue(first.isTemplate)
        XCTAssertNil(renderer.changedImage(for: readings(cpu: 10, after: 2), styles: [:], scale: 2))
        let changed = readings(cpu: 50, after: 4)
        XCTAssertNotNil(renderer.changedImage(for: changed, styles: [:], scale: 2))
        XCTAssertNotNil(renderer.changedImage(for: changed, styles: [:], scale: 1))
        XCTAssertNil(renderer.changedImage(for: changed, styles: [:], scale: 1))
        XCTAssertNotNil(renderer.changedImage(for: changed, styles: [:], scale: 2))
        XCTAssertNotNil(renderer.changedImage(for: changed.reversed(), styles: [:], scale: 2))
        XCTAssertNotNil(renderer.changedImage(for: [], styles: [:], scale: 2))
        XCTAssertNil(renderer.changedImage(for: [], styles: [:], scale: 2))

        func spark(_ load: Double) -> MenuBarReading {
            var history = MenuBarHistory()
            _ = history.record(.init(cpuLoad: load))
            return MenuBarReading(.cpu, history: history, battery: nil, loc: .shared, includeTrend: true)
        }
        // Both one-point trends draw a dash, including after the spoken value changes.
        XCTAssertNotNil(renderer.changedImage(for: [spark(10)], styles: [.cpu: .sparkline], scale: 2))
        XCTAssertNil(renderer.changedImage(for: [spark(50)], styles: [.cpu: .sparkline], scale: 2))
    }

    @MainActor
    func testPaneURLNotifiesAnExistingDashboardRouteObserver() throws {
        let actions = MenuActions.shared
        let previousOpen = actions.openWindowByID
        defer {
            actions.openWindowByID = previousOpen
            actions.pendingRoute = nil
        }
        var windows: [String] = []
        actions.openWindowByID = { windows.append($0) }
        let changed = expectation(description: "Existing dashboard observes pendingRoute")
        withObservationTracking {
            _ = actions.pendingRoute
        } onChange: {
            changed.fulfill()
        }
        let url = try XCTUnwrap(URL(string: "sano://pane/memory"))
        SanoAppDelegate().application(NSApplication.shared, open: [url])
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(actions.pendingRoute, .pane(.module(.memory)))
        XCTAssertEqual(windows, ["main"])
    }

    @MainActor
    func testColdLaunchURLWaitsForWindowAction() throws {
        let actions = MenuActions.shared
        let previousOpen = actions.openWindowByID
        let previousRoute = actions.pendingRoute
        defer {
            actions.openWindowByID = previousOpen
            actions.pendingRoute = previousRoute
        }
        var windows: [String] = []
        let recordOpen: (String) -> Void = { windows.append($0) }
        // A discarded window action must receive no calls before the new scene captures one.
        actions.openWindowByID = recordOpen
        actions.openWindowByID = nil
        let app = NSApplication.shared
        let url = try XCTUnwrap(URL(string: "sano://pane/memory"))
        SanoAppDelegate().application(app, open: [url])
        XCTAssertTrue(windows.isEmpty)
        XCTAssertEqual(actions.pendingRoute, .pane(.module(.memory)))

        actions.openWindowByID = recordOpen
        XCTAssertEqual(windows, ["main"])
        XCTAssertEqual(actions.pendingRoute, .pane(.module(.memory)))
    }

    @MainActor
    func testLaunchLayouts() {
        // Leave headroom for framework layout changes; the original tuple and shell were 4145 and 457 bytes.
        XCTAssertLessThan(MemoryLayout<SanoApp.Body>.size, 2048)
        XCTAssertLessThan(MemoryLayout<DashboardShell>.size, 384)
    }
}
