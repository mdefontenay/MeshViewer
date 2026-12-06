import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Meshes that move during a case (DESIGN.md §5.12): which points and parts move, how far at
/// each step, their positions read lazily; static cases read nothing; topology changes fall back.
struct CaseMotionTests {
    /// A 4 × 2 × 2 box whose inlet (x = 0) oscillates in y, the points up to x = 2 following.
    static func movingBox(_ name: String, amplitude: Double = 0.1, topologyChangeAt: String? = nil,
                          processors: Int = 0) throws -> (URL, TestOpenFOAMCases.Options) {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz) = (4, 2, 2)
        o.times = ["0", "0.25", "0.5", "0.75"]
        o.movingAmplitude = amplitude
        o.topologyChangeAt = topologyChangeAt
        o.processors = processors
        return (try TestOpenFOAMCases.write(name, o), o)
    }

    static func detect(_ simulation: SimulationCase) throws -> CaseMotion? {
        try CaseMotion.detect(try #require(simulation.points), steps: simulation.timeSteps, model: simulation.mesh)
    }

    /// The loader path: the points at x 0 and 1 move (18 of 45; one inside the volume), so the
    /// inlet, walls and frontAndBack move and the outlet doesn't; 0.1 at t = 0.25 and 0.75, none
    /// at 0 and 0.5 (sin(π) under the tolerance).
    @Test(arguments: [0, 2]) func openFOAMMovingCase(processors: Int) throws {
        let (url, o) = try Self.movingBox("moving-\(processors)", processors: processors)
        defer { try? FileManager.default.removeItem(at: url) }
        let simulation = try OpenFOAMReader.read(caseURL: url)
        #expect(simulation.model.fields?.points != nil) // carried to the window
        let motion = try #require(try Self.detect(simulation))
        #expect(motion.isMoving && motion.topologyChange == nil)
        #expect(motion.pointCount == (processors == 0 ? 45 : 54)) // processors repeat their shared x = 2 points
        #expect(motion.movingPoints.count == 18 && motion.movingSurfacePointCount == 17)
        let parts = simulation.mesh.parts.map(\.name)
        let moving = Set(motion.movingParts.map { parts[$0] })
        #expect(moving == ["inlet", "walls", "frontAndBack"])
        let inlet = try #require(parts.firstIndex(of: "inlet"))
        #expect(abs(motion.partDisplacement[inlet] - 0.1) < 1e-6)
        let byTime = simulation.timeSteps.map { motion.stepDisplacement[$0.id] ?? -1 }
        #expect(byTime[0] == 0 && byTime[2] == 0)
        #expect(abs(byTime[1] - 0.1) < 1e-9 && abs(byTime[3] - 0.1) < 1e-9)
        #expect(abs(motion.maxDisplacement - 0.1) < 1e-9)

        // Positions read when asked for, of the moving points only, relative to the model's origin.
        #expect(try motion.positions(at: simulation.timeSteps[0]) == nil)
        #expect(motion.keptBytes == motion.movingPoints.byteCount)
        let at = try #require(try motion.positions(at: simulation.timeSteps[1]))
        #expect(at.count == 18 * 3)
        let origin = simulation.mesh.origin
        for k in 0..<18 {
            let x = Double(at[k * 3]) + origin.x, y = Double(at[k * 3 + 1]) + origin.y
            #expect(x < 2)
            let rest = y - o.displacement(x: x, time: 0.25)
            #expect(abs(rest - rest.rounded()) < 1e-5, "point \(k) at y \(y)")
        }
        #expect(motion.keptBytes == motion.movingPoints.byteCount + at.byteCount)
        print("Moving box: kept \(motion.allStepsBytes) B with every step read, a copy per step \(motion.fullCopyBytes) B")
        #expect(motion.allStepsBytes < motion.fullCopyBytes)
    }

    /// A time folder without points has the last earlier one's (OpenFOAM's rule).
    @Test func stepWithoutPointsTakesTheLastOnes() throws {
        let (url, _) = try Self.movingBox("inherit")
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.removeItem(at: url.appending(path: "0.75/polyMesh"))
        let simulation = try OpenFOAMReader.read(caseURL: url)
        let motion = try #require(try Self.detect(simulation))
        #expect(abs((motion.stepDisplacement[3] ?? 0) - 0) < 1e-9) // 0.5's points: at rest
        try FileManager.default.removeItem(at: url.appending(path: "0.5/polyMesh"))
        let again = try #require(try Self.detect(try OpenFOAMReader.read(caseURL: url)))
        #expect(abs((again.stepDisplacement[2] ?? 0) - 0.1) < 1e-9 && abs((again.stepDisplacement[3] ?? 0) - 0.1) < 1e-9)
    }

    /// Static: no time folder has points, nothing is read; points written unchanged: nothing moves.
    @Test func staticCases() throws {
        var o = TestOpenFOAMCases.Options()
        o.times = ["0", "0.5"]
        let url = try TestOpenFOAMCases.write("static", o)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try Self.detect(try OpenFOAMReader.read(caseURL: url)) == nil)

        let (same, _) = try Self.movingBox("unchanged", amplitude: 0)
        defer { try? FileManager.default.removeItem(at: same) }
        let motion = try #require(try Self.detect(try OpenFOAMReader.read(caseURL: same)))
        #expect(!motion.isMoving && motion.movingPoints.count == 0 && motion.movingParts.isEmpty)
        #expect(motion.maxDisplacement == 0)
    }

    /// Another number of points at a step: shown static, the step named.
    @Test func openFOAMTopologyChange() throws {
        let (url, _) = try Self.movingBox("topology", topologyChangeAt: "0.5")
        defer { try? FileManager.default.removeItem(at: url) }
        let motion = try #require(try Self.detect(try OpenFOAMReader.read(caseURL: url)))
        #expect(motion.topologyChange == "0.5")
        #expect(!motion.isMoving && motion.movingParts.isEmpty && motion.movingPoints.count == 0)
        #expect(try motion.positions(at: TimeStep(id: 1, time: 0.25, location: url)) == nil)
    }

    /// A Tecplot sequence: each file's coordinates. Zone "front" moves (its x = 0 side and the
    /// points behind it, one inside), "back" doesn't.
    @Test func tecplotSequence() throws {
        let folder = try TestFrames.folder("moving")
        defer { try? FileManager.default.removeItem(at: folder) }
        let times = [0, 0.25, 0.5, 0.75]
        var list = FrameList()
        list.add(try times.enumerated().map { try TestFrames.writeBricks("flow_\($0.offset).dat", in: folder, time: $0.element, amplitude: 0.1) })
        let simulation = try FileSequence.load(list, folder: folder, open: FileSequenceTests.open)
        let motion = try #require(try Self.detect(simulation))
        #expect(motion.isMoving && motion.pointCount == 54)
        #expect(motion.movingPoints.count == 18 && motion.movingSurfacePointCount == 17)
        let parts = simulation.mesh.parts.map(\.name)
        #expect(motion.movingParts.map { parts[$0] } == ["front"])
        let byStep = simulation.timeSteps.map { motion.stepDisplacement[$0.id] ?? -1 }
        #expect(byStep[0] == 0 && byStep[2] == 0 && abs(byStep[1] - 0.1) < 1e-6 && abs(byStep[3] - 0.1) < 1e-6)
        #expect(try motion.positions(at: simulation.timeSteps[3])?.count == 18 * 3)

        // A file with another number of nodes: a topology change, named.
        try TestFrames.writeBricks("flow_2.dat", in: folder, time: 0.5, amplitude: 0.1, extraNode: true)
        let changed = try #require(try Self.detect(try FileSequence.load(list, folder: folder, open: FileSequenceTests.open)))
        #expect(changed.topologyChange == "flow_2.dat" && !changed.isMoving)
    }

    /// pitzDaily: static (no points in its 601 time folders), found by names only.
    @Test(.testFiles("pitzDaily")) func pitzDailyIsStatic() throws {
        let simulation = try OpenFOAMReader.read(caseURL: TestFiles.url("pitzDaily"))
        let start = ContinuousClock.now
        #expect(try Self.detect(simulation) == nil)
        print("pitzDaily: static, found in \((ContinuousClock.now - start) / .milliseconds(1)) ms (601 time folders looked at)")
    }

    /// A 216 k-point binary case, 10 moving steps: detection time and memory against a copy per step.
    @Test(.speed) func bigMovingCase() throws {
        var o = TestOpenFOAMCases.Options()
        (o.nx, o.ny, o.nz, o.binary) = (60, 60, 60, true)
        o.times = (0...10).map { String(Double($0) / 40) }
        o.movingAmplitude = 0.1
        let url = try TestOpenFOAMCases.write("moving-big", o)
        defer { try? FileManager.default.removeItem(at: url) }
        let simulation = try OpenFOAMReader.read(caseURL: url)
        let before = ProcessMeasure.footprint()
        let start = ContinuousClock.now
        let motion = try #require(try Self.detect(simulation))
        let ms = (ContinuousClock.now - start) / .milliseconds(1)
        let (_, peak) = ProcessMeasure.footprint()
        let read = ContinuousClock.now
        for step in simulation.timeSteps { _ = try motion.positions(at: step) }
        let readMs = (ContinuousClock.now - read) / .milliseconds(1)
        #expect(motion.movingPoints.count == 2 * 61 * 61)
        print("""
            Moving 60³ case: \(motion.pointCount) points, \(motion.movingPoints.count) move, \(motion.movingStepCount) steps; \
            detected in \(String(format: "%.1f", ms)) ms (peak +\((peak - before.now) / 1_000_000) MB); every step's positions \
            read in \(String(format: "%.1f", readMs)) ms; kept \(motion.keptBytes / 1000) kB vs a copy per step \(motion.fullCopyBytes / 1000) kB
            """)
    }
}
