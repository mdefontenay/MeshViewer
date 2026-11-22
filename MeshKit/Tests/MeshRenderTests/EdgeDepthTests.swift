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
    /// scene large (so near/far span a lot more than the gap). The zooms keep the gap several
    /// pixels deep: thinner than a pixel, no depth test can tell which is in front.
    static func scene() throws -> MeshModel {
        var text = "g Plate\nv -1 -1 0\nv 1 -1 0\nv 1 1 0\nv -1 1 0\nf 1 2 3\nf 1 3 4\n"
        text += "g Cube\n"
        for z in [-1.002, -0.002] { for (x, y) in [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)] { text += "v \(x) \(y) \(z)\n" } }
        for q in [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]] {
            text += "f " + q.map { String($0 + 5) }.joined(separator: " ") + "\n"
        }
        text += "g Far\nv 60 60 0\nv 61 60 0\nv 60 61 0\nf 13 14 15\n"
        return try TestModels.read("edge-depth.obj", text)
    }

    /// Pixels that differ between two images.
    static func differences(_ a: [SIMD4<UInt8>], _ b: [SIMD4<UInt8>]) -> Int {
        zip(a, b).filter { p, q in (0..<3).contains { abs(Int(p[$0]) - Int(q[$0])) > 8 } }.count
    }

    @Test(arguments: [Camera.Projection.parallel, .perspective], [0.02, 0.0005])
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

        renderer.display = DisplayOptions(faces: true, featureEdges: false)
        try offscreen.render(renderer)
        let plain = offscreen.pixels()
        renderer.display = DisplayOptions(faces: true, featureEdges: true)
        try offscreen.render(renderer)
        #expect(Self.differences(plain, offscreen.pixels()) == 0, "edges show through the plate")

        // Without the plate, the same edges are drawn over the cube's faces.
        renderer.setPartStates(hidden: [0], selected: [])
        renderer.display = DisplayOptions(faces: true, featureEdges: false)
        try offscreen.render(renderer)
        let cube = offscreen.pixels()
        renderer.display = DisplayOptions(faces: true, featureEdges: true)
        try offscreen.render(renderer)
        #expect(Self.differences(cube, offscreen.pixels()) > 200, "edges hidden by their own faces")
    }
}
