import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The volume cells of 3D Fluent meshes, rebuilt from the faces on first use.
struct FluentCellTests {
    /// Cells 1–6: two hexahedra sharing a face, a tetrahedron, a pyramid, a prism, a polyhedron.
    static let cells = [CellFixtures.hexahedron, CellFixtures.secondHexahedron, CellFixtures.tetrahedron,
                        CellFixtures.pyramid, CellFixtures.prism, CellFixtures.polyhedron]

    /// Faces as Fluent writes them: (nodes, c0, c1), the right-hand normal pointing into c0
    /// (`towardC1`: the other way, which the reader turns over). Interior faces first.
    static func faces(towardC1: Bool = false) -> (interior: [([Int], Int, Int)], boundary: [([Int], Int, Int)]) {
        var found: [Set<Int>: (nodes: [Int], cell: Int, other: Int)] = [:]
        var order: [Set<Int>] = []
        for (c, cell) in cells.enumerated() {
            for face in CellFixtures.faces(of: cell) { // outward from cell c + 1
                let key = Set(face)
                if found[key] != nil {
                    found[key]!.other = c + 1
                } else {
                    found[key] = (face, c + 1, 0)
                    order.append(key)
                }
            }
        }
        var interior: [([Int], Int, Int)] = [], boundary: [([Int], Int, Int)] = []
        for key in order {
            let f = found[key]!
            // Outward from `cell`: toward `other`, its c0. A boundary face is turned to point into its cell.
            var record = f.other > 0 ? (f.nodes, f.other, f.cell) : (Array(f.nodes.reversed()), f.cell, 0)
            if towardC1 { record.0.reverse() }
            if f.other > 0 { interior.append(record) } else { boundary.append(record) }
        }
        return (interior, boundary)
    }

    static func hex(_ v: Int) -> String { String(v, radix: 16) }

    static let header = "(2 3)\n(10 (0 1 \(hex(CellFixtures.nodes.count)) 0 3))\n(12 (0 1 6 0 0))\n"
    static let names = "(45 (1 fluid fluid)())\n(45 (2 solid solid)())\n(45 (3 interior default-interior)())\n(45 (4 wall walls)())\n"
    static let cellZones = "(12 (1 1 3 1 0))\n(12 (2 4 6 1 0))\n"

    static func ascii(towardC1: Bool = false) -> String {
        let (interior, boundary) = faces(towardC1: towardC1)
        var s = header + "(10 (5 1 \(hex(CellFixtures.nodes.count)) 1 3)(\n"
        for p in CellFixtures.nodes { s += "\(p.x) \(p.y) \(p.z)\n" }
        s += "))\n" + cellZones
        s += "(13 (3 1 \(hex(interior.count)) 2 4)(\n"
        for f in interior { s += (f.0.map { $0 + 1 } + [f.1, f.2]).map(hex).joined(separator: " ") + "\n" }
        s += "))\n(13 (4 \(hex(interior.count + 1)) \(hex(interior.count + boundary.count)) 3 0)(\n"
        for f in boundary { s += ([f.0.count] + f.0.map { $0 + 1 } + [f.1, f.2]).map(hex).joined(separator: " ") + "\n" }
        return s + "))\n" + names
    }

    static func binary() -> Data {
        let (interior, boundary) = faces()
        var d = Data(header.utf8)
        d.append(Data("(3010 (5 1 \(hex(CellFixtures.nodes.count)) 1 3)(".utf8))
        for p in CellFixtures.nodes { for c in 0..<3 { d.append(p[c].bitPattern, bigEndian: false) } }
        d.append(Data(")End of Binary Section 3010)\n\(cellZones)".utf8))
        d.append(Data("(3013 (3 1 \(hex(interior.count)) 2 4)(".utf8))
        for f in interior { for v in f.0.map({ $0 + 1 }) + [f.1, f.2] { d.append(Int32(v), bigEndian: false) } }
        d.append(Data(")End of Binary Section 3013)\n".utf8))
        d.append(Data("(3013 (4 \(hex(interior.count + 1)) \(hex(interior.count + boundary.count)) 3 0)(".utf8))
        for f in boundary { for v in [f.0.count] + f.0.map({ $0 + 1 }) + [f.1, f.2] { d.append(Int32(v), bigEndian: false) } }
        d.append(Data(")End of Binary Section 3013)\n\(names)".utf8))
        return d
    }

    static func check(_ model: MeshModel) throws {
        let loader = try #require(model.volumeCells)
        #expect(loader.loaded == nil)
        let cells = try loader.cells()
        CellFixtures.check(cells, origin: model.origin, expected: Self.cells)
        #expect(cells.typeCounts == [1, 1, 1, 2, 1])
        #expect(cells.zoneNames == ["fluid", "solid"])
        #expect(cells.runs == [CellRun(first: 0, count: 3, zone: 0), CellRun(first: 3, count: 3, zone: 1)])
        #expect(cells.polyhedronFaces?.count == 32) // every face of the file: 1 interior, 31 on the boundary
    }

    @Test func asciiCells() throws {
        try Self.check(MeshFileReader.read(Fixtures.write("cells-ascii.msh", Self.ascii())))
    }

    @Test func binaryCells() throws {
        try Self.check(MeshFileReader.read(Fixtures.write("cells-binary.msh", Self.binary())))
    }

    @Test func facesPointingTheOtherWayAreTurnedOver() throws {
        try Self.check(MeshFileReader.read(Fixtures.write("cells-c1.msh", Self.ascii(towardC1: true))))
    }

    @Test func boundaryIsUnchanged() throws {
        let model = try MeshFileReader.read(Fixtures.write("cells-boundary.msh", Self.ascii()))
        #expect(model.parts.map(\.name) == ["walls"])
        #expect(model.volumeInfo?.cellCount == 6)
        #expect(model.volumeInfo?.boundaryFaceCount == 31)
        #expect(MSHTestSupport.signedVolume(model) > 0, "normals point out of the domain")
    }

    @Test func cellWithoutFacesIsReported() throws {
        // The declaration says 7 cells; cell 7 has no face.
        let text = Self.ascii().replacingOccurrences(of: "(12 (0 1 6 0 0))", with: "(12 (0 1 7 0 0))")
        let model = try MeshFileReader.read(Fixtures.write("cells-missing.msh", text))
        #expect(throws: MeshReadError.invalidFluent(String(localized: "cell 7 has fewer than 4 faces."))) {
            try model.volumeCells?.cells()
        }
    }

    @Test func twoDimensionalFileHasNoCells() throws {
        let text = "(2 2)\n(10 (1 1 3 1 2)(\n0 0\n1 0\n0 1\n))\n(12 (7 1 1 1 1))\n(13 (3 1 3 3 2)(\n1 2 1 0\n2 3 1 0\n3 1 1 0\n))\n"
        let model = try MeshFileReader.read(Fixtures.write("cells-2d.msh", text))
        #expect(model.volumeCells == nil)
    }

    /// The boxes of `FluentReaderTests`: two hexahedra, faces in every layout. The first one's
    /// inlet is split in two triangles, so it has 7 faces: a polyhedron.
    @Test(arguments: [4, 0, 5])
    func boxCells(wallType: Int) throws {
        let model = try MeshFileReader.read(Fixtures.write("box-cells-\(wallType).msh", FluentReaderTests.ascii(wallType: wallType)))
        let cells = try #require(model.volumeCells).cells()
        #expect(cells.typeCounts == [0, 0, 0, 1, 1])
        #expect(UGRIDCellTests.insideOut(cells) == 0)
    }

    /// 1 M hexahedra, binary (generated): open, then the first read of the cells.
    @Test(.speed) func millionHexahedra() throws {
        let url = try TestMeshes.hexBoxFluent(cellsPerSide: 100)
        let (_, cells) = try CellMeasurement.measure("Fluent 1 M hexahedra") { try MeshFileReader.read(url) }
        #expect(cells.typeCounts == [0, 0, 0, 1_000_000, 0])
        #expect(UGRIDCellTests.insideOut(cells) == 0)
    }
}
