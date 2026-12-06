import Foundation
import MeshCore
import MeshRender
import MeshTestSupport
import simd
import Testing
@testable import MeshUI

/// A deforming case in the window (DESIGN.md §5.16, §5.17): positions = open + amplification ×
/// scale × displacement, Max and True Scale, the three ways of playing, the contour's step and
/// pulse, Show Undeformed, remembered per file; a `.bdf` without results is as before.
@MainActor @Suite(.serialized)
struct DeformationPlayerTests {
    static let pull = (1...6).map { id in (id: id, values: [0.001 * Double(id), -0.5, 0.25, 0, 0, 0.01]) }
    static let wave = (1...6).map { id in (id: id, values: [0, 0, id % 3 == 0 ? 1.0 : 0.2, 0, 0, 0]) }

    @MainActor final class Fixture {
        let window: WindowModel
        let renderer: MeshRenderer
        let model: MeshModel
        let open: [Float]
        let simulation: SimulationCase

        init(_ sets: [TestOP2Files.ResultSet], filePath: String? = nil) throws {
            let bdf = try TestOP2Files.plate(sets)
            simulation = try NastranLoader().load(bdf, results: bdf.deletingPathExtension().appendingPathExtension("op2"), lengthUnit: "m")
            let context = try #require(RenderContext.shared)
            renderer = MeshRenderer(context: context)
            window = WindowModel(viewport: ViewportController(renderer: nil))
            window.contour.renderer = renderer
            let undo = UndoManager()
            undo.groupsByEvent = false
            window.undoManager = undo
            model = simulation.model
            open = model.positions.array
            let mesh = try GPUMesh(model: model, context: context)
            renderer.show(mesh)
            window.load(mesh, filePath: filePath)
        }

        var deformation: DeformationController { window.deformation }

        /// One Undo step (the test's undo manager doesn't group by event).
        func step(_ body: () -> Void) {
            guard let undo = window.undoManager else { return body() }
            undo.beginUndoGrouping()
            body()
            undo.endUndoGrouping()
        }

        /// Waits until the deformation's largest displacement is read and the geometry written.
        func settle() async throws {
            for _ in 0..<400 where deformation.amplification == nil || renderer.hasPendingGeometry {
                try await Task.sleep(for: .milliseconds(5))
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        /// The largest distance of any node from open + k × its grid's translation.
        func error(factor k: Double, _ grids: [(id: Int, values: [Double])]) throws -> Double {
            let nastran = try #require(model.nastran)
            var worst = 0.0
            for n in 0..<model.nodeCount {
                let g = Int(nastran.nodeGrids[n]), id = Int(nastran.gridIDs[g])
                let t = try #require(grids.first { $0.id == id }).values
                for a in 0..<3 {
                    let expected = Double(open[n * 3 + a]) + k * t[a]
                    worst = max(worst, abs(Double(model.positions[n * 3 + a]) - expected))
                }
            }
            return worst
        }
    }

    @Test func maxSetsTheAmplificationAndTheGeometryFollows() async throws {
        let f = try Fixture([.init(subtitle: "Pull", grids: Self.pull)])
        try await f.settle()
        let d = f.deformation
        #expect(d.isActive && d.label == "Static · Pull")
        let largest = simd_length(SIMD3(0.006, -0.5, 0.25))
        let size = simd_length(f.model.bounds.size)
        #expect(abs(d.maxDisplacement - 0.075 * size) < 1e-12) // the default: 7.5 % of the model
        let k = try #require(d.amplification)
        #expect(abs(k - d.maxDisplacement / largest) < 1e-5)
        #expect(try f.error(factor: k, Self.pull) < 1e-5)
        // The box the helpers use grows by Max, once.
        #expect(f.renderer.motionReach == d.maxDisplacement)

        f.step { d.setMax(0) }
        try await f.settle()
        #expect(try f.error(factor: 0, Self.pull) == 0) // 0: the undeformed shape
        f.step { d.trueScale() }
        try await f.settle()
        #expect(abs((d.amplification ?? 0) - 1) < 1e-5)
        #expect(try f.error(factor: 1, Self.pull) < 1e-5)
        f.window.undoManager?.undo()
        try await f.settle()
        #expect(d.maxDisplacement == 0)
    }

    /// A ramp scales with the slider; a mode's shape follows cos 2πf; a run shows its steps' own.
    @Test func theThreeWaysOfPlaying() async throws {
        let f = try Fixture([.init(subtitle: "Pull", grids: Self.pull),
                             .init(analysis: 2, word5: 1, word6: 4 * .pi * .pi * 100, grids: Self.wave),
                             .init(analysis: 6, word5: 0.1, grids: Self.pull), .init(analysis: 6, word5: 0.2, grids: Self.wave)])
        let d = f.deformation
        #expect(d.deformations.map(\.label) == ["Static · Pull", "Mode 1 · 10 Hz", "Transient · Pull"])
        try await f.settle()
        f.step { d.setMax(1) }
        d.setFraction(0.5)
        try await f.settle()
        let k0 = try #require(d.amplification)
        #expect(try f.error(factor: 0.5 * k0, Self.pull) < 1e-5)

        f.step { d.select(1) }
        try await f.settle()
        let k1 = try #require(d.amplification)
        #expect(abs(k1 - 1) < 1e-6) // Max 1, largest 1
        d.setFraction(0.5) // half a cycle: the shape upside down
        try await f.settle()
        #expect(try f.error(factor: -k1, Self.wave) < 1e-5)

        f.step { d.select(2) }
        try await f.settle()
        d.setFraction(0)
        try await f.settle()
        #expect(d.label == "Transient · Pull · step 1/2")
        let k2 = try #require(d.amplification)
        #expect(try f.error(factor: k2, Self.pull) < 1e-5)
        d.setFraction(1)
        try await f.settle()
        #expect(d.label == "Transient · Pull · step 2/2")
        #expect(try f.error(factor: k2, Self.wave) < 1e-5)
        // The contours show the run's step.
        #expect(f.window.contour.deformationStep == 3 && f.window.contour.deformationAnimates)

        // Playing moves through it, then stops where it is.
        d.setSeconds(0.5)
        d.play()
        try await Task.sleep(for: .milliseconds(300))
        #expect(d.isPlaying)
        d.pause()
        #expect(!d.isPlaying)
        #expect(f.window.contour.showsPlayer == false) // its own player, not the time steps'
    }

    /// A mode's colors pulse on a fixed range: components by cos 2πf, magnitudes by its size.
    @Test func contourColorsFollowThePhase() async throws {
        let f = try Fixture([.init(analysis: 2, word5: 1, word6: 100, grids: Self.wave)])
        try await f.settle()
        let contour = f.window.contour
        f.step { contour.add() }
        let id = try #require(contour.selected?.id)
        let fields = try #require(f.model.fields)
        let t3 = try #require(fields.variableNames.firstIndex(of: "Shape T3"))
        let magnitude = try #require(fields.variableNames.firstIndex(of: "Shape |T|"))
        f.step { contour.setVariable(id, t3) }
        f.deformation.setFraction(0.5)
        try await f.settle()
        #expect(f.renderer.contourValueScale == -1)
        f.step { contour.setVariable(id, magnitude) }
        f.deformation.setFraction(0.4)
        try await f.settle()
        #expect(abs(Double(f.renderer.contourValueScale) - abs(cos(2 * .pi * 0.4))) < 1e-6)
    }

    @Test func showUndeformedAndSettingsRememberedPerFile() async throws {
        let path = "/tmp/DeformationPlayerTests-\(UUID().uuidString).bdf"
        defer { ViewerSettings.resetFile(path) }
        let f = try Fixture([.init(grids: Self.pull)], filePath: path)
        try await f.settle()
        f.step { f.deformation.setShowsUndeformed(true) }
        #expect(f.renderer.showsUndeformed)
        f.step { f.deformation.setMax(0.25) }
        f.deformation.setSeconds(4)
        let again = try Fixture([.init(grids: Self.pull)], filePath: path)
        try await again.settle()
        #expect(again.deformation.maxDisplacement == 0.25 && again.deformation.seconds == 4 && again.deformation.showsUndeformed)
        #expect(again.renderer.showsUndeformed)
    }

    /// A `.bdf` alone: no deformation, no player, the unit asked as before.
    @Test(.testFiles("Nastran/plate/plate.bdf")) func aModelWithoutResultsIsAsBefore() throws {
        let context = try #require(RenderContext.shared)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        let model = try MeshFileReader.read(TestFiles.url("Nastran/plate/plate.bdf"))
        let path = "/tmp/DeformationPlayerTests-\(UUID().uuidString).bdf"
        window.load(try GPUMesh(model: model, context: context), filePath: path)
        #expect(!window.deformation.isActive && model.fields == nil)
        #expect(window.contour.deformationStep == nil && !window.contour.showsPlayer)
        #expect(window.asksFileUnit && window.isNastran)
    }

    /// Playing wingbox (2.7 K grids) and test_model_cfast at 60 fps: the frames written per second.
    @Test(.speed, .testFiles("Nastran/wingbox/wingbox_stitched_together-000.bdf",
                             "Nastran/wingbox/wingbox_stitched_together-000.op2"))
    func playbackSpeed() async throws {
        let bdf = TestFiles.url("Nastran/wingbox/wingbox_stitched_together-000.bdf")
        let op2 = TestFiles.url("Nastran/wingbox/wingbox_stitched_together-000.op2")
        let reader = NastranLoader()
        _ = try reader.load(bdf, results: op2, lengthUnit: "in") // warm
        var opens: [Double] = [], indexes: [Double] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let model = try MeshFileReader.read(bdf)
            let read = ContinuousClock.now
            _ = try NastranResults.load(model: model, modelURL: bdf, results: op2, lengthUnit: "in")
            opens.append((ContinuousClock.now - start) / .microseconds(1))
            indexes.append((ContinuousClock.now - read) / .microseconds(1))
        }
        let simulation = try reader.load(bdf, results: op2, lengthUnit: "in")
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        let window = WindowModel(viewport: ViewportController(renderer: nil))
        window.contour.renderer = renderer
        let mesh = try GPUMesh(model: simulation.model, context: context)
        renderer.show(mesh)
        window.load(mesh, filePath: nil)
        let d = window.deformation
        for _ in 0..<400 where d.amplification == nil { try await Task.sleep(for: .milliseconds(5)) }
        let first = ContinuousClock.now
        let step = try #require(simulation.timeSteps.first)
        _ = try #require(simulation.displacements).displacements(at: step)
        let setRead = (ContinuousClock.now - first) / .microseconds(1)
        window.contour.add()
        let id = try #require(window.contour.selected?.id)
        window.contour.setVariable(id, try #require(simulation.fields.firstIndex { $0.name == "|T|" }))
        d.setSeconds(1)
        d.play()
        try await Task.sleep(for: .seconds(3))
        let rate = d.measuredFrameRate ?? 0
        d.pause()
        opens.sort(); indexes.sort()
        print("NASTRAN RESULTS wingbox: \(simulation.mesh.nastran?.gridCount ?? 0) grids, \(simulation.deformations.count) deformation(s); open with results \(String(format: "%.2f", opens[2] / 1000)) ms median (results index \(String(format: "%.2f", indexes[2] / 1000)) ms), a set read \(String(format: "%.2f", setRead / 1000)) ms; playing at \(String(format: "%.1f", rate)) fps")
        #expect(rate > 50)

        // test_model_cfast: its .op2 has stresses and forces but no displacements (said, the model opens alone).
        let cfast = TestFiles.url("Nastran/msc/test_model_cfast.bdf"), cfastResults = TestFiles.url("Nastran/msc/test_model_cfast.op2")
        guard TestFiles.exists("Nastran/msc/test_model_cfast.op2") else { return }
        var cfastTimes: [Double] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let model = try MeshFileReader.read(cfast)
            #expect(throws: OP2Results.Problem.noDisplacements) {
                try NastranResults.load(model: model, modelURL: cfast, results: cfastResults, lengthUnit: "mm")
            }
            cfastTimes.append((ContinuousClock.now - start) / .microseconds(1))
        }
        cfastTimes.sort()
        print("NASTRAN RESULTS test_model_cfast: open with its .op2 (3.4 MB, no displacements) \(String(format: "%.2f", cfastTimes[2] / 1000)) ms median")
    }
}
