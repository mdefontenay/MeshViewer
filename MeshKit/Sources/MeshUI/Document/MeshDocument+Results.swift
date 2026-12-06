import Foundation
import MeshCore
import MeshRender

/// A Nastran model's results (DESIGN.md §5.16): read with the model when chosen before, else
/// added or changed while it's open (the import sheet, File ▸ Add Results…, Settings ▸ Case).
/// Changing them keeps the window as it is: the model is the same, with other fields.
extension MeshDocument {
    /// The open model is Nastran bulk data (results can go with it).
    var isNastran: Bool { loaded?.model.nastran != nil }

    /// The `.op2` shown, if any.
    var resultsURL: URL? {
        guard isNastran, let fields = loaded?.model.fields else { return nil }
        return fields.steps.first?.location
    }

    /// The model file's results read onto the open model, without showing them (the sheet checks
    /// them first). Throws `OP2Results.Problem`.
    @MainActor
    func readResults(_ url: URL, unit: String?) async throws -> SimulationCase {
        guard let model = loaded?.model.withoutResults, let filePath else { throw OP2Results.Problem.notOP2 }
        return try await Self.readResults(model: model, modelURL: URL(filePath: filePath), results: url, unit: unit)
    }

    @concurrent
    static func readResults(model: MeshModel, modelURL: URL, results: URL, unit: String?) async throws -> SimulationCase {
        try Diagnostics.io.withIntervalSignpost("Nastran results") {
            try NastranResults.load(model: model, modelURL: modelURL, results: results, lengthUnit: unit)
        }
    }

    /// Shows a results case read by `readResults` (nil: the model alone). The window keeps its
    /// camera, parts and tools (`Loaded.isRemesh`).
    @MainActor
    func showResults(_ simulation: SimulationCase?) async throws {
        guard let loaded, loaded.model.nastran != nil else { return }
        let model = simulation?.model ?? loaded.model.withoutResults
        let mesh = try await Self.makeMesh(model)
        content = .loaded(Loaded(mesh: mesh, openStart: nil, cadFile: nil, isRemesh: true))
    }

    @concurrent
    private static func makeMesh(_ model: MeshModel) async throws -> GPUMesh { try gpuMesh(model) }

    /// At open, in the background: the results remembered for the model, read with it. A file
    /// that can't be used is said in Info ▸ Warnings; the model opens alone.
    static func attachResults(_ model: MeshModel, modelURL: URL, results: URL?, unit: String?) -> MeshModel {
        guard let results, model.nastran != nil else { return model }
        do {
            return try NastranResults.load(model: model, modelURL: modelURL, results: results, lengthUnit: unit).model
        } catch {
            var details = model.details ?? FileDetails()
            details.warnings.append(String(localized: "Results “\(results.lastPathComponent)”: \(error.localizedDescription)"))
            return model.withDetails(details)
        }
    }
}
