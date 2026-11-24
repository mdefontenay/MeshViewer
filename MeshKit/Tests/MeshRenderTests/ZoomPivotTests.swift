import Foundation
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// Zooming over gappy geometry (Lessons §5): the pivot is picked when a zoom gesture starts and
/// kept while it lasts, a miss keeps the last pivot, refocusing never changes the image, and the
/// eye only ever closes in, never moves back, in perspective and parallel.
@MainActor @Suite(.serialized)
struct ZoomPivotTests {
    /// Small cubes spread over a grid at different depths, with wide gaps between them.
    static func gappyModel() throws -> MeshModel {
        var text = "solid cubes\n"
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        for i in 0..<6 {
            for j in 0..<6 {
                let o = SIMD3<Double>(Double(i) * 4, Double(j) * 4, Double((i * 7 + j * 3) % 5) * 3)
                let c: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]].map { o + $0 }
                for q in quads {
                    for t in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] {
                        text += "facet normal 0 0 0\nouter loop\n" + t.map { "vertex \(c[$0].x) \(c[$0].y) \(c[$0].z)" }.joined(separator: "\n") + "\nendloop\nendfacet\n"
                    }
                }
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "gappy-\(UUID()).stl")
        try (text + "endsolid cubes\n").write(to: url, atomically: true, encoding: .utf8)
        return try MeshFileReader.read(url)
    }

    /// Lets the frame's pick come back (GPU copy, then the main actor).
    private func settle() async throws {
        for _ in 0..<5 { try await Task.sleep(for: .milliseconds(1)) }
    }

    @Test(arguments: [Camera.Projection.perspective, .parallel])
    func zoomingInOverGapsNeverMovesBack(_ projection: Camera.Projection) async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let clock = DisplayModeTests.ManualClock()
        renderer.motionClock = clock
        renderer.show(try GPUMesh(model: try Self.gappyModel(), context: context))
        renderer.setInitialProjection(projection)
        let offscreen = try Offscreen(context: context, width: 400, height: 400, readable: false)
        try offscreen.render(renderer)
        let scene = renderer.sceneBounds
        // A point of the view over a cube (points, y up), found with the picker itself.
        var anchor: CGPoint?
        search: for y in stride(from: 60.0, through: 340, by: 20) {
            for x in stride(from: 60.0, through: 340, by: 20) {
                let pick: MeasurePick? = await withCheckedContinuation { done in
                    renderer.pickPoint(atViewPoint: CGPoint(x: x, y: y), snap: false, aids: PickAids()) { done.resume(returning: $0) }
                }
                if pick != nil { anchor = CGPoint(x: x, y: y); break search }
            }
        }
        let start = try #require(anchor, "no cube under any point of the view")
        var pivots = Set<String>()
        var stalled = 0
        for step in 0..<400 {
            // The pointer wanders a few points over cubes and the gaps between them; every 40
            // events the fingers pause (a new gesture picks again).
            let jitter = Double(step % 7) - 3
            let point = CGPoint(x: start.x + jitter, y: start.y - jitter)
            clock.now += step % 40 == 39 ? .milliseconds(400) : .milliseconds(8)
            let before = renderer.camera
            renderer.zoom(by: exp(0.004 * 10), atViewPoint: point)
            try offscreen.render(renderer)
            let afterZoom = renderer.camera
            try await settle()
            let after = renderer.camera
            // A pivot that arrived only refocuses: the image (eye, size on screen) stays.
            if after != afterZoom {
                pivots.insert("\(renderer.zoomFocus.pivot.map { "\($0)" } ?? "")")
                let eyeShift = simd_distance(after.eye(scene: scene), afterZoom.eye(scene: scene))
                #expect(eyeShift < 1e-9 * scene.radius || projection == .parallel, "step \(step): refocus moved the eye")
            }
            // Closing in: never larger, never back along the line of sight.
            #expect(afterZoom.halfHeight <= before.halfHeight * (1 + 1e-12), "step \(step): zoomed out")
            if projection == .perspective {
                let forward = simd_dot(before.eye(scene: scene) - afterZoom.eye(scene: scene), before.direction)
                #expect(forward >= -1e-12 * scene.radius, "step \(step): the eye moved back")
                // The pivot ahead of the eye only gets closer.
                if let pivot = renderer.zoomFocus.pivot {
                    let d0 = simd_distance(before.eye(scene: scene), pivot), d1 = simd_distance(afterZoom.eye(scene: scene), pivot)
                    #expect(d1 <= d0 + 1e-9 * scene.radius, "step \(step): farther from the pivot")
                }
            }
            if afterZoom.halfHeight == before.halfHeight { stalled += 1 }
        }
        #expect(!pivots.isEmpty, "the pointer was over cubes: a pivot was picked")
        print("Zoom over gaps (\(projection)): \(pivots.count) pivots, \(stalled) of 400 events at the zoom limit")
    }

    /// The zoom limit stops a zoom but never turns it around: a camera refocused closer than the
    /// limit doesn't jump out on the next zoom in.
    @Test func limitNeverReversesTheZoom() {
        let scene = BoundingBox(min: .zero, max: SIMD3(repeating: 10))
        var camera = Camera(yaw: 0.3, pitch: 0.4, halfHeight: 1e-7, projection: .perspective)
        let before = camera.halfHeight
        camera.zoom(by: 1.05, at: SIMD2(0.2, 0.1), aspect: 1, scene: scene)
        #expect(camera.halfHeight == before)
        camera.halfHeight = 1e7
        camera.zoom(by: 1 / 1.05, at: .zero, aspect: 1, scene: scene)
        #expect(camera.halfHeight == 1e7)
        camera.zoom(by: 1.05, at: .zero, aspect: 1, scene: scene)
        #expect(camera.halfHeight < 1e7)
    }

    /// Zoom to Bad Cells (or Fit) on a few cells of a big domain puts the camera closer than the
    /// zoom limit: zooming in from there stays, it doesn't jump out to the limit.
    @Test func zoomInAfterZoomingToATinyBox() throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: try Self.gappyModel(), context: context))
        let offscreen = try Offscreen(context: context, width: 200, height: 200, readable: false)
        try offscreen.render(renderer)
        let corner = renderer.modelBounds.min
        renderer.zoom(toVolumeBox: BoundingBox(min: corner, max: corner + SIMD3(repeating: 1e-8)))
        let fitted = renderer.camera.halfHeight
        #expect(fitted < Camera.closest * 2 * renderer.sceneBounds.radius)
        for _ in 0..<20 {
            renderer.zoom(by: 1.04, atViewPoint: CGPoint(x: 100, y: 100))
            #expect(renderer.camera.halfHeight <= fitted)
        }
    }

    /// The camera trace (Debug ▸ Record Camera Trace) records zooms and camera changes with their writer.
    @Test func cameraTraceRecords() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "trace-\(UUID()).tsv")
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: try Self.gappyModel(), context: context))
        #expect(CameraTrace.start(at: url) == url)
        defer { CameraTrace.stop() }
        renderer.zoom(by: 1.1, atViewPoint: .zero)
        renderer.fit()
        CameraTrace.stop()
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("\tzoom\tfactor=1.1"))
        #expect(text.contains("writer=zoom") && text.contains("writer=fit"))
        #expect(text.contains("near=") && text.contains("far="))
    }

    /// Refocusing keeps the image: the same eye (perspective) and the same view matrix (parallel).
    @Test(arguments: [Camera.Projection.perspective, .parallel])
    func refocusKeepsTheImage(_ projection: Camera.Projection) {
        let scene = BoundingBox(min: SIMD3(repeating: -5), max: SIMD3(repeating: 5))
        var camera = Camera(yaw: 0.7, pitch: 0.3, halfHeight: 3, projection: projection)
        let matrix = camera.viewProjection(aspect: 1.5, scene: scene)
        camera.refocus(at: SIMD3(1, -2, 0.5), scene: scene)
        let moved = camera.viewProjection(aspect: 1.5, scene: scene)
        for c in 0..<4 {
            #expect(simd_length(matrix[c] - moved[c]) < 1e-4)
        }
        #expect(abs(simd_dot(camera.target - SIMD3(1, -2, 0.5), camera.direction)) < 1e-9) // at the point's depth
    }

    /// Show Bad Cells: a point on a bad cell's face is found (the zoom pivot over cells no plane cuts).
    @Test func pivotOnBadCells() async throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 4, cells: true))
        let cells = try #require(try await model.volumeCells?.load())
        let engine = try QualityEngine(cells: .volume(cells), context: context)
        let measure = try await engine.measure(.scaledJacobian)
        _ = try await engine.count(.scaledJacobian, threshold: 2, faces: true) // every cell bad
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setQuality(QualityDisplay(engine: engine, metric: .scaledJacobian, threshold: 2, scale: measure.scale,
                                           colors: false, badOnly: true, facesVersion: 1))
        let offscreen = try Offscreen(context: context, width: 200, height: 200, readable: false)
        try offscreen.render(renderer)
        let pick: MeasurePick? = await withCheckedContinuation { done in
            renderer.pickPoint(pixelX: 100, y: 100, snap: false, aids: PickAids()) { done.resume(returning: $0) }
        }
        let point = try #require(pick).point - model.origin
        // On the box's surface: one coordinate at a face of the box.
        let box = model.bounds
        let onFace = (0..<3).contains { abs(point[$0] - box.min[$0]) < 1e-4 || abs(point[$0] - box.max[$0]) < 1e-4 }
        #expect(onFace, "\(point)")
    }
}
