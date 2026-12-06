import Foundation
import Metal
import MeshCore
import simd
import Testing
@testable import MeshRender

/// Feature edges win against the faces they lie on, but never show through a face in front of
/// them, in both projections and at any zoom (Lessons §4).
@MainActor
struct EdgeDepthTests {
    /// A plate (z = 0), a cube whose top is 0.002 below it, and a far triangle that makes the
    /// scene large (so near/far span a lot more than the gap). Zoomed in, the gap is several
    /// pixels deep; zoomed out (half-height 1, a pixel is ~0.013), far less than a pixel, like a
    /// sheet in front of a part: the depth buffer still tells them apart.
    static func scene() throws -> MeshModel {
        var text = "g Plate\nv -3 -3 0\nv 3 -3 0\nv 3 3 0\nv -3 3 0\nf 1 2 3\nf 1 3 4\n"
        text += "g Cube\n"
        for z in [-1.002, -0.002] { for (x, y) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] { text += "v \(x) \(y) \(z)\n" } }
        for q in [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]] {
            text += "f " + q.map { String($0 + 5) }.joined(separator: " ") + "\n"
        }
        text += "g Far\nv 60 60 0\nv 61 60 0\nv 60 61 0\nf 13 14 15\n"
        return try TestModels.read("edge-depth.obj", text)
    }

    /// The widths these tests were measured with (1.5 pt feature edges, 1 pt mesh edges, never
    /// thinner): they test the depth bias, not the widths (EdgeWidthTests).
    static func display(faces: Bool, meshEdges: Bool = false, featureEdges: Bool) -> DisplayOptions {
        var display = DisplayOptions(faces: faces, meshEdges: meshEdges, featureEdges: featureEdges,
                                     meshEdgeWidth: 1, featureEdgeWidth: 1.5)
        display.fullWidthModelSize = 0
        return display
    }

    /// Pixels that differ between two images.
    static func differences(_ a: [SIMD4<UInt8>], _ b: [SIMD4<UInt8>]) -> Int {
        zip(a, b).filter { p, q in (0..<3).contains { abs(Int(p[$0]) - Int(q[$0])) > 8 } }.count
    }

    @Test(arguments: [Camera.Projection.parallel, .perspective], [1, 0.02, 0.0005])
    func edgesBehindAFaceStayHidden(projection: Camera.Projection, halfHeight: Double) throws {
        let context = try #require(RenderContext.shared)
        let model = try Self.scene()
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setFeatureEdges(try FeatureEdges.compute(model), for: model)
        let offscreen = try Offscreen(context: context, width: 200, height: 150)
        // Looking straight down at the cube's top corner (0.5, 0.5), zoomed in close: the cube's
        // top edges run through the middle of the picture, just under the plate.
        let corner = SIMD3(0.5, 0.5, 0) - model.origin
        renderer.setCamera(Camera(target: corner, yaw: -.pi / 2, pitch: .pi / 2, halfHeight: halfHeight, projection: projection))

        renderer.display = Self.display(faces: true, featureEdges: false)
        try offscreen.render(renderer)
        let plain = offscreen.pixels()
        renderer.display = Self.display(faces: true, featureEdges: true)
        try offscreen.render(renderer)
        #expect(Self.differences(plain, offscreen.pixels()) == 0, "edges show through the plate")
        renderer.display = Self.display(faces: true, meshEdges: true, featureEdges: false)
        try offscreen.render(renderer)
        let meshEdges = offscreen.pixels()
        renderer.display = Self.display(faces: true, meshEdges: true, featureEdges: true)
        try offscreen.render(renderer)
        #expect(Self.differences(meshEdges, offscreen.pixels()) == 0, "edges show through the plate (mesh edges on)")
        // The cube's mesh edges don't show through either: the same as the plate alone.
        renderer.display = Self.display(faces: true, meshEdges: true, featureEdges: false)
        renderer.setPartStates(hidden: [1], selected: [])
        try offscreen.render(renderer)
        #expect(Self.differences(meshEdges, offscreen.pixels()) == 0, "mesh edges show through the plate")

        // Without the plate, the same edges are drawn over the cube's faces.
        renderer.setPartStates(hidden: [0], selected: [])
        renderer.display = Self.display(faces: true, featureEdges: false)
        try offscreen.render(renderer)
        let cube = offscreen.pixels()
        renderer.display = Self.display(faces: true, featureEdges: true)
        try offscreen.render(renderer)
        #expect(Self.differences(cube, offscreen.pixels()) > 200, "edges hidden by their own faces")
    }

    /// Edges on steep faces (seen at a grazing angle) keep their full width: the faces around
    /// them never cover part of it. Counted against the same edges with nothing to hide them.
    @Test(arguments: [Camera.Projection.parallel, .perspective], [1.2, 0.05])
    func edgesOnSteepFacesKeepTheirWidth(projection: Camera.Projection, halfHeight: Double) throws {
        let context = try #require(RenderContext.shared)
        let model = try Self.scene()
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setFeatureEdges(try FeatureEdges.compute(model), for: model)
        renderer.setPartStates(hidden: [0, 2], selected: [])
        let offscreen = try Offscreen(context: context, width: 200, height: 150)
        // Low over the cube, toward its top corner: the top face is seen at ~10°.
        let corner = SIMD3(0.5, 0.5, -0.002) - model.origin
        renderer.setCamera(Camera(target: corner, yaw: 0.3, pitch: 0.17, halfHeight: halfHeight, projection: projection))
        renderer.display = Self.display(faces: true, featureEdges: false)
        try offscreen.render(renderer)
        let faces = offscreen.pixels()
        renderer.display = Self.display(faces: true, featureEdges: true)
        try offscreen.render(renderer)
        let drawn = Self.differences(faces, offscreen.pixels())
        // Measured with the edges pulled toward the eye, which kept their full width: 953, 631
        // (parallel), 813, 1010 (perspective).
        let full = [Camera.Projection.parallel: [1.2: 953, 0.05: 631], .perspective: [1.2: 813, 0.05: 1010]]
        let expected = try #require(full[projection]?[halfHeight])
        #expect(Double(drawn) > 0.95 * Double(expected), "edges partly covered by their own faces")
    }
}
