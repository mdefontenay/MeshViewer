import Foundation
import MeshCore

extension FileDetails {
    /// "Units: millimeters · 13 items skipped (SPLINE 12, TEXT 1)"; empty when there's nothing to say.
    var summary: String {
        var parts: [String] = []
        if let units { parts.append(String(localized: "Units: \(units)")) }
        if !skipped.isEmpty {
            let list = skipped.map { "\($0.type) \($0.count.formatted())" }.joined(separator: ", ")
            let text = AttributedString(localized: "^[\(skippedCount) item](inflect: true) skipped (\(list))")
            parts.append(String(text.characters))
        }
        return parts.joined(separator: " · ")
    }
}
