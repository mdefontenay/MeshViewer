import Foundation
import MeshCGNS
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshRender

/// Cell Quality on big meshes (DESIGN.md §8.10, §9): the first computation (cells read, put on
/// the GPU, measured), switching measure (new, then one computed before), moving the threshold,
/// the bad cells' faces, and a frame with the cut colored or the bad cells shown (2560 × 1664, 4× MSAA).
@MainActor @Suite(.serialized, .speed)
struct QualityPerformanceTests {
    @Test func sixMillionTetrahedra() async throws {
        try await measure("Gmsh 6 M tetrahedra", MeshFileReader.read(TestMeshes.tetBoxGmsh(cellsPerSide: 100)))
    }

    @Test func tenMillionHexahedra() async throws {
        try await measure("UGRID 10 M hexahedra", MeshFileReader.read(TestMeshes.hexBoxUGRID(cellsPerSide: 216, cells: true)))
    }

    @Test func oneraM6Full() async throws {
        let url = URL(filePath: #filePath).appending(path: "../../../../TestFiles/onera_m6_full.cgns").standardized
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/onera_m6_full.cgns is missing: not measured.")
            return
        }
        try await measure("onera_m6_full.cgns (10 M cells)", CGNSReader.read(url))
    }

    private func measure(_ name: String, _ model: MeshModel) async throws {
        let context = try #require(RenderContext.shared)
        let loader = try #require(model.volumeCells)
        func ms(_ since: ContinuousClock.Instant) -> Double { Double((ContinuousClock.now - since) / .microseconds(1)) / 1000 }

        // The first time (what `QualityController.activate` does): pipelines, cells, engine, measure, count.
        let start = ContinuousClock.now
        try await context.prepareQuality()
        let pipelines = ms(start)
        let cells = try await loader.load()
        let read = ms(start)
        let engine = try QualityEngine(cells: .volume(cells), context: context)
        let measureStart = ContinuousClock.now
        let first = try await engine.measure(.skewness)
        let firstMeasure = ms(measureStart)
        _ = try await engine.count(.skewness, threshold: 0.9, faces: false)
        let total = ms(start)

        // Switching to a measure not computed yet, then back to one computed before.
        var switches: [String] = []
        for metric in [QualityMetric.aspectRatio, .scaledJacobian, .size] {
            let t = ContinuousClock.now
            _ = try await engine.measure(metric)
            _ = try await engine.count(metric, threshold: metric.defaultThreshold, faces: false)
            switches.append("\(metric) \(Self.format(ms(t)))")
        }
        let back = ContinuousClock.now
        _ = try await engine.measure(.skewness)
        let bad = try await engine.count(.skewness, threshold: 0.9, faces: false)
        let switchBack = ms(back)

        // Moving the threshold: a count each time.
        var counts: [Double] = []
        for i in 0..<21 {
            let t = ContinuousClock.now
            _ = try await engine.count(.skewness, threshold: 0.3 + 0.03 * Double(i), faces: false)
            if i > 0 { counts.append(ms(t)) }
        }
        // Show Bad Cells: count and faces (a looser threshold for more of them).
        let facesStart = ContinuousClock.now
        let shown = try await engine.count(.skewness, threshold: 0.5, faces: true)
        let faces = ms(facesStart)

        // Frames: the cut colored by the measure, then only the bad cells.
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664, readable: false)
        renderer.setSectionCutter(try SectionCutter(cells: cells, clusters: CellClusters.build(cells), context: context))
        try context.prepareSection()
        renderer.setSections([SectionState(plane: .axis(0, through: model.bounds.center))])
        func frames(colors: Bool, badOnly: Bool) throws -> Double {
            renderer.setQuality(QualityDisplay(engine: engine, metric: .skewness, threshold: 0.5, scale: first.scale,
                                               colors: colors, badOnly: badOnly))
            var gpu: [Double] = []
            for frame in 0..<13 {
                var camera = renderer.camera
                camera.orbit(dx: 4, dy: 1)
                renderer.setCamera(camera)
                let (commands, _) = try offscreen.render(renderer)
                if frame >= 3 { gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000) }
            }
            return Self.median(gpu)
        }
        renderer.setQuality(nil)
        _ = try frames(colors: false, badOnly: false)
        let plain = try frames(colors: false, badOnly: false)
        let colored = try frames(colors: true, badOnly: false)
        let badOnly = try frames(colors: true, badOnly: true)
        print("""
            Cell quality, \(name): \(first.checked) cells; first time \(Self.format(total)) ms (pipelines \(Self.format(pipelines)), \
            cells read \(Self.format(read - pipelines)), skewness on the GPU \(Self.format(firstMeasure))); \
            switching to \(switches.joined(separator: ", ")) ms; back to skewness \(Self.format(switchBack)) ms; \
            threshold move median \(Self.format(Self.median(counts))) ms; \(bad.bad) bad (> 0.9); \
            bad cells' faces (> 0.5: \(shown.bad) cells, \(shown.triangles) triangles) \(Self.format(faces)) ms; \
            frame GPU median: cut \(Self.format(plain)), colored \(Self.format(colored)), bad cells only \(Self.format(badOnly)) ms
            """)
        #expect(firstMeasure < 500)
        #expect(Self.median(counts) < 16)
    }

    static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    static func format(_ value: Double) -> String { String(format: "%.1f", value) }
}
