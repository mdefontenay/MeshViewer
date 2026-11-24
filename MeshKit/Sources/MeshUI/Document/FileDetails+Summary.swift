import Foundation
import MeshCore

extension FileDetails {
    /// "13 items skipped (SPLINE 12, TEXT 1)"; empty when there's nothing to say. The unit is in
    /// the toolbar's unit pull-down.
    var summary: String {
        guard !skipped.isEmpty else { return "" }
        let list = skipped.map { "\($0.type) \($0.count.formatted())" }.joined(separator: ", ")
        let text = AttributedString(localized: "^[\(skippedCount) item](inflect: true) skipped (\(list))")
        return String(text.characters)
    }
}
