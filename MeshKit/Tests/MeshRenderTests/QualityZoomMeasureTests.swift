import Foundation
import MeshCGNS
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// The reported case without the UI: `onera_m6_full.cgns`, Aspect Ratio, Show Bad Cells, bad if
/// > 1.58, zoomed in step by step at 2560 × 1664, 4× MSAA: frame times and the camera per step.
@MainActor @Suite(.serialized, .speed)
struct QualityZoomMeasureTests {
    @Test func oneraBadCellsZoom() async throws {
        let url = URL(filePath: #filePath).appending(path: "../../../../TestFiles/onera_m6_full.cgns").standardized
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/onera_m6_full.cgns is missing: not measured.")
            return
        }
        let context = try #require(RenderContext.shared)
        let model = try CGNSReader.read(url)
        let cells = try #require(try await model.volumeCells?.load())
        let engine = try QualityEngine(cells: .volume(cells), context: context)
        let measure = try await engine.measure(.aspectRatio)
        let count = try await engine.count(.aspectRatio, threshold: 1.58, faces: true)
        print("ZOOMCASE bad \(count.bad) of \(measure.checked), triangles \(count.triangles), truncated \(count.truncated)")
        for projection in [Camera.Projection.perspective, .parallel] {
            let renderer = MeshRenderer(context: context)
            renderer.show(try GPUMesh(model: model, context: context))
            renderer.setInitialProjection(projection)
            renderer.setQuality(QualityDisplay(engine: engine, metric: .aspectRatio, threshold: 1.58, scale: measure.scale,
                                               colors: false, badOnly: true, facesVersion: 1))
            let offscreen = try Offscreen(context: context, width: 2560, height: 1664, readable: false, scale: 2)
            try offscreen.render(renderer)
            let scene = renderer.sceneBounds
            for step in 0..<240 {
                let before = renderer.camera
                let start = ContinuousClock.now
                renderer.zoom(by: exp(0.004 * 12), atViewPoint: CGPoint(x: 640, y: 420))
                let (commands, encode) = try offscreen.render(renderer)
                try await Task.sleep(for: .milliseconds(1)) // the pivot's pick comes back
                let wall = Double((ContinuousClock.now - start) / .microseconds(1)) / 1000
                let gpu = (commands.gpuEndTime - commands.gpuStartTime) * 1000
                let c = renderer.camera
                let eye = c.eye(scene: scene)
                if step % 12 == 0 || c.halfHeight > before.halfHeight || simd_dot(before.eye(scene: scene) - eye, before.direction) < 0 {
                    print(String(format: "ZOOMCASE %@ step %3d gpu %6.1f ms encode %5.2f wall %6.1f | h %.3e eye→target %.3e moved %.3e",
                                 "\(projection)", step, gpu, encode, wall, c.halfHeight, simd_distance(eye, c.target),
                                 simd_distance(eye, before.eye(scene: scene))))
                }
            }
        }
    }
}
