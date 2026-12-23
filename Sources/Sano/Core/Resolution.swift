import Foundation

/// Storage resolution tier. The raw value is persisted in the SQLite `res` column.
public enum Resolution: Int32, Sendable, Codable, CaseIterable {
    case fine = 0    // 1/min, 48h
    case medium = 1  // 5min,  30d
    case coarse = 2  // 1h,    90d
    case archive = 3 // 1d,    365d

    public static func best(for range: ClosedRange<Date>) -> Resolution {
        let span = range.upperBound.timeIntervalSince(range.lowerBound)
        switch span {
        case ..<(48 * 3600):   return .fine
        case ..<(30 * 86_400): return .medium
        case ..<(90 * 86_400): return .coarse
        default:               return .archive
        }
    }
}

/// Defines the bucket size and retention window for each resolution tier.
public struct RetentionPolicy: Sendable {
    public struct Tier: Sendable {
        public let resolution: Resolution
        public let bucketSeconds: Int64
        public let retentionSeconds: Int64
    }

    public let tiers: [Tier]

    public static let `default` = RetentionPolicy(tiers: [
        Tier(resolution: .fine,   bucketSeconds: 60,   retentionSeconds: 48 * 3600),
        Tier(resolution: .medium, bucketSeconds: 300,  retentionSeconds: 30 * 86_400),
        Tier(resolution: .coarse, bucketSeconds: 3600, retentionSeconds: 90 * 86_400),
        Tier(resolution: .archive, bucketSeconds: 86_400, retentionSeconds: 365 * 86_400),
    ])
}
