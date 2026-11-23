import Foundation
import MeshCore
import MeshRender
import Testing
@testable import MeshUI

/// The selection tool's modes, Undo, and the sidebar's part selection (DESIGN.md §8.5).
@MainActor @Suite(.serialized)
struct SelectionToolTests {
    private func window(_ text: String, ext: String = "obj") throws -> (WindowModel, UndoManager) {
        let context = try #require(RenderContext.shared)
        let url = FileManager.default.temporaryDirectory.appending(path: "selection-\(UUID()).\(ext)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try MeshFileReader.read(url)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        let undo = UndoManager()
        undo.groupsByEvent = false
        window.undoManager = undo
        window.load(try GPUMesh(model: model, context: context))
        return (window, undo)
    }

    private static let twoQuads = "g A\nv 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nf 1 2 3 4\ng B\nv 2 0 0\nv 3 0 0\nv 3 1 0\nf 5 6 7\n"

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    @Test func meshesOfferEveryModeDrawingsOnlyTheirs() throws {
        let (mesh, _) = try window(Self.twoQuads)
        #expect(mesh.selection.available == SelectionMode.allCases)
        let dxf = ["0", "SECTION", "2", "ENTITIES", "0", "LINE", "8", "A", "10", "0", "20", "0", "30", "0",
                   "11", "5", "21", "0", "31", "0", "0", "ENDSEC", "0", "EOF"].joined(separator: "\n")
        let (drawing, _) = try window(dxf, ext: "dxf")
        #expect(drawing.selection.available == [.part, .featureEdge, .featureNode])
        #expect(SelectionMode.groupsOffered(drawing.selection.available) == [[.part], [.featureEdge, .featureNode]])
    }

    @Test func selectingIsUndoableAndModesKeepTheirOwnElements() throws {
        let (window, undo) = try window(Self.twoQuads)
        let cell = MeshElement.cell(part: 0, triangles: 0..<2)
        step(undo) { window.setSelectionMode(.cell) }
        step(undo) { window.selection.click(cell, extending: false) }
        #expect(window.selection.elements == [cell])
        #expect(undo.undoActionName == "Select Cell")
        step(undo) { window.selection.click(.cell(part: 1, triangles: 2..<3), extending: true) }
        #expect(window.selection.elements.count == 2)
        step(undo) { window.selection.click(cell, extending: true) } // ⇧-click again: removed
        #expect(window.selection.elements == [.cell(part: 1, triangles: 2..<3)])

        // Another mode clears the elements; Undo brings them and the mode back.
        step(undo) { window.setSelectionMode(.meshNode) }
        #expect(window.selection.mode == .meshNode && window.selection.elements.isEmpty)
        undo.undo()
        #expect(window.selection.mode == .cell && window.selection.elements == [.cell(part: 1, triangles: 2..<3)])

        // A click on nothing clears; so does Deselect All.
        step(undo) { window.selection.click(nil, extending: false) }
        #expect(window.selection.elements.isEmpty)
        undo.undo()
        step(undo) { window.deselectAll() }
        #expect(!window.hasSelection)
    }

    /// No mode by default; choosing the active mode again turns the tool off (Undo brings it back).
    @Test func startsWithoutModeAndTogglesOff() throws {
        let (window, undo) = try window(Self.twoQuads)
        #expect(window.selection.mode == nil)
        step(undo) { window.toggleSelectionMode(.cell) }
        #expect(window.selection.mode == .cell)
        step(undo) { window.selection.click(.cell(part: 0, triangles: 0..<2), extending: false) }
        step(undo) { window.toggleSelectionMode(.cell) }
        #expect(window.selection.mode == nil && window.selection.elements.isEmpty)
        undo.undo()
        #expect(window.selection.mode == .cell && window.selection.elements.count == 1)
    }

    /// Part mode and the sidebar are one selection: selecting parts leaves element modes, and
    /// choosing an element mode deselects the parts.
    @Test func partSelectionAndModesStayInStep() throws {
        let (window, undo) = try window(Self.twoQuads)
        step(undo) { window.setSelectionMode(.meshFace) }
        step(undo) { window.selection.click(.meshFace(part: 0, triangle: 0), extending: false) }
        step(undo) { window.parts.setSelection([1]) } // the sidebar
        #expect(window.selection.mode == .part && window.selection.elements.isEmpty)
        step(undo) { window.setSelectionMode(.cell) }
        #expect(window.parts.selection.isEmpty)
    }
}
