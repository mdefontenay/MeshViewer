import Foundation
import Observation
import Synchronization
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// The MSH export's choices in the window (DESIGN.md §8.11): the options sheet before the save
/// panel, the unit's scale, the boundary types in the scene, and the export through the controller.
@MainActor @Suite(.serialized)
struct MSHExportSheetTests {
    private func window(_ url: URL) throws -> WindowModel {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context))
        return window
    }

    @Test func unitChoicesAndScales() {
        let mm = LengthDisplay(fileUnit: .millimeter, unit: .inch)
        #expect(MSHUnit.choices(mm) == [.file, .meters, .display])
        #expect(MSHUnit.meters.options(mm, boundaryTypes: [:]).scale == 1e-3)
        #expect(abs(MSHUnit.display.options(mm, boundaryTypes: [:]).scale - 1 / 25.4) < 1e-15)
        #expect(MSHUnit.file.options(mm, boundaryTypes: [:]) == MSHOptions(scale: 1, unitName: "millimeters"))
        // No unit in the file: nothing to convert from.
        #expect(MSHUnit.choices(LengthDisplay()) == [.file])
        #expect(MSHUnit.file.options(LengthDisplay(), boundaryTypes: [:]).unitName == nil)
    }

    @Test func choosingMSHOpensTheOptionsThenExports() async throws {
        let window = try window(try TestMeshes.hexBoxUGRID(cellsPerSide: 3, cells: true))
        let model = try #require(window.loadedModel)
        window.export.request(.fluentMSH, for: model)
        #expect(window.export.optionsFormat == .fluentMSH)
        #expect(window.export.requestedFormat == nil) // the save panel waits for Export…
        window.export.boundaryTypes[2] = .pressureOutlet
        let scene = window.exportScene(model, filePath: nil)
        #expect(scene.msh.boundaryTypes == [2: .pressureOutlet])

        let folder = FileManager.default.temporaryDirectory.appending(path: "MSHSheetTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "box.msh")
        window.export.start(scene, format: .fluentMSH, to: url, cadFile: nil, applied: [])
        await window.export.waitForExport()
        #expect(window.export.optionsFormat == nil) // the sheet closes when written
        #expect(try MeshFileReader.read(url).parts.count == 6)
    }

    /// File ▸ Export To lists only what the model can be written in, and follows a file that
    /// loads after its window opened (the menu was left empty before).
    @Test func theMenuFollowsTheLoadedFile() throws {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        #expect(window.exportFormats.isEmpty)
        let changed = Mutex(false)
        withObservationTracking { _ = window.exportFormats } onChange: { changed.withLock { $0 = true } }
        let surface = try MeshFileReader.read(try TestBoxes.obj(TestBoxes.row(1)))
        window.load(try GPUMesh(model: surface, context: context))
        #expect(changed.withLock { $0 })
        #expect(window.exportFormats == [.stlBinary, .stlText, .obj, .ply, .vtu, .cgns]) // no MSH for a surface
        window.load(try GPUMesh(model: try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 2, cells: true)), context: context))
        #expect(window.exportFormats.contains(.fluentMSH) && window.exportFormats.contains(.gmshMSH))
    }

    @Test func aSurfaceCantAskForMSH() throws {
        let window = try window(try TestBoxes.obj(TestBoxes.row(1)))
        window.export.request(.gmshMSH, for: try #require(window.loadedModel))
        #expect(window.export.optionsFormat == nil)
    }
}
