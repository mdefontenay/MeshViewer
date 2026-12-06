import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// Files chosen by hand (DESIGN.md §5.11): what the sheet learns of each file before it opens,
/// and the case they make: one frame per file, on the first file's mesh.
struct FileSequenceTests {
    static let open: FileSequence.Opener = { try MeshFileReader.read($0, name: $0.deletingPathExtension().lastPathComponent) }

    /// A file's time and mesh from its layout; other formats and bad files say why they can't be frames.
    @Test func frameInfo() throws {
        let folder = try TestFrames.folder("info")
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try TestFrames.write("a.dat", in: folder, frame: 0, time: 0.25)
        let b = try TestFrames.write("b.dat", in: folder, frame: 1, time: nil)
        let other = try TestFrames.write("other.dat", in: folder, frame: 2, time: 1, square: false)
        let meshOnly = try TestFrames.write("mesh.dat", in: folder, frame: 0, time: nil, variables: "X Y Z")
        let stl = try TestBoxes.stl([TestBoxes.unit])
        let bad = folder.appending(path: "bad.dat")
        try "VARIABLES = X Y Z\nZONE N=4, E=2, F=FEPOINT, ET=TRIANGLE\n0 0 0\n".write(to: bad, atomically: true, encoding: .utf8)

        let info = FrameInfo.read(a)
        #expect(info.time == 0.25 && info.hasResults && info.problem == nil)
        #expect(FrameInfo.read(b).time == nil)
        #expect(FrameInfo.read(b).meshSignature == info.meshSignature)
        #expect(FrameInfo.read(other).meshSignature != info.meshSignature)
        #expect(!FrameInfo.read(meshOnly).hasResults)
        #expect(!FrameInfo.read(stl).hasResults && FrameInfo.read(stl).problem != nil)
        #expect(FrameInfo.read(bad).problem != nil)
    }

    /// The case: the first file with results is the mesh; each frame reads its own file, in the list's order.
    @Test func caseOfChosenFiles() throws {
        let folder = try TestFrames.folder("case")
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = try (0..<4).map { try TestFrames.write("flow_\($0 * 5).dat", in: folder, frame: $0, time: Double($0)) }
        let meshOnly = try TestFrames.write("grid.dat", in: folder, frame: 0, time: nil, variables: "X Y Z")
        var list = FrameList()
        list.add([meshOnly] + urls)
        list.reverse() // flow_15, flow_10, flow_5, flow_0, grid
        let simulation = try FileSequence.load(list, folder: folder, open: Self.open)
        #expect(simulation.fields.map(\.name) == ["P"])
        let model = simulation.model
        let fields = try #require(model.fields)
        #expect(fields.stepCount == 5 && fields.shownStep == 4)
        // No time read into the list here: start + place × step.
        #expect((0..<5).map(fields.time(ofStep:)) == [0, 1, 2, 3, 4])
        let node = 2
        let values = try (0..<4).map { try fields.data(variable: 0, step: $0, model: model).values[node] }
        // frame × 10 + file node (the drawn node's, the same in every file): frames 3, 2, 1, 0.
        #expect(values.map { $0 - values[3] } == [30, 20, 10, 0])
        // The mesh-only file: its frame has the field missing.
        #expect(try fields.data(variable: 0, step: 4, model: model).missingCount == model.nodeCount)
    }

    /// A file on another mesh: its frame says so by name; the others still read.
    @Test func otherMeshIsNamed() throws {
        let folder = try TestFrames.folder("other")
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try TestFrames.write("a.dat", in: folder, frame: 0, time: nil)
        let b = try TestFrames.write("b.dat", in: folder, frame: 1, time: nil, square: false)
        var list = FrameList()
        list.add([a, b])
        let model = try FileSequence.load(list, folder: folder, open: Self.open).model
        let fields = try #require(model.fields)
        #expect(throws: MeshReadError.frameMeshDiffers("b.dat")) { try fields.data(variable: 0, step: 1, model: model) }
        #expect(try fields.data(variable: 0, step: 0, model: model).missingCount == 0)
    }

    @Test func noResults() throws {
        let folder = try TestFrames.folder("none")
        defer { try? FileManager.default.removeItem(at: folder) }
        var list = FrameList()
        list.add([try TestFrames.write("grid.dat", in: folder, frame: 0, time: nil, variables: "X Y Z")])
        #expect(throws: MeshReadError.noFrames) { try FileSequence.load(list, folder: folder, open: Self.open) }
    }
}
