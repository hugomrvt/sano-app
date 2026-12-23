import Foundation

public func processMatches(_ query: String, name: String, pid: Int32, bundleID: String?) -> Bool {
    query.isEmpty || name.localizedStandardContains(query) || String(pid).contains(query)
        || bundleID?.localizedStandardContains(query) == true
}

public struct ProcessCPUHistory {
    private struct Ring {
        let name: String
        var values: [Double] = []
        var oldest = 0

        mutating func append(_ value: Double) {
            if values.count < 30 {
                values.append(value)
            } else {
                values[oldest] = value
                oldest = (oldest + 1) % values.count
            }
        }

        var chronological: [Double] {
            oldest == 0 ? values : Array(values[oldest...] + values[..<oldest])
        }
    }

    private var rings: [Int32: Ring] = [:]

    public init() {}

    /// One complete sample, including processes hidden by the pane's filter.
    public mutating func record(_ cpuByPID: [Int32: (name: String, cpu: Double)]) {
        for pid in rings.keys where cpuByPID[pid] == nil {
            rings.removeValue(forKey: pid)
        }
        for (pid, sample) in cpuByPID {
            if rings[pid]?.name != sample.name { rings[pid] = Ring(name: sample.name) }
            rings[pid]?.append(sample.cpu)
        }
    }

    public subscript(pid: Int32) -> [Double] { rings[pid]?.chronological ?? [] }
}
