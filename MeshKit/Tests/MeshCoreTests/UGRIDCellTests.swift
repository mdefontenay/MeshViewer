import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The volume cells of UGRID files, read on first use.
struct UGRIDCellTests {
    /// One tetrahedron, pyramid, prism and hexahedron (`CellFixtures`), one boundary triangle.
    /// `tetrahedron`: its corners as written (to write it inside out).
    static func cellsUGRID(bigEndian: Bool, double: Bool, tetrahedron: [Int] = CellFixtures.tetrahedron.corners,
                           badNode: Bool = false) -> Data {
        var data = Data()
        func int(_ v: Int) { data.append(Int32(v), bigEndian: bigEndian) }
        let nodes = CellFixtures.nodes
        for v in [nodes.count, 1, 0, 1, 1, 1, 1] { int(v) }
        for p in nodes {
            for c in 0..<3 {
                if double { data.append(p[c].bitPattern, bigEndian: bigEndian) }
                else { data.append(Float(p[c]).bitPattern, bigEndian: bigEndian) }
            }
        }
        for n in [1, 3, 2] { int(n) } // the tetrahedron's bottom, outward
        int(7)
        let p = CellFixtures.pyramid.corners
        // UGRID pyramids: base corners 1, 4, then the apex, then 2, 3 (AFLR3 order).
        let pyramid = [p[0], p[3], p[4], p[1], p[2]]
        let hex = CellFixtures.hexahedron.corners
        for cell in [tetrahedron, pyramid, CellFixtures.prism.corners, badNode ? [-1] + hex.dropFirst() : hex] {
            for n in cell { int(n + 1) }
        }
        return data
    }

    @Test(arguments: ["lb8", "b8", "lb4", "b4"])
    func everyCellType(_ kind: String) throws {
        let (big, double) = UGRIDReaderTests.names[kind]!
        let url = try Fixtures.write("cells.\(kind).ugrid", Self.cellsUGRID(bigEndian: big, double: double))
        let model = try MeshFileReader.read(url)
        let loader = try #require(model.volumeCells)
        #expect(loader.loaded == nil) // opening reads no cell
        let cells = try loader.cells()
        CellFixtures.check(cells, origin: model.origin, expected: CellFixtures.fixed)
        #expect(cells.typeCounts == [1, 1, 1, 1, 0])
        #expect(cells.nodeCount == CellFixtures.nodes.count)
        #expect(cells.zoneNames == ["cells"])
        #expect(cells.runs == [CellRun(first: 0, count: 4, zone: 0)])
        #expect(try loader.cells() === cells) // read once
        // Node numbering is the file's: node 8 is the pyramid's apex.
        #expect(model.origin + SIMD3<Double>(cells.position(ofNode: 8)) == SIMD3(2.5, 0.5, 1))
    }

    @Test func insideOutTypeIsTurnedOver() throws {
        let t = CellFixtures.tetrahedron.corners
        let url = try Fixtures.write("inside-out.lb8.ugrid", Self.cellsUGRID(bigEndian: false, double: true, tetrahedron: [t[0], t[2], t[1], t[3]]))
        let model = try MeshFileReader.read(url)
        let cells = try #require(model.volumeCells).cells()
        CellFixtures.check(cells, origin: model.origin, expected: CellFixtures.fixed)
    }

    @Test func badNodeIsReportedWhenTheCellsAreRead() throws {
        let url = try Fixtures.write("bad-cell.lb8.ugrid", Self.cellsUGRID(bigEndian: false, double: true, badNode: true))
        let model = try MeshFileReader.read(url) // the boundary opens
        #expect(throws: MeshReadError.vertexIndexOutOfRange(index: 0, vertexCount: CellFixtures.nodes.count)) {
            try model.volumeCells?.cells()
        }
    }

    @Test func fileWrittenToAfterOpeningIsNotRead() throws {
        let url = try Fixtures.write("changed.lb8.ugrid", Self.cellsUGRID(bigEndian: false, double: true))
        let model = try MeshFileReader.read(url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 100) // reading the mapped cells now would crash (SIGBUS)
        try handle.close()
        #expect(throws: MeshReadError.fileChanged) { try model.volumeCells?.cells() }
    }

    @Test func fileReplacedAfterOpeningKeepsItsCells() throws {
        let url = try Fixtures.write("replaced.lb8.ugrid", Self.cellsUGRID(bigEndian: false, double: true))
        let model = try MeshFileReader.read(url)
        try Data([1, 2, 3]).write(to: url, options: .atomic) // a new file at the same path, as apps save
        let cells = try #require(model.volumeCells).cells()
        CellFixtures.check(cells, origin: model.origin, expected: CellFixtures.fixed)
    }

    @Test func surfaceOnlyFileHasNoCells() throws {
        let url = try Fixtures.write("no-cells.lb8.ugrid", UGRIDReaderTests.cubeUGRID(bigEndian: false, double: true, hexes: 0))
        #expect(try MeshFileReader.read(url).volumeCells == nil)
    }

    /// The author's own file (TestFiles/ at the repository root): 1.15 M tetrahedra, 219 K prisms.
    @Test func finFromTestFiles() throws {
        let url = URL(filePath: #filePath).appending(path: "../../../../TestFiles/fin.lb8.ugrid").standardized
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/fin.lb8.ugrid is missing: not tested.")
            return
        }
        let (model, cells) = try CellMeasurement.measure("fin.lb8.ugrid") { try MeshFileReader.read(url) }
        #expect(cells.typeCounts == [1_153_101, 0, 219_330, 0, 0])
        #expect(cells.nodeCount == model.volumeInfo?.nodeCount)
        #expect(Self.insideOut(cells) == 0)
    }

    /// 10 M hexahedra: opening is as fast as without cells; the first read of the cells is timed.
    @Test(.speed) func tenMillionHexahedra() throws {
        let url = try TestMeshes.hexBoxUGRID(cellsPerSide: 216, cells: true)
        let (_, cells) = try CellMeasurement.measure("UGRID 10 M hexahedra") { try MeshFileReader.read(url) }
        #expect(cells.typeCounts == [0, 0, 0, 216 * 216 * 216, 0])
        #expect(Self.insideOut(cells) == 0)
    }

    /// Cells whose volume is negative, after the reader's orientation check.
    static func insideOut(_ cells: VolumeCells) -> Int {
        let t = cells.types.pointer, o = cells.offsets.pointer, n = cells.nodes.pointer, p = cells.positions.pointer
        let ranges = Parallel.ranges(cells.cellCount)
        return Parallel.map(ranges.count) { r in
            ranges[r].reduce(0) { count, c in
                t[c] < 4 && VolumeCellBuilder.signedVolume(Int(t[c]), n + Int(o[c]), p) < 0 ? count + 1 : count
            }
        }.reduce(0, +)
    }
}
