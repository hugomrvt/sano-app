import Foundation

/// Sidebar destinations and their language-independent URL identifiers.
public enum DetailRoute: Hashable, Sendable, Identifiable, CaseIterable {
    case overview, module(ModuleID), connections, analytics, insights, alerts, fans, thermalMap, privacy

    public static let allCases: [Self] = ModuleID.allCases.map(Self.module) + [
        .overview, .connections, .analytics, .insights, .alerts, .fans, .thermalMap, .privacy,
    ]

    public var id: String {
        switch self {
        case .module(.process): "processes"
        case .module(let module): module.rawValue
        case .overview: "overview"
        case .connections: "connections"
        case .analytics: "analytics"
        case .insights: "insights"
        case .alerts: "alerts"
        case .fans: "fans"
        case .thermalMap: "thermal-map"
        case .privacy: "privacy"
        }
    }
}

public enum DeepLink: Equatable, Sendable {
    case pane(DetailRoute)
    case incident(UUID)

    public func destination(in availablePanes: [DetailRoute]) -> DetailRoute {
        switch self {
        case .pane(let pane): availablePanes.contains(pane) ? pane : .overview
        case .incident: .alerts
        }
    }

    public init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "sano", parts.user == nil, parts.password == nil,
              parts.port == nil, parts.path.hasPrefix("/") else { return nil }
        let id = String(parts.path.dropFirst())
        switch parts.host?.lowercased() {
        case "pane":
            guard let route = DetailRoute.allCases.first(where: { $0.id == id }) else { return nil }
            self = .pane(route)
        case "incident":
            guard let uuid = UUID(uuidString: id) else { return nil }
            self = .incident(uuid)
        default:
            return nil
        }
    }
}
