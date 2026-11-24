import Foundation
import MeshCore
import MeshRender
import simd
import Testing
@testable import MeshUI

/// The Edit tab (DESIGN.md §8.9): edits applied to the selected parts or the whole model, the
/// Changes list's Undo and Reset, each an Undo step of the app, what's remembered
/// per file, and Measure and Section following.
@MainActor @Suite(.serialized)
struct EditToolTests {
    /// Two OBJ unit cubes, the first from (0, 0, 0), the second from (2, 0, 0).
    private func window(filePath: String? = nil) throws -> (WindowModel, UndoManager) {
        let context = try #require(RenderContext.shared)
        var text = ""
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        for i in 0..<2 {
            text += "g Cube \(i + 1)\n"
            for z in [0.0, 1.0] { for (dx, dy) in [(0.0, 0.0), (1, 0), (1, 1), (0, 1)] { text += "v \(Double(i) * 2 + dx) \(dy) \(z)\n" } }
            for q in quads { text += "f " + q.map { String(i * 8 + $0 + 1) }.joined(separator: " ") + "\n" }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "edit-\(UUID()).obj")
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        let undo = UndoManager()
        undo.groupsByEvent = false
        window.undoManager = undo
        window.load(try GPUMesh(model: try MeshFileReader.read(url), context: context), filePath: filePath)
        return (window, undo)
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    private func withStore(_ body: () throws -> Void) throws {
        let name = "EditToolTests-\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        let previous = ViewerSettings.store
        ViewerSettings.store = store
        defer {
            ViewerSettings.store = previous
            store.removePersistentDomain(forName: name)
        }
        try body()
    }

    /// Where the edits show the node the file has at `file` (file coordinates). Nodes are
    /// numbered in order of first use, not as the file lists them.
    private func corner(_ window: WindowModel, part: Int, at file: SIMD3<Double>) throws -> SIMD3<Double> {
        let model = try #require(window.loadedModel)
        let node = try #require((0..<model.nodeCount).first { model.filePosition(ofNode: $0) == file })
        return model.filePosition(ofNode: node, inPart: part, edits: window.edit.shown)
    }

    @Test func selectedPartsOrTheWholeModel() throws {
        let (window, undo) = try window()
        let edit = window.edit
        #expect(edit.isAvailable && edit.applied.isEmpty)
        // Rotate 90° about Z about the second cube's center: (2, 0, 0) → (3, 0, 0).
        step(undo) { edit.applyDraft(.rotate, toParts: [1]) }
        #expect(edit.drafts.map(\.kind) == [.move, .rotate, .mirror])
        #expect(edit.applied.count == 1 && edit.applied[0].parts == [1])
        #expect(try corner(window, part: 1, at: [2, 0, 0]) == [3, 0, 0])
        #expect(try corner(window, part: 0, at: [0, 0, 0]) == [0, 0, 0]) // the other part stays
        #expect(undo.undoActionName == "Rotate")
        // Nothing selected: the whole model, mirrored across YZ at the origin.
        edit.update(.mirror) { $0.axis = .x; $0.pivot = .origin }
        step(undo) { edit.applyDraft(.mirror, toParts: []) }
        #expect(edit.applied[1].parts == nil)
        #expect(try corner(window, part: 0, at: [1, 0, 0]) == [-1, 0, 0])
        #expect(try corner(window, part: 1, at: [2, 0, 0]) == [-3, 0, 0])
        #expect(edit.summary(of: edit.applied[1]) == "Mirror X · Origin · Whole model")
        #expect(EditController.mirrorHint(.x) == "X becomes −X, across the YZ plane.")
        // Move, in the window's unit.
        edit.update(.move) { $0.distances = [0, 0, 5] }
        step(undo) { edit.applyDraft(.move, toParts: [0]) }
        #expect(undo.undoActionName == "Translate")
        #expect(try corner(window, part: 0, at: [1, 0, 0]) == [-1, 0, 5])
        // Nothing to do: no step.
        edit.update(.move) { $0.distances = .zero }
        edit.applyDraft(.move, toParts: [0])
        #expect(edit.applied.count == 3)
        // Edit ▸ Undo takes them back one by one.
        undo.undo()
        #expect(try corner(window, part: 0, at: [1, 0, 0]) == [-1, 0, 0])
        undo.undo()
        undo.undo()
        #expect(edit.applied.isEmpty && edit.shown == .none)
        undo.redo()
        #expect(edit.applied.count == 1)
    }

    @Test func undoAndResetButtonsAreUndoSteps() throws {
        let (window, undo) = try window()
        let edit = window.edit
        edit.update(.move) { $0.distances = [1, 0, 0] }
        step(undo) { edit.applyDraft(.move, toParts: []) }
        step(undo) { edit.applyDraft(.move, toParts: [1]) }
        step(undo) { edit.removeLast() }
        #expect(edit.applied.count == 1 && undo.undoActionName == "Remove Translate")
        undo.undo()
        #expect(edit.applied.count == 2)
        step(undo) { edit.reset() }
        #expect(edit.applied.isEmpty && undo.undoActionName == "Reset Changes")
        undo.undo()
        #expect(edit.applied.count == 2)
    }

    @Test func rememberedPerFile() throws {
        try withStore {
            let path = "/tmp/edit-\(UUID()).obj"
            let (window, undo) = try window(filePath: path)
            step(undo) { window.edit.applyDraft(.rotate, toParts: [1]) }
            let (again, _) = try self.window(filePath: path)
            #expect(again.edit.applied == window.edit.applied)
            #expect(try corner(again, part: 1, at: [2, 0, 0]) == [3, 0, 0])
            let (other, _) = try self.window(filePath: "/tmp/other-\(UUID()).obj")
            #expect(other.edit.applied.isEmpty)
        }
    }

    /// Measure's points follow the part they're on; a point on another part stays. Section's
    /// X, Y, Z and sliders span the moved model; its planes don't move.
    @Test func measureAndSectionFollow() throws {
        let (window, undo) = try window()
        window.measure.add([3, 1, 1], part: 1)
        window.measure.add([0, 0, 0], part: 0)
        let section = window.section
        step(undo) { section.add() }
        let plane = try #require(section.sections.first?.state.plane)
        let edit = window.edit
        edit.update(.move) { $0.distances = [0, 4, 0] }
        step(undo) { edit.applyDraft(.move, toParts: [1]) }
        #expect(window.measure.points == [[3, 5, 1], [0, 0, 0]])
        if case .distance(let total, _) = window.measure.result {
            #expect(abs(total - simd_length(SIMD3<Double>(3, 5, 1))) < 1e-12)
        } else {
            Issue.record("no distance")
        }
        #expect(section.sections.first?.state.plane == plane)
        let model = try #require(window.loadedModel)
        let range = section.positionRange(try #require(section.sections.first?.id))
        #expect(range.upperBound >= 0 && abs(section.bounds.max.y + model.origin.y - 5) < 1e-12)
        undo.undo()
        #expect(window.measure.points == [[3, 1, 1], [0, 0, 0]])
    }
}
