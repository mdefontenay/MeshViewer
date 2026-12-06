import Foundation
import MeshTestSupport
import Testing
@testable import MeshCore

/// The volume cells of Gmsh files (2.2 and 4.1, ASCII and binary), read on first use.
struct GmshCellTests {
    /// `CellFixtures`' fixed cells and a second-order tetrahedron (10 nodes, on the first one's
    /// corners) in two volume groups, and a wall triangle (so surfaces are what's drawn).
    static var mesh: GmshReaderTests.Mesh {
        var mesh = GmshReaderTests.Mesh()
        var nodes = CellFixtures.nodes
        let t = CellFixtures.tetrahedron.corners
        let edges = [(0, 1), (1, 2), (2, 0), (0, 3), (2, 3), (1, 3)]
        for (a, b) in edges { nodes.append((nodes[t[a]] + nodes[t[b]]) / 2) }
        mesh.nodes = nodes.enumerated().map { ($0 + 1, $1) }
        func tags(_ corners: [Int]) -> [Int] { corners.map { $0 + 1 } }
        mesh.elements = [
            .init(type: 2, dimension: 2, physical: 1, entity: 1, nodes: tags([0, 2, 1])),
            .init(type: 4, dimension: 3, physical: 10, entity: 1, nodes: tags(t)),
            .init(type: 11, dimension: 3, physical: 10, entity: 1, nodes: tags(t + Array(35..<41))),
            .init(type: 7, dimension: 3, physical: 10, entity: 1, nodes: tags(CellFixtures.pyramid.corners)),
            .init(type: 6, dimension: 3, physical: 20, entity: 2, nodes: tags(CellFixtures.prism.corners)),
            .init(type: 5, dimension: 3, physical: 20, entity: 2, nodes: tags(CellFixtures.hexahedron.corners)),
        ]
        mesh.names = [(2, 1, "Wall"), (3, 10, "Fluid"), (3, 20, "Solid")]
        return mesh
    }

    static let expected = [CellFixtures.tetrahedron, CellFixtures.tetrahedron, CellFixtures.pyramid,
                           CellFixtures.prism, CellFixtures.hexahedron]

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func everyCellType(version4: Bool, binary: Bool) throws {
        let data = version4 ? Self.mesh.v41(binary: binary) : Self.mesh.v22(binary: binary)
        let url = try Fixtures.write("cells-\(version4 ? 41 : 22)-\(binary).msh", data)
        let model = try MeshFileReader.read(url)
        #expect(model.parts.map(\.name) == ["Wall"])
        let loader = try #require(model.volumeCells)
        #expect(loader.loaded == nil)
        let cells = try loader.cells()
        CellFixtures.check(cells, origin: model.origin, expected: Self.expected) // corners only
        #expect(cells.typeCounts == [2, 1, 1, 1, 0])
        #expect(cells.zoneNames == ["Fluid", "Solid"])
        #expect(cells.runs == [CellRun(first: 0, count: 3, zone: 0), CellRun(first: 3, count: 2, zone: 1)])
        #expect(cells.nodeCount == 41)
    }

    @Test func volumeOnlyFileHasCellsToo() throws {
        let url = try Fixtures.write("cells-volume-only.msh", GmshReaderTests.box("prism").v41(binary: true))
        let model = try MeshFileReader.read(url)
        let cells = try #require(model.volumeCells).cells()
        #expect(cells.cellCount == model.volumeInfo?.cellCount)
        #expect(UGRIDCellTests.insideOut(cells) == 0)
    }

    @Test func surfaceOnlyFileHasNoCells() throws {
        var mesh = Self.mesh
        mesh.elements = mesh.elements.filter { $0.dimension == 2 }
        let url = try Fixtures.write("cells-none.msh", mesh.v41(binary: false))
        #expect(try MeshFileReader.read(url).volumeCells == nil)
    }

    /// 6 M tetrahedra, no surface elements (the outer faces are drawn).
    @Test(.speed) func sixMillionTetrahedra() throws {
        let url = try TestMeshes.tetBoxGmsh(cellsPerSide: 100)
        let (_, cells) = try CellMeasurement.measure("Gmsh 6 M tetrahedra") { try MeshFileReader.read(url) }
        #expect(cells.typeCounts == [6_000_000, 0, 0, 0, 0])
        #expect(UGRIDCellTests.insideOut(cells) == 0)
    }
}
