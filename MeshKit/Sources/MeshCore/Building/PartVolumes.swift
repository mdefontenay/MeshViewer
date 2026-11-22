import simd

/// Volumes of a triangle model's parts (the parts list sorts and filters by them). Only closed,
/// consistently oriented parts have one (`FeatureEdges.closedParts`): the sum over triangles of
/// the signed volume of the tetrahedron they make with the origin. CAD solids get their exact
/// volume from MeshCAD instead.
public enum PartVolumes {
    public static func compute(_ model: MeshModel, closedParts: [Bool]) -> [Double?] {
        let pieceSize = 1 << 16
        var pieces: [TriangleRun] = []
        for run in model.triangleRuns where closedParts.indices.contains(run.part) && closedParts[run.part] {
            var first = run.first
            while first < run.first + run.count {
                let count = min(pieceSize, run.first + run.count - first)
                pieces.append(TriangleRun(first: first, count: count, part: run.part))
                first += count
            }
        }
        let sums = Parallel.map(pieces.count) { i -> Double in
            let piece = pieces[i]
            let index = model.indices.pointer, node = model.vertexNodes.pointer, xyz = model.positions.pointer
            @inline(__always) func p(_ corner: Int) -> SIMD3<Double> {
                let q = xyz + Int(node[Int(index[corner])]) * 3
                return SIMD3(Double(q[0]), Double(q[1]), Double(q[2]))
            }
            var sum = 0.0
            for t in piece.first..<(piece.first + piece.count) {
                sum += simd_dot(p(t * 3), simd_cross(p(t * 3 + 1), p(t * 3 + 2)))
            }
            return sum
        }
        var volumes = [Double](repeating: 0, count: model.parts.count)
        for (piece, sum) in zip(pieces, sums) { volumes[piece.part] += sum }
        return model.parts.indices.map { part in
            // Inside-out parts (all triangles reversed) are closed too: their volume is negative.
            closedParts.indices.contains(part) && closedParts[part] ? abs(volumes[part]) / 6 : nil
        }
    }
}
