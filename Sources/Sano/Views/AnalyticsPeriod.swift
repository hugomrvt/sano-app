import Foundation
import SanoCore

/// An explicit window the user dials in for a custom comparison.
struct AnalyticsPeriod: Hashable {
    var start: Date
    var end: Date

    init(_ range: ClosedRange<Date>) {
        start = range.lowerBound
        end = range.upperBound
    }

    var range: ClosedRange<Date> {
        let lo = min(start, end)
        let hi = max(start, end)
        // Guard against a zero-width window collapsing the chart domain.
        return lo == hi ? lo...hi.addingTimeInterval(60) : lo...hi
    }
}

/// What Compare measures the current window against.
enum AnalyticsCompareBaseline: Hashable, CaseIterable {
    case previous, dayEarlier, weekEarlier, custom

    /// How far back the baseline window sits for a window of `span`; nil for
    /// `.custom`, and when the shift would make the two windows overlap.
    func offset(for span: TimeInterval) -> TimeInterval? {
        switch self {
        case .previous:    span
        case .dayEarlier:  span <= 86_400 ? 86_400 : nil
        case .weekEarlier: span <= 604_800 ? 604_800 : nil
        case .custom:      nil
        }
    }

    func label(_ language: AppLanguage) -> String {
        let fr = language == .fr
        switch self {
        case .previous:    return fr ? "Période précédente" : "Previous period"
        case .dayEarlier:  return fr ? "Un jour plus tôt" : "One day earlier"
        case .weekEarlier: return fr ? "Une semaine plus tôt" : "One week earlier"
        case .custom:      return fr ? "Plages personnalisées…" : "Custom ranges…"
        }
    }
}
