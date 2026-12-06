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
        #expect(isBackground(wire, diagonal))                    // a quad's diagonal isn't a mesh edge
        #expect(Self.modelPixels(wire) < faces)
    }

    /// Mesh edges are the file's faces' edges: the same cube drawn from quads shows no diagonals,
    /// drawn from triangles it does; the quads' real edges are drawn in both.
    @Test func meshEdgesFollowTheFilesFaces() throws {
        let context = try #require(RenderContext.shared)
        let offscreen = try Offscreen(context: context, width: 240, height: 140)
        func render(triangles: Bool, faces: Bool) throws -> (pixels: [SIMD4<UInt8>], at: (SIMD3<Double>) -> SIMD4<UInt8>) {
            let model = try TestModels.cubes(1, triangles: triangles)
            let renderer = MeshRenderer(context: context)
            renderer.show(try GPUMesh(model: model, context: context))
            renderer.display = DisplayOptions(faces: faces, meshEdges: true, meshEdgeWidth: 2)
            try offscreen.render(renderer)
            let pixels = offscreen.pixels()
            let cube = model.parts[0].bounds
            return (pixels, { p in
                let q = offscreen.pixel(of: cube.min + p, renderer: renderer)
                return pixels[q.y * offscreen.width + q.x]
            })
        }
        func isBackground(_ c: SIMD4<UInt8>) -> Bool { abs(Int(c[0]) - Int(c[2])) < 25 }
        let diagonal = SIMD3(0.3, 0.3, 1.0), edge = SIMD3(0.5, 0.0, 1.0), inside = SIMD3(0.3, 0.6, 1.0)

        let quadWire = try render(triangles: false, faces: false)
        let triangleWire = try render(triangles: true, faces: false)
        #expect(isBackground(quadWire.at(diagonal)))
        #expect(!isBackground(triangleWire.at(diagonal)))
        #expect(!isBackground(quadWire.at(edge)))
        #expect(isBackground(quadWire.at(inside)))
        #expect(Self.modelPixels(quadWire.pixels) < Self.modelPixels(triangleWire.pixels))

        // On the faces: the diagonal is as light as the face around it, unless it's a triangle edge.
        let quadFaces = try render(triangles: false, faces: true)
        let triangleFaces = try render(triangles: true, faces: true)
        func brightness(_ c: SIMD4<UInt8>) -> Int { Int(c[0]) + Int(c[1]) + Int(c[2]) }
        #expect(abs(brightness(quadFaces.at(diagonal)) - brightness(quadFaces.at(inside))) < 30)
        #expect(brightness(triangleFaces.at(diagonal)) < brightness(triangleFaces.at(inside)) - 60)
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

    /// Anti-aliasing off (Settings): the single-sample pipelines draw the same model and picking works.
    @Test func withoutAntialiasingTheModelIsDrawnAndPicked() async throws {
        let (renderer, multisampled, model) = try Self.setUp()
        let context = try #require(RenderContext.shared)
        let single = try Offscreen(context: context, width: 240, height: 140, sampleCount: 1)
        renderer.display = DisplayOptions(meshEdges: true, featureEdges: true)
        try multisampled.render(renderer)
        try single.render(renderer)
        let (a, b) = (Self.modelPixels(multisampled.pixels()), Self.modelPixels(single.pixels()))
        #expect(b > 0 && abs(a - b) < a / 10)
        let center = single.pixel(of: model.parts[1].bounds.center, renderer: renderer)
        #expect(await single.pick(renderer, x: center.x, y: center.y) == 1)
    }

    /// Mesh edges, feature edges drawn.
    static func shown(_ renderer: MeshRenderer, moving: Bool) -> [Bool] {
        let shown = renderer.edgesShown(moving: moving)
        return [shown.mesh, shown.feature]
    }

    @Test func edgesHideWhileMovingUnlessThatHidesEverything() throws {
        let (renderer, _, _) = try Self.setUp()
        renderer.display = DisplayOptions(meshEdges: true, featureEdges: true,
                                          meshEdgesWhileMoving: .always, featureEdgesWhileMoving: .always)
        #expect(Self.shown(renderer, moving: true) == [false, false])
        #expect(Self.shown(renderer, moving: false) == [true, true])
        renderer.display.meshEdgesWhileMoving = .never
        #expect(Self.shown(renderer, moving: true) == [true, false])
        // Faces off: the edges are all there is, so the feature edges stay.
        renderer.display = DisplayOptions(faces: false, meshEdges: true, featureEdges: true,
                                          meshEdgesWhileMoving: .always, featureEdgesWhileMoving: .always)
        #expect(Self.shown(renderer, moving: true) == [false, true])
        renderer.display = DisplayOptions(faces: false, meshEdges: true, meshEdgesWhileMoving: .always)
        #expect(Self.shown(renderer, moving: true) == [true, false])
    }

    /// Auto hides edges only from the measured sizes on; a small model keeps them while moving.
    @Test func autoHidesEdgesOnlyOnLargeModels() throws {
        let (renderer, _, _) = try Self.setUp()
        renderer.display = DisplayOptions(meshEdges: true, featureEdges: true)
        #expect(Self.shown(renderer, moving: true) == [true, true]) // a few cubes
        renderer.drawnTriangles = DisplayOptions.autoHideMeshEdgeTriangles
        renderer.drawnFeatureEdges = DisplayOptions.autoHideFeatureEdges
        #expect(Self.shown(renderer, moving: true) == [false, false])
        renderer.updatePartTable() // back to the real counts
        #expect(Self.shown(renderer, moving: true) == [true, true])
    }

    /// Edges come back one `edgesDelay` after the last move, not while a drag or pinch holds still.
    /// Deterministic: a clock the test moves, and the check the waiting task makes, made by hand.
    @Test func edgesComeBackAfterTheCameraStops() throws {
        let (renderer, _, _) = try Self.setUp()
        let clock = ManualClock()
        renderer.motionClock = clock
        renderer.display = DisplayOptions(meshEdges: true, meshEdgesWhileMoving: .always)
        renderer.beginGesture()
        renderer.zoom(by: 1.1, atViewPoint: .zero)
        #expect(!renderer.meshEdgesVisible)
        clock.now += MeshRenderer.edgesDelay * 2
        #expect(renderer.checkMotion() != nil)
        #expect(!renderer.meshEdgesVisible) // fingers still on the trackpad
        renderer.endGesture()
        clock.now += MeshRenderer.edgesDelay / 2
        #expect(renderer.checkMotion() == MeshRenderer.edgesDelay / 2)
        #expect(!renderer.meshEdgesVisible)
        clock.now += MeshRenderer.edgesDelay / 2
        #expect(renderer.checkMotion() == nil)
        #expect(renderer.meshEdgesVisible && renderer.motionTask == nil)
        // Scrolling (no gesture): many events, the wait counts from the last.
        for _ in 0..<5 {
            renderer.zoom(by: 1.01, atViewPoint: .zero)
            clock.now += .milliseconds(50)
            #expect(renderer.checkMotion() == MeshRenderer.edgesDelay - .milliseconds(50))
        }
        #expect(!renderer.meshEdgesVisible)
        clock.now += MeshRenderer.edgesDelay
        #expect(renderer.checkMotion() == nil)
        #expect(renderer.meshEdgesVisible && renderer.motionTask == nil)
    }

    /// Time that moves only when the test says; the renderer's waiting task never wakes by itself.
    @MainActor final class ManualClock: MotionClock {
        var now = Duration.zero
        func sleep(for duration: Duration) async { try? await Task.sleep(for: .seconds(3600)) }
    }
}
