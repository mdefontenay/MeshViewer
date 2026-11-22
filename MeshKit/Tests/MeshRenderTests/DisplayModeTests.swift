import Foundation
import Metal
import MeshCore
import simd
import Testing
@testable import MeshRender

/// Faces, mesh edges and feature edges through the real render path (off-screen).
@MainActor
struct DisplayModeTests {
    static func setUp() throws -> (MeshRenderer, Offscreen, MeshModel) {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.cubes(2)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setFeatureEdges(try FeatureEdges.compute(model), for: model)
        let offscreen = try Offscreen(context: context, width: 240, height: 140)
        try offscreen.render(renderer)
        return (renderer, offscreen, model)
    }

    /// Pixels that aren't the background gradient (which is grey: blue ≈ red).
    static func modelPixels(_ pixels: [SIMD4<UInt8>]) -> Int {
        pixels.filter { abs(Int($0[0]) - Int($0[2])) > 25 }.count
    }

    @Test func featureEdgesAreReadyAndPerPart() throws {
        let (renderer, _, _) = try Self.setUp()
        #expect(renderer.hasFeatureEdges)
        #expect(renderer.featureEdgeSpans == [0..<24]) // 12 sharp edges per cube, one batch
        renderer.setPartStates(hidden: [0], selected: [])
        #expect(renderer.featureEdgeSpans == [12..<24])
    }

    @Test func facesOffShowsOnlyTheEdges() throws {
        let (renderer, offscreen, model) = try Self.setUp()
        let faces = Self.modelPixels(offscreen.pixels())
        // Points on the cube's top face that no edge covers, in front or behind, from the
        // isometric view: one inside a triangle, one on the top face's diagonal (a mesh edge,
        // not a feature edge).
        let cube = model.parts[0].bounds
        let inside = offscreen.pixel(of: cube.min + SIMD3(0.3, 0.6, 1), renderer: renderer)
        let diagonal = offscreen.pixel(of: cube.min + SIMD3(0.3, 0.3, 1), renderer: renderer)
        func isBackground(_ pixels: [SIMD4<UInt8>], _ p: (x: Int, y: Int)) -> Bool {
            let c = pixels[p.y * offscreen.width + p.x]
            return abs(Int(c[0]) - Int(c[2])) < 25
        }

        renderer.display = DisplayOptions(faces: false, featureEdges: true)
        try offscreen.render(renderer)
        let lines = offscreen.pixels()
        #expect(Self.modelPixels(lines) > 100)                   // the edges are drawn…
        #expect(Self.modelPixels(lines) < faces / 2)             // …and only the edges
        #expect(isBackground(lines, inside))                     // see-through
        #expect(isBackground(lines, diagonal))                   // diagonals aren't feature edges

        renderer.display = DisplayOptions(faces: false, meshEdges: true, meshEdgeWidth: 2)
        try offscreen.render(renderer)
        let wire = offscreen.pixels()
        #expect(isBackground(wire, inside))
        #expect(!isBackground(wire, diagonal))                   // mesh edges include the diagonals
        #expect(Self.modelPixels(wire) < faces)
    }

    @Test func togglingRebuildsNothing() throws {
        let (renderer, offscreen, model) = try Self.setUp()
        let indices = Data(bytes: model.indices.rawPointer, count: model.indices.byteCount)
        let edges = renderer.featureEdges?.nodes.contents()
        for display in [DisplayOptions(meshEdges: true), DisplayOptions(featureEdges: true),
                        DisplayOptions(faces: false, featureEdges: true), DisplayOptions(meshEdgeWidth: 2)] {
            renderer.display = display
            try offscreen.render(renderer)
        }
        #expect(Data(bytes: model.indices.rawPointer, count: model.indices.byteCount) == indices)
        #expect(renderer.featureEdges?.nodes.contents() == edges) // the same buffer, never recomputed
    }

    @Test func meshEdgesHideWhileMovingUnlessThatHidesEverything() throws {
        let (renderer, _, _) = try Self.setUp()
        renderer.display = DisplayOptions(meshEdges: true)
        renderer.isMoving = true
        #expect(!renderer.meshEdgesVisible)
        renderer.display.hidesMeshEdgesWhileMoving = false
        #expect(renderer.meshEdgesVisible)
        renderer.display = DisplayOptions(faces: false, meshEdges: true) // nothing else to show
        #expect(renderer.meshEdgesVisible)
        renderer.isMoving = false
    }
}
