import SwiftUI

/// A sparkline that is rebuilt only when its own readings change: the pane's body runs
/// on every tick of every module, and a chart is the expensive part of a tile.
struct OverviewSpark: View, Equatable {
    let values: [Double]
    let color: Color
    let domain: ClosedRange<Double>

    // The colour follows the module, which is fixed per call site.
    nonisolated static func == (a: OverviewSpark, b: OverviewSpark) -> Bool {
        a.values == b.values && a.domain == b.domain
    }

    var body: some View {
        Sparkline(values: values, color: color, yDomain: domain, showTerminalDot: false)
    }
}
