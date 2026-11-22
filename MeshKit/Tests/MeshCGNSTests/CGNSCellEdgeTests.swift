@preconcurrency import CHDF5
import Foundation
import MeshCore
import simd
import Testing
@testable import MeshCGNS

/// Mesh Edges shows the CGNS faces, not their triangles: quads' diagonals and polygons' fans are
/// flagged as cuts (`TriangleFlags`), and the faces are counted as in the file.
extension CGNSReaderTests {
    /// (drawn edges, cut edges, faces) per part, edges as welded node pairs.
    static func cellEdges(_ model: MeshModel) -> [(drawn: Int, cutAlsoDrawn: Bool, faces: Int)] {
        model.parts.indices.map { part in
            var drawn = Set<SIMD2<UInt32>>(), cuts = Set<SIMD2<UInt32>>()
            for t in 0..<model.triangleCount {
                let word = model.triangleParts.pointer[t]
                guard TriangleFlags.part(ofPartWord: word) == part else { continue }
                let flags = TriangleFlags.flags(ofPartWord: word)
                let n = (0..<3).map { model.vertexNodes.pointer[Int(model.indices.pointer[t * 3 + $0])] }
                for (k, bit) in [TriangleFlags.cut01, TriangleFlags.cut12, TriangleFlags.cut20].enumerated() {
                    let a = n[k], b = n[(k + 1) % 3]
                    let edge = a < b ? SIMD2(a, b) : SIMD2(b, a)
                    if flags & bit != 0 { cuts.insert(edge) } else { drawn.insert(edge) }
                }
            }
            return (drawn.count, !drawn.isDisjoint(with: cuts), model.parts[part].faceCount)
        }
    }

    /// Floor and Lid: one quad each; Skin: 3 quads and the back face as 2 triangles.
    @Test func mixedSectionShowsItsFaces() throws {
        let edges = Self.cellEdges(try CGNSReader.read(Self.mixedFile(offsets: .correct)))
        #expect(edges.map(\.drawn) == [4, 4, 13]) // the skin: a band of 12 edges and the back's diagonal
        #expect(edges.map(\.faces) == [1, 1, 5])
        #expect(!edges.contains { $0.cutAlsoDrawn })
    }

    @Test(arguments: [false, true])
    func ngonQuadsShowTheirEdges(cgns3: Bool) throws {
        let edges = Self.cellEdges(try CGNSReader.read(Self.ngonFile(cgns3: cgns3)))
        #expect(edges.map(\.drawn) == [20]) // the 2 × 1 × 1 box's edges, no diagonals
        #expect(edges.map(\.faces) == [10])
        #expect(!edges.contains { $0.cutAlsoDrawn })
    }

    /// A surface of NGON faces: a hexagon (4 triangles), and a quad with a repeated node, which is
    /// one triangle whose three edges are all real.
    @Test func ngonHexagonShowsItsOutline() throws {
        let url = Self.directory.appending(path: "hexagon.cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base(cellDimension: 2)
        var nodes = (0..<6).map { k in SIMD3(cos(Double(k) * .pi / 3), sin(Double(k) * .pi / 3), 0) }
        nodes += [SIMD3(3, 0, 0), SIMD3(4, 0, 0), SIMD3(3, 1, 0)]
        let zone = w.zone(base, "Surface", nodes: nodes, cells: 2)
        let connectivity: [Int32] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 9]
        w.section(zone, "Faces", type: 22, range: 1...2, connectivity: connectivity, offsets: [0, 6, 10])
        H5Gclose(zone); H5Gclose(base); w.close()
        let model = try CGNSReader.read(url)
        #expect(model.triangleCount == 5)
        let edges = Self.cellEdges(model)
        #expect(edges.map(\.drawn) == [6 + 3])
        #expect(edges.map(\.faces) == [2])
        #expect(!edges.contains { $0.cutAlsoDrawn })
        #expect(model.volumeInfo?.boundaryFaceCount == 2)
    }
}
