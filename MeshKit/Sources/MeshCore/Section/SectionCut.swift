import simd

/// The cut of one volume cell by a plane, on the CPU, in Double (DESIGN.md §8.6). The GPU cuts
/// every cell the same way (`Section.metal`, same edge tables); this one serves the selected
/// cells' highlights, the inspector and the tests.
public enum SectionCut {
    /// Edges of each fixed type, as corner pairs (CGNS order), by `CellType` raw value. Must
    /// match `MVSectionEdges` in Section.metal.
    public static let edges: [[(Int, Int)]] = [
        [(0, 1), (1, 2), (2, 0), (0, 3), (1, 3), (2, 3)],
        [(0, 1), (1, 2), (2, 3), (3, 0), (0, 4), (1, 4), (2, 4), (3, 4)],
        [(0, 1), (1, 2), (2, 0), (3, 4), (4, 5), (5, 3), (0, 3), (1, 4), (2, 5)],
        [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4), (0, 4), (1, 5), (2, 6), (3, 7)],
    ]

    /// Faces of each fixed type, outward (right-hand normal out of the cell), CGNS SIDS.
    public static let faces: [[[Int]]] = [
        [[0, 2, 1], [0, 1, 3], [1, 2, 3], [2, 0, 3]],
        [[0, 3, 2, 1], [0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]],
        [[0, 2, 1], [3, 4, 5], [0, 1, 4, 3], [1, 2, 5, 4], [2, 0, 3, 5]],
        [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]],
    ]

    /// Where the plane crosses the cell, as a polygon in order around it (model-relative
    /// coordinates); empty if it doesn't. A node exactly on the plane counts as on its front side.
    public static func polygon(of cell: Int, in cells: VolumeCells, plane: SectionPlane) -> [SIMD3<Double>] {
        var points: [SIMD3<Double>] = []
        func position(_ node: UInt32) -> SIMD3<Double> { SIMD3<Double>(cells.position(ofNode: Int(node))) }
        func cross(_ a: UInt32, _ b: UInt32) {
            let pa = position(a), pb = position(b)
            let da = plane.distance(pa), db = plane.distance(pb)
            guard (da >= 0) != (db >= 0) else { return }
            points.append(pa + (pb - pa) * (da / (da - db)))
        }
        let entries = cells.entries(of: cell)
        let type = cells.type(of: cell)
        if type == .polyhedron {
            guard let faces = cells.polyhedronFaces else { return [] }
            for entry in entries {
                let nodes = faces.nodes(of: Int(entry & ~PolyhedronFaces.reversed))
                for k in nodes.indices {
                    let a = nodes[k], b = nodes[(k + 1) % nodes.count]
                    if a < b { cross(a, b) } // each edge once: its two faces run it both ways
                }
            }
        } else {
            for (a, b) in edges[Int(type.rawValue)] { cross(entries[a], entries[b]) }
        }
        guard points.count >= 3 else { return [] }
        // A cut of a convex cell is convex: order its corners by angle around their center.
        let center = points.reduce(.zero, +) / Double(points.count)
        let (u, v) = plane.basis
        return points.sorted {
            atan2(simd_dot($0 - center, v), simd_dot($0 - center, u)) < atan2(simd_dot($1 - center, v), simd_dot($1 - center, u))
        }
    }

    public static func area(_ polygon: [SIMD3<Double>]) -> Double {
        guard polygon.count >= 3 else { return 0 }
        var sum = SIMD3<Double>.zero
        for i in 1..<(polygon.count - 1) { sum += simd_cross(polygon[i] - polygon[0], polygon[i + 1] - polygon[0]) }
        return simd_length(sum) / 2
    }

    /// A cell's outward faces as node lists (polyhedra: their faces, turned outward).
    public static func outwardFaces(of cell: Int, in cells: VolumeCells) -> [[UInt32]] {
        let entries = cells.entries(of: cell)
        let type = cells.type(of: cell)
        if type == .polyhedron {
            guard let faces = cells.polyhedronFaces else { return [] }
            return entries.map { entry in
                let nodes = Array(faces.nodes(of: Int(entry & ~PolyhedronFaces.reversed)))
                return entry & PolyhedronFaces.reversed != 0 ? nodes.reversed() : nodes
            }
        }
        return faces[Int(type.rawValue)].map { $0.map { entries[$0] } }
    }

    /// The cell's volume and center (Double, model-relative), from its outward faces.
    public static func volume(of cell: Int, in cells: VolumeCells) -> (volume: Double, center: SIMD3<Double>) {
        let faces = outwardFaces(of: cell, in: cells)
        guard let reference = faces.first?.first.map({ SIMD3<Double>(cells.position(ofNode: Int($0))) }) else { return (0, .zero) }
        var volume = 0.0, weighted = SIMD3<Double>.zero
        for face in faces where face.count >= 3 {
            let p = face.map { SIMD3<Double>(cells.position(ofNode: Int($0))) }
            for i in 1..<(p.count - 1) {
                let v = simd_dot(p[0] - reference, simd_cross(p[i] - reference, p[i + 1] - reference)) / 6
                volume += v
                weighted += (reference + p[0] + p[i] + p[i + 1]) / 4 * v
            }
        }
        return (volume, volume != 0 ? weighted / volume : reference)
    }
}
