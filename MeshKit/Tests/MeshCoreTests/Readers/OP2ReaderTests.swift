import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Nastran `.op2` results (DESIGN.md §5.16) against the numbers the same runs printed in their
/// `.f06` files (pyNastran's sample models in `TestFiles/Nastran/`).
struct OP2ReaderTests {
    static let plate = "Nastran/plate/plate"
    static let elements = "Nastran/sol_101_elements/"

    /// The model and its results as a case.
    static func load(_ name: String, results: String? = nil) throws -> SimulationCase {
        let bdf = TestFiles.url(name + ".bdf"), op2 = TestFiles.url((results ?? name) + ".op2")
        return try NastranLoader().load(bdf, results: op2, lengthUnit: "in")
    }

    /// Grid `id`'s six values at the case's step `step`, in the basic system.
    static func values(_ simulation: SimulationCase, step: Int, grid id: Int32) throws -> [Float] {
        let nastran = try #require(simulation.mesh.nastran)
        let g = try #require((0..<nastran.gridCount).first { nastran.gridIDs[$0] == id })
        let reader = try #require(simulation.displacements)
        let d = try reader.displacements(at: simulation.timeSteps[step])
        return (0..<6).map { d[g * 6 + $0] }
    }

    static func close(_ a: [Float], _ b: [Double], relative: Double = 1e-5) -> Bool {
        let scale = max(b.map(abs).max() ?? 0, 1e-12)
        return zip(a, b).allSatisfy { abs(Double($0) - $1) <= relative * scale }
    }

    @Test(.testFiles("Nastran/plate/plate.bdf", "Nastran/plate/plate.op2"))
    func staticDisplacementsMatchTheF06() throws {
        let simulation = try Self.load(Self.plate)
        #expect(simulation.deformations.count == 1)
        #expect(simulation.deformations[0].label == "Static · DEFAULT") // the file's subtitle
        #expect(simulation.deformations[0].playback == .ramp)
        #expect(try Self.close(Self.values(simulation, step: 0, grid: 2), [6.224124e-06, 2.957988e-06, 0, 0, 0, 6.779606e-07]))
        #expect(try Self.close(Self.values(simulation, step: 0, grid: 6), [3.683496e-05, 9.305489e-06, 0, 0, 0, 3.944540e-06]))
        #expect(try Self.close(Self.values(simulation, step: 0, grid: 10), [1.696037e-05, 1.670254e-06, 0, 0, 0, 3.249870e-07]))
        // T1, T2, T3, |T| with the file's unit; rotations in radians.
        #expect(simulation.fields.prefix(4).map(\.name) == ["T1", "T2", "T3", "|T|"])
        #expect(simulation.fields[0].unit == "in" && simulation.fields[4].unit == "rad")
    }

    @Test(.testFiles(elements + "mode_solid_shell_bar.bdf", elements + "mode_solid_shell_bar.op2"))
    func modeFrequenciesAndShapesMatchTheF06() throws {
        let simulation = try Self.load(Self.elements + "mode_solid_shell_bar")
        #expect(simulation.deformations.map(\.label) == ["Mode 1 · 71.3 Hz", "Mode 2 · 76 Hz", "Mode 3 · 126 Hz"])
        #expect(simulation.deformations.allSatisfy { $0.playback == .oscillation && $0.isShape })
        let index = try OP2Results(url: TestFiles.url(Self.elements + "mode_solid_shell_bar.op2"))
        let hz = index.sets.compactMap(\.frequency)
        for (found, printed) in zip(hz, [7.126832e+01, 7.595746e+01, 1.257872e+02]) { #expect(abs(found - printed) < 1e-4 * printed) }
        #expect(try Self.close(Self.values(simulation, step: 0, grid: 1),
                               [-2.931720e-01, -5.107800e-01, -1.129750e-01, 2.192765e-01, -7.441864e-02, -2.423957e-01]))
        #expect(try Self.close(Self.values(simulation, step: 1, grid: 5), [-9.248207e-01, 2.397236e-01, 1.455007e-01, 0, 0, 0]))
        // Shapes have no unit.
        #expect(simulation.fields.allSatisfy { $0.name.hasPrefix("Shape ") && $0.unit == "" })
    }

    @Test(.testFiles(elements + "buckling_solid_shell_bar.bdf", elements + "buckling_solid_shell_bar.op2"))
    func bucklingIsTheStaticPreloadThenItsShapes() throws {
        let simulation = try Self.load(Self.elements + "buckling_solid_shell_bar")
        let labels = simulation.deformations.map(\.label)
        #expect(labels.first == "Static · DEFAULT1") // the file keeps the subtitle in capitals
        #expect(labels.dropFirst().allSatisfy { $0.hasPrefix("Buckling ") && $0.contains(" · factor ") })
        #expect(labels[1].hasPrefix("Buckling 1 · factor "))
        #expect(simulation.deformations.dropFirst().allSatisfy { $0.playback == .ramp && $0.isShape })
        // Displacement fields at the static step only, shapes at the buckling steps.
        #expect(simulation.fields.contains { $0.name == "T1" && $0.steps == [0] })
        #expect(simulation.fields.contains { $0.name == "Shape T1" && $0.steps?.contains(0) == false })
    }

    @Test(.testFiles(elements + "transient_solid_shell_bar.bdf", elements + "transient_solid_shell_bar.op2"))
    func aTransientRunIsOneDeformationThroughItsSteps() throws {
        let simulation = try Self.load(Self.elements + "transient_solid_shell_bar")
        let run = try #require(simulation.deformations.first)
        #expect(run.label == "Transient · DEFAULT")
        #expect(run.playback == .sequence && run.steps.count > 10)
        #expect(run.label(atStep: 11) == "Transient · DEFAULT · step 12/\(run.steps.count)")
        let times = run.steps.compactMap { simulation.timeSteps[$0].time }
        #expect(times.count == run.steps.count && zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// Every grid's output system is cylindrical: turned to the basic system, they're the plain model's.
    @Test(.testFiles(elements + "static_solid_shell_bar_global_radial_cd.op2", elements + "static_solid_shell_bar.op2"))
    func aLocalOutputSystemIsTurnedToTheBasicOne() throws {
        let radial = try Self.load(Self.elements + "static_solid_shell_bar_global_radial_cd")
        let plain = try Self.load(Self.elements + "static_solid_shell_bar")
        #expect(radial.mesh.nastran?.outputSystems != nil)
        #expect(try Self.close(Self.values(radial, step: 0, grid: 1), [-1.116251e-03, 1.035899e-04, 7.851645e-04]))
        #expect(try Self.close(Self.values(radial, step: 0, grid: 3), [-1.229546e-03, -3.114698e-05, 1.249150e-03]))
        for grid: Int32 in [2, 4, 5, 9, 13] {
            let a = try Self.values(radial, step: 0, grid: grid), b = try Self.values(plain, step: 0, grid: grid)
            #expect(Self.close(a, b.map(Double.init), relative: 1e-4), "grid \(grid)")
        }
    }

    /// A 2 × 1 plate of two CQUAD4 (grids 1–6) and its results, written with `TestOP2Files`.
    static func synthetic(_ sets: [TestOP2Files.ResultSet], bigEndian: Bool = false, wide: Bool = false) throws -> SimulationCase {
        let bdf = try TestOP2Files.plate(sets, bigEndian: bigEndian, wide: wide)
        return try NastranLoader().load(bdf, results: bdf.deletingPathExtension().appendingPathExtension("op2"), lengthUnit: "mm")
    }

    static let pull = (1...6).map { id in (id: id, values: [0.001 * Double(id), -0.5, 0.25, 0, 0, 0.01]) }

    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func bothByteOrdersAndWordSizesRead(bigEndian: Bool, wide: Bool) throws {
        let simulation = try Self.synthetic([.init(subtitle: "Pull", grids: Self.pull),
                                             .init(analysis: 2, word5: 1, word6: 4 * .pi * .pi * 100, grids: Self.pull)],
                                            bigEndian: bigEndian, wide: wide)
        #expect(simulation.deformations.map(\.label) == ["Static · Pull", "Mode 1 · 10 Hz"])
        #expect(try Self.close(Self.values(simulation, step: 0, grid: 4), [0.004, -0.5, 0.25, 0, 0, 0.01]))
        #expect(try Self.close(Self.values(simulation, step: 1, grid: 6), [0.006, -0.5, 0.25, 0, 0, 0.01]))
    }

    @Test func resultsOfAnotherModelAreRefused() throws {
        let other = (100...105).map { (id: $0, values: [1.0, 0, 0, 0, 0, 0]) }
        #expect(throws: OP2Results.Problem.gridsDontMatch(6)) { try Self.synthetic([.init(grids: other)]) }
        #expect(OP2Results.Problem.gridsDontMatch(6).localizedDescription.contains("don’t match"))
    }

    /// Grids the model hasn't are left out with a warning; grids without results stay in place (NaN).
    @Test func aPartialMatchWarnsAndDrawsOnlyWhatMatches() throws {
        let some = [(id: 1, values: [1.0, 0, 0, 0, 0, 0]), (id: 2, values: [2.0, 0, 0, 0, 0, 0]), (id: 99, values: [9.0, 0, 0, 0, 0, 0])]
        let simulation = try Self.synthetic([.init(grids: some)])
        #expect(simulation.summary?.warnings.contains { $0.contains("1 of 3 grids") } == true)
        #expect(try Self.values(simulation, step: 0, grid: 2)[0] == 2)
        #expect(try Self.values(simulation, step: 0, grid: 3)[0].isNaN)
    }

    @Test(.testFiles(elements + "freq_solid_shell_bar.op2"))
    func complexResultsSayNotSupported() throws {
        #expect(throws: OP2Results.Problem.complexOnly(String(localized: "frequency response"))) {
            try OP2Results(url: TestFiles.url(Self.elements + "freq_solid_shell_bar.op2"))
        }
    }

    @Test(.testFiles("Nastran/plate/plate_formatted.op2"))
    func aFormattedFileSaysNotSupported() throws {
        #expect(throws: OP2Results.Problem.formatted) {
            try OP2Results(url: TestFiles.url("Nastran/plate/plate_formatted.op2"))
        }
        #expect(OP2Results.Problem.formatted.localizedDescription.contains("not supported yet"))
    }

    @Test(.testFiles("Nastran/msc/test_model_cfast.op2"))
    func aFileWithoutDisplacementsSaysSo() throws {
        #expect(throws: OP2Results.Problem.noDisplacements) {
            try OP2Results(url: TestFiles.url("Nastran/msc/test_model_cfast.op2"))
        }
    }

    @Test(.testFiles("Nastran/plate/plate.bdf", "Nastran/plate/plate.op2"))
    func theResultsFileIsFoundNextToTheModel() {
        #expect(NastranResults.detect(model: TestFiles.url(Self.plate + ".bdf"))?.lastPathComponent == "plate.op2")
        #expect(NastranResults.detect(model: TestFiles.url("Nastran/bend/bend_A1_105.bdf")) == nil)
    }

    @Test func caseControlGivesTheSolutionTitlesAndOutput2() {
        let control = NastranCaseControl.parse("""
            ASSIGN OUTPUT2 = 'runs/wing.op2', UNIT = 12
            SOL SESTATIC
            CEND
            TITLE = Wing
            SUBCASE 1
              SUBTITLE = Cruise
            SUBCASE 2
              LABEL = Gust
            BEGIN BULK
            TITLE = not this
            """)
        #expect(control.solution == 101 && control.output2 == "runs/wing.op2")
        #expect(control.titles(ofSubcase: 1) == .init(title: "Wing", subtitle: "Cruise", label: ""))
        #expect(control.titles(ofSubcase: 2).label == "Gust")
        #expect(NastranCaseControl.parse("SOL 144\nCEND").staticName == "Static aeroelastic")
    }
}
