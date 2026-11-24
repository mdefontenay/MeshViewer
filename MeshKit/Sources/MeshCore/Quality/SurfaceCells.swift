import simd

/// The triangles and quadrilaterals of a mesh file without volume cells (2D meshes, surface
/// meshes), for Cell Quality (DESIGN.md §8.10): the file's faces found again from the model's
/// triangles (a face is a triangle and those after it flagged `sameFace`, `TriangleFlags`).
/// Faces cut into more than two triangles (polygons) are skipped.
public final class SurfaceCells: Sendable {
    /// Four node numbers per cell (into `MeshModel.positions`), in order around it; a triangle's
    /// fourth is `UInt32.max`.
    public let corners: SharedArray<UInt32>
    /// Each model triangle's cell, or `UInt32.max` for a skipped polygon's: the colors read it.
    public let triangleCells: SharedArray<UInt32>
    /// Polygons skipped.
    public let skipped: Int
    /// The normal valid cells face, when nearly all face one way (a 2D mesh): it signs areas and
    /// Jacobians, so a flipped cell shows as inverted. Nil for closed or folded surfaces.
    public let reference: SIMD3<Double>?

    public static let none = UInt32.max

    init(corners: SharedArray<UInt32>, triangleCells: SharedArray<UInt32>, skipped: Int, reference: SIMD3<Double>?) {
        self.corners = corners
        self.triangleCells = triangleCells
        self.skipped = skipped
        self.reference = reference
    }

    public var count: Int { corners.count / 4 }

    public func corners(of cell: Int) -> [UInt32] {
        (0..<4).map { corners[cell * 4 + $0] }.filter { $0 != Self.none }
    }

    /// Finds the faces in parallel: each chunk of triangles takes the faces that start in it.
    public static func build(_ model: MeshModel) -> SurfaceCells {
        let triangleCount = model.triangleCount
        let parts = model.triangleParts, indices = model.indices, vertexNodes = model.vertexNodes
        func continues(_ t: Int) -> Bool {
            t < triangleCount && TriangleFlags.flags(ofPartWord: parts[t]) & TriangleFlags.sameFace != 0
        }
        func node(_ t: Int, _ c: Int) -> UInt32 { vertexNodes[Int(indices[t * 3 + c])] }

        let ranges = Parallel.ranges(triangleCount)
        let starts = Parallel.map(ranges.count) { r in ranges[r].reduce(0) { $0 + (continues($1) ? 0 : 1) } }
        var firsts: [Int] = [0]
        for count in starts { firsts.append(firsts.last! + count) }
        let cellCount = firsts.last!
        let corners = SharedArray<UInt32>(count: cellCount * 4)
        let triangleCells = SharedArray<UInt32>(count: triangleCount)
        let positions = model.positions
        func position(_ node: UInt32) -> SIMD3<Double> {
            let p = positions.pointer + Int(node) * 3
            return SIMD3(Double(p[0]), Double(p[1]), Double(p[2]))
        }

        // Per chunk: polygons skipped, the sum of vector areas and of areas.
        let sums = Parallel.map(ranges.count) { r -> (Int, SIMD3<Double>, Double) in
            var cell = firsts[r]
            var skipped = 0
            var vectorSum = SIMD3<Double>.zero, areaSum = 0.0
            var t = ranges[r].lowerBound
            // The first face of the chunk starts at its first triangle without `sameFace`.
            while t < ranges[r].upperBound, continues(t) { t += 1 }
            while t < ranges[r].upperBound {
                var end = t + 1
                while continues(end) { end += 1 }
                let out = corners.pointer + cell * 4
                var valid = true
                let a = (node(t, 0), node(t, 1), node(t, 2))
                switch end - t {
                case 1:
                    out[0] = a.0; out[1] = a.1; out[2] = a.2; out[3] = none
                case 2:
                    // The corner of the first triangle that isn't in the second, then around in its winding.
                    // (No arrays: this runs for every face.)
                    let b = (node(t + 1, 0), node(t + 1, 1), node(t + 1, 2))
                    func inB(_ x: UInt32) -> Bool { x == b.0 || x == b.1 || x == b.2 }
                    func inA(_ x: UInt32) -> Bool { x == a.0 || x == a.1 || x == a.2 }
                    let d = !inA(b.0) ? b.0 : !inA(b.1) ? b.1 : !inA(b.2) ? b.2 : none
                    if d == none {
                        valid = false
                    } else if !inB(a.0) {
                        out[0] = a.2; out[1] = a.0; out[2] = a.1; out[3] = d
                    } else if !inB(a.1) {
                        out[0] = a.0; out[1] = a.1; out[2] = a.2; out[3] = d
                    } else if !inB(a.2) {
                        out[0] = a.1; out[1] = a.2; out[2] = a.0; out[3] = d
                    } else {
                        valid = false
                    }
                default:
                    valid = false
                }
                if valid {
                    let p0 = position(out[0]), p1 = position(out[1]), p2 = position(out[2])
                    let area = out[3] == none ? simd_cross(p1 - p0, p2 - p0) / 2
                        : simd_cross(p2 - p0, position(out[3]) - p1) / 2
                    vectorSum += area
                    areaSum += simd_length(area)
                } else {
                    skipped += 1
                    for k in 0..<4 { out[k] = none }
                }
                for triangle in t..<end { triangleCells[triangle] = valid ? UInt32(cell) : none }
                cell += 1
                t = end
            }
            return (skipped, vectorSum, areaSum)
        }
        let skipped = sums.reduce(0) { $0 + $1.0 }
        let vectorSum = sums.reduce(SIMD3<Double>.zero) { $0 + $1.1 }
        let areaSum = sums.reduce(0.0) { $0 + $1.2 }
        let consistent = areaSum > 0 && simd_length(vectorSum) > 0.5 * areaSum
        return SurfaceCells(corners: corners, triangleCells: triangleCells, skipped: skipped,
                            reference: consistent ? simd_normalize(vectorSum) : nil)
    }
}
