import Foundation
import SQLite3

/// SQLite asks bound text/blob to either be kept (STATIC) or copied (TRANSIENT).
/// We always copy, so the Swift `String` backing store can be freed immediately.
let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Serialize labels to deterministic (sorted-key) compact JSON so the UNIQUE
/// index `(metric,res,ts,labels)` is stable across processes. Empty => "".
func encodeLabels(_ labels: [String: String]) -> String {
    guard !labels.isEmpty else { return "" }
    guard let data = try? JSONSerialization.data(withJSONObject: labels, options: [.sortedKeys]),
          let string = String(data: data, encoding: .utf8) else { return "" }
    return string
}

func decodeLabels(_ string: String) -> [String: String] {
    guard !string.isEmpty, let data = string.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
    return object
}
