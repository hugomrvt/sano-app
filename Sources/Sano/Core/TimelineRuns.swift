import Foundation

/// The unbroken run each timestamp belongs to: a new run starts after a gap longer
/// than `maxGap`, so a chart never joins two moments nothing was observed between.
public func powerTimelineRuns(_ stamps: [Date], maxGap: TimeInterval) -> [Int] {
    var run = 0
    return stamps.indices.map { index in
        if index > 0, stamps[index].timeIntervalSince(stamps[index - 1]) > maxGap { run += 1 }
        return run
    }
}

/// Index of the first element of the latest unbroken run within `seconds` of the newest stamp.
public func recentTailStart(_ stamps: [Date], within seconds: TimeInterval, maxGap: TimeInterval) -> Int {
    guard let newest = stamps.last else { return 0 }
    var start = stamps.count - 1
    while start > 0,
          newest.timeIntervalSince(stamps[start - 1]) <= seconds,
          stamps[start].timeIntervalSince(stamps[start - 1]) <= maxGap {
        start -= 1
    }
    return start
}

/// Whether the buffer drops a reading: older than the retention, unless it belongs to
/// the `retention` seconds ending at the snapshot the UI shows. `recent` clips to that
/// snapshot, which is frozen while the window is not key: trimming by age alone would
/// empty a chart beside figures that are still on screen.
public func recentExpired(_ stamp: Date, newest: Date, shown: Date, retention: TimeInterval) -> Bool {
    stamp < newest.addingTimeInterval(-retention)
        && (stamp > shown || stamp < shown.addingTimeInterval(-retention))
}
