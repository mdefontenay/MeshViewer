import CoreGraphics
import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshPreview

/// Previews in the real budget (2 s, 200 MB), one test at a time with nothing else running: the
/// footprint is the process's (DESIGN.md §6). The first draw in a process costs Metal ~130 MB
/// once, outside any budget: each test draws a small file first.
@Suite(.serialized) struct PreviewSpeedTests {
    static let size = CGSize(width: 256, height: 256)

    /// Draws once so Metal's one-time setup isn't counted in the file's footprint.
    static func warmUp() async throws {
        _ = await PreviewFixtures.render(try TestBoxes.stl(TestBoxes.row(1)), size: size)
    }

    /// Footprint added at the peak while `body` runs, in MB.
    static func peak<T: Sendable>(_ body: () async -> T) async -> (T, Double) {
        let peak = PeakFootprint()
        let value = await body()
        return (value, peak.stop())
    }

    @Test(.heavy) func aHugeSTLIsDecimatedInTheBudget() async throws {
        let url = try TestMeshes.torusSTL(triangles: 10_000_000) // 500 MB
        try await Self.warmUp()
        let (preview, added) = await Self.peak { await PreviewFixtures.render(url, size: Self.size, scale: 2) }
        #expect(preview.kind == .decimated)
        #expect(preview.timings.total < 2000)
        #expect(added < 200, "\(added) MB")
        #expect(try PreviewPixels(#require(preview.image)).drawn().count > 50_000)
        print("Preview 10 M triangle STL: \(preview.timings), \(added) MB, \(preview.info.drawnTriangles) triangles")
    }

    /// The simplified surface looks like the whole one: the same silhouette but for the edges.
    @Test(.heavy) func aDecimatedSTLLooksLikeTheWholeOne() async throws {
        let url = try TestMeshes.facetedTorusSTL(triangles: 1_500_000)
        try await Self.warmUp()
        let whole = await PreviewFixtures.render(url, size: Self.size, budget: PreviewBudget(memoryBytes: 4 << 30))
        let small = await PreviewFixtures.render(url, size: Self.size)
        #expect(whole.kind == .surface && small.kind == .decimated)
        #expect(small.info.drawnTriangles < whole.info.drawnTriangles / 2)
        let a = try PreviewPixels(#require(whole.image)), b = try PreviewPixels(#require(small.image))
        var both = 0, either = 0
        for y in 0..<a.height {
            for x in 0..<a.width {
                let p = a.isDrawn(x, y), q = b.isDrawn(x, y)
                if p && q { both += 1 }
                if p || q { either += 1 }
            }
        }
        #expect(Double(both) / Double(either) > 0.97, "silhouettes overlap \(Double(both) / Double(either))")
    }

    /// Every format on the user's files: in the budget, timings in the log.
    @Test(.heavy, .testFiles("nose_cone.stl", "rocket_engine.stl", "avbay.obj", "blunt_cone.msh", "coupler.dxf", "fin.cgns",
                             "onera_m6_full.cgns", "fin.lb8.ugrid", "fin_tec.dat", "onera_m6_tec.dat", "onera_m6.step",
                             "rocket_engine.step", "nose_cone_avbay.step", "pitzDaily"))
    func theUsersFilesInTheBudget() async throws {
        try await Self.warmUp()
        for name in ["nose_cone.stl", "rocket_engine.stl", "avbay.obj", "blunt_cone.msh", "coupler.dxf", "fin.cgns",
                     "onera_m6_full.cgns", "fin.lb8.ugrid", "fin_tec.dat", "onera_m6_tec.dat", "onera_m6.step",
                     "rocket_engine.step", "nose_cone_avbay.step", "pitzDaily"] {
            let (preview, added) = await Self.peak {
                await PreviewFixtures.render(TestFiles.url(name), size: Self.size, scale: 2)
            }
            #expect(preview.timings.total < 2000, "\(name): \(preview.timings.total) ms")
            #expect(added < 200, "\(name): \(added) MB")
            // nose_cone_avbay.step: OpenCASCADE's parse alone adds ~235 MB (test below).
            #expect(preview.kind != .none || name == "nose_cone_avbay.step", "\(name): \(String(describing: preview.fallback))")
            print("Preview \(name): \(preview.kind), \(preview.timings), \(added) MB")
        }
    }

    /// A STEP whose read alone is about the budget (~235 MB in a fresh process, less after other
    /// files whose freed memory it reuses): the placeholder, stopped during the read, or drawn;
    /// with room for the read, drawn whole at the normal tier.
    @Test(.heavy, .testFiles("nose_cone_avbay.step"))
    func aSTEPDrawsWhenItsReadFits() async throws {
        try await Self.warmUp()
        let url = TestFiles.url("nose_cone_avbay.step")
        let tight = await PreviewFixtures.render(url, size: Self.size, scale: 2)
        #expect(tight.kind == .surface || tight.fallback == .outOfMemory)
        #expect(tight.timings.total < 1000)
        let roomy = await PreviewFixtures.render(url, size: Self.size, scale: 2, budget: PreviewBudget(memoryBytes: 300 << 20))
        #expect(roomy.kind == .surface)
        #expect(roomy.timings.total < 2000)
        #expect(try PreviewPixels(#require(roomy.image)).drawn().count > 20_000)
        print("Preview nose_cone_avbay.step: 200 MB \(tight.timings), 300 MB \(roomy.timings) tier \(roomy.info.cadTier ?? "")")
    }

    /// A 1.5 M-triangle STL needs ~240 MB to read whole: simplified at 200 MB, whole with heavy
    /// previews (300 MB); a volume mesh guessed at ~250 MB: no preview, then drawn.
    @Test(.heavy) func aFileBetweenTheBudgetsNeedsHeavyPreviews() async throws {
        try await Self.warmUp()
        let stl = try TestMeshes.facetedTorusSTL(triangles: 1_500_000)
        let normal = await PreviewFixtures.render(stl, size: Self.size)
        let heavy = await PreviewFixtures.render(stl, size: Self.size, settings: PreviewSettings(allowsHeavyPreviews: true))
        #expect(normal.kind == .decimated && heavy.kind == .surface, "\(normal.kind) \(heavy.kind)")
        let ugrid = try TestMeshes.hexBoxUGRID(cellsPerSide: 230) // 12 M nodes, the cells a sparse hole
        let off = await PreviewFixtures.render(ugrid, size: Self.size)
        let on = await PreviewFixtures.render(ugrid, size: Self.size, settings: PreviewSettings(allowsHeavyPreviews: true))
        #expect(off.kind == .none && off.fallback == .wouldNeedTooMuchMemory)
        #expect(on.kind == .surface, "\(String(describing: on.fallback))")
        print("Preview between the budgets: STL \(normal.timings.total) / \(heavy.timings.total) ms, UGRID \(on.timings.total) ms")
    }
}
