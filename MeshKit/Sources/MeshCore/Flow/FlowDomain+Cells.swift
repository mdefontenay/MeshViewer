import Foundation

/// The elements' corners and faces (DESIGN.md §8.15): a cell's faces as triangles (quads cut along
/// their first diagonal, polygons as fans), from its type's corner order (CGNS's, `CellType`) or a
/// polyhedron's own faces; a surface element is its triangle. Nothing is stored per face.
extension FlowDomain {
    /// Each corner node of element `e` once.
    @inline(__always)
    static func forEachCorner(_ e: Int, cells: VolumeCells?, triangles: SharedArray<UInt32>?, _ body: (Int) -> Void) {
        if let triangles {
            let t = triangles.pointer + e * 3
            body(Int(t[0])); body(Int(t[1])); body(Int(t[2]))
            return
        }
        guard let cells else { return }
        let entries = cells.entries(of: e)
        guard cells.type(of: e) == .polyhedron, let faces = cells.polyhedronFaces else {
            for node in entries { body(Int(node)) }
            return
        }
        var seen: [UInt32] = []
        seen.reserveCapacity(16)
        for f in entries {
            for node in faces.nodes(of: Int(f & ~PolyhedronFaces.reversed)) where !seen.contains(node) {
                seen.append(node)
                body(Int(node))
            }
        }
    }

    /// The triangles of element `e`'s faces, until `body` returns true.
    @inline(__always)
    func forEachFaceTriangle(_ e: Int, _ body: (UInt32, UInt32, UInt32) -> Bool) {
        if let triangles {
            let t = triangles.pointer + e * 3
            _ = body(t[0], t[1], t[2])
            return
        }
        guard let cells else { return }
        let n = cells.entries(of: e)
        @inline(__always) func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Bool {
            body(n[a], n[b], n[c]) || body(n[a], n[c], n[d])
        }
        @inline(__always) func tri(_ a: Int, _ b: Int, _ c: Int) -> Bool { body(n[a], n[b], n[c]) }
        switch cells.type(of: e) {
        case .tetrahedron:
            guard n.count >= 4 else { return }
            _ = tri(0, 2, 1) || tri(0, 1, 3) || tri(1, 2, 3) || tri(0, 3, 2)
        case .pyramid:
            guard n.count >= 5 else { return }
            _ = quad(0, 3, 2, 1) || tri(0, 1, 4) || tri(1, 2, 4) || tri(2, 3, 4) || tri(3, 0, 4)
        case .prism:
            guard n.count >= 6 else { return }
            _ = tri(0, 2, 1) || tri(3, 4, 5) || quad(0, 1, 4, 3) || quad(1, 2, 5, 4) || quad(2, 0, 3, 5)
        case .hexahedron:
            guard n.count >= 8 else { return }
            _ = quad(0, 3, 2, 1) || quad(4, 5, 6, 7) || quad(0, 1, 5, 4) || quad(1, 2, 6, 5) || quad(2, 3, 7, 6) || quad(3, 0, 4, 7)
        case .polyhedron:
            guard let faces = cells.polyhedronFaces else { return }
            for f in n {
                let nodes = faces.nodes(of: Int(f & ~PolyhedronFaces.reversed))
                guard nodes.count >= 3 else { continue }
                for k in 1..<(nodes.count - 1) where body(nodes[0], nodes[k], nodes[k + 1]) { return }
            }
        }
    }
}
