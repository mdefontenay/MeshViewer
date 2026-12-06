import Foundation

/// The cell (element) each triangle of a Tecplot zone shows (DESIGN.md §8.12), in the order
/// `TecplotFaces` makes them, for cell-centered variables. Made at open only for zones with a
/// cell-centered variable. Nil where the order isn't known (polygons, the outside of
/// finite-element volumes): those zones show cell values as missing.
extension TecplotFaces {
    /// Triangles a quad makes (`appendQuad`): 2, 1 if corners repeat into a triangle, else 0.
    @inline(__always)
    static func quadTriangles(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> Int {
        var u = (a, b, c, d), n = 1
        withUnsafeMutableBytes(of: &u) { raw in
            let s = raw.bindMemory(to: UInt32.self)
            for k in 1..<4 where s[k] != s[n - 1] { s[n] = s[k]; n += 1 }
            if n > 1, s[n - 1] == s[0] { n -= 1 }
        }
        return n == 4 ? 2 : (n == 3 ? 1 : 0)
    }

    /// Triangle and quadrilateral zones: the element of each triangle `surface` made.
    static func surfaceCells(_ connectivity: SharedArray<UInt32>, nodesPerElement k: Int) -> [UInt32] {
        let elements = connectivity.count / k, c = SharedPointer(connectivity.pointer)
        let ranges = Parallel.ranges(elements, minimum: 16_384)
        return Parallel.map(ranges.count) { r -> [UInt32] in
            var out: [UInt32] = []
            for e in ranges[r] {
                let p = c.base + e * k
                let n = k == 3 ? (p[0] != p[1] && p[1] != p[2] && p[2] != p[0] ? 1 : 0)
                    : quadTriangles(p[0], p[1], p[2], p[3])
                for _ in 0..<n { out.append(UInt32(e)) }
            }
            return out
        }.flatMap { $0 }
    }

    /// Ordered zones: the cell of each triangle `orderedSurface` or `orderedVolume` made
    /// (cells numbered with I fastest, (I−1)(J−1)(K−1) of them).
    static func orderedCells(_ zone: TecplotZone) -> [UInt32] {
        let sizes = [zone.i, zone.j, zone.k], strides = [1, zone.i, zone.i * zone.j]
        let cellSizes = sizes.map { max($0 - 1, 1) }
        let cellStrides = [1, cellSizes[0], cellSizes[0] * cellSizes[1]]
        var out: [UInt32] = []
        func side(u: Int, w: Int, fixedNode: Int, fixedCell: Int, high: Bool) {
            for row in 0..<(sizes[w] - 1) {
                for column in 0..<(sizes[u] - 1) {
                    let n = fixedNode + column * strides[u] + row * strides[w]
                    let a = UInt32(n), b = UInt32(n + strides[u]), c = UInt32(n + strides[u] + strides[w]), d = UInt32(n + strides[w])
                    let count = high ? quadTriangles(a, b, c, d) : quadTriangles(a, d, c, b)
                    let cell = UInt32(fixedCell + column * cellStrides[u] + row * cellStrides[w])
                    for _ in 0..<count { out.append(cell) }
                }
            }
        }
        let axes = (0..<3).filter { sizes[$0] > 1 }
        if axes.count == 2 {
            side(u: axes[0], w: axes[1], fixedNode: 0, fixedCell: 0, high: true)
        } else if axes.count == 3 {
            for f in 0..<3 {
                let u = (f + 1) % 3, w = (f + 2) % 3
                for high in [false, true] {
                    side(u: u, w: w, fixedNode: high ? (sizes[f] - 1) * strides[f] : 0,
                         fixedCell: high ? (cellSizes[f] - 1) * cellStrides[f] : 0, high: high)
                }
            }
        }
        return out
    }

    /// Polyhedron zones: the element of each triangle `polyhedronBoundary` made.
    static func polyhedronCells(_ p: TecplotMesh.Polytope) -> [UInt32] {
        var out: [UInt32] = []
        let o = p.faceOffsets.pointer, left = p.left.pointer, right = p.right.pointer
        for f in 0..<p.faceCount {
            let hasLeft = left[f] > 0, hasRight = right[f] > 0
            guard hasLeft != hasRight else { continue }
            let n = Int(o[f + 1] - o[f])
            guard n >= 3 else { continue }
            let cell = UInt32(hasLeft ? left[f] - 1 : right[f] - 1)
            for _ in 0..<(n - 2) { out.append(cell) }
        }
        return out
    }
}
