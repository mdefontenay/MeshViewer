import Foundation
import simd

/// Turns triangle corners into the drawn surface (DESIGN.md §2.2–2.4), in parallel:
///
/// 1. Bounds (and a check that every coordinate is a number). The center becomes the origin.
/// 2. **Weld**: corners at exactly the same position become one node. Corners are sorted into
///    buckets by a hash of their position (a counting sort), then each bucket is deduplicated
///    with a small hash table that fits in the core's cache.
/// 3. **Normals**: face normals and corner angles are computed during the bucket sort, while
///    each triangle is in cache. Then, per node, corners are grouped by face normal: faces
///    meeting at more than `smoothingAngle` get separate render vertices (a sharp edge); each
///    group's normal is the angle-weighted average of its faces.
/// 4. Nodes and render vertices are numbered in order of first use in the file (prefix sums),
///    so the GPU reads positions mostly in order.
///
/// Readers that cut quads and polygons into triangles pass `triangleFlags` (`TriangleFlags`, a
/// byte per triangle): they end up in the triangles' part words.
///
/// Temporary memory: 20 bytes per corner on top of the result (600 MB at 10 M triangles).
package enum SurfaceBuilder {
    /// Faces meeting at more than this angle are shaded with separate normals.
    /// Same angle as feature edges (Lessons §6).
    static let smoothingAngle = 30.0 * Double.pi / 180

    package static func build<Source: CornerPositions>(
        _ source: Source, partNames: [String], runs: [PartRun],
        partAssemblies: [Int?] = [], assemblies: [PartAssembly] = [], volumeInfo: VolumeMeshInfo? = nil,
        triangleFlags: SharedArray<UInt8>? = nil, pieceStarts: [Int] = []
    ) throws -> MeshModel {
        let cornerCount = source.cornerCount
        guard cornerCount >= 3 else { throw MeshReadError.noTriangles }
        guard cornerCount < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        let triangleCount = cornerCount / 3
        // Corner ranges that start at a triangle, so a triangle's corners are handled together.
        let ranges = Parallel.ranges(triangleCount).map { $0.lowerBound * 3 ..< $0.upperBound * 3 }
        let signposter = Diagnostics.io

        // 1. Bounds.
        let box = try signposter.withIntervalSignpost("Bounds") {
            try bounds(source, ranges: ranges)
        }
        try Task.checkCancellation()
        let center = box.center

        // 2–3. Weld and group normals.
        let sorted = signposter.withIntervalSignpost("Bucket") {
            bucketSort(source, ranges: ranges)
        }
        try Task.checkCancellation()
        let links = SharedArray<UInt64>(count: cornerCount)   // corner → (first corner of its render vertex) << 32 | first corner of its node
        let packed = SharedArray<UInt32>(count: cornerCount)  // at a render vertex's first corner: its packed normal, later its id
        signposter.withIntervalSignpost("Weld and normals") {
            weld(source, sorted: sorted, links: links, packedNormals: packed)
        }
        try Task.checkCancellation()

        // 4. Number nodes and render vertices in order of first use.
        let counts = Parallel.map(ranges.count) { r -> (nodes: Int, vertices: Int) in
            var nodes = 0, vertices = 0
            let link = links.pointer
            for c in ranges[r] {
                let l = link[c]
                if UInt32(truncatingIfNeeded: l) == UInt32(c) { nodes += 1 }
                if UInt32(truncatingIfNeeded: l >> 32) == UInt32(c) { vertices += 1 }
            }
            return (nodes, vertices)
        }
        var nodeBase = [Int](), vertexBase = [Int]()
        var nodeCount = 0, vertexCount = 0
        for count in counts {
            nodeBase.append(nodeCount)
            vertexBase.append(vertexCount)
            nodeCount += count.nodes
            vertexCount += count.vertices
        }

        let positions = SharedArray<Float>(count: nodeCount * 3)
        let normals = SharedArray<Float>(count: vertexCount * 3)
        let vertexNodes = SharedArray<UInt32>(count: vertexCount)
        let indices = SharedArray<UInt32>(count: cornerCount)
        // Reused: corner → node id, at first corners only.
        let nodeIDs = sorted.buckets.rawPointer.bindMemory(to: UInt32.self, capacity: cornerCount)
        signposter.withIntervalSignpost("Number") {
            Parallel.forEach(ranges.count) { r in
                var node = nodeBase[r], vertex = vertexBase[r]
                let xyz = positions.pointer, nxyz = normals.pointer
                let link = links.pointer, packed = packed.pointer, ids = nodeIDs
                for c in ranges[r] {
                    let l = link[c]
                    if UInt32(truncatingIfNeeded: l) == UInt32(c) {
                        let p = source.position(c) - center
                        xyz[node * 3] = Float(p.x)
                        xyz[node * 3 + 1] = Float(p.y)
                        xyz[node * 3 + 2] = Float(p.z)
                        ids[c] = UInt32(node)
                        node += 1
                    }
                    if UInt32(truncatingIfNeeded: l >> 32) == UInt32(c) {
                        let n = unpackNormal(packed[c])
                        nxyz[vertex * 3] = n.x
                        nxyz[vertex * 3 + 1] = n.y
                        nxyz[vertex * 3 + 2] = n.z
                        packed[c] = UInt32(vertex)
                        vertex += 1
                    }
                }
            }
            Parallel.forEach(ranges.count) { r in
                let link = links.pointer, packed = packed.pointer, ids = nodeIDs
                let out = indices.pointer, vertexNode = vertexNodes.pointer
                for c in ranges[r] {
                    let l = link[c]
                    let rep = Int(l >> 32)
                    let vertex = packed[rep]
                    if rep == c {
                        vertexNode[Int(vertex)] = ids[Int(UInt32(truncatingIfNeeded: l))]
                    }
                    out[c] = vertex
                }
            }
        }
        let table = PartTable(names: partNames, assemblies: partAssemblies, runs: runs, triangleCount: triangleCount,
                              flags: triangleFlags)
        let parts = signposter.withIntervalSignpost("Part bounds") {
            table.parts(bounds: table.bounds(indices: indices, vertexNodes: vertexNodes, positions: positions))
        }
        return MeshModel(
            origin: center,
            bounds: BoundingBox(min: box.min - center, max: box.max - center),
            positions: positions, vertexNodes: vertexNodes, normals: normals,
            indices: indices, triangleParts: table.triangleParts, triangleRuns: table.runs, parts: parts, assemblies: assemblies,
            volumeInfo: volumeInfo, pieceStarts: pieceStarts)
    }

    // MARK: - Steps

    private static func bounds<Source: CornerPositions>(
        _ source: Source, ranges: [Range<Int>]
    ) throws -> BoundingBox {
        let boxes = Parallel.map(ranges.count) { r -> BoundingBox? in
            var box = BoundingBox.empty
            var finite = true
            for c in ranges[r] {
                let p = source.position(c)
                finite = finite && all(p - p .== 0) // false for NaN and infinity
                box.formUnion(p)
            }
            return finite ? box : nil
        }
        var box = BoundingBox.empty
        for b in boxes {
            guard let b else { throw MeshReadError.invalidCoordinates }
            box.formUnion(b)
        }
        return box
    }

    struct Buckets {
        /// Corners grouped by bucket, in file order within each bucket:
        /// corner index in the low 32 bits, its packed shading (`packShading`) in the high 32 bits.
        let buckets: SharedArray<UInt64>
        let starts: [Int] // bucket b is buckets[starts[b] ..< starts[b + 1]]
        var count: Int { starts.count - 1 }
    }

    /// Counting sort of the corners by the top bits of their position hash. The scatter pass also
    /// computes each triangle's normal and corner angles while the triangle is in cache, so the
    /// weld (which visits corners in bucket order, all over the file) doesn't have to.
    private static func bucketSort<Source: CornerPositions>(
        _ source: Source, ranges: [Range<Int>]
    ) -> Buckets {
        let cornerCount = source.cornerCount
        // About 1024 corners per bucket: a bucket's table stays in L1/L2.
        let bits = max(0, Int(log2(Double(cornerCount) / 1024).rounded(.up)))
        let bucketCount = 1 << bits
        let shift = 64 - bits

        let table = SharedArray<UInt32>(count: ranges.count * bucketCount)
        Parallel.forEach(ranges.count) { r in
            let row = table.pointer + r * bucketCount
            for c in ranges[r] {
                row[Int(hash(key(source.position(c))) >> shift)] += 1
            }
        }
        // Counts → offsets, bucket-major so each bucket's corners stay in file order.
        var starts = [Int](repeating: 0, count: bucketCount + 1)
        var running = 0
        let t = table.pointer
        for b in 0..<bucketCount {
            starts[b] = running
            for r in 0..<ranges.count {
                let count = Int(t[r * bucketCount + b])
                t[r * bucketCount + b] = UInt32(running)
                running += count
            }
        }
        starts[bucketCount] = running

        let buckets = SharedArray<UInt64>(count: cornerCount)
        Parallel.forEach(ranges.count) { r in
            let row = table.pointer + r * bucketCount
            let out = buckets.pointer
            for first in stride(from: ranges[r].lowerBound, to: ranges[r].upperBound, by: 3) {
                let a = source.position(first), b = source.position(first + 1), c = source.position(first + 2)
                let ab = b - a, bc = c - b, ca = a - c
                let cross = simd_cross(ab, -ca)
                let length = simd_length(cross)
                let normal = length > 0 ? cross / length : .zero
                // Corner angles; all three corners share the cross product's length.
                func put(_ k: Int, _ p: SIMD3<Double>, _ angle: Float) {
                    let bucket = Int(hash(key(p)) >> shift)
                    out[Int(row[bucket])] = UInt64(packShading(normal: normal, angle: angle)) << 32 | UInt64(first + k)
                    row[bucket] += 1
                }
                // Single precision is enough: angles are stored in 8 bits.
                let sine = Float(length)
                put(0, a, atan2f(sine, Float(-simd_dot(ca, ab))))
                put(1, b, atan2f(sine, Float(-simd_dot(ab, bc))))
                put(2, c, atan2f(sine, Float(-simd_dot(bc, ca))))
            }
        }
        return Buckets(buckets: buckets, starts: starts)
    }

    private struct Cluster {
        var sum: SIMD3<Double>
        var direction: SIMD3<Double>
        var rep: UInt32
    }

    /// For every corner, `links` = (first corner of its smoothing group) << 32 | (first corner at
    /// the same position); `packedNormals` at each group's first corner = the group's normal.
    ///
    /// Each bucket is processed in small local arrays (cache-resident): every corner's position and
    /// face normal are read once, and each corner gets a single 8-byte write.
    private static func weld<Source: CornerPositions>(
        _ source: Source, sorted: Buckets, links: SharedArray<UInt64>, packedNormals: SharedArray<UInt32>
    ) {
        let groups = min(sorted.count, Parallel.width * 16)
        let cosLimit = cos(smoothingAngle)
        let starts = sorted.starts
        Parallel.forEach(groups) { g in
            let firstBucket = sorted.count * g / groups
            let lastBucket = sorted.count * (g + 1) / groups
            var largest = 0
            for b in firstBucket..<lastBucket { largest = max(largest, starts[b + 1] - starts[b]) }
            guard largest > 0 else { return }

            // Open-addressing table of local corner indices, sized for the largest bucket of this group.
            let capacity = max(16, (2 * largest).nextPowerOfTwo)
            let hashes = UnsafeMutablePointer<UInt64>.allocate(capacity: capacity)
            let heads = UnsafeMutablePointer<Int32>.allocate(capacity: capacity)
            let tails = UnsafeMutablePointer<Int32>.allocate(capacity: capacity)
            // Per corner of the bucket (local index): next corner at the same position, face normals.
            let keys = UnsafeMutablePointer<SIMD3<Double>>.allocate(capacity: largest)
            let next = UnsafeMutablePointer<Int32>.allocate(capacity: largest)
            let faceNormal = UnsafeMutablePointer<SIMD3<Double>>.allocate(capacity: largest)
            let faceAngle = UnsafeMutablePointer<Double>.allocate(capacity: largest)
            let order = UnsafeMutablePointer<Int>.allocate(capacity: largest)
            defer {
                keys.deallocate(); hashes.deallocate(); heads.deallocate(); tails.deallocate()
                next.deallocate(); faceNormal.deallocate(); faceAngle.deallocate(); order.deallocate()
            }
            var clusters: [Cluster] = []
            clusters.reserveCapacity(8)
            let link = links.pointer, packed = packedNormals.pointer

            for b in firstBucket..<lastBucket {
                let start = starts[b], stop = starts[b + 1]
                guard start < stop else { continue }
                let entries = sorted.buckets.pointer + start
                let mask = max(16, (2 * (stop - start)).nextPowerOfTwo) - 1
                heads.update(repeating: -1, count: mask + 1)

                // Read positions and shading first, in a loop without dependencies, so the CPU
                // overlaps the cache misses of these scattered reads.
                let count = stop - start
                for i in 0..<count {
                    let entry = entries[i]
                    keys[i] = key(source.position(Int(UInt32(truncatingIfNeeded: entry))))
                    (faceNormal[i], faceAngle[i]) = unpackShading(UInt32(truncatingIfNeeded: entry >> 32))
                }

                // Group the bucket's corners by exact position, keeping file order in each group.
                var nodes = 0
                for i in 0..<count {
                    let p = keys[i]
                    next[i] = -1
                    let h = hash(p)
                    var s = Int(truncatingIfNeeded: h) & mask
                    while true {
                        if heads[s] < 0 {
                            heads[s] = Int32(i); tails[s] = Int32(i); hashes[s] = h
                            order[nodes] = s
                            nodes += 1
                            break
                        }
                        if hashes[s] == h && keys[Int(heads[s])] == p {
                            next[Int(tails[s])] = Int32(i)
                            tails[s] = Int32(i)
                            break
                        }
                        s = (s + 1) & mask
                    }
                }

                // Per node: smoothing groups by face normal.
                for o in 0..<nodes {
                    var i = Int(heads[order[o]])
                    let nodeCorner = entries[i] & 0xFFFF_FFFF
                    clusters.removeAll(keepingCapacity: true)
                    while i >= 0 {
                        let normal = faceNormal[i]
                        var chosen = -1
                        if normal == .zero {
                            chosen = clusters.isEmpty ? -1 : 0 // degenerate triangle: shading doesn't matter
                        } else {
                            for j in clusters.indices where simd_dot(normal, clusters[j].direction) >= cosLimit {
                                chosen = j
                                break
                            }
                        }
                        if chosen < 0 {
                            clusters.append(Cluster(sum: .zero, direction: normal, rep: UInt32(truncatingIfNeeded: entries[i])))
                            chosen = clusters.count - 1
                        }
                        clusters[chosen].sum += normal * faceAngle[i]
                        let length = simd_length(clusters[chosen].sum)
                        if length > 0 { clusters[chosen].direction = clusters[chosen].sum / length }
                        link[Int(entries[i] & 0xFFFF_FFFF)] = UInt64(clusters[chosen].rep) << 32 | nodeCorner
                        i = Int(next[i])
                    }
                    for cluster in clusters {
                        packed[Int(cluster.rep)] = packNormal(cluster.direction)
                    }
                }
            }
        }
    }

    // MARK: - Small helpers

    /// -0 and +0 are the same position.
    @inline(__always)
    private static func key(_ p: SIMD3<Double>) -> SIMD3<Double> { p + 0.0 }

    @inline(__always)
    private static func hash(_ p: SIMD3<Double>) -> UInt64 {
        var h = p.x.bitPattern &* 0x9E37_79B9_7F4A_7C15
        h ^= (p.y.bitPattern &* 0xC2B2_AE3D_27D4_EB4F).rotateLeft(21)
        h ^= (p.z.bitPattern &* 0x1656_67B1_9E37_79F9).rotateLeft(42)
        // MurmurHash3 finalizer: spreads every input bit over the top bits used for buckets.
        h ^= h >> 33
        h &*= 0xFF51_AFD7_ED55_8CCD
        h ^= h >> 33
        h &*= 0xC4CE_B9FE_1A85_EC53
        h ^= h >> 33
        return h
    }

    /// A face normal and a corner angle in 32 bits: octahedral normal in 2 × 12 bits, angle in 8 bits.
    /// Plenty for shading weights. `UInt32.max` marks a degenerate triangle (no normal).
    @inline(__always)
    static func packShading(normal n: SIMD3<Double>, angle: Float) -> UInt32 {
        let l1 = abs(n.x) + abs(n.y) + abs(n.z)
        guard l1 > 0 else { return .max }
        var x = n.x / l1, y = n.y / l1
        if n.z < 0 {
            (x, y) = ((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1))
        }
        let qx = UInt32(((x * 0.5 + 0.5) * 4095).rounded())
        let qy = UInt32(((y * 0.5 + 0.5) * 4095).rounded())
        let qa = UInt32((min(max(angle / .pi, 0), 1) * 254).rounded()) // 255 is kept for the marker
        return qx | qy << 12 | qa << 24
    }

    @inline(__always)
    static func unpackShading(_ packed: UInt32) -> (normal: SIMD3<Double>, angle: Double) {
        guard packed != .max else { return (.zero, 0) }
        var x = Double(packed & 0xFFF) / 4095 * 2 - 1
        var y = Double(packed >> 12 & 0xFFF) / 4095 * 2 - 1
        let z = 1 - abs(x) - abs(y)
        if z < 0 {
            (x, y) = ((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1))
        }
        return (simd_normalize(SIMD3(x, y, z)), Double(packed >> 24) / 254 * .pi)
    }

    /// Octahedral encoding in 2 × 16 bits (used only between the weld and numbering passes).
    static func packNormal(_ n: SIMD3<Double>) -> UInt32 {
        let l1 = abs(n.x) + abs(n.y) + abs(n.z)
        guard l1 > 0 else { return packNormal(SIMD3(0, 0, 1)) }
        var x = n.x / l1, y = n.y / l1
        if n.z < 0 {
            (x, y) = ((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1))
        }
        let qx = UInt16(bitPattern: Int16((x * 32767).rounded()))
        let qy = UInt16(bitPattern: Int16((y * 32767).rounded()))
        return UInt32(qx) | UInt32(qy) << 16
    }

    static func unpackNormal(_ packed: UInt32) -> SIMD3<Float> {
        var x = Float(Int16(bitPattern: UInt16(truncatingIfNeeded: packed))) / 32767
        var y = Float(Int16(bitPattern: UInt16(truncatingIfNeeded: packed >> 16))) / 32767
        let z = 1 - abs(x) - abs(y)
        if z < 0 {
            (x, y) = ((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1))
        }
        return simd_normalize(SIMD3(x, y, z))
    }
}

private extension UInt64 {
    @inline(__always)
    func rotateLeft(_ n: UInt64) -> UInt64 { (self << n) | (self >> (64 - n)) }
}

private extension Int {
    var nextPowerOfTwo: Int { self <= 1 ? 1 : 1 << (Int.bitWidth - (self - 1).leadingZeroBitCount) }
}
