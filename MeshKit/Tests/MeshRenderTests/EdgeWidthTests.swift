import Foundation
import Metal
import MeshCAD
import MeshCore
import Testing
@testable import MeshRender

/// Edge widths: the setting is the most they get; they thin out as the model gets small on
/// screen, down to a pixel (Lessons §4).
@MainActor
struct EdgeWidthTests {
    @Test func widthFollowsTheModelsSizeOnScreen() {
        var display = DisplayOptions(featureEdgeWidth: 1)
        let full = display.fullWidthModelSize
        #expect(display.edgeHalfWidth(1, modelSize: full * 3, pixelsPerPoint: 2) == 1) // never wider
        #expect(display.edgeHalfWidth(1, modelSize: full, pixelsPerPoint: 2) == 1)
        #expect(display.edgeHalfWidth(1, modelSize: full / 2, pixelsPerPoint: 2) == 0.5)
        #expect(display.edgeHalfWidth(1, modelSize: full / 10, pixelsPerPoint: 2) == 0.5) // one pixel at least
        #expect(display.edgeHalfWidth(0.25, modelSize: full / 10, pixelsPerPoint: 1) == 0.125) // unless set thinner
        display.fullWidthModelSize = 0
        #expect(display.edgeHalfWidth(1, modelSize: 1, pixelsPerPoint: 2) == 1)
    }

    /// Zoomed far out, the same edges cover fewer pixels per edge than at full width.
    @Test func zoomedOutEdgesAreThinner() throws {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.cubes(2)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setFeatureEdges(try FeatureEdges.compute(model), for: model)
        let offscreen = try Offscreen(context: context, width: 400, height: 300, scale: 2)
        try offscreen.render(renderer) // fitted
        var camera = renderer.camera
        camera.halfHeight *= 4
        renderer.setCamera(camera)
        func edgePixels(_ display: DisplayOptions) throws -> Int {
            renderer.display = DisplayOptions(featureEdges: false)
            try offscreen.render(renderer)
            let faces = offscreen.pixels()
            renderer.display = display
            try offscreen.render(renderer)
            return EdgeDepthTests.differences(faces, offscreen.pixels())
        }
        var fixed = DisplayOptions(featureEdges: true, featureEdgeWidth: 2)
        fixed.fullWidthModelSize = 0
        let thinned = try edgePixels(DisplayOptions(featureEdges: true, featureEdgeWidth: 2))
        let full = try edgePixels(fixed)
        #expect(thinned > 0)
        #expect(Double(thinned) < 0.7 * Double(full))
    }

    /// The user's nose cone (`TestFiles/`, not committed), on a Retina-sized view (1600 × 1000
    /// pixels, 800 × 500 points): edge widths and the pixels where an edge of a part shows through
    /// another part in front of it, zoomed in, fitted and zoomed out, in both projections, before
    /// (1.5 pt, never thinner) and now (1 pt, thinning). Printed for Lessons §4.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: CADRenderingTests.noseCone.path)))
    func noseConeEdgeWidthsAndShowThrough() async throws {
        let model = try await STEPReader.read(CADRenderingTests.noseCone, defaultName: "nose cone")
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 1600, height: 1000, scale: 2)
        try offscreen.render(renderer) // fitted
        let fitted = renderer.camera

        var before = DisplayOptions(featureEdges: true, featureEdgeWidth: 1.5)
        before.fullWidthModelSize = 0
        let now = DisplayOptions(featureEdges: true)
        for projection in [Camera.Projection.parallel, .perspective] {
            for (name, zoom) in [("zoomed in ×4", 0.25), ("fitted", 1.0), ("zoomed out ×4", 4.0)] {
                var camera = fitted
                camera.setProjection(projection)
                camera.halfHeight *= zoom
                renderer.setCamera(camera)
                renderer.display = DisplayOptions(featureEdges: false)
                try offscreen.render(renderer)
                let faces = try offscreen.partIDs(renderer)
                var results: [(halfWidth: Float, edges: Int, through: Int)] = []
                for display in [before, now] {
                    renderer.display = display
                    try offscreen.render(renderer)
                    let halfWidth = display.edgeHalfWidth(display.featureEdgeWidth, modelSize: renderer.modelSizeOnScreen(offscreen.geometry),
                                                          pixelsPerPoint: Double(offscreen.scale))
                    let (edges, through) = Self.showThrough(faces: faces, edges: try offscreen.partIDs(renderer),
                                                            width: offscreen.width, height: offscreen.height,
                                                            radius: Int(halfWidth.rounded(.up)) + 2)
                    results.append((halfWidth, edges, through))
                }
                let (b, n) = (results[0], results[1])
                print("Nose cone, \(projection), \(name): line width \(2 * b.halfWidth) → \(2 * n.halfWidth) px, edge pixels over other parts \(b.edges) → \(n.edges), shown through \(b.through) → \(n.through)")
                #expect(n.through <= b.through)
                if zoom < 1 { #expect(n.halfWidth == 1) } // 1 pt on Retina: the full width
            }
        }
    }

    /// Pixels an edge drew over another part (`edges`), and those of them where the edge's part
    /// has no face within `radius` pixels: hidden there, so the edge shows through (`through`).
    /// Edges on a silhouette always have their part's faces beside them.
    static func showThrough(faces: [UInt32], edges: [UInt32], width: Int, height: Int, radius: Int) -> (Int, Int) {
        var drawn = 0, through = 0
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let part = edges[i]
                guard part != 0, part != faces[i] else { continue }
                drawn += 1
                var beside = false
                search: for dy in -radius...radius {
                    let yy = y + dy
                    guard yy >= 0, yy < height else { continue }
                    for dx in -radius...radius {
                        let xx = x + dx
                        if xx >= 0, xx < width, faces[yy * width + xx] == part {
                            beside = true
                            break search
                        }
                    }
                }
                if !beside { through += 1 }
            }
        }
        return (drawn, through)
    }
}
