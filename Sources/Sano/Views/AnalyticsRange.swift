import Foundation
import SanoCore

/// Time-window presets shared by Timeline, Compare and Correlation. Each preset is a
/// fixed span; `HistoryStore` picks the storage resolution from the span via
/// `Resolution.best(for:)`.
enum AnalyticsRange: String, CaseIterable, Identifiable, Hashable {
    case h1, h6, h24, d7, d30, d90, y1

    var id: String { rawValue }

    /// Span in seconds covered by this preset.
    var span: TimeInterval {
        switch self {
        case .h1:  3_600
        case .h6:  21_600
        case .h24: 86_400
        case .d7:  604_800
        case .d30: 2_592_000
        case .d90: 7_776_000
        case .y1:  31_536_000
        }
    }

    /// Short label for the segmented picker, in the active language (EN "24 h" /
    /// "7 d", FR "24 h" / "7 j"). Hours read the same in both; only the day marker
    /// flips.
    func label(_ language: AppLanguage) -> String {
        let day = language == .fr ? "j" : "d"
        switch self {
        case .h1:  return "1 h"
        case .h6:  return "6 h"
        case .h24: return "24 h"
        case .d7:  return "7 \(day)"
        case .d30: return "30 \(day)"
        case .d90: return "90 \(day)"
        case .y1:  return language == .fr ? "1 an" : "1 y"
        }
    }

    /// The window in words, for a legend or an export header: "past 6 h" / "sur 6 h".
    func phrase(_ language: AppLanguage) -> String {
        language == .fr ? "sur \(label(language))" : "past \(label(language))"
    }

    /// The window ending at `end`. The caller resolves it once per reload: a range
    /// rebuilt from the clock on every render drifts away from the data it describes.
    func range(endingAt end: Date) -> ClosedRange<Date> {
        end.addingTimeInterval(-span)...end
    }
}
