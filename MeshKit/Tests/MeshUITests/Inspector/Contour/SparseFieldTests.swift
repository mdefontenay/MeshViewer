import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import Testing
@testable import MeshUI

/// A case whose fields are at some steps only (DESIGN.md §5.10, §8.12), steady (iterations):
/// the contour animates over its field's steps, a step without it is drawn without colors and
/// said so, at rest the last step with it is shown; the file's units are marked "(File)".
@MainActor @Suite(.serialized)
struct SparseFieldTests {
    private func window() throws -> (WindowModel, MeshRenderer) {
        let url = try TestFoamLayouts.steadyDecomposed("sparse-window", serialToo: false)
        let model = try MeshFileReader.read(url, contentType: .folder)
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        window.undoManager = UndoManager()
        window.load(try GPUMesh(model: model, context: context), filePath: nil)
        window.contour.player.loops = true
        return (window, renderer)
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func playsOnlyTheStepsWithTheField() async throws {
        let (window, renderer) = try window()
        let contour = window.contour
        #expect(contour.stepsAreIterations)
        #expect(contour.timeText(ofStep: 3) == "Iteration 150" && contour.timeParts(ofStep: 3) == nil)
        contour.add()
        let id = try #require(contour.selected?.id)
        let ma = try #require(contour.variables.first { contour.fields?.variableNames[$0] == "Ma" })
        contour.setVariable(id, ma)
        // At rest: the last step with Ma (100), said so.
        try await wait { renderer.contour != nil }
        let item = try #require(contour.selected)
        #expect(contour.restStep == 2)
        #expect(contour.sparseNote(item) == "Shown at iteration 100, the last with \(contour.menuTitle(ma)).")

        contour.setAnimation(true)
        contour.setStep(1)
        try await wait { contour.player.shown?.key.step == 1 }
        #expect(contour.player.skipped == [0, 3])
        #expect(contour.player.stepAfter(1) == 2 && contour.player.stepAfter(2) == 1) // loops over 50 and 100
        contour.stepForward()
        #expect(contour.player.step == 2)
        contour.stepBackward()
        #expect(contour.player.step == 1)
        #expect(contour.playerNote == nil)

        // The slider on a step without Ma: no colors, never another step's; said so.
        contour.setStep(3)
        #expect(renderer.contour == nil && contour.player.shown == nil)
        let note = "No \(contour.menuTitle(ma)) at iteration 150."
        let shown = try #require(contour.selected)
        #expect(contour.playerNote == note && contour.sparseNote(shown) == note)
    }

    /// p from its file's dimensions (m²/s²): marked "(File)"; Ma's plain numbers too.
    @Test func fileUnitsAreMarked() throws {
        let (window, _) = try window()
        let contour = window.contour
        contour.add()
        let id = try #require(contour.selected?.id)
        let p = try #require(contour.variables.first { contour.fields?.variableNames[$0] == "p [m^2/s^2]" })
        contour.setVariable(id, p)
        let pItem = try #require(contour.selected)
        #expect(contour.declaredUnitSymbol(pItem) == "m²/s²")
        let ma = try #require(contour.variables.first { contour.fields?.variableNames[$0] == "Ma" })
        contour.setVariable(id, ma)
        let maItem = try #require(contour.selected)
        #expect(contour.declaredUnitSymbol(maItem) == "")
    }
}
