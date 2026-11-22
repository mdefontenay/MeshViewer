/// The outer faces of volume cells: the faces only one cell uses (DESIGN.md §5.6), for meshes
/// that store no boundary faces (a Gmsh file with volume elements only).
///
/// Each face gets a 64-bit hash of its sorted corner nodes. Faces are bucketed by the hash's top
/// bits (a counting sort, in parallel: count per piece, then scatter), then each bucket, small
/// enough for the cache, goes through a local hash table: a hash seen once is an outer face. A 64-bit hash makes
/// a false match unlikely (≈ 10⁻⁵ at 40 M faces), so faces aren't compared node by node.
/// Outer faces keep the cell's own orientation (normals out of the cell).
enum OuterFaces {
    /// Volume cells by family (tet, pyramid, prism, hex): corners (4, 5, 6, 8 per cell, Gmsh order)
    /// and a part key per cell.
    struct Cells {
        var corners = (0..<4).map { _ in SharedArray<UInt32>(count: 0) }
        var groups = (0..<4).map { _ in SharedArray<Int32>(count: 0) }
    }

    struct Output {
        /// Physical groups (keys ≥ 1) first, then entities, by tag; triangles in pieces (a quad
        /// face is two, with its diagonal flagged, `TriangleFlags`).
        var groups: [(key: Int32, pieces: [TriangleList])]
        var faceCount: Int
    }

    static let cornerCounts = [4, 5, 6, 8]
    static let faceCounts = [4, 5, 5, 6]
    static let firstFace = [0, 4, 9, 14]
    /// Each family's faces, 4 corner slots each (−1: triangle), ordered so the normal points out.
    static let faceTable: [Int8] = [
        0, 2, 1, -1, 0, 1, 3, -1, 0, 3, 2, -1, 1, 2, 3, -1, // tet
        0, 3, 2, 1, 0, 1, 4, -1, 1, 2, 4, -1, 2, 3, 4, -1, 3, 0, 4, -1, // pyramid
        0, 2, 1, -1, 3, 4, 5, -1, 0, 1, 4, 3, 1, 2, 5, 4, 2, 0, 3, 5, // prism
        0, 3, 2, 1, 4, 5, 6, 7, 0, 1, 5, 4, 1, 2, 6, 5, 2, 3, 7, 6, 3, 0, 4, 7, // hex
    ]

    static func extract(_ cells: Cells) throws -> Output {
        let counts = (0..<4).map { cells.groups[$0].count }
        var starts5 = [0, 0, 0, 0, 0]
        for f in 0..<4 { starts5[f + 1] = starts5[f] + counts[f] }
        let cellStart = starts5
        let faceTotal = (0..<4).reduce(0) { $0 + counts[$1] * faceCounts[$1] }
        guard cellStart[4] < 1 << 29 else { throw MeshReadError.tooLarge }
        guard faceTotal > 0 else { return Output(groups: [], faceCount: 0) }

        // Buckets of ~32 K faces (their table fits in the L2 cache); few enough (≤ 1 K) that
        // the scatter's write streams stay cached.
        var bits = 1
        while bits < 10, faceTotal >> bits > 32_768 { bits += 1 }
        let bucketCount = 1 << bits, shift = UInt64(64 - bits)
        var jobs: [(family: Int, cells: Range<Int>)] = []
        for f in 0..<4 { jobs += Parallel.ranges(counts[f], minimum: 16_384).map { (f, $0) } }

        let table = faceTable
        let corners = cells.corners.map { SharedPointer($0.pointer) }
        /// Calls `body(hash, ref)` for each face of the job's cells; ref = (global cell << 3) | face.
        @inline(__always) func faces(_ job: (family: Int, cells: Range<Int>), _ body: (UInt64, UInt32) -> Void) {
            let f = job.family, n = cornerCounts[f], first = firstFace[f], faceCount = faceCounts[f]
            let c = corners[f].base
            table.withUnsafeBufferPointer { t in
                for cell in job.cells {
                    let nodes = c + cell * n
                    let ref = UInt32(cellStart[f] + cell) << 3
                    for k in 0..<faceCount {
                        let slots = t.baseAddress! + (first + k) * 4
                        let a = nodes[Int(slots[0])], b = nodes[Int(slots[1])], d = nodes[Int(slots[2])]
                        let e = slots[3] < 0 ? UInt32.max : nodes[Int(slots[3])]
                        body(hash(a, b, d, e), ref | UInt32(k))
                    }
                }
            }
        }

        // 1. Faces per bucket per job, then where each job's faces of a bucket go.
        let perJob = Parallel.map(jobs.count) { j -> [Int32] in
            var row = [Int32](repeating: 0, count: bucketCount)
            faces(jobs[j]) { h, _ in row[Int(h >> shift)] += 1 }
            return row
        }
        var starts = [Int](repeating: 0, count: jobs.count * bucketCount)
        var bucketStart = [Int](repeating: 0, count: bucketCount + 1)
        var running = 0
        for b in 0..<bucketCount {
            bucketStart[b] = running
            for j in 0..<jobs.count {
                starts[j * bucketCount + b] = running
                running += Int(perJob[j][b])
            }
        }
        bucketStart[bucketCount] = running
        try Task.checkCancellation()

        // 2. Scatter hashes and refs.
        let hashes = SharedArray<UInt64>(count: faceTotal), refs = SharedArray<UInt32>(count: faceTotal)
        let h = SharedPointer(hashes.pointer), r = SharedPointer(refs.pointer)
        Parallel.forEach(jobs.count) { j in
            var next = Array(starts[(j * bucketCount)..<((j + 1) * bucketCount)])
            faces(jobs[j]) { hash, ref in
                let b = Int(hash >> shift)
                h[next[b]] = hash
                r[next[b]] = ref
                next[b] += 1
            }
        }
        try Task.checkCancellation()

        // 3. Per bucket: count each hash in a local open-addressing table (linear probing on the
        // hash's low bits, which the bucket didn't use), then keep the faces counted once.
        let groups = cells.groups.map { SharedPointer($0.pointer) }
        let bucketRanges = Parallel.ranges(bucketCount, minimum: 1)
        let firstHalf = TriangleFlags.fan(earlier: false, later: true)
        let secondHalf = TriangleFlags.fan(earlier: true, later: false)
        let pieces = Parallel.map(bucketRanges.count) { i -> (groups: [Int32: TriangleList], faces: Int) in
            var out: [Int32: TriangleList] = [:]
            var found = 0
            let largest = bucketRanges[i].map { bucketStart[$0 + 1] - bucketStart[$0] }.max() ?? 0
            var capacity = 16
            while capacity < 2 * largest { capacity <<= 1 }
            let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: capacity)
            let seen = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            let slots = UnsafeMutablePointer<UInt32>.allocate(capacity: max(largest, 1))
            defer { keys.deallocate(); seen.deallocate(); slots.deallocate() }
            table.withUnsafeBufferPointer { t in
                for b in bucketRanges[i] {
                    let first = bucketStart[b], count = bucketStart[b + 1] - first
                    var size = 16
                    while size < 2 * count { size <<= 1 }
                    let mask = size - 1
                    keys.update(repeating: 0, count: size)
                    for k in 0..<count {
                        let key = h[first + k] | 1 // 0 marks an empty slot
                        var slot = Int(truncatingIfNeeded: key) & mask
                        while keys[slot] != 0 && keys[slot] != key { slot = (slot + 1) & mask }
                        if keys[slot] == 0 { keys[slot] = key; seen[slot] = 1 } else { seen[slot] = 2 }
                        slots[k] = UInt32(slot)
                    }
                    for k in 0..<count where seen[Int(slots[k])] == 1 {
                        let ref = Int(r[first + k]), global = ref >> 3, face = ref & 7
                        var f = 0
                        while global >= cellStart[f + 1] { f += 1 }
                        let cell = global - cellStart[f]
                        let nodes = corners[f].base + cell * cornerCounts[f]
                        let corner = t.baseAddress! + (firstFace[f] + face) * 4
                        let a = nodes[Int(corner[0])], b = nodes[Int(corner[1])], c = nodes[Int(corner[2])]
                        let key = groups[f][cell]
                        if corner[3] >= 0 {
                            out[key, default: TriangleList()].append(a, b, c, flags: firstHalf)
                            out[key, default: TriangleList()].append(a, c, nodes[Int(corner[3])], flags: secondHalf)
                        } else {
                            out[key, default: TriangleList()].append(a, b, c)
                        }
                        found += 1
                    }
                }
            }
            return (out, found)
        }
        var merged: [Int32: [TriangleList]] = [:]
        for piece in pieces { for (key, triangles) in piece.groups { merged[key, default: []].append(triangles) } }
        let keys = merged.keys.sorted { a, b in (a >= 1) != (b >= 1) ? a >= 1 : abs(a) < abs(b) }
        return Output(groups: keys.map { ($0, merged[$0] ?? []) }, faceCount: pieces.reduce(0) { $0 + $1.faces })
    }

    /// Hash of a face's corner nodes, whatever their order (`d` is `UInt32.max` for a triangle).
    @inline(__always)
    static func hash(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt64 {
        // Sorting network for four values.
        var (a, b, c, d) = (a, b, c, d)
        if a > b { swap(&a, &b) }
        if c > d { swap(&c, &d) }
        if a > c { swap(&a, &c) }
        if b > d { swap(&b, &d) }
        if b > c { swap(&b, &c) }
        var x = (UInt64(a) << 32 | UInt64(b)) &* 0x9E37_79B9_7F4A_7C15
        x ^= (UInt64(c) << 32 | UInt64(d)) &+ 0x632B_E59B_D9B4_E019
        x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
        x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
        return x ^ (x >> 31)
    }
}
