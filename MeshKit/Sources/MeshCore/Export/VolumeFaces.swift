/// The faces of volume cells, matched in pairs, for the MSH exports (DESIGN.md §8.11): Fluent
/// lists every face with its two cells, Gmsh the boundary faces turned out of their cell.
///
/// A face is a ref, `cell << 3 | k` (the cell's k-th face, `OuterFaces.faceTable`, outward). Each
/// face gets a 64-bit hash of its sorted corners; its top bits choose a bucket of ~16 K faces. One
/// pass counts the faces per bucket; then the buckets are taken in bands of at most
/// `bandFaces` faces: a pass over the cells scatters the band's faces (32 bits of hash and the ref,
/// 8 bytes) and each bucket is sorted and matched on its own, comparing corners exactly. So the
/// memory is one band (32 MB), whatever the mesh, at the cost of a pass over the cells per band.
struct VolumeFaces {
    /// Faces in a band: 8 bytes each.
    static let bandFaces = 4 << 20
    static let bucketFaces = 16_384

    let cells: CellFaces

    init(_ cells: VolumeCells) throws {
        guard cells.typeCounts[Int(CellType.polyhedron.rawValue)] == 0 else { throw ExportError.polyhedraInMSH }
        guard cells.cellCount < 1 << 29 else { throw ExportError.tooLarge }
        self.cells = CellFaces(cells)
    }

    /// The faces of every cell, `cellCount` passes over the cells (for the progress).
    var faceTotal: Int { cells.faceTotal }

    /// Matches the faces band by band. For each batch of buckets (in parallel), `interior` gets a
    /// bucket's shared faces, `a << 32 | b` with face `a` of the first cell and `b` of the second,
    /// and returns bytes, which `write` gets in order with the bucket's pair count. Returns the
    /// boundary faces (one cell), sorted.
    /// - Parameter passes: called after each pass over the cells (the count, then each band).
    func match(interior: ((UnsafeBufferPointer<UInt64>) -> [UInt8])?, write: ([UInt8], Int) throws -> Void,
               passes: () throws -> Void) throws -> [UInt32] {
        let total = faceTotal
        guard total > 0 else { return [] }
        var bits = 1
        while bits < 16, total >> bits > Self.bucketFaces { bits += 1 }
        let bucketCount = 1 << bits, shift = UInt64(64 - bits)
        let jobs = Parallel.ranges(cells.count, minimum: 16_384)
        let cells = cells

        // 1. Faces per bucket per job.
        let perJob = Parallel.map(jobs.count) { j -> [Int32] in
            var row = [Int32](repeating: 0, count: bucketCount)
            row.withUnsafeMutableBufferPointer { row in
                cells.forEachFace(jobs[j]) { hash, _ in row[Int(hash >> shift)] += 1 }
            }
            return row
        }
        var bucketSizes = [Int](repeating: 0, count: bucketCount)
        for row in perJob { for b in 0..<bucketCount { bucketSizes[b] += Int(row[b]) } }
        try passes()

        // Bands of whole buckets.
        var bands: [Range<Int>] = []
        var first = 0, size = 0, largest = 0
        for b in 0..<bucketCount {
            if size > 0, size + bucketSizes[b] > Self.bandFaces {
                bands.append(first..<b)
                largest = max(largest, size)
                first = b
                size = 0
            }
            size += bucketSizes[b]
        }
        bands.append(first..<bucketCount)
        largest = max(largest, size)

        let entries = SharedArray<UInt64>(count: largest)
        let slots = SharedPointer(entries.pointer)
        var boundary: [UInt32] = []
        for band in bands {
            // 2. The band's faces, each job to its own slots.
            var bucketStart = [Int](repeating: 0, count: band.count + 1)
            for (i, b) in band.enumerated() { bucketStart[i + 1] = bucketStart[i] + bucketSizes[b] }
            var starts = [Int](repeating: 0, count: jobs.count * band.count)
            for (i, b) in band.enumerated() {
                var running = bucketStart[i]
                for j in 0..<jobs.count {
                    starts[j * band.count + i] = running
                    running += Int(perJob[j][b])
                }
            }
            let low = UInt64(band.lowerBound), width = band.count
            Parallel.forEach(jobs.count) { j in
                var next = Array(starts[(j * width)..<((j + 1) * width)])
                next.withUnsafeMutableBufferPointer { next in
                    cells.forEachFace(jobs[j]) { hash, ref in
                        let b = Int(truncatingIfNeeded: (hash >> shift) &- low)
                        guard b >= 0, b < width else { return }
                        slots[next[b]] = UInt64(UInt32(truncatingIfNeeded: hash)) << 32 | UInt64(ref)
                        next[b] += 1
                    }
                }
            }
            try passes()

            // 3. Each bucket sorted and matched; a batch of buckets at a time, written in order.
            var start = 0
            while start < width {
                let end = min(start + BatchWriter.batchSize, width)
                let results = Parallel.map(end - start) { i -> (bytes: [UInt8], pairs: Int, boundary: [UInt32], error: ExportError?) in
                    let range = bucketStart[start + i]..<bucketStart[start + i + 1]
                    let bucket = UnsafeMutableBufferPointer(start: slots.base + range.lowerBound, count: range.count)
                    return Self.matchBucket(bucket, cells, interior: interior)
                }
                for result in results {
                    if let error = result.error { throw error }
                    if result.pairs > 0 { try write(result.bytes, result.pairs) }
                    boundary += result.boundary
                }
                try Task.checkCancellation()
                start = end
            }
        }
        boundary.sort()
        return boundary
    }

    /// Sorts a bucket by hash, then pairs the faces with the same corners. The pairs are written
    /// over the bucket's start (there are fewer of them than entries) for `interior`.
    private static func matchBucket(_ bucket: UnsafeMutableBufferPointer<UInt64>, _ cells: CellFaces,
                                    interior: ((UnsafeBufferPointer<UInt64>) -> [UInt8])?)
        -> (bytes: [UInt8], pairs: Int, boundary: [UInt32], error: ExportError?) {
        var bucket = bucket
        bucket.sort()
        var boundary: [UInt32] = []
        var pairs = 0
        var i = 0
        let n = bucket.count
        while i < n {
            let hash = bucket[i] >> 32
            var j = i + 1
            while j < n, bucket[j] >> 32 == hash { j += 1 }
            if j - i == 1 {
                boundary.append(UInt32(truncatingIfNeeded: bucket[i]))
            } else {
                // Faces of the same hash: grouped by their exact corners (almost always one pair).
                var refs = (i..<j).map { UInt32(truncatingIfNeeded: bucket[$0]) }
                while let a = refs.first {
                    let key = cells.key(a)
                    let same = refs.filter { cells.key($0) == key }
                    refs.removeAll { cells.key($0) == key }
                    switch same.count {
                    case 1: boundary.append(a)
                    case 2:
                        bucket[pairs] = UInt64(same[0]) << 32 | UInt64(same[1])
                        pairs += 1
                    default: return ([], 0, [], .facesSharedByMoreThanTwoCells)
                    }
                }
            }
            i = j
        }
        let bytes = interior.map { $0(UnsafeBufferPointer(rebasing: bucket[0..<pairs])) } ?? []
        return (bytes, pairs, boundary, nil)
    }
}

/// The cells' faces read in place: a cell's type and corners, its faces from `OuterFaces.faceTable`.
struct CellFaces: @unchecked Sendable {
    let count: Int
    let faceTotal: Int
    private let types: UnsafePointer<UInt8>
    private let offsets: UnsafePointer<UInt32>
    private let nodes: UnsafePointer<UInt32>
    /// 4 slots per face (−1: a triangle), by family; each family's first face and face count.
    private let table = Self.table
    private let firstFace = Self.firstFace
    private let faceCounts = Self.faceCounts

    // Plain pointers for the inner loops (arrays would be retained and bounds-checked there).
    private nonisolated(unsafe) static let table = copy(OuterFaces.faceTable)
    private nonisolated(unsafe) static let firstFace = copy(OuterFaces.firstFace)
    private nonisolated(unsafe) static let faceCounts = copy(OuterFaces.faceCounts)

    private static func copy<T>(_ values: [T]) -> UnsafePointer<T> {
        let p = UnsafeMutablePointer<T>.allocate(capacity: values.count)
        p.initialize(from: values, count: values.count)
        return UnsafePointer(p)
    }

    init(_ cells: VolumeCells) {
        count = cells.cellCount
        types = UnsafePointer(cells.types.pointer)
        offsets = UnsafePointer(cells.offsets.pointer)
        nodes = UnsafePointer(cells.nodes.pointer)
        faceTotal = (0..<4).reduce(0) { $0 + cells.typeCounts[$1] * OuterFaces.faceCounts[$1] }
    }

    @inline(__always) func type(of cell: Int) -> Int { Int(types[cell]) }
    @inline(__always) func faceCount(of cell: Int) -> Int { faceCounts[Int(types[cell])] }

    /// Face `ref`'s corner count: 3 or 4.
    @inline(__always)
    func cornerCount(_ ref: UInt32) -> Int {
        (table + (firstFace[Int(types[Int(ref >> 3)])] + Int(ref & 7)) * 4)[3] < 0 ? 3 : 4
    }

    /// Face `ref`'s corners, outward from its cell (right-hand normal out); returns 3 or 4.
    @inline(__always)
    func corners(_ ref: UInt32, _ out: UnsafeMutablePointer<UInt32>) -> Int {
        let cell = Int(ref >> 3), k = Int(ref & 7)
        let c = nodes + Int(offsets[cell])
        let slots = table + (firstFace[Int(types[cell])] + k) * 4
        out[0] = c[Int(slots[0])]; out[1] = c[Int(slots[1])]; out[2] = c[Int(slots[2])]
        guard slots[3] >= 0 else { return 3 }
        out[3] = c[Int(slots[3])]
        return 4
    }

    /// The face's corners sorted (a triangle's fourth is `UInt32.max`): the same for both cells.
    func key(_ ref: UInt32) -> SIMD4<UInt32> {
        var f = SIMD4<UInt32>(repeating: .max)
        withUnsafeMutablePointer(to: &f) { p in
            p.withMemoryRebound(to: UInt32.self, capacity: 4) { _ = corners(ref, $0) }
        }
        return Self.sorted(f)
    }

    /// Four corners sorted (a sorting network).
    @inline(__always)
    static func sorted(_ f: SIMD4<UInt32>) -> SIMD4<UInt32> {
        var (a, b, c, d) = (f.x, f.y, f.z, f.w)
        if a > b { swap(&a, &b) }
        if c > d { swap(&c, &d) }
        if a > c { swap(&a, &c) }
        if b > d { swap(&b, &d) }
        if b > c { swap(&b, &c) }
        return SIMD4(a, b, c, d)
    }

    /// Calls `body(hash, ref)` for each face of the cells in `range`.
    @inline(__always)
    func forEachFace(_ range: Range<Int>, _ body: (UInt64, UInt32) -> Void) {
        for cell in range {
            let t = Int(types[cell]), c = nodes + Int(offsets[cell])
            let first = firstFace[t]
            for k in 0..<faceCounts[t] {
                let slots = table + (first + k) * 4
                let e = slots[3] < 0 ? UInt32.max : c[Int(slots[3])]
                body(OuterFaces.hash(c[Int(slots[0])], c[Int(slots[1])], c[Int(slots[2])], e), UInt32(cell << 3 | k))
            }
        }
    }
}
