import XCTest
import SanoCore
@testable import SanoApp

final class DeepLinkTests: XCTestCase {
    func testEveryIntentPaneRoundTripsThroughDeepLink() throws {
        for pane in SanoPane.allCases {
            let url = try XCTUnwrap(DeepLink.paneURL(id: pane.rawValue), pane.rawValue)
            guard case .pane(let route) = DeepLink(url: url) else {
                return XCTFail("No route for \(pane.rawValue)")
            }
            XCTAssertEqual(route.id, pane.rawValue)
        }
    }

    @MainActor
    func testFansURLReplacesAlertsInLiveWindow() throws {
        let actions = MenuActions.shared
        let previousOpen = actions.openWindowByID
        let previousNavigate = actions.navigate
        let previousRoute = actions.pendingRoute
        let previousJump = actions.pendingJumpUntil
        defer {
            actions.pendingRoute = previousRoute
            actions.pendingJumpUntil = previousJump
            actions.navigate = previousNavigate
            actions.openWindowByID = previousOpen
        }
        actions.openWindowByID = { _ in }
        var route = DetailRoute.alerts
        actions.navigate = { route = $0.destination(in: SidebarSection.allRoutes) }
        let url = try XCTUnwrap(URL(string: "sano://pane/fans"))
        actions.open(try XCTUnwrap(DeepLink(url: url)))
        XCTAssertEqual(route, .fans)
    }

    func testUnavailablePaneFallsBackToOverview() {
        let available: [DetailRoute] = [.overview, .module(.memory), .alerts]
        XCTAssertEqual(DeepLink.pane(.module(.power)).destination(in: available), .overview)
        XCTAssertEqual(DeepLink.pane(.module(.memory)).destination(in: available), .module(.memory))
        XCTAssertEqual(DeepLink.incident(UUID()).destination(in: available), .alerts)
    }

    func testPaneAndIncidentURLs() throws {
        func parse(_ string: String) throws -> DeepLink? {
            DeepLink(url: try XCTUnwrap(URL(string: string)))
        }

        let panes: [String: DetailRoute] = [
            "overview": .overview, "cpu": .module(.cpu), "memory": .module(.memory),
            "gpu": .module(.gpu), "disk": .module(.disk), "network": .module(.network),
            "sensors": .module(.sensors), "battery": .module(.battery), "power": .module(.power),
            "processes": .module(.process), "system": .module(.system), "connections": .connections,
            "analytics": .analytics, "insights": .insights, "alerts": .alerts, "fans": .fans,
            "thermal-map": .thermalMap, "privacy": .privacy,
        ]
        XCTAssertEqual(Set(panes.values), Set(DetailRoute.allCases))
        for (id, route) in panes {
            XCTAssertEqual(route.id, id)
            XCTAssertEqual(try parse("sano://pane/\(id)"), .pane(route))
        }
        let id = UUID()
        XCTAssertEqual(try parse("sano://incident/\(id.uuidString)"), .incident(id))
        for url in ["https://pane/cpu", "sano://pane/", "sano://pane/other", "sano://pane/cpu/more",
                    "sano://unknown/cpu", "sano://incident/invalid", "sano://pane@other/cpu"] {
            XCTAssertNil(try parse(url), url)
        }
    }
}
