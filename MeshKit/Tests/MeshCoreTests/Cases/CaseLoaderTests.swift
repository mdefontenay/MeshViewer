import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Case loaders (DESIGN.md §5.11): which one takes a folder, and the uniform case every loader
/// gives, through a second tiny solver written with the public API only.
struct CaseLoaderTests {
    /// OpenFOAM's folders (serial, decomposed, a `.foam` file in them) are OpenFOAM's; the tiny
    /// solver's are its; a folder of neither is no one's (its files are chosen by hand).
    @Test func loaderSelection() throws {
        let foam = try TestOpenFOAMCases.write("loader-serial", TestOpenFOAMCases.Options())
        defer { try? FileManager.default.removeItem(at: foam) }
        var o = TestOpenFOAMCases.Options()
        o.processors = 2
        let decomposed = try TestOpenFOAMCases.write("loader-decomposed", o)
        defer { try? FileManager.default.removeItem(at: decomposed) }
        let tiny = try TinyCaseLoader.write("selection")
        defer { try? FileManager.default.removeItem(at: tiny) }
        let empty = try TestFrames.folder("loader-empty")
        defer { try? FileManager.default.removeItem(at: empty) }
        let dotFoam = foam.appending(path: "case.foam")
        FileManager.default.createFile(atPath: dotFoam.path, contents: Data())

        #expect(CaseLoaders.loader(for: foam)?.solverName == "OpenFOAM")
        #expect(CaseLoaders.loader(for: decomposed)?.solverName == "OpenFOAM")
        #expect(CaseLoaders.loader(for: dotFoam)?.solverName == "OpenFOAM")
        #expect(CaseLoaders.loader(for: empty) == nil)
        #expect(CaseLoaders.loader(for: tiny) == nil) // not registered in the app
        #expect(CaseLoaders.loader(named: "OpenFOAM") != nil)

        // With the tiny solver registered after OpenFOAM: each takes its own folders, in order.
        let loaders: [any CaseLoader] = [OpenFOAMLoader(), TinyCaseLoader()]
        #expect(CaseLoaders.loader(for: tiny, among: loaders)?.solverName == "Tiny")
        #expect(CaseLoaders.loader(for: foam, among: loaders)?.solverName == "OpenFOAM")
        #expect(CaseLoaders.loader(for: empty, among: loaders) == nil)
        // A folder both recognize: the first registered wins.
        FileManager.default.createFile(atPath: foam.appending(path: TinyCaseLoader.marker).path, contents: Data())
        #expect(CaseLoaders.loader(for: foam, among: loaders)?.solverName == "OpenFOAM")
        #expect(CaseLoaders.loader(for: foam, among: Array(loaders.reversed()))?.solverName == "Tiny")

        // MeshFormat: every folder is a case, read by the loaders.
        #expect(MeshFormat(path: empty.path) == .simulationCase)
        #expect(MeshFormat(fileExtension: "foam") == .simulationCase)
        #expect(throws: MeshReadError.notACase) { try MeshFileReader.read(empty, contentType: .folder) }
    }

    /// The uniform interface: fields, steps in order with their times, lazy reads by step id, and a
    /// new order that keeps what was read.
    @Test func uniformInterface() throws {
        let reads = ReadCounter()
        let loader = TinyCaseLoader(stepCount: 4, reads: reads)
        let folder = try TinyCaseLoader.write("uniform")
        defer { try? FileManager.default.removeItem(at: folder) }
        let simulation = try loader.load(folder)
        let model = simulation.model
        let fields = try #require(model.fields)
        #expect(reads.count == 0) // nothing read at open
        #expect(fields.variableNames == ["p", "q"])
        #expect(fields.contourVariables == [0, 1])
        #expect(fields.location(of: 0) == .nodes && fields.location(of: 1) == .triangles)
        #expect(fields.stepCount == 4 && fields.shownStep == 3 && fields.lastStep == 3)
        #expect((0..<4).map(fields.time(ofStep:)) == [0, 0.1, 0.2, 0.3])

        for step in 0..<4 {
            let p = try fields.data(variable: 0, step: step, model: model)
            #expect(p.values[5] == TinyCaseLoader.p(step: step, node: 5))
            #expect(try fields.data(variable: 1, step: step, model: model).values[0] == TinyCaseLoader.q(step: step))
        }
        #expect(reads.all == [0, 0, 1, 1, 2, 2, 3, 3])
        #expect(try fields.data(variable: 0, model: model).values[0] == TinyCaseLoader.p(step: 3, node: 0)) // shown: kept

        // Reversed, without the old step 1: place 0 is step 3, read before, not again.
        var list = FrameList(steps: fields.steps, solver: loader.solverName)
        list.reverse()
        list.remove(atOffsets: [2])
        fields.setSteps(list.steps)
        #expect(fields.stepCount == 3)
        #expect((0..<3).map(fields.time(ofStep:)) == [0.3, 0.2, 0])
        #expect(try fields.data(variable: 0, step: 0, model: model).values[1] == TinyCaseLoader.p(step: 3, node: 1))
        #expect(try fields.data(variable: 0, step: 2, model: model).values[1] == TinyCaseLoader.p(step: 0, node: 1))
        #expect(reads.count == 8)
        #expect(fields.shownStep == 0) // the shown step (3) is followed to its new place
        #expect(fields.cachedData(variable: 1, step: 1)?.values[0] == TinyCaseLoader.q(step: 2))
        // Probes: no sampling, the step read whole, not kept.
        #expect(try fields.samples(variable: 0, step: 1, elements: [2, 0], model: model) == [TinyCaseLoader.p(step: 2, node: 2), TinyCaseLoader.p(step: 2, node: 0)])
        #expect(fields.step(5) == nil)
        #expect(throws: MeshReadError.fieldUnavailable) { try fields.data(variable: 0, step: 5, model: model) }
    }

    /// OpenFOAM through the loader: the case's steps are its time folders, numbered in time order.
    @Test func openFOAMIsALoader() throws {
        var o = TestOpenFOAMCases.Options()
        o.times = ["0", "0.5", "1"]
        let url = try TestOpenFOAMCases.write("loader-steps", o)
        defer { try? FileManager.default.removeItem(at: url) }
        let simulation = try OpenFOAMLoader().load(url)
        #expect(simulation.solverName == "OpenFOAM")
        #expect(simulation.timeSteps.map(\.id) == [0, 1, 2])
        #expect(simulation.timeSteps.map(\.time) == [0, 0.5, 1])
        #expect(simulation.timeSteps.map(\.location.lastPathComponent) == ["0", "0.5", "1"])
        #expect(simulation.shownStep == 2)
        #expect(!simulation.fields.isEmpty)
    }
}
