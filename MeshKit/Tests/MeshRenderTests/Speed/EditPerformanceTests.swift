import Foundation
import Metal
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// The Edit tool on the biggest models (DESIGN.md §8.9, §9): an edit is a few matrices, the next
/// frame shows it; frames with moved parts cost what they did before. Full display size.
@MainActor @Suite(.serialized, .speed)
struct EditPerformanceTests {
    typealias Frame = FramePerformanceTests

    /// Applying an edit (transforms, bounds, draw lists) plus one frame, and frames while orbiting
    /// with and without the edit.
    private func measure(_ name: String, _ model: MeshModel, edit: ModelEdit, cut: Bool = false) throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: Frame.width, height: Frame.height, readable: false)
        try offscreen.render(renderer)
        if cut {
            let cells = try #require(model.volumeCells).cells()
            renderer.setSectionCutter(try SectionCutter(cells: cells, clusters: CellClusters.build(cells), context: context))
            renderer.setSections([SectionState(plane: .axis(0, through: .zero), showsPlane: false)])
            try offscreen.render(renderer)
        }
        let edits = EditTransforms(edits: [edit], partCount: model.parts.count, origin: model.origin)
        func frames() throws -> [Double] {
            var gpu: [Double] = []
            for frame in 0..<25 {
                var camera = renderer.camera
                camera.orbit(dx: 6, dy: 1)
                renderer.setCamera(camera)
                let (commands, _) = try offscreen.render(renderer)
                if frame >= 5 { gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
            }
            return gpu
        }
        let plain = Frame.median(try frames())
        var applies: [Double] = []
        for _ in 0..<10 {
            renderer.setEdits(.none)
            try offscreen.render(renderer)
            let start = ContinuousClock.now
            renderer.setEdits(edits)
            let update = Frame.milliseconds(since: start)
            let (commands, encode) = try offscreen.render(renderer)
            applies.append(update + encode + (commands.gpuEndTime - commands.gpuStartTime) * 1000)
        }
        let moved = Frame.median(try frames())
        let apply = Frame.median(applies)
        print("Edit, \(name): apply + frame \(Frame.format(apply)) ms (median of 10); frame GPU median \(Frame.format(plain)) ms unedited, \(Frame.format(moved)) ms edited")
        #expect(apply < 1000.0 / 60)
        #expect(moved < plain * 1.15 + 0.5)
    }

    @Test func tenMillionTriangles() throws {
        let model = try MeshFileReader.read(TestMeshes.torusSTL(triangles: 10_000_000))
        try measure("STL 10 M triangles, rotate 30°", model,
                    edit: ModelEdit(kind: .rotate(axis: .z, degrees: 30), pivot: .center, pivotPoint: model.fileBounds.center))
    }

    @Test func thousandPartsHalfMirrored() throws {
        let model = try TestModels.cubes(1000)
        try measure("1000 parts, 500 mirrored", model,
                    edit: ModelEdit(kind: .mirror(axis: .x), pivot: .center, pivotPoint: model.fileBounds.center,
                                    parts: Array(stride(from: 0, to: 1000, by: 2))))
    }

    @Test func tenMillionHexahedraCut() throws {
        let model = try MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 216, cells: true))
        try measure("UGRID 10 M hexahedra, cut, rotate 30°", model,
                    edit: ModelEdit(kind: .rotate(axis: .y, degrees: 30), pivot: .center, pivotPoint: model.fileBounds.center),
                    cut: true)
    }
}
