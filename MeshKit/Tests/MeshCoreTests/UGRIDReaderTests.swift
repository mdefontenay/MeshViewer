import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

struct UGRIDReaderTests {
    /// The unit cube: 4 side quads (tags 1, 2, 1, 2), top and bottom as 2 triangles each (tag 3),
    /// and one hexahedron that the reader must skip.
    static func cubeUGRID(bigEndian: Bool, double: Bool, tags: [Int32] = [1, 2, 1, 2, 3, 3, 3, 3],
                          hexes: Int = 1) -> Data {
        var data = Data()
        func int(_ v: Int) { data.append(Int32(v), bigEndian: bigEndian) }
        let triangles = [[1, 3, 2], [1, 4, 3], [5, 6, 7], [5, 7, 8]]
        let quads = [[1, 2, 6, 5], [2, 3, 7, 6], [3, 4, 8, 7], [4, 1, 5, 8]]
        for v in [8, triangles.count, quads.count, 0, 0, 0, hexes] { int(v) }
        for p in Fixtures.cubeCorners {
            for c in 0..<3 {
                if double { data.append(p[c].bitPattern, bigEndian: bigEndian) }
                else { data.append(Float(p[c]).bitPattern, bigEndian: bigEndian) }
            }
        }
        for t in triangles { for n in t { int(n) } }
        for q in quads { for n in q { int(n) } }
        // Tags: triangles first, then quads.
        for tag in tags { int(Int(tag)) }
        for _ in 0..<hexes { for n in 1...8 { int(n) } }
        return data
    }

    static let names = ["lb8": (false, true), "b8": (true, true), "lb4": (false, false), "b4": (true, false)]

    @Test(arguments: ["lb8", "b8", "lb4", "b4"])
    func variants(_ kind: String) throws {
        let (big, double) = Self.names[kind]!
        // Tags are per face in file order: 4 triangles, then 4 quads.
        let url = try Fixtures.write("cube-\(kind).\(kind).ugrid", Self.cubeUGRID(bigEndian: big, double: double, tags: [3, 3, 3, 3, 1, 2, 1, 2]))
        let model = try MeshFileReader.read(url)
        #expect(model.triangleCount == 12)
        #expect(model.nodeCount == 8)
        #expect(model.parts.map(\.name) == ["Boundary 1", "Boundary 2", "Boundary 3"])
        #expect(model.parts.map(\.triangleCount) == [4, 4, 4])
        #expect(model.volumeInfo == VolumeMeshInfo(formatName: "UGRID", nodeCount: 8, cellCount: 1, boundaryFaceCount: 8))
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(repeating: 1)))
        // One run per part: the triangles of a tag are together although the faces alternate.
        #expect(model.triangleRuns.map(\.count) == [4, 4, 4])
    }

    @Test func plainExtensionIsWorkedOutFromHeader() throws {
        for (kind, (big, double)) in Self.names {
            let url = try Fixtures.write("plain-\(kind).ugrid", Self.cubeUGRID(bigEndian: big, double: double))
            let model = try MeshFileReader.read(url)
            #expect(model.triangleCount == 12, "\(kind)")
            #expect(model.fileBounds.max == SIMD3(repeating: 1), "\(kind)")
        }
    }

    @Test func namesComeFromMapbc() throws {
        let url = try Fixtures.write("wing.lb8.ugrid", Self.cubeUGRID(bigEndian: false, double: true, tags: [3, 3, 3, 3, 1, 2, 1, 2]))
        _ = try Fixtures.write("wing.mapbc", "3\n1 4000 Wall\n2 5005 Far Field\n3 3000\n")
        let model = try MeshFileReader.read(url)
        // A boundary without a name in the file is still "Boundary N".
        #expect(model.parts.map(\.name) == ["Wall", "Far Field", "Boundary 3"])
    }

    @Test func noMapbcGivesNumberedBoundaries() throws {
        let url = try Fixtures.write("lonely.lb8.ugrid", Self.cubeUGRID(bigEndian: false, double: true))
        let model = try MeshFileReader.read(url)
        #expect(model.parts.map(\.name) == ["Boundary 1", "Boundary 2", "Boundary 3"])
    }

    @Test func tagsKeepTheirNumbers() throws {
        let url = try Fixtures.write("gaps.lb8.ugrid", Self.cubeUGRID(bigEndian: false, double: true, tags: [7, 7, 7, 7, 3, 3, 3, 3]))
        let model = try MeshFileReader.read(url)
        #expect(model.parts.map(\.name) == ["Boundary 3", "Boundary 7"])
    }

    @Test func mapbcParsing() {
        #expect(UGRIDReader.parseMapbc("2\n1 3000 inlet\n2 4000 my wall\n") == [1: "inlet", 2: "my wall"])
        #expect(UGRIDReader.parseMapbc("garbage\n") == [:])
    }

    // MARK: Broken files

    @Test func truncatedFileIsReported() throws {
        let data = Self.cubeUGRID(bigEndian: false, double: true)
        let cut = try Fixtures.write("cut.lb8.ugrid", data.prefix(200))
        #expect(throws: MeshReadError.self) { try MeshFileReader.read(cut) }
        // Cut inside the cells: the boundary is intact, but the file is damaged all the same.
        let short = try Fixtures.write("short.lb8.ugrid", data.dropLast(8))
        #expect(throws: MeshReadError.incompleteFile(expectedBytes: data.count, actualBytes: data.count - 8)) {
            try MeshFileReader.read(short)
        }
    }

    @Test func wrongExtensionIsABadHeader() throws {
        // Written big-endian, named little-endian: the counts are nonsense.
        let url = try Fixtures.write("wrong.lb8.ugrid", Self.cubeUGRID(bigEndian: true, double: true))
        #expect(throws: MeshReadError.self) { try MeshFileReader.read(url) }
        let junk = try Fixtures.write("junk.ugrid", Data(repeating: 0x7f, count: 400))
        #expect(throws: MeshReadError.self) { try MeshFileReader.read(junk) }
    }

    @Test func nodeNumberOutOfRange() throws {
        var data = Self.cubeUGRID(bigEndian: false, double: true)
        // The first triangle's first node, after the header and 8 nodes of 3 Float64.
        let offset = 28 + 8 * 24
        data.replaceSubrange(offset..<offset + 4, with: [99, 0, 0, 0])
        let url = try Fixtures.write("badnode.lb8.ugrid", data)
        #expect(throws: MeshReadError.vertexIndexOutOfRange(index: 99, vertexCount: 8)) { try MeshFileReader.read(url) }
    }

    @Test func emptyFile() throws {
        let url = try Fixtures.write("empty.lb8.ugrid", Data())
        #expect(throws: MeshReadError.self) { try MeshFileReader.read(url) }
    }

    // MARK: Speed

    /// The author's own file (TestFiles/ at the repository root), when it's there.
    @Test func finFromTestFiles() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "TestFiles/fin.lb8.ugrid")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let start = ContinuousClock.now
        let model = try MeshFileReader.read(url)
        print("fin.lb8.ugrid: \(model.triangleCount) triangles, \(model.parts.count) parts, \(model.volumeInfo?.cellCount ?? 0) cells in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
        #expect(model.volumeInfo?.cellCount == 1_153_101 + 219_330)
        #expect(model.triangleCount == 32_692 + 2 * 1_770)
    }

    /// 10 M hexahedra: the boundaries are shown in under 1 s (the volume cells aren't read).
    @Test(.speed) func tenMillionCells() throws {
        let url = try TestMeshes.hexBoxUGRID(cellsPerSide: 216)
        var best = Double.infinity
        var model: MeshModel?
        for _ in 0..<3 {
            model = nil
            let start = ContinuousClock.now
            model = try MeshFileReader.read(url)
            let elapsed = ContinuousClock.now - start
            best = min(best, Double(elapsed.components.attoseconds) / 1e18 + Double(elapsed.components.seconds))
        }
        let m = try #require(model)
        #expect(m.volumeInfo?.cellCount == 216 * 216 * 216)
        #expect(m.parts.count == 6)
        #expect(m.triangleCount == 6 * 216 * 216 * 2)
        print("UGRID \(m.volumeInfo?.cellCount ?? 0) cells (\(m.triangleCount) boundary triangles): \(String(format: "%.0f", best * 1000)) ms")
        #expect(best < 1)
    }
}
