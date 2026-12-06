import Foundation
import MeshCore

/// A Nastran model's results in its window (DESIGN.md §5.16): asked for when the model opens
/// and an `.op2` is found, added or changed later.
extension WindowModel {
    /// The unit already given to the open Nastran file (the sheet shows it).
    var givenUnit: LengthUnit? { loadedModel.flatMap(givenFileUnit) }

    /// A Nastran model whose unit is known but whose results were never decided: the sheet asks
    /// when an `.op2` is found next to it (or named by ASSIGN OUTPUT2).
    func askForResultsIfFound(_ document: MeshDocument) async {
        guard document.isNastran, !asksFileUnit, document.resultsURL == nil, let path = document.filePath,
              ViewerSettings.results(forFile: path) == nil else { return }
        let found = await Self.detectResults(URL(filePath: path))
        guard found != nil, !Task.isCancelled, document.filePath == path else { return }
        asksFileUnit = true
    }

    @concurrent
    private static func detectResults(_ model: URL) async -> URL? { NastranResults.detect(model: model) }

    /// The sheet's or Settings' choice: remembered, then shown (a failure in an alert).
    func applyResults(_ draft: ResultsDraft, to document: MeshDocument, unit: String?) {
        Task {
            do {
                try await draft.apply(to: document, unit: unit ?? givenUnit?.symbol)
            } catch {
                resultsFailure = error.localizedDescription
            }
        }
    }

    /// File ▸ Add Results…: an `.op2` chosen, read and shown at once.
    func addResults(to document: MeshDocument) async {
        let draft = ResultsDraft()
        let unit = givenUnit?.symbol
        await draft.choose(document: document, unit: unit)
        guard draft.url != nil else { return }
        do {
            try await draft.apply(to: document, unit: unit)
            if case .problem(let message) = draft.status { resultsFailure = message }
        } catch {
            resultsFailure = error.localizedDescription
        }
    }
}
