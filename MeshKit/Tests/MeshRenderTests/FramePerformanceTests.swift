import Foundation
import Metal
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshRender

/// Speed targets from DESIGN.md §9, rendered off-screen at the built-in display's full size with
/// the viewport's formats and render path. On-screen frames add only the presentation.
@MainActor @Suite(.serialized, .speed)
struct FramePerformanceTests {
    static let width = 2560, height = 1664

    @Test(arguments: [false, true], [RenderContext.sampleCount, 1])
    func orbitTenMillionTriangles(meshEdges: Bool, sampleCount: Int) throws {
        guard sampleCount > 1 || !meshEdges else { return } // anti-aliasing off: one case is enough
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestMeshes.torusSTL(triangles: 10_000_000))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.display.meshEdges = meshEdges
        let offscreen = try Offscreen(context: context, width: Self.width, height: Self.height, readable: false,
                                      sampleCount: sampleCount)

        var gpu: [Double] = [], cpu: [Double] = []
        for frame in 0..<40 {
            if frame > 0 {
                // Orbit through `setCamera`, so edges stay drawn: the costliest case.
                var camera = renderer.camera
                camera.orbit(dx: 6, dy: 1)
                renderer.setCamera(camera)
            }
            let (commands, encode) = try offscreen.render(renderer)
            cpu.append(encode)
            if frame >= 5 { gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000) } // after warm-up
        }
        let (gpuMedian, gpuWorst, cpuMedian) = (Self.median(gpu), gpu.max() ?? 0, Self.median(cpu))
        print("Frame, 10 M triangles, \(Self.width)×\(Self.height) \(sampleCount)× MSAA, edges \(meshEdges ? "on" : "off"): GPU median \(Self.format(gpuMedian)) ms, worst \(Self.format(gpuWorst)) ms; CPU encode median \(Self.format(cpuMedian)) ms")
        #expect(gpuMedian < 1000.0 / 60) // the built-in display runs at 60 Hz
        #expect(cpuMedian < 1)
    }

    /// Select All and Hide All on 1000 parts: the part table, the draw list and one frame
    /// (CPU until committed + GPU) must fit in 8 ms, so the change shows on the next frame.
    @Test func selectAllAndHideAllOnAThousandParts() throws {
        let context = try #require(RenderContext.shared)
        let model = try TestModels.cubes(1000)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: Self.width, height: Self.height, readable: false)
        try offscreen.render(renderer)
        let all = Set(model.parts.indices)
        let steps: [(String, Set<Int>, Set<Int>)] = [
            ("Select All", [], all), ("Deselect All", [], []), ("Hide All", all, []), ("Show All", [], []),
        ]
        for (name, hidden, selected) in steps {
            var totals: [Double] = []
            for _ in 0..<10 {
                renderer.setPartStates(hidden: [], selected: []) // start from the same state
                try offscreen.render(renderer)
                let start = ContinuousClock.now
                renderer.setPartStates(hidden: hidden, selected: selected)
                let update = Self.milliseconds(since: start)
                let (commands, encode) = try offscreen.render(renderer)
                totals.append(update + encode + (commands.gpuEndTime - commands.gpuStartTime) * 1000)
            }
            let median = Self.median(totals)
            print("\(name), 1000 parts: part table + frame \(Self.format(median)) ms (median of 10)")
            #expect(median < 8)
        }
    }

    /// Toggling faces and edges is only uniforms and which passes run: nothing is rebuilt, the
    /// next frame shows it. Measured on 1 M sliver triangles with half a million feature edges,
    /// at full display size; the frame times are those of each mode.
    @Test func togglingFacesAndEdges() throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestMeshes.facetedTorusSTL(triangles: 1_000_000))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setFeatureEdges(try FeatureEdges.compute(model), for: model)
        let offscreen = try Offscreen(context: context, width: Self.width, height: Self.height, readable: false)
        try offscreen.render(renderer)
        let modes: [(String, DisplayOptions)] = [
            ("Faces only (no toggle)", DisplayOptions()),
            ("Mesh Edges on", DisplayOptions(meshEdges: true)),
            ("Feature Edges on", DisplayOptions(featureEdges: true)),
            ("Faces off (feature edges)", DisplayOptions(faces: false, featureEdges: true)),
            ("Faces off (mesh edges)", DisplayOptions(faces: false, meshEdges: true)),
            ("Thick mesh edges", DisplayOptions(meshEdges: true, meshEdgeWidth: 2)),
        ]
        for (name, display) in modes {
            var updates: [Double] = [], frames: [Double] = []
            for _ in 0..<10 {
                renderer.display = DisplayOptions()
                try offscreen.render(renderer)
                let start = ContinuousClock.now
                renderer.display = display
                updates.append(Self.milliseconds(since: start))
                let (commands, encode) = try offscreen.render(renderer)
                frames.append(encode + (commands.gpuEndTime - commands.gpuStartTime) * 1000)
            }
            print("\(name), 1 M triangles + 500 k feature edges: toggle \(Self.format(Self.median(updates))) ms, frame \(Self.format(Self.median(frames))) ms (medians of 10)")
            #expect(Self.median(updates) < 0.5) // nothing rebuilt: the change is in the next frame
        }
    }

    /// Where Auto starts hiding edges while moving (`DisplayOptions.autoHide…`): GPU frame time
    /// with faces only, with mesh edges, with feature edges, at full display size on Retina
    /// (2560 × 1664 pixels, 1280 × 832 points, default widths), for growing models. Smooth tori
    /// (few feature edges) for mesh edges, faceted ones (an edge per two triangles) for feature edges.
    @Test(arguments: [false, true], [250_000, 500_000, 1_000_000, 2_000_000, 4_000_000, 8_000_000])
    func autoHideThresholds(faceted: Bool, triangles: Int) throws {
        guard !faceted || triangles <= 4_000_000 else { return } // 8 M slivers: past what the GPU times reliably
        let context = try #require(RenderContext.shared)
        let url = faceted ? try TestMeshes.facetedTorusSTL(triangles: triangles) : try TestMeshes.torusSTL(triangles: triangles)
        let model = try MeshFileReader.read(url)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let edges = try FeatureEdges.compute(model)
        renderer.setFeatureEdges(edges, for: model)
        let offscreen = try Offscreen(context: context, width: Self.width, height: Self.height, readable: false, scale: 2)
        try offscreen.render(renderer)
        func frame(_ display: DisplayOptions) throws -> Double {
            renderer.display = display
            var gpu: [Double] = []
            for i in 0..<14 {
                var camera = renderer.camera
                camera.orbit(dx: 6, dy: 1)
                renderer.setCamera(camera)
                let (commands, _) = try offscreen.render(renderer)
                if i >= 4 { gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
            }
            return Self.median(gpu)
        }
        let faces = try frame(DisplayOptions())
        let mesh = try frame(DisplayOptions(meshEdges: true))
        let feature = try frame(DisplayOptions(featureEdges: true))
        print("Auto threshold, \(faceted ? "faceted" : "smooth") torus, \(triangles) triangles, \(edges.count) feature edges: GPU faces \(Self.format(faces)) ms, + mesh edges \(Self.format(mesh)) ms, + feature edges \(Self.format(feature)) ms")
        // Below the thresholds, frames with the edges fit 60 Hz.
        if triangles < DisplayOptions.autoHideMeshEdgeTriangles { #expect(mesh < 1000.0 / 60) }
        if edges.count < DisplayOptions.autoHideFeatureEdges { #expect(feature < 1000.0 / 60) }
    }

    /// A pick reads one pixel of the last frame: request to answer on the main actor.
    @Test func pickUnderTheCursor() async throws {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: TestModels.cubes(1000), context: context))
        let offscreen = try Offscreen(context: context, width: Self.width, height: Self.height, readable: false)
        try offscreen.render(renderer)
        var times: [Double] = []
        for i in 0..<30 {
            let start = ContinuousClock.now
            _ = await offscreen.pick(renderer, x: 100 + i * 70, y: Self.height / 2)
            times.append(Self.milliseconds(since: start))
        }
        let median = Self.median(times)
        print("Pick: \(Self.format(median)) ms median, \(Self.format(times.max() ?? 0)) ms worst (30 picks)")
        #expect(median < 2)
    }

    static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    static func format(_ value: Double) -> String { String(format: "%.2f", value) }
    static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}
