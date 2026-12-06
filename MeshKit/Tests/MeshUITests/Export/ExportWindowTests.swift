import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// Export in the window (DESIGN.md §8.11): the scene follows the window (names, colors, hidden
/// parts, edits); edits not exported mark the window and make closing and Quit ask first.
@MainActor @Suite(.serialized)
struct ExportWindowTests {
    /// Two OBJ unit cubes, "Cube 1" and "Cube 2".
    private func window() throws -> (WindowModel, UndoManager) {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        let undo = UndoManager()
        undo.groupsByEvent = false
        window.undoManager = undo
        window.load(try GPUMesh(model: try TestBoxes.read(try TestBoxes.obj(TestBoxes.row(2))), context: context))
        return (window, undo)
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    private func destination(_ name: String) -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ExportWindowTests-\(UUID())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    @Test func theSceneIsWhatTheWindowShows() throws {
        let (window, undo) = try window()
        let model = try #require(window.loadedModel)
        step(undo) { _ = window.parts.rename(part: 1, to: "Lid") }
        step(undo) { window.parts.setColor(SIMD3(1, 0, 0), for: [0]) }
        step(undo) { window.parts.hide([0]) }
        step(undo) { window.edit.applyDraft(.rotate, toParts: [1]) }
        var scene = window.exportScene(model, filePath: nil)
        #expect(scene.names == ["Cube 1", "Lid"])
        #expect(scene.colors[0] == SIMD3(1, 0, 0) && scene.colors[1] == model.parts[1].color)
        #expect(scene.exportedParts == [1])
        #expect(scene.edits == window.edit.shown && scene.edits.movesParts)
        window.export.includesHidden = true
        scene = window.exportScene(model, filePath: nil)
        #expect(scene.exportedParts == [0, 1])
        #expect(window.hasHiddenParts)
    }

    @Test func editsUntilExported() async throws {
        let (window, undo) = try window()
        let model = try #require(window.loadedModel)
        #expect(!window.hasUnexportedEdits)
        step(undo) { window.parts.hide([1]) } // not an edit: nothing to export
        #expect(!window.hasUnexportedEdits)
        step(undo) { window.edit.applyDraft(.mirror, toParts: []) }
        #expect(window.hasUnexportedEdits)

        let url = destination("cubes_edited.stl")
        window.export.start(window.exportScene(model, filePath: nil), format: .stlText, to: url, cadFile: nil,
                            applied: window.edit.applied)
        #expect(window.export.isExporting)
        await window.export.waitForExport()
        #expect(!window.export.isExporting && window.export.failure == nil)
        #expect(!window.hasUnexportedEdits)
        #expect(try MeshFileReader.read(url).parts.map(\.name) == ["Cube 1"])

        // Another edit isn't exported; taking it back again is what was exported.
        step(undo) { window.edit.applyDraft(.rotate, toParts: [0]) }
        #expect(window.hasUnexportedEdits)
        step(undo) { window.edit.removeLast() }
        #expect(!window.hasUnexportedEdits)
        // Reset: the model as the file has it, nothing to export.
        step(undo) { window.edit.reset() }
        #expect(!window.hasUnexportedEdits)
    }

    @Test func closingAndQuitAskFirst() throws {
        let (window, undo) = try window()
        let (other, _) = try self.window()
        WindowModel.openWindows.add(window)
        WindowModel.openWindows.add(other)
        defer {
            WindowModel.openWindows.remove(window)
            WindowModel.openWindows.remove(other)
        }
        #expect(MeshAppDelegate.windowAskingBeforeQuit() == nil)
        step(undo) { window.edit.applyDraft(.mirror, toParts: [1]) }
        // Quit asks in the window with edits, as a sheet there.
        #expect(MeshAppDelegate.windowAskingBeforeQuit() === window)
        #expect(window.export.closePrompt == .quit && other.export.closePrompt == nil)
        // "Close" there: these edits aren't asked about again, and Quit goes on.
        window.export.discardEdits(window.edit.applied)
        window.export.closePrompt = nil
        #expect(!window.hasUnexportedEdits)
        #expect(MeshAppDelegate.windowAskingBeforeQuit() == nil)
    }

    @Test func defaultNamesAndFormats() throws {
        let (window, undo) = try window()
        let model = try #require(window.loadedModel)
        #expect(ExportController.formats(for: model) == [.stlBinary, .stlText, .obj, .ply, .vtu, .cgns])
        window.export.request(.cgns, for: model)
        #expect(window.export.requestedFormat == .cgns && window.export.format == .cgns)
        window.export.requestedFormat = nil
        window.export.request(.ugrid, for: model) // not offered for a surface: nothing asked
        #expect(window.export.requestedFormat == nil && window.export.format == .cgns)
        step(undo) { window.edit.applyDraft(.mirror, toParts: []) }
        window.export.format = .obj
        #expect(window.export.format.defaultFileName(for: "cubes.obj", edited: !window.edit.applied.isEmpty) == "cubes_edited.obj")
    }
}
