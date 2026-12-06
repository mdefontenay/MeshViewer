import Foundation
import simd

/// What Feature Face, Feature Edge and Feature Node select on a mesh (DESIGN.md §8.5), built once
/// in the background the first time one of those modes is chosen, so a click only looks things up:
///
/// - **Feature faces**: the regions of a part bounded by its feature edges (triangles joined across
///   smooth edges). Per triangle its face, and per face its triangles (for drawing it at once).
/// - **Feature edges**: chains of feature edge segments between feature nodes.
/// - **Feature nodes**: where chains end, meet (three or more segments) or turn by more than
///   `cornerAngle`.
///
/// Memory: 8 bytes per triangle and ~20 per feature segment. Numbers are global, each part's
/// consecutive (`partFirstFace`, `partFirstChain`), so a face's number in its part is a subtraction.
public final class FeatureTopology: Sendable {
    public let edges: FeatureEdges
    /// Per triangle: its feature face.
    public let triangleFaces: SharedArray<UInt32>
    /// Triangles by face: face f's are `faceTriangles[faceStarts[f] ..< faceStarts[f + 1]]`.
    public let faceTriangles: SharedArray<UInt32>
    public let faceStarts: SharedArray<UInt32>
    public let partFirstFace: [Int]
    /// Per feature segment: its chain; chains' segments in order along them.
    public let segmentChains: SharedArray<UInt32>
    public let chainSegments: SharedArray<UInt32>
    public let chainStarts: [Int]
    public let partFirstChain: [Int]
    /// One bit per node.
    private let featureNodeBits: SharedArray<UInt64>
    /// Open-addressing table of segments (+ 1, 0 = empty) by (a, b, part), for lookups.
    private let lookupTable: SharedArray<UInt32>

    /// A chain turning more than this at a node splits there (Lessons §6).
    public static let cornerAngle = 25.0 * Double.pi / 180

    public var faceCount: Int { faceStarts.count - 1 }
    public var chainCount: Int { chainStarts.count - 1 }

    public func triangles(ofFace face: Int) -> Range<Int> { Int(faceStarts[face])..<Int(faceStarts[face + 1]) }
    public func segments(ofChain chain: Int) -> Range<Int> { chainStarts[chain]..<chainStarts[chain + 1] }

    public func isFeatureNode(_ node: UInt32) -> Bool {
        featureNodeBits[Int(node) >> 6] & (1 << UInt64(node & 63)) != 0
    }

    /// The feature segment joining two nodes in a part, if they make one (one or two probes).
    public func segment(_ a: UInt32, _ b: UInt32, part: Int) -> Int? {
        let (a, b) = (min(a, b), max(a, b))
        let mask = lookupTable.count - 1
        var slot = Self.slot(a, b, UInt32(truncatingIfNeeded: part), mask: mask)
        while true {
            let entry = lookupTable[slot]
            guard entry != 0 else { return nil }
            let s = Int(entry) - 1
            if edges.parts[s] == UInt32(truncatingIfNeeded: part), edges.nodes[2 * s] == a || edges.nodes[2 * s + 1] == a,
               edges.nodes[2 * s] == b || edges.nodes[2 * s + 1] == b {
                return s
            }
            slot = (slot + 1) & mask
        }
    }

    @inline(__always) private static func slot(_ a: UInt32, _ b: UInt32, _ part: UInt32, mask: Int) -> Int {
        var h = (UInt64(a) << 32 | UInt64(b)) &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(part) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= h >> 29
        return Int(truncatingIfNeeded: h) & mask
    }

    public static func compute(_ model: MeshModel, edges: FeatureEdges) throws -> FeatureTopology {
        try FeatureTopology(model, edges: edges)
    }

    private init(_ model: MeshModel, edges: FeatureEdges) throws {
        self.edges = edges
        (triangleFaces, faceTriangles, faceStarts, partFirstFace) = try Self.faces(model)
        try Task.checkCancellation()
        (segmentChains, chainSegments, chainStarts, partFirstChain, featureNodeBits) = Self.chains(model, edges)
        lookupTable = Self.lookup(edges)
    }

    // MARK: - Faces

    private static func faces(_ model: MeshModel) throws
        -> (SharedArray<UInt32>, SharedArray<UInt32>, SharedArray<UInt32>, [Int]) {
        let surface = SurfaceAccess(model)
        let cosLimit = cos(FeatureEdges.angle)
        let pieceStarts = model.pieceStarts
        // Pairs of triangles joined by a smooth edge (the same rule as feature edges).
        let pairs = try EdgeGroups.map(model, initial: { [UInt64]() }) { edge, pairs in
            guard edge.count == 2,
                  FeatureEdges.joinsSmoothly(edge, surface, cosLimit: cosLimit, pieceStarts: pieceStarts).smooth else { return }
            pairs.append(UInt64(edge.first / 3) << 32 | UInt64(edge.second / 3))
        }
        try Task.checkCancellation()

        // Union-find over the pairs (path halving).
        let count = model.triangleCount
        let parentArray = SharedArray<UInt32>(count: count)
        let parent = parentArray.pointer
        for t in 0..<count { parent[t] = UInt32(t) }
        @inline(__always) func root(_ t: UInt32) -> UInt32 {
            var t = t
            while parent[Int(t)] != t {
                parent[Int(t)] = parent[Int(parent[Int(t)])]
                t = parent[Int(t)]
            }
            return t
        }
        for group in pairs {
            for pair in group {
                let a = root(UInt32(truncatingIfNeeded: pair >> 32)), b = root(UInt32(truncatingIfNeeded: pair))
                if a != b { parent[Int(max(a, b))] = min(a, b) }
            }
        }

        // Every triangle points at its root: the face's first triangle (unions keep the smaller).
        for t in 0..<count { parent[t] = root(UInt32(t)) }

        // Number the faces part by part, in file order: a face's root comes first, so it's
        // numbered when first met. `parent` becomes the triangle → face table.
        var runsByPart = [[TriangleRun]](repeating: [], count: model.parts.count)
        for run in model.triangleRuns { runsByPart[run.part].append(run) }
        var partFirstFace = [Int](repeating: 0, count: model.parts.count + 1)
        var faceSizes: [UInt32] = []
        for part in model.parts.indices {
            partFirstFace[part] = faceSizes.count
            for run in runsByPart[part] {
                for t in run.first..<(run.first + run.count) {
                    let r = Int(parent[t])
                    let face: UInt32
                    if r == t {
                        face = UInt32(faceSizes.count)
                        faceSizes.append(0)
                    } else {
                        face = parent[r] // the root was numbered already (it comes first)
                    }
                    parent[t] = face
                    faceSizes[Int(face)] += 1
                }
            }
        }
        partFirstFace[model.parts.count] = faceSizes.count

        // Triangles by face (counting sort).
        let starts = SharedArray<UInt32>(count: faceSizes.count + 1)
        for f in faceSizes.indices { starts[f + 1] = starts[f] + faceSizes[f] }
        let sorted = SharedArray<UInt32>(count: count)
        var cursor = [UInt32](repeating: 0, count: faceSizes.count)
        for f in faceSizes.indices { cursor[f] = starts[f] }
        for t in 0..<count {
            let f = Int(parent[t])
            sorted[Int(cursor[f])] = UInt32(t)
            cursor[f] += 1
        }
        return (parentArray, sorted, starts, partFirstFace)
    }

    // MARK: - Chains and nodes

    private static func chains(_ model: MeshModel, _ edges: FeatureEdges)
        -> (SharedArray<UInt32>, SharedArray<UInt32>, [Int], [Int], SharedArray<UInt64>) {
        let cosCorner = cos(cornerAngle)
        // Per node (reset after each part): segments at it (the first two), and whether it's a
        // corner (0 not known yet, 1 no, 2 yes). Flat arrays, no hashing: linear in the segments.
        let nodeCount = model.nodeCount, total = edges.count
        let degreeArray = SharedArray<UInt8>(count: nodeCount), cornerArray = SharedArray<UInt8>(count: nodeCount)
        let firstArray = SharedArray<Int32>(count: nodeCount), secondArray = SharedArray<Int32>(count: nodeCount)
        let visitedArray = SharedArray<Bool>(count: total)
        let bitsArray = SharedArray<UInt64>(count: (nodeCount + 63) / 64)
        let chainsArray = SharedArray<UInt32>(count: total), orderArray = SharedArray<UInt32>(count: total)
        var chainStarts = [0], partFirstChain: [Int] = []
        // Raw pointers for the whole walk: one random access each, no class or closure in the
        // loop (10 M triangles: 1.10 → 0.46 s, Lessons §6). The arrays live until the end.
        withExtendedLifetime((model.positions, edges.nodes, degreeArray, cornerArray, firstArray, secondArray, visitedArray)) {
            let nodes = edges.nodes.pointer, positions = model.positions.pointer
            let degree = degreeArray.pointer, cornerState = cornerArray.pointer
            let firstSegment = firstArray.pointer, secondSegment = secondArray.pointer
            let visited = visitedArray.pointer, bits = bitsArray.pointer
            let segmentChains = chainsArray.pointer, chainSegments = orderArray.pointer
            @inline(__always) func position(_ n: UInt32) -> SIMD3<Float> {
                let p = positions + Int(n) * 3
                return SIMD3(p[0], p[1], p[2])
            }
            @inline(__always) func other(_ s: Int, _ node: UInt32) -> UInt32 {
                nodes[2 * s] == node ? nodes[2 * s + 1] : nodes[2 * s]
            }
            @inline(__always) func isCorner(_ n: UInt32) -> Bool {
                let i = Int(n)
                if cornerState[i] == 0 {
                    var corner = degree[i] != 2
                    if !corner {
                        let p = position(n)
                        let d1 = simd_normalize(position(other(Int(firstSegment[i]), n)) - p)
                        let d2 = simd_normalize(position(other(Int(secondSegment[i]), n)) - p)
                        corner = Double(simd_dot(-d1, d2)) < cosCorner // turns more than the corner angle
                    }
                    cornerState[i] = corner ? 2 : 1
                    if corner { bits[i >> 6] |= 1 << UInt64(i & 63) }
                }
                return cornerState[i] == 2
            }
            var cursor = 0
            func walk(from start: UInt32, along first: Int) {
                let id = UInt32(chainStarts.count - 1)
                var node = start, s = first
                while !visited[s] {
                    visited[s] = true
                    segmentChains[s] = id
                    chainSegments[cursor] = UInt32(s)
                    cursor += 1
                    node = other(s, node)
                    guard !isCorner(node) else { break }
                    let a = Int(firstSegment[Int(node)]), b = Int(secondSegment[Int(node)])
                    s = a == s ? b : a
                }
                chainStarts.append(cursor)
            }
            for range in edges.partRanges {
                partFirstChain.append(chainStarts.count - 1)
                for k in (2 * range.lowerBound)..<(2 * range.upperBound) {
                    let i = Int(nodes[k]), s = Int32(k >> 1)
                    if degree[i] == 0 { firstSegment[i] = s } else if degree[i] == 1 { secondSegment[i] = s }
                    if degree[i] < 255 { degree[i] += 1 }
                }
                // Chains start at corners; what's left are closed loops.
                for s in range where !visited[s] {
                    if isCorner(nodes[2 * s]) {
                        walk(from: nodes[2 * s], along: s)
                    } else if isCorner(nodes[2 * s + 1]) {
                        walk(from: nodes[2 * s + 1], along: s)
                    }
                }
                for s in range where !visited[s] { walk(from: nodes[2 * s], along: s) }
                for k in (2 * range.lowerBound)..<(2 * range.upperBound) {
                    degree[Int(nodes[k])] = 0
                    cornerState[Int(nodes[k])] = 0
                }
            }
        }
        partFirstChain.append(chainStarts.count - 1)
        return (chainsArray, orderArray, chainStarts, partFirstChain, bitsArray)
    }

    private static func lookup(_ edges: FeatureEdges) -> SharedArray<UInt32> {
        let size = max(16, 2 * edges.count).nextPowerOfTwoValue, mask = size - 1
        let table = SharedArray<UInt32>(count: size)
        let nodes = edges.nodes.pointer, parts = edges.parts.pointer, slots = table.pointer
        for s in 0..<edges.count {
            let a = nodes[2 * s], b = nodes[2 * s + 1]
            var slot = Self.slot(min(a, b), max(a, b), parts[s], mask: mask)
            while slots[slot] != 0 { slot = (slot + 1) & mask }
            slots[slot] = UInt32(s + 1)
        }
        return table
    }
}
