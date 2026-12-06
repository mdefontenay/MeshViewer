import Foundation
import MeshCAD
import MeshCADTestSupport
import MeshCore
import MeshRender
import Testing
@testable import MeshUI

/// Changing the meshing level replaces the mesh, but the window keeps its parts' states and Undo.
@MainActor
struct MeshingLevelTests {
    @Test func aLevelChangeKeepsWhatIsHiddenAndSelected() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeshUITests-\(UUID()).step")
        defer { try? FileManager.default.removeItem(at: url) }
        let written = url.path.withCString(MCADTestWriteTwoCopies)
        try #require(written)
        let context = try #require(RenderContext.shared)
        let (file, medium) = try await CADFile.open(url, defaultName: "copies")
        let window = WindowModel(viewport: ViewportController(renderer: MeshRenderer(context: context)))
        let undo = UndoManager()
        undo.groupsByEvent = false
        window.undoManager = undo
        window.load(try GPUMesh(model: medium, context: context))

        undo.beginUndoGrouping()
        window.parts.hideFace(2, ofPart: 1)
        undo.endUndoGrouping()
        undo.beginUndoGrouping()
        window.parts.setSelection([0])
        undo.endUndoGrouping()

        let fine = try GPUMesh(model: try await file.mesh(.veryFine), context: context)
        window.load(fine, isRemesh: true)
        #expect(window.parts.hiddenFaces == [1: [2]])
        #expect(window.parts.selection == [0])
        #expect(window.parts.parts.map(\.triangleCount) == fine.model.parts.map(\.triangleCount))
        #expect(window.viewport.renderer?.hiddenFaces == [1: [2]])
        #expect(window.viewport.renderer?.selectedParts == [0])
        #expect(undo.canUndo)

        // Another file: everything starts over.
        window.load(try GPUMesh(model: medium, context: context))
        #expect(window.parts.hiddenFaces.isEmpty && window.parts.selection.isEmpty)
        #expect(!undo.canUndo)
    }
}
