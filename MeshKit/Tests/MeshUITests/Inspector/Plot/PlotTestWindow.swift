import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A window on a small OpenFOAM case for the Plot tests, its settings in a suite of their own (Lessons §9).
@MainActor
struct PlotTestWindow {
    let window: WindowModel
    let renderer: MeshRenderer
    var contour: ContourController { window.contour }

    /// A case of `nx × ny × nz` cells (2D when nz is 1): p = cell + t, U = (cell, 2 cell, t), pointT = point number.
    static func openFOAM(_ name: String, times: [String] = ["0", "0.5", "1", "1.5", "2"], nx: Int = 4, ny: Int = 3, nz: Int = 1,
                         compressible: Bool = false, filePath: String? = nil, undoSteps: Bool = false) throws -> PlotTestWindow {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.twoD, o.times, o.firstTimeUniform, o.compressible) = (nx, ny, nz, nz == 1, times, false, compressible)
        let url = try TestOpenFOAMCases.write(name, o)
        return try window(try MeshFileReader.read(url, contentType: .folder), filePath: filePath, undoSteps: undoSteps)
    }

    /// `undoSteps`: each action its own Undo step (wrapped in `step`), else grouped as the run loop does.
    static func window(_ model: MeshModel, filePath: String? = nil, undoSteps: Bool = false) throws -> PlotTestWindow {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        let undo = UndoManager()
        undo.groupsByEvent = !undoSteps
        window.undoManager = undo
        window.load(try GPUMesh(model: model, context: context), filePath: filePath)
        return PlotTestWindow(window: window, renderer: renderer)
    }

    /// Each action its own Undo step, as each event is in the app.
    func step(_ body: () -> Void) {
        window.undoManager?.beginUndoGrouping()
        body()
        window.undoManager?.endUndoGrouping()
    }

    func variable(_ name: String) throws -> Int {
        try #require(contour.variables.first { contour.identities[$0]?.name == name })
    }

    /// Places a probe at `node` (and `triangle`) as a click does: from the contour tab shown, else for the plot shown.
    func placeProbe(node: Int, triangle: Int?, forPlot plot: Int? = nil) {
        contour.startProbing(forPlot: plot ?? (contour.selected == nil || contour.selectedPlotID != nil ? contour.selectedPlotID : nil))
        #expect(contour.isProbing)
        step { contour.placeProbe(node: node, part: 0, triangle: triangle) }
    }

    /// The selected plot's series, read to the end.
    func series(_ plot: PlotItem? = nil) async throws -> PlotSeries {
        let plot = try #require(plot ?? contour.selectedPlot)
        let key = try #require(contour.seriesKey(plot))
        contour.requestSeries(plot)
        for _ in 0..<2000 where contour.series[key]?.isComplete != true { try await Task.sleep(for: .milliseconds(5)) }
        return try #require(contour.series[key])
    }

    /// Settings in a suite of their own (one async test at a time: `TemporaryStore`).
    static func withStore(_ body: () async throws -> Void) async throws {
        try await TemporaryStore.run("PlotTests", body)
    }
}

/// Settings in a suite of their own for a test that awaits (DESIGN.md §8.4): one such test at a time.
/// Two at once swap `ViewerSettings.store` across each other's awaits and one ends up restoring the
/// store under the other mid-test (Lessons §10).
@MainActor
enum TemporaryStore {
    private static var busy = false

    static func run(_ prefix: String, _ body: () async throws -> Void) async throws {
        while busy { try await Task.sleep(for: .milliseconds(2)) }
        busy = true
        defer { busy = false }
        let name = "\(prefix)-\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer {
            ViewerSettings.store = previous
            store.removePersistentDomain(forName: name)
        }
        try await body()
    }
}
