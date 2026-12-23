import Foundation

/// A manual note pinned to an instant on the telemetry timeline (R-ANNOT):
/// "macOS upgrade", "started the big render", "swapped the SSD". Persisted in
/// the history database so notes share the retention story and exports of the
/// data they annotate.
public struct TimelineAnnotation: Sendable, Codable, Hashable, Identifiable {
    public let id: UUID
    public var date: Date
    public var text: String

    public init(id: UUID = UUID(), date: Date, text: String) {
        self.id = id
        self.date = date
        self.text = text
    }
}
