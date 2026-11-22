import Foundation
import simd

/// Feature edges, simple version (DESIGN.md §5.2): per part, the edges where the surface bends
/// more than `angle` (sharp), open borders (one triangle) and non-manifold edges (three or more).
/// The full version (smooth ridges, gap bridging, noise filtering, Lessons §6) comes later.
///
/// Edges join nodes, so they're shared by triangles across split normals. Each part is on its own:
/// an edge between two parts is a border of each. Computed in parallel like the weld: triangle
/// edges are bucketed by a hash of (node, node), then grouped per bucket in a small table.
public struct FeatureEdges: Sendable {
    /// Two nodes per edge, edges sorted by part.
    public let nodes: SharedArray<UInt32>
    /// The part of each edge.
    public let parts: SharedArray<UInt32>
    /// Edges of each part: `nodes[2 * range.lowerBound ..< 2 * range.upperBound]`.
    public let partRanges: [Range<Int>]
    /// Parts that are closed surfaces, consistently oriented: every edge has two triangles that
    /// run it in opposite directions. Only these have a volume (`PartVolumes`).
    public let closedParts: [Bool]

    public var count: Int { parts.count }

    /// Faces bending more than this make a feature edge (the smoothing angle, §2.4).
    public static let angle = 30.0 * Double.pi / 180

    public static func compute(_ model: MeshModel) throws -> FeatureEdges {
        let triangleCount = model.triangleCount
        let cornerCount = triangleCount * 3
        let index = model.indices.pointer, vertexNode = model.vertexNodes.pointer
        let triangleParts = model.triangleParts.pointer
        /// The triangle's part, without its flags (`TriangleFlags`).
        @inline(__always) func partOf(_ triangle: Int) -> UInt32 { triangleParts[triangle] & TriangleFlags.partMask }
        @inline(__always) func node(_ corner: Int) -> UInt32 { vertexNode[Int(index[corner])] }
        @inline(__always) func edgeKey(_ corner: Int) -> (UInt32, UInt32, Bool) {
            let first = corner / 3 * 3
            let a = node(corner), b = node(first + (corner - first + 1) % 3)
            return a < b ? (a, b, true) : (b, a, false) // forward: the triangle runs a → b
        }
        @inline(__always) func hash(_ a: UInt32, _ b: UInt32, _ part: UInt32) -> UInt64 {
            var h = (UInt64(a) << 32 | UInt64(b)) &* 0x9E37_79B9_7F4A_7C15
            h ^= UInt64(part) &* 0xC2B2_AE3D_27D4_EB4F
            h ^= h >> 31
            h &*= 0xBF58_476D_1CE4_E5B9
            return h ^ (h >> 29)
        }

        // Bucket the triangle edges (one per corner: corner k runs from node k to node k + 1).
        let ranges = Parallel.ranges(triangleCount).map { $0.lowerBound * 3 ..< $0.upperBound * 3 }
        let bits = max(0, Int(log2(Double(max(cornerCount, 1)) / 1024).rounded(.up)))
        let bucketCount = 1 << bits, shift = 64 - bits
        let table = SharedArray<UInt32>(count: ranges.count * bucketCount)
        Parallel.forEach(ranges.count) { r in
            let row = table.pointer + r * bucketCount
            for c in ranges[r] {
                let (a, b, _) = edgeKey(c)
                row[Int(hash(a, b, partOf(c / 3)) >> shift)] += 1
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
                let (a, b, _) = edgeKey(c)
                let bucket = Int(hash(a, b, partOf(c / 3)) >> shift)
                sorted[Int(row[bucket])] = UInt32(c)
                row[bucket] += 1
            }
        }
        try Task.checkCancellation()

        // Per bucket: group equal (a, b, part) and keep the feature ones.
        let cosLimit = cos(angle)
        let positions = model.positions.pointer
        @inline(__always) func faceNormal(_ triangle: Int, flipped: Bool) -> SIMD3<Float> {
            func p(_ k: Int) -> SIMD3<Float> {
                let q = positions + Int(node(triangle * 3 + k)) * 3
                return SIMD3(q[0], q[1], q[2])
            }
            let a = p(0), n = simd_cross(p(1) - a, p(2) - a)
            let length = simd_length(n)
            guard length > 0 else { return .zero }
            return (flipped ? -n : n) / length
        }
        let groups = min(bucketCount, Parallel.width * 16)
        let found = Parallel.map(groups) { g -> (edges: [(a: UInt32, b: UInt32, part: UInt32)], open: Set<UInt32>) in
            var result: [(a: UInt32, b: UInt32, part: UInt32)] = []
            var open = Set<UInt32>()
            let firstBucket = bucketCount * g / groups, lastBucket = bucketCount * (g + 1) / groups
            var largest = 0
            for b in firstBucket..<lastBucket { largest = max(largest, starts[b + 1] - starts[b]) }
            guard largest > 0 else { return (result, open) }
            let capacity = max(16, 2 * largest).nextPowerOfTwoValue
            // Per slot: key, first corner, its direction, count; and the second corner if any.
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
                    let (a, b, _) = edgeKey(c)
                    let part = partOf(c / 3)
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
                    var isFeature = counts[s] != 2 // border or non-manifold
                    if isFeature { open.insert(part) }
                    if !isFeature {
                        let c1 = Int(first[s]), c2 = Int(second[s])
                        // Consistent neighbors run the shared edge in opposite directions;
                        // if not, one triangle is flipped and its normal must be too.
                        let flipped = edgeKey(c1).2 == edgeKey(c2).2
                        if flipped { open.insert(part) }
                        let n1 = faceNormal(c1 / 3, flipped: false), n2 = faceNormal(c2 / 3, flipped: flipped)
                        if n1 != .zero && n2 != .zero && Double(simd_dot(n1, n2)) < cosLimit { isFeature = true }
                    }
                    if isFeature { result.append((a, b, part)) }
                    first[s] = -1; second[s] = -1; counts[s] = 0
                }
                used.removeAll(keepingCapacity: true)
            }
            return (result, open)
        }
        try Task.checkCancellation()

        // Sort the edges by part (counting sort), so each part's edges are one range.
        let partCount = model.parts.count
        var perPart = [Int](repeating: 0, count: partCount + 1)
        var closedParts = [Bool](repeating: true, count: partCount)
        for group in found {
            for edge in group.edges { perPart[Int(edge.part) + 1] += 1 }
            for part in group.open { closedParts[Int(part)] = false }
        }
        for p in 0..<partCount { perPart[p + 1] += perPart[p] }
        let partRanges = (0..<partCount).map { perPart[$0]..<perPart[$0 + 1] }
        let total = perPart[partCount]
        let nodes = SharedArray<UInt32>(count: total * 2), parts = SharedArray<UInt32>(count: total)
        var cursor = perPart
        for group in found {
            for edge in group.edges {
                let e = cursor[Int(edge.part)]
                cursor[Int(edge.part)] += 1
                nodes[2 * e] = edge.a
                nodes[2 * e + 1] = edge.b
                parts[e] = edge.part
            }
        }
        return FeatureEdges(nodes: nodes, parts: parts, partRanges: partRanges, closedParts: closedParts)
    }
}

private extension Int {
    var nextPowerOfTwoValue: Int { self <= 1 ? 1 : 1 << (Int.bitWidth - (self - 1).leadingZeroBitCount) }
}
