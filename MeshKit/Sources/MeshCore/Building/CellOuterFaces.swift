/// The outer faces of volume cells in CSR (`VolumeCells`' layout: any mix of fixed types and
/// polyhedra), with the cell each triangle comes from (cell fields drawn on the outside). The same
/// method as `OuterFaces` (DESIGN.md §5.6): a 64-bit hash per face (sorted corners for up to four,
/// an order-free sum beyond), a counting sort into cache-sized buckets in parallel, a local table
/// per bucket; a face seen once is outside. Faces keep the cell's orientation (normals out).
enum CellOuterFaces {
    struct Output {
        /// Triangles in pieces, a quad or polygon fanned with its cuts flagged (`TriangleFlags`).
        var pieces: [TriangleList]
        /// Each piece's triangles' cells.
        var cells: [[UInt32]]
        var faceCount: Int
    }

    /// - Parameters: `types` (`CellType` raw values), `offsets` (one more than cells), `nodes`
    ///   (corners in CGNS order; a polyhedron's entries are face numbers into `faces`, top bit set
    ///   when the face points into the cell).
    static func extract(types: SharedArray<UInt8>, offsets: SharedArray<UInt32>, nodes: SharedArray<UInt32>,
                        faces: PolyhedronFaces?) throws -> Output {
        let cellCount = types.count
        guard cellCount < 1 << 40 else { throw MeshReadError.tooLarge }
        let t = SharedPointer(types.pointer), o = SharedPointer(offsets.pointer), n = SharedPointer(nodes.pointer)
        let faceOffsets = faces.map { SharedPointer($0.offsets.pointer) }, faceNodes = faces.map { SharedPointer($0.nodes.pointer) }
        let table = OuterFaces.faceTable
        let polyhedron = CellType.polyhedron.rawValue
        let jobs = Parallel.ranges(cellCount, minimum: 16_384)

        @inline(__always) func faceCount(_ c: Int) -> Int {
            let type = t[c]
            return type == polyhedron ? Int(o[c + 1] - o[c]) : OuterFaces.faceCounts[Int(type)]
        }
        /// A face's corners into `out` (outward), returns how many.
        @inline(__always) func corners(_ c: Int, _ k: Int, _ out: inout [UInt32]) -> Int {
            let type = Int(t[c])
            if type == Int(polyhedron) {
                guard let faceOffsets, let faceNodes else { return 0 }
                let entry = n[Int(o[c]) + k], f = Int(entry & ~PolyhedronFaces.reversed)
                let start = Int(faceOffsets[f]), count = Int(faceOffsets[f + 1]) - start
                if out.count < count { out = [UInt32](repeating: 0, count: count) }
                let inward = entry & PolyhedronFaces.reversed != 0
                for j in 0..<count { out[j] = faceNodes[start + (inward ? count - 1 - j : j)] }
                return count
            }
            let base = Int(o[c]), slots = (OuterFaces.firstFace[type] + k) * 4
            if out.count < 4 { out = [UInt32](repeating: 0, count: 4) }
            out[0] = n[base + Int(table[slots])]; out[1] = n[base + Int(table[slots + 1])]; out[2] = n[base + Int(table[slots + 2])]
            if table[slots + 3] < 0 { return 3 }
            out[3] = n[base + Int(table[slots + 3])]
            return 4
        }
        @inline(__always) func hash(_ face: [UInt32], _ count: Int) -> UInt64 {
            if count <= 4 { return OuterFaces.hash(face[0], face[1], face[2], count == 4 ? face[3] : UInt32.max) }
            var sum: UInt64 = 0, mixed: UInt64 = 0
            for j in 0..<count {
                var x = UInt64(face[j]) &* 0x9E37_79B9_7F4A_7C15
                x = (x ^ (x >> 29)) &* 0xBF58_476D_1CE4_E5B9
                sum = sum &+ x
                mixed ^= x >> 7
            }
            var h = sum ^ (mixed &* 0x94D0_49BB_1331_11EB) ^ UInt64(count)
            h = (h ^ (h >> 31)) &* 0xD6E8_FEB8_6659_FD93
            return h ^ (h >> 32)
        }
        func eachFace(_ cells: Range<Int>, _ body: (UInt64, UInt64) -> Void) {
            var face: [UInt32] = []
            for c in cells {
                for k in 0..<faceCount(c) {
                    let count = corners(c, k, &face)
                    guard count >= 3 else { continue }
                    body(hash(face, count), UInt64(c) << 20 | UInt64(k))
                }
            }
        }

        let faceTotal = Parallel.map(jobs.count) { j in jobs[j].reduce(0) { $0 + faceCount($1) } }.reduce(0, +)
        guard faceTotal > 0 else { return Output(pieces: [], cells: [], faceCount: 0) }
        var bits = 1
        while bits < 10, faceTotal >> bits > 32_768 { bits += 1 }
        let bucketCount = 1 << bits, shift = UInt64(64 - bits)

        // 1. Faces per bucket per job, then where each job's faces of a bucket go.
        let perJob = Parallel.map(jobs.count) { j -> [Int32] in
            var row = [Int32](repeating: 0, count: bucketCount)
            eachFace(jobs[j]) { h, _ in row[Int(h >> shift)] += 1 }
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
        let hashes = SharedArray<UInt64>(count: running), refs = SharedArray<UInt64>(count: running)
        let h = SharedPointer(hashes.pointer), r = SharedPointer(refs.pointer)
        Parallel.forEach(jobs.count) { j in
            var next = Array(starts[(j * bucketCount)..<((j + 1) * bucketCount)])
            eachFace(jobs[j]) { hash, ref in
                let b = Int(hash >> shift)
                h[next[b]] = hash
                r[next[b]] = ref
                next[b] += 1
            }
        }
        try Task.checkCancellation()

        // 3. Per bucket: a hash seen once is an outer face; its triangles and cell.
        let bucketRanges = Parallel.ranges(bucketCount, minimum: 1)
        let pieces = Parallel.map(bucketRanges.count) { i -> (list: TriangleList, cells: [UInt32], faces: Int) in
            var list = TriangleList()
            var cells: [UInt32] = []
            var found = 0
            let largest = bucketRanges[i].map { bucketStart[$0 + 1] - bucketStart[$0] }.max() ?? 0
            var capacity = 16
            while capacity < 2 * largest { capacity <<= 1 }
            let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: capacity)
            let seen = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            let slots = UnsafeMutablePointer<UInt32>.allocate(capacity: max(largest, 1))
            defer { keys.deallocate(); seen.deallocate(); slots.deallocate() }
            var face: [UInt32] = []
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
                    let ref = r[first + k], c = Int(ref >> 20), local = Int(ref & 0xF_FFFF)
                    let corners = corners(c, local, &face)
                    let before = list.count
                    face.withUnsafeBufferPointer { list.appendFan($0.baseAddress!, corners, reversed: false) }
                    for _ in before..<list.count { cells.append(UInt32(c)) }
                    found += 1
                }
            }
            return (list, cells, found)
        }
        return Output(pieces: pieces.map(\.list), cells: pieces.map(\.cells), faceCount: pieces.reduce(0) { $0 + $1.faces })
    }
}
