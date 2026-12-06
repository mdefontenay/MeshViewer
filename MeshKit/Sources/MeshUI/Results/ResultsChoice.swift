import Foundation
import MeshCore

/// A Nastran model's results (DESIGN.md §5.16): whether the window shows them and which `.op2`,
/// remembered per model file like its unit (cleared by Reset All Settings).
struct ResultsChoice: Codable, Equatable, Sendable {
    var include: Bool
    /// The `.op2`'s path; nil: none chosen.
    var path: String?

    var url: URL? { include ? path.map { URL(filePath: $0) } : nil }
}

extension ViewerSettings {
    static let resultsKey = "NastranResultsByFile"

    /// The results chosen for a model file; nil: never decided (the import sheet asks when an
    /// `.op2` is found).
    static func results(forFile path: String) -> ResultsChoice? { value(ResultsChoice.self, forKey: resultsKey, path: path) }

    static func setResults(_ choice: ResultsChoice?, forFile path: String) {
        setValue(choice, forKey: resultsKey, path: path)
    }
}

extension MeshModel {
    /// The model without its results (fields, the Case group's summary): the bulk data alone.
    var withoutResults: MeshModel {
        guard fields != nil || details?.caseSummary != nil else { return self }
        var details = self.details
        details?.caseSummary = nil
        return withFields(nil).withDetails(details)
    }
}
