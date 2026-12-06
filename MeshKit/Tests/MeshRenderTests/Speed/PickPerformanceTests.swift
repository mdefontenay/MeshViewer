import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshRender

/// Picking must stay instant on the biggest meshes (DESIGN.md §3, §8.5): the GPU copies the
/// pixels around the pointer from the last frame's pick image, the CPU looks only at what they show.
@MainActor @Suite(.serialized, .speed)
struct PickPerformanceTests {
    @Test func pickOnTenMillionTriangles() async throws {
        let context = try #require(RenderContext.shared)
        // Smooth and dense: about a triangle per pixel, the most candidates around the pointer.
        let model = try MeshFileReader.read(TestMeshes.torusSTL(triangles: 10_000_000))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: FramePerformanceTests.width,
                                      height: FramePerformanceTests.height, readable: false, scale: 2)
        try offscreen.render(renderer)
        let aids = PickAids(topology: try FeatureTopology.compute(model, edges: try FeatureEdges.compute(model)))
        // On the torus's near side, left of the hole.
        let (x, y) = (offscreen.width / 2 - offscreen.width / 5, offscreen.height / 2)

        let partTimes = try await Self.measure {
            let start = ContinuousClock.now
            let pick = await offscreen.pickWithFace(renderer, x: x, y: y)
            #expect(pick != nil)
            return FramePerformanceTests.milliseconds(since: start)
        }
        print("Pick (part, 1 pixel), 10 M triangles: median \(FramePerformanceTests.format(FramePerformanceTests.median(partTimes))) ms, worst \(FramePerformanceTests.format(partTimes.max() ?? 0)) ms")

        for mode in SelectionMode.allCases {
            var picked: MeshElement?
            let times = try await Self.measure {
                let start = ContinuousClock.now
                picked = await withCheckedContinuation { continuation in
                    renderer.pickElement(mode, pixelX: x, y: y, aids: aids) { continuation.resume(returning: $0) }
                }
                return FramePerformanceTests.milliseconds(since: start)
            }
            let median = FramePerformanceTests.median(times)
            print("Pick (\(mode.rawValue)), 10 M triangles: median \(FramePerformanceTests.format(median)) ms, worst \(FramePerformanceTests.format(times.max() ?? 0)) ms")
            // A smooth torus has no feature edges or nodes to find; everything else is under the pointer.
            #expect((picked != nil) == !(mode == .featureEdge || mode == .featureNode))
            #expect(median < 8) // half a 60 Hz frame, in the unoptimized test build

            // Highlighting it: the buffers, then one frame.
            if let picked {
                let start = ContinuousClock.now
                renderer.setHighlights(selected: [picked], hovered: nil, aids: aids)
                let update = FramePerformanceTests.milliseconds(since: start)
                let (commands, encode) = try offscreen.render(renderer)
                print("  highlight: update \(FramePerformanceTests.format(update)) ms, frame CPU \(FramePerformanceTests.format(encode)) ms + GPU \(FramePerformanceTests.format((commands.gpuEndTime - commands.gpuStartTime) * 1000)) ms")
                renderer.setHighlights(selected: [], hovered: nil, aids: aids)
                try offscreen.render(renderer)
            }
        }

        // The Measure tool (DESIGN.md §8.7): a point on the surface, or snapped to a node.
        var points: [SIMD3<Double>] = []
        for snap in [false, true] {
            let times = try await Self.measure {
                let start = ContinuousClock.now
                let point = await withCheckedContinuation { continuation in
                    renderer.pickPoint(pixelX: x, y: y, snap: snap, aids: PickAids()) { continuation.resume(returning: $0) }
                }
                #expect(point != nil)
                if let point, points.count < 2 { points.append(point.point) }
                return FramePerformanceTests.milliseconds(since: start)
            }
            let median = FramePerformanceTests.median(times)
            print("Measure pick (snap \(snap)), 10 M triangles: median \(FramePerformanceTests.format(median)) ms, worst \(FramePerformanceTests.format(times.max() ?? 0)) ms")
            #expect(median < 8)
        }
        let (plain, _) = try offscreen.render(renderer)
        var overlay = MeasureOverlay()
        overlay.lines = [.init(points[0], points[1])]
        overlay.points = points.map { .init($0) }
        overlay.labels = [.init("12.345 mm", at: points[0])]
        renderer.setMeasureOverlay(overlay)
        let (measured, encode) = try offscreen.render(renderer)
        print("  measure overlay: frame CPU \(FramePerformanceTests.format(encode)) ms, GPU \(FramePerformanceTests.format((measured.gpuEndTime - measured.gpuStartTime) * 1000)) ms (without: \(FramePerformanceTests.format((plain.gpuEndTime - plain.gpuStartTime) * 1000)) ms)")
    }

    static func measure(_ body: () async throws -> Double) async throws -> [Double] {
        var times: [Double] = []
        for _ in 0..<20 { times.append(try await body()) }
        return times
    }
}
