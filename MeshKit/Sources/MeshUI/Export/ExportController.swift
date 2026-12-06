import AppKit
import MeshCAD
import MeshCGNS
import MeshCore
import Observation
import UniformTypeIdentifiers

/// File ▸ Export… for one window (DESIGN.md §8.11): the sheet's choices, the export running in
/// the background with its progress, and whether the Edit tool's edits have been exported (the
/// window title says "Edited" until they are, and closing asks first).
@MainActor @Observable
final class ExportController {
    /// Set by File ▸ Export To; the window answers with the save panel and clears it.
    var requestedFormat: ExportFormat?
    var format = ExportFormat.stlBinary
    var includesHidden = false
    /// MSH (Fluent, Gmsh): the options sheet is up for this format (boundary types, unit), then
    /// shows the export's progress.
    var optionsFormat: ExportFormat?
    /// MSH: the unit the coordinates are written in.
    var mshUnit = MSHUnit.file
    /// Fluent: each part's boundary type (wall when not set), by part.
    var boundaryTypes: [Int: FluentBoundaryType] = [:]
    /// An MSH export's failure, shown in its sheet (instead of the window's alert).
    var sheetFailure: String?
    /// While writing: the fraction done.
    private(set) var progress: Double?
    /// The last export's failure, for the alert.
    var failure: String?
    /// The edits written by the last export of this window; edits differing from them aren't exported.
    private(set) var exportedEdits: [ModelEdit] = []
    /// Closing the window or quitting with edits not exported: the question in the window.
    var closePrompt: ClosePrompt?

    enum ClosePrompt: Identifiable {
        case close, quit
        var id: Self { self }
    }

    @ObservationIgnored private var task: Task<Void, Never>?

    /// The close question's explanation.
    static var closeMessage: String {
        String(localized: "The edits (Translate, Rotate, Mirror) are only in this window. To keep them, export the model first.")
    }
    /// The document window, for Quit's question and its title's "Edited".
    @ObservationIgnored weak var window: NSWindow?

    /// A new file: nothing exported yet.
    func load() {
        cancel()
        exportedEdits = []
        closePrompt = nil
        optionsFormat = nil
        boundaryTypes = [:]
        mshUnit = .file
    }

    /// The edits are on screen only: the file doesn't have them, no export does.
    func hasUnexportedEdits(_ applied: [ModelEdit]) -> Bool {
        !applied.isEmpty && applied != exportedEdits
    }

    /// The user chose to close without exporting: the window won't ask again for these edits.
    func discardEdits(_ applied: [ModelEdit]) {
        exportedEdits = applied
    }

    var isExporting: Bool { progress != nil }

    /// The formats offered for the model (STEP for CAD files, whose shapes stay open; MSH for 3D volume meshes).
    static func formats(for model: MeshModel, is2D: Bool = false) -> [ExportFormat] {
        ExportFormat.offered(for: model, exactCAD: model.cad != nil, is2D: is2D)
    }

    /// File ▸ Export To: asks the window for the save panel, in a format the model offers; MSH
    /// formats first open their options sheet.
    func request(_ chosen: ExportFormat, for model: MeshModel?, is2D: Bool = false) {
        guard !isExporting, let model, Self.formats(for: model, is2D: is2D).contains(chosen) else { return }
        format = chosen
        failure = nil
        sheetFailure = nil
        if chosen.hasOptions { optionsFormat = chosen } else { requestedFormat = chosen }
    }

    // MARK: - Writing

    /// The last export written (tests, the log).
    private(set) var lastResult: MeshExporter.Result?

    /// Writes the scene to `url` in the background; the sheet shows the progress, then closes.
    /// - applied: the Edit tool's list the scene's transforms come from (exported once written).
    func start(_ scene: ExportScene, format: ExportFormat, to url: URL, cadFile: CADFile?, applied: [ModelEdit]) {
        guard !isExporting else { return }
        progress = 0
        failure = nil
        let (updates, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let report: @Sendable (Double) -> Void = { continuation.yield($0) }
        task = Task { [weak self] in
            let watcher = Task { [weak self] in
                for await fraction in updates where self?.progress != nil {
                    self?.progress = fraction
                }
            }
            defer {
                continuation.finish()
                watcher.cancel()
            }
            do {
                let result = if format == .step, let cadFile {
                    try await cadFile.exportSTEP(scene, to: url, progress: report)
                } else if format == .cgns {
                    try await CGNSExporter.export(scene, to: url, progress: report)
                } else {
                    try await MeshExporter.export(scene, as: format, to: url, progress: report)
                }
                guard let self else { return }
                lastResult = result
                progress = nil
                exportedEdits = applied
                optionsFormat = nil
            } catch is CancellationError {
                self?.progress = nil
            } catch {
                guard let self else { return }
                progress = nil
                if optionsFormat != nil { sheetFailure = error.localizedDescription } else { failure = error.localizedDescription }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        progress = nil
    }

    /// Waits for the export in progress, if any (tests).
    func waitForExport() async {
        await task?.value
    }
}
