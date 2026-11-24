import Foundation
import simd

/// The triangles each Tecplot zone draws (DESIGN.md §5.9), in parallel pieces: surface zones
/// their faces, volume zones their outside (faces only one cell uses), oriented outward.
enum TecplotFaces {
    typealias Faces = (pieces: [TriangleList], faceCount: Int)

    private static let firstHalf = TriangleFlags.fan(earlier: false, later: true)
    private static let secondHalf = TriangleFlags.fan(earlier: true, later: false)

    /// A quad, or a triangle if corners repeat (FUN3D and Fluent write triangles as quads with a
    /// repeated last node). Returns whether it made a face.
    @inline(__always)
    static func appendQuad(_ list: inout TriangleList, _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> Bool {
        var u = (a, b, c, d), n = 1
        withUnsafeMutableBytes(of: &u) { raw in
            let s = raw.bindMemory(to: UInt32.self)
            for k in 1..<4 where s[k] != s[n - 1] { s[n] = s[k]; n += 1 }
            if n > 1, s[n - 1] == s[0] { n -= 1 }
        }
        switch n {
        case 3: list.append(u.0, u.1, u.2)
        case 4:
            list.append(u.0, u.1, u.2, flags: firstHalf)
            list.append(u.0, u.2, u.3, flags: secondHalf)
        default: return false
        }
        return true
    }

    /// Triangle and quadrilateral zones.
    static func surface(_ connectivity: SharedArray<UInt32>, nodesPerElement k: Int) -> Faces {
        let elements = connectivity.count / k, c = SharedPointer(connectivity.pointer)
        let ranges = Parallel.ranges(elements, minimum: 16_384)
        let results = Parallel.map(ranges.count) { r -> (TriangleList, Int) in
            var list = TriangleList(), faces = 0
            for e in ranges[r] {
                let p = c.base + e * k
                if k == 3 {
                    guard p[0] != p[1], p[1] != p[2], p[2] != p[0] else { continue }
                    list.append(p[0], p[1], p[2])
                    faces += 1
                } else if appendQuad(&list, p[0], p[1], p[2], p[3]) {
                    faces += 1
                }
            }
            return (list, faces)
        }
        return (results.map(\.0), results.reduce(0) { $0 + $1.1 })
    }

    /// An ordered zone with two dimensions above 1: a structured grid of quads.
    static func orderedSurface(_ zone: TecplotZone, nodeBase: Int) -> Faces {
        let sizes = [zone.i, zone.j, zone.k], strides = [1, zone.i, zone.i * zone.j]
        let axes = (0..<3).filter { sizes[$0] > 1 }
        guard axes.count == 2 else { return ([], 0) }
        return grid(rows: sizes[axes[1]] - 1, columns: sizes[axes[0]] - 1) { row, column in
            let n = nodeBase + column * strides[axes[0]] + row * strides[axes[1]]
            let su = strides[axes[0]], sv = strides[axes[1]]
            return (UInt32(n), UInt32(n + su), UInt32(n + su + sv), UInt32(n + sv))
        }
    }

    /// An ordered zone with three dimensions above 1: its six sides, normals out for a right-handed grid.
    static func orderedVolume(_ zone: TecplotZone, nodeBase: Int) -> Faces {
        let sizes = [zone.i, zone.j, zone.k], strides = [1, zone.i, zone.i * zone.j]
        var pieces: [TriangleList] = [], faces = 0
        for f in 0..<3 {
            let u = (f + 1) % 3, w = (f + 2) % 3 // u × w points along +f
            for high in [false, true] {
                let fixed = high ? (sizes[f] - 1) * strides[f] : 0
                let side = grid(rows: sizes[w] - 1, columns: sizes[u] - 1) { row, column in
                    let n = nodeBase + fixed + column * strides[u] + row * strides[w]
                    let a = UInt32(n), b = UInt32(n + strides[u]), c = UInt32(n + strides[u] + strides[w]), d = UInt32(n + strides[w])
                    return high ? (a, b, c, d) : (a, d, c, b)
                }
                pieces += side.pieces
                faces += side.faceCount
            }
        }
        return (pieces, faces)
    }

    private static func grid(rows: Int, columns: Int, _ quad: @escaping (Int, Int) -> (UInt32, UInt32, UInt32, UInt32)) -> Faces {
        let ranges = Parallel.ranges(rows, minimum: max(1, 16_384 / max(columns, 1)))
        let results = Parallel.map(ranges.count) { r -> (TriangleList, Int) in
            var list = TriangleList(), faces = 0
            for row in ranges[r] {
                for column in 0..<columns {
                    let q = quad(row, column)
                    if appendQuad(&list, q.0, q.1, q.2, q.3) { faces += 1 }
                }
            }
            return (list, faces)
        }
        return (results.map(\.0), results.reduce(0) { $0 + $1.1 })
    }

    /// Polygon zones: each element's edges (the left element walks a face's nodes in order, the
    /// right one backward) chained into a loop, then fanned.
    static func polygons(_ p: TecplotMesh.Polytope, elements: Int) -> Faces {
        let faces = p.faceCount
        var counts = [Int](repeating: 0, count: elements + 1)
        for f in 0..<faces {
            let l = Int(p.left[f]), r = Int(p.right[f])
            if l >= 1, l <= elements { counts[l] += 1 }
            if r >= 1, r <= elements { counts[r] += 1 }
        }
        for e in 0..<elements { counts[e + 1] += counts[e] }
        var next = counts, edges = [UInt32](repeating: 0, count: counts[elements] * 2)
        for f in 0..<faces {
            let a = p.faceNodes[f * 2], b = p.faceNodes[f * 2 + 1]
            let l = Int(p.left[f]), r = Int(p.right[f])
            if l >= 1, l <= elements { edges[next[l - 1] * 2] = a; edges[next[l - 1] * 2 + 1] = b; next[l - 1] += 1 }
            if r >= 1, r <= elements { edges[next[r - 1] * 2] = b; edges[next[r - 1] * 2 + 1] = a; next[r - 1] += 1 }
        }
        let starts = counts, allEdges = edges
        let ranges = Parallel.ranges(elements, minimum: 4096)
        let results = Parallel.map(ranges.count) { r -> (TriangleList, Int) in
            var list = TriangleList(), made = 0
            var loop: [UInt32] = []
            for e in ranges[r] {
                let first = starts[e], n = starts[e + 1] - first
                guard n >= 3 else { continue }
                loop.removeAll(keepingCapacity: true)
                loop.append(allEdges[first * 2])
                var current = allEdges[first * 2 + 1]
                var closed = false
                for _ in 1..<n + 1 {
                    if current == loop[0] { closed = true; break }
                    loop.append(current)
                    guard let k = (0..<n).first(where: { allEdges[(first + $0) * 2] == current }) else { break }
                    current = allEdges[(first + k) * 2 + 1]
                }
                guard closed, loop.count >= 3 else { continue }
                loop.withUnsafeBufferPointer { list.appendFan($0.baseAddress!, loop.count, reversed: false) }
                made += 1
            }
            return (list, made)
        }
        return (results.map(\.0), results.reduce(0) { $0 + $1.1 })
    }

    /// Polyhedron zones: the faces with an element on one side only.
    static func polyhedronBoundary(_ p: TecplotMesh.Polytope) -> Faces {
        let ranges = Parallel.ranges(p.faceCount, minimum: 16_384)
        let o = p.faceOffsets.pointer, nodes = SharedPointer(p.faceNodes.pointer)
        let left = p.left.pointer, right = p.right.pointer
        let results = Parallel.map(ranges.count) { r -> (TriangleList, Int) in
            var list = TriangleList(), made = 0
            for f in ranges[r] {
                let hasLeft = left[f] > 0, hasRight = right[f] > 0
                guard hasLeft != hasRight else { continue }
                list.appendFan(nodes.base + Int(o[f]), Int(o[f + 1] - o[f]), reversed: hasLeft)
                made += 1
            }
            return (list, made)
        }
        return (results.map(\.0), results.reduce(0) { $0 + $1.1 })
    }

    /// Tetrahedron and brick zones: bricks with collapsed corners become tetrahedra, pyramids and
    /// prisms (Tecplot's convention), then the faces only one cell uses (`OuterFaces`).
    static func volume(_ connectivity: SharedArray<UInt32>, kind: TecplotZone.Kind) throws -> Faces {
        let cells = classify(connectivity, kind: kind)
        var outer = OuterFaces.Cells()
        for f in 0..<4 {
            outer.corners[f] = cells[f]
            outer.groups[f] = SharedArray<Int32>(count: cells[f].count / OuterFaces.cornerCounts[f]) // all 0: one group
        }
        let result = try OuterFaces.extract(outer)
        return (result.groups.flatMap(\.pieces), result.faceCount)
    }

    /// Corners by family (tetrahedra, pyramids, prisms, hexahedra), in the Gmsh/CGNS order.
    static func classify(_ connectivity: SharedArray<UInt32>, kind: TecplotZone.Kind) -> [SharedArray<UInt32>] {
        if kind == .tetrahedron {
            return [connectivity] + (1..<4).map { _ in SharedArray<UInt32>(count: 0) }
        }
        let elements = connectivity.count / 8, c = SharedPointer(connectivity.pointer)
        @inline(__always) func family(_ p: UnsafeMutablePointer<UInt32>) -> Int {
            if p[4] == p[5], p[5] == p[6], p[6] == p[7] { return p[2] == p[3] ? 0 : 1 }
            return p[2] == p[3] && p[6] == p[7] ? 2 : 3
        }
        let ranges = Parallel.ranges(elements, minimum: 16_384)
        let counts = Parallel.map(ranges.count) { r -> [Int] in
            var n = [0, 0, 0, 0]
            for e in ranges[r] { n[family(c.base + e * 8)] += 1 }
            return n
        }
        var starts = [[Int]](), totals = [0, 0, 0, 0]
        for n in counts { starts.append(totals); for f in 0..<4 { totals[f] += n[f] } }
        let out = (0..<4).map { SharedArray<UInt32>(count: totals[$0] * OuterFaces.cornerCounts[$0]) }
        let o = out.map { SharedPointer($0.pointer) }
        let picks: [[Int]] = [[0, 1, 2, 4], [0, 1, 2, 3, 4], [0, 1, 2, 4, 5, 6], [0, 1, 2, 3, 4, 5, 6, 7]]
        Parallel.forEach(ranges.count) { r in
            var next = starts[r]
            for e in ranges[r] {
                let p = c.base + e * 8, f = family(p), pick = picks[f]
                let dst = o[f].base + next[f] * pick.count
                for k in 0..<pick.count { dst[k] = p[pick[k]] }
                next[f] += 1
            }
        }
        return out
    }

    /// Turns a closed surface over if its normals point in (files disagree on node order).
    static func orientOutward(_ faces: Faces, nodes: SharedArray<Double>) -> Faces {
        let xyz = nodes.pointer
        guard let firstList = faces.pieces.first(where: { $0.count > 0 }) else { return faces }
        let o0 = Int(firstList.corners[0]) * 3
        let origin = SIMD3(xyz[o0], xyz[o0 + 1], xyz[o0 + 2])
        let pieces = faces.pieces
        let volumes = Parallel.map(pieces.count) { i -> Double in
            var sum = 0.0
            let corners = pieces[i].corners
            func point(_ n: UInt32) -> SIMD3<Double> {
                let k = Int(n) * 3
                return SIMD3(xyz[k], xyz[k + 1], xyz[k + 2]) - origin
            }
            for t in 0..<pieces[i].count {
                sum += simd_dot(point(corners[t * 3]), simd_cross(point(corners[t * 3 + 1]), point(corners[t * 3 + 2])))
            }
            return sum
        }
        guard volumes.reduce(0, +) < 0 else { return faces }
        let turned = Parallel.map(pieces.count) { i -> TriangleList in
            var list = pieces[i]
            list.turnOver()
            return list
        }
        return (turned, faces.faceCount)
    }
}
