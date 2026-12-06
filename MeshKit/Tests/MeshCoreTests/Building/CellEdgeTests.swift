import Foundation
import simd
import Testing
@testable import MeshCore

/// The edges Mesh Edges draws: a triangle's edges except the cuts inside the file's face
/// (`TriangleFlags`). Node pairs, as welded nodes.
enum CellEdges {
    static func pair(_ a: UInt32, _ b: UInt32) -> SIMD2<UInt32> { a < b ? SIMD2(a, b) : SIMD2(b, a) }

    /// (drawn, cut) edges of a part, or of the whole model.
    static func of(_ model: MeshModel, part: Int? = nil) -> (drawn: Set<SIMD2<UInt32>>, cuts: Set<SIMD2<UInt32>>) {
        var drawn = Set<SIMD2<UInt32>>(), cuts = Set<SIMD2<UInt32>>()
        let index = model.indices.pointer, vertexNode = model.vertexNodes.pointer
        for t in 0..<model.triangleCount {
            let word = model.triangleParts.pointer[t]
            if let part, TriangleFlags.part(ofPartWord: word) != part { continue }
            let flags = TriangleFlags.flags(ofPartWord: word)
            let n = (0..<3).map { vertexNode[Int(index[t * 3 + $0])] }
            for (k, bit) in [TriangleFlags.cut01, TriangleFlags.cut12, TriangleFlags.cut20].enumerated() {
                let edge = pair(n[k], n[(k + 1) % 3])
                if flags & bit != 0 { cuts.insert(edge) } else { drawn.insert(edge) }
            }
        }
        return (drawn, cuts)
    }

    /// Every part: the edges drawn, no cut drawn by a neighbor, and the faces counted.
    static func check(_ model: MeshModel, edges: [Int], faces: [Int], sourceLocation: SourceLocation = #_sourceLocation) {
        let perPart = model.parts.indices.map { of(model, part: $0) }
        #expect(perPart.map(\.drawn.count) == edges, "edges drawn per part", sourceLocation: sourceLocation)
        #expect(perPart.allSatisfy { $0.drawn.isDisjoint(with: $0.cuts) }, "a cut is also drawn", sourceLocation: sourceLocation)
        #expect(model.parts.map(\.faceCount) == faces, "faces per part", sourceLocation: sourceLocation)
    }
}

/// Mesh Edges shows the file's faces, not the triangles they're drawn with: for every reader
/// that cuts quads and polygons up, the cuts are flagged and the faces counted as in the file.
struct CellEdgeTests {
    @Test func fanFlags() {
        // A hexagon: 4 triangles (0 1 2) (0 2 3) (0 3 4) (0 4 5).
        let flags = (1...4).map { k in TriangleFlags.fan(earlier: k > 1, later: k < 4) }
        #expect(flags == [TriangleFlags.cut20, TriangleFlags.cut01 | TriangleFlags.cut20 | TriangleFlags.sameFace,
                          TriangleFlags.cut01 | TriangleFlags.cut20 | TriangleFlags.sameFace,
                          TriangleFlags.cut01 | TriangleFlags.sameFace])
        // Stored (0, k + 1, k): the cuts swap places.
        #expect(TriangleFlags.fan(earlier: false, later: true, reversed: true) == TriangleFlags.cut01)
        var list = TriangleList()
        list.append(0, 1, 2)
        #expect(list.flags.isEmpty) // whole triangles carry no flags
        let quad: [UInt32] = [3, 4, 5, 6]
        quad.withUnsafeBufferPointer { list.appendFan($0.baseAddress!, 4, reversed: false) }
        #expect(list.flags == [0, TriangleFlags.cut20, TriangleFlags.cut01 | TriangleFlags.sameFace])
    }

    /// Quads only: the cube's 4 side quads in one part; mixed: the same with the 4 end triangles.
    @Test func ugridQuadsAndMixedPart() throws {
        let split = try Fixtures.write("cells-split.lb8.ugrid", UGRIDReaderTests.cubeUGRID(bigEndian: false, double: true, tags: [2, 2, 2, 2, 1, 1, 1, 1]))
        CellEdges.check(try MeshFileReader.read(split), edges: [12, 10], faces: [4, 4]) // quads; triangles
        let mixed = try Fixtures.write("cells-mixed.lb8.ugrid", UGRIDReaderTests.cubeUGRID(bigEndian: false, double: true, tags: [1, 1, 1, 1, 1, 1, 1, 1]))
        let model = try MeshFileReader.read(mixed)
        CellEdges.check(model, edges: [14], faces: [8]) // the cube's 12 edges and the 2 end triangles' diagonals
        #expect(model.triangleCount == 12)
    }

    /// Walls: 8 quads (fixed size, mixed or polygonal sections), the inlet as 2 triangles, the outlet a polygon.
    @Test(arguments: [4, 0, 5])
    func fluentFaces(wallType: Int) throws {
        let ascii = try Fixtures.write("cells-fluent-\(wallType).msh", FluentReaderTests.ascii(wallType: wallType))
        CellEdges.check(try MeshFileReader.read(ascii), edges: [20, 5, 4], faces: [8, 2, 1])
        let binary = try Fixtures.write("cells-fluent-binary-\(wallType).msh", FluentReaderTests.binary(wallType: wallType))
        CellEdges.check(try MeshFileReader.read(binary), edges: [20, 5, 4], faces: [8, 2, 1])
    }

    /// 2D: the triangle's cell is fanned from its center, the spokes are cuts.
    @Test func fluentFlatCells() throws {
        let url = try Fixtures.write("cells-flat.msh", "(2 2)\n(10 (1 1 3 1 2)(\n0 0\n1 0\n0 1\n))\n(12 (7 1 1 1 1))\n(13 (3 1 3 3 2)(\n1 2 1 0\n2 3 1 0\n3 1 1 0\n))\n(45 (7 fluid air)())\n")
        let model = try MeshFileReader.read(url)
        #expect(model.parts.map(\.triangleCount) == [3, 0])
        CellEdges.check(model, edges: [3, 0], faces: [1, 0])
    }

    @Test func gmshSurfaceQuadsAndOuterFaces() throws {
        for (i, data) in [GmshReaderTests.cube().v22(binary: false), GmshReaderTests.cube().v41(binary: true)].enumerated() {
            let model = try MeshFileReader.read(try Fixtures.write("cells-gmsh-\(i).msh", data))
            CellEdges.check(model, edges: [12, 10], faces: [4, 4]) // walls: 4 quads; ends: 4 triangles
        }
        // No surface elements: the outer faces of two hexahedra, 10 quads.
        let box = try MeshFileReader.read(try Fixtures.write("cells-gmsh-hex.msh", GmshReaderTests.box("hex").v41(binary: true)))
        CellEdges.check(box, edges: [20], faces: [10])
        #expect(box.triangleCount == 20)
    }

    @Test func objAndPLYPolygons() throws {
        // A hexagon and, next to it, a quad and a triangle in the same group.
        var obj = "g cells\n"
        for k in 0..<6 { obj += "v \(cos(Double(k) * .pi / 3)) \(sin(Double(k) * .pi / 3)) 0\n" }
        obj += "v 3 0 0\nv 4 0 0\nv 4 1 0\nv 3 1 0\nv 5 0 0\nf 1 2 3 4 5 6\nf 7 8 9 10\nf 8 11 9\n"
        let model = try MeshFileReader.read(try Fixtures.write("cells.obj", obj))
        #expect(model.triangleCount == 7)
        CellEdges.check(model, edges: [6 + 4 + 2], faces: [3])

        let ply = "ply\nformat ascii 1.0\nelement vertex 6\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n"
            + (0..<6).map { k in "\(cos(Double(k) * .pi / 3)) \(sin(Double(k) * .pi / 3)) 0\n" }.joined() + "6 0 1 2 3 4 5\n"
        let hexagon = try MeshFileReader.read(try Fixtures.write("cells.ply", ply))
        #expect(hexagon.triangleCount == 4)
        CellEdges.check(hexagon, edges: [6], faces: [1])
    }

    /// 3DFACE quads and triangles, SOLID, a MESH hexagon, a polyface quad and a polygon mesh.
    @Test func dxfFaces() throws {
        let d = DXFReaderTests.file(units: nil) { _ in } entities: { d in
            d.face(layer: "Faces", [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 1, 0), SIMD3(0, 1, 0)])
            d.face(layer: "Faces", [SIMD3(1, 0, 0), SIMD3(2, 0, 0), SIMD3(1, 1, 0)])
            d.entity("SOLID", layer: "Solid", [(10, 0), (20, 2), (30, 0), (11, 1), (21, 2), (31, 0),
                                               (12, 0), (22, 3), (32, 0), (13, 1), (23, 3), (33, 0)])
            var mesh: [(Int, Any)] = [(100, "AcDbSubDMesh"), (71, 2), (72, 0), (91, 0), (92, 6)]
            for k in 0..<6 { mesh += [(10, 5 + cos(Double(k) * .pi / 3)), (20, sin(Double(k) * .pi / 3)), (30, 0)] }
            mesh += [(93, 7), (90, 6)] + (0..<6).map { (90, $0) } + [(94, 0), (95, 0), (90, 0)]
            d.entity("MESH", layer: "Hexagon", mesh)
            d.entity("POLYLINE", layer: "Polyface", [(66, 1), (70, 64), (71, 4), (72, 1)])
            for (x, y) in [(0, 5), (1, 5), (1, 6), (0, 6)] { d.entity("VERTEX", layer: "Polyface", [(10, x), (20, y), (30, 0), (70, 192)]) }
            d.entity("VERTEX", layer: "Polyface", [(10, 0), (20, 0), (30, 0), (70, 128), (71, 1), (72, 2), (73, 3), (74, 4)])
            d.entity("SEQEND", layer: "Polyface", [])
            d.entity("POLYLINE", layer: "Grid", [(66, 1), (70, 16), (71, 3), (72, 2)])
            for i in 0..<3 { for j in 0..<2 { d.entity("VERTEX", layer: "Grid", [(10, i), (20, 8 + j), (30, 0), (70, 64)]) } }
            d.entity("SEQEND", layer: "Grid", [])
        }
        let model = try DXFReader.read(MappedFile(url: try Fixtures.write("cells.dxf", d.text())))
        #expect(model.parts.map(\.name) == ["Faces", "Solid", "Hexagon", "Polyface", "Grid"])
        #expect(model.parts.map(\.triangleCount) == [3, 2, 4, 2, 4])
        CellEdges.check(model, edges: [6, 4, 6, 4, 7], faces: [2, 1, 1, 1, 2])
        #expect(model.faceCount == 7)
    }

    /// Triangle files keep every edge: nothing is flagged.
    @Test func trianglesKeepAllTheirEdges() throws {
        let url = try Fixtures.write("cells.stl", Fixtures.binarySTL(triangles: Fixtures.cubeTriangles.map { $0.map { SIMD3<Float>(Fixtures.cubeCorners[$0]) } }))
        let model = try MeshFileReader.read(url)
        CellEdges.check(model, edges: [18], faces: [12])
        #expect(model.triangleParts.array.allSatisfy { $0 >> TriangleFlags.shift == 0 })
    }
}
