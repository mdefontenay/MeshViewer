import Foundation
import simd

/// A surface's triangle edges grouped by (node, node, part), in parallel (DESIGN.md §5.2): what
/// feature edges and feature faces are made of. Edges join nodes, so they're shared by triangles
/// across split normals; each part is on its own (an edge between two parts belongs to each).
/// Triangle edges are bucketed by a hash of (node, node, part), then grouped per bucket in a
/// small table, each group of buckets on its own core.
package enum EdgeGroups {
    /// One distinct edge. Corner k of a triangle runs from its node k to node k + 1.
    package struct Edge {
        package let a: UInt32, b: UInt32 // a < b
        package let part: UInt32
        /// Triangles that have it (stops counting at 255).
        package let count: Int
        /// Corners of the first two triangles that have it (`second` is -1 if there's only one).
        package let first: Int, second: Int
    }

    /// Calls `body` on every distinct edge. Groups of buckets run in parallel, each with its own
    /// `Result` (made by `initial`); the results come back in group order.
    package static func map<Result>(_ model: MeshModel, initial: () -> Result,
                                    _ body: (Edge, inout Result) -> Void) throws -> [Result] {
        let surface = SurfaceAccess(model)
        let triangleCount = model.triangleCount
        let cornerCount = triangleCount * 3
        @inline(__always) func hash(_ a: UInt32, _ b: UInt32, _ part: UInt32) -> UInt64 {
            var h = (UInt64(a) << 32 | UInt64(b)) &* 0x9E37_79B9_7F4A_7C15
            h ^= UInt64(part) &* 0xC2B2_AE3D_27D4_EB4F
            h ^= h >> 31
            h &*= 0xBF58_476D_1CE4_E5B9
            return h ^ (h >> 29)
        }

        // Bucket the triangle edges (one per corner).
        let ranges = Parallel.ranges(triangleCount).map { $0.lowerBound * 3 ..< $0.upperBound * 3 }
        let bits = max(0, Int(log2(Double(max(cornerCount, 1)) / 1024).rounded(.up)))
        let bucketCount = 1 << bits, shift = 64 - bits
        let table = SharedArray<UInt32>(count: ranges.count * bucketCount)
        Parallel.forEach(ranges.count) { r in
            let row = table.pointer + r * bucketCount
            for c in ranges[r] {
                let (a, b, _) = surface.edgeKey(c)
                row[Int(hash(a, b, surface.part(c / 3)) >> shift)] += 1
            }
        }
        var starts = [Int](repeating: 0, count: bucketCount + 1)
        var running = 0
        for bucket in 0..<bucketCount {
            starts[bucket] = running
            for r in 0..<ranges.count {
                let count = Int(table[r * bucketCount + bucket])
                table[r * bucketCount + bucket] = UInt32(running)
                running += count
            }
        }
        starts[bucketCount] = running
        let sorted = SharedArray<UInt32>(count: cornerCount)
        Parallel.forEach(ranges.count) { r in
            let row = table.pointer + r * bucketCount
            for c in ranges[r] {
                let (a, b, _) = surface.edgeKey(c)
                let bucket = Int(hash(a, b, surface.part(c / 3)) >> shift)
                sorted[Int(row[bucket])] = UInt32(c)
                row[bucket] += 1
            }
        }
        try Task.checkCancellation()

        // Per bucket: group equal (a, b, part).
        let groups = min(bucketCount, Parallel.width * 16)
        return Parallel.map(groups) { g -> Result in
            var result = initial()
            let firstBucket = bucketCount * g / groups, lastBucket = bucketCount * (g + 1) / groups
            var largest = 0
            for b in firstBucket..<lastBucket { largest = max(largest, starts[b + 1] - starts[b]) }
            guard largest > 0 else { return result }
            let capacity = max(16, 2 * largest).nextPowerOfTwoValue
            // Per slot: key, first corner, count; and the second corner if any.
            var keys = [(UInt32, UInt32, UInt32)](repeating: (0, 0, 0), count: capacity)
            var first = [Int32](repeating: -1, count: capacity)
            var second = [Int32](repeating: -1, count: capacity)
            var counts = [UInt8](repeating: 0, count: capacity)
            var used: [Int] = []
            used.reserveCapacity(largest)
            for bucket in firstBucket..<lastBucket {
                let mask = max(16, 2 * (starts[bucket + 1] - starts[bucket])).nextPowerOfTwoValue - 1
                for i in starts[bucket]..<starts[bucket + 1] {
                    let c = Int(sorted[i])
                    let (a, b, _) = surface.edgeKey(c)
                    let part = surface.part(c / 3)
                    var s = Int(truncatingIfNeeded: hash(a, b, part) >> 8) & mask
                    while true {
                        if first[s] < 0 {
                            keys[s] = (a, b, part); first[s] = Int32(c); counts[s] = 1; used.append(s)
                            break
                        }
                        if keys[s] == (a, b, part) {
                            if counts[s] == 1 { second[s] = Int32(c) }
                            counts[s] = counts[s] &+ (counts[s] < 255 ? 1 : 0)
                            break
                        }
                        s = (s + 1) & mask
                    }
                }
                for s in used {
                    let (a, b, part) = keys[s]
                    body(Edge(a: a, b: b, part: part, count: Int(counts[s]), first: Int(first[s]), second: Int(second[s])),
                         &result)
                    first[s] = -1; second[s] = -1; counts[s] = 0
                }
                used.removeAll(keepingCapacity: true)
            }
            return result
        }
    }
}

/// Reads a surface's triangles, corners and normals without copying (for the edge passes).
package struct SurfaceAccess: @unchecked Sendable {
    let index: UnsafeMutablePointer<UInt32>
    let vertexNode: UnsafeMutablePointer<UInt32>
    let triangleParts: UnsafeMutablePointer<UInt32>
    let positions: UnsafeMutablePointer<Float>

    package init(_ model: MeshModel) {
        index = model.indices.pointer
        vertexNode = model.vertexNodes.pointer
        triangleParts = model.triangleParts.pointer
        positions = model.positions.pointer
    }

    /// The triangle's part, without its flags (`TriangleFlags`).
    @inline(__always) package func part(_ triangle: Int) -> UInt32 { triangleParts[triangle] & TriangleFlags.partMask }
    @inline(__always) package func node(_ corner: Int) -> UInt32 { vertexNode[Int(index[corner])] }

    /// The edge from corner `corner` to the next one: its nodes in increasing order, and whether
    /// the triangle runs it that way.
    @inline(__always) package func edgeKey(_ corner: Int) -> (UInt32, UInt32, Bool) {
        let first = corner / 3 * 3
        let a = node(corner), b = node(first + (corner - first + 1) % 3)
        return a < b ? (a, b, true) : (b, a, false)
    }

    @inline(__always) func position(_ node: UInt32) -> SIMD3<Float> {
        let q = positions + Int(node) * 3
        return SIMD3(q[0], q[1], q[2])
    }

    /// The triangle's unit normal (zero if it has no area), negated if `flipped`.
    @inline(__always) func faceNormal(_ triangle: Int, flipped: Bool) -> SIMD3<Float> {
        let a = position(node(triangle * 3))
        let n = simd_cross(position(node(triangle * 3 + 1)) - a, position(node(triangle * 3 + 2)) - a)
        let length = simd_length(n)
        guard length > 0 else { return .zero }
        return (flipped ? -n : n) / length
    }

    /// Whether an edge with exactly two triangles is smooth: they bend by `angle` or less.
    /// Consistent neighbors run the shared edge in opposite directions; if not, one is flipped
    /// and its normal must be too (Lessons §6). `flipped` tells which case it was.
    @inline(__always) package func isSmooth(_ edge: EdgeGroups.Edge, cosLimit: Double) -> (smooth: Bool, flipped: Bool) {
        let flipped = edgeKey(edge.first).2 == edgeKey(edge.second).2
        let n1 = faceNormal(edge.first / 3, flipped: false), n2 = faceNormal(edge.second / 3, flipped: flipped)
        let bends = n1 != .zero && n2 != .zero && Double(simd_dot(n1, n2)) < cosLimit
        return (!bends, flipped)
    }
}

extension Int {
    var nextPowerOfTwoValue: Int { self <= 1 ? 1 : 1 << (Int.bitWidth - (self - 1).leadingZeroBitCount) }
}
