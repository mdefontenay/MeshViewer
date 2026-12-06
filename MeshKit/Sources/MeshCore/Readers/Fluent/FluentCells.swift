import Foundation

/// The volume cells of a 3D Fluent mesh, read on first use (DESIGN.md §5.6). Fluent stores no
/// cell connectivity: only faces, each with its two cells. So every face (boundary and interior)
/// is read, the faces are gathered per cell, and each cell is rebuilt from its faces: 4 triangles
/// make a tetrahedron, a quad and 4 triangles a pyramid, 2 triangles and 3 quads a prism, 6 quads
/// a hexahedron, in the CGNS corner order; anything else (polyhedra, cells with split faces) stays
/// a polyhedron. Parent faces of refined zones (type 0x1f) are left out.
extension FluentReader {
    static func cells(_ file: MappedFile, _ scan: FluentScan, origin: SIMD3<Double>) throws -> VolumeCells {
        guard file.isUnchanged else { throw MeshReadError.fileChanged }
        let base = file.base
        let signposter = Diagnostics.io
        let start = ContinuousClock.now
        var phases: [(String, ContinuousClock.Instant)] = []
        let nodeTotal = max(scan.declaredNodes, scan.nodeSections.map(\.last).max() ?? 0)
        let cellTotal = max(scan.declaredCells, scan.cellZones.map(\.cells.upperBound).max() ?? 0)
        let sections = (scan.faceSections + scan.interiorSections).filter { $0.type != 0x1f }
        for section in scan.nodeSections + sections { file.prefetch(section.body) }

        let doubles = try signposter.withIntervalSignpost("Fluent cell nodes") {
            try readNodes(base, scan.nodeSections, total: nodeTotal)
        }
        let xyz = doubles.pointer
        let positions = VolumeCellBuilder.positions(count: nodeTotal, origin: origin) { i in
            SIMD3(xyz[i * 3], xyz[i * 3 + 1], xyz[i * 3 + 2])
        }
        try Task.checkCancellation()
        phases.append(("nodes", .now))

        let faces = try signposter.withIntervalSignpost("Fluent all faces") {
            try FaceRecords(base, sections, nodeTotal: nodeTotal, cellTotal: cellTotal)
        }
        try Task.checkCancellation()
        phases.append(("faces", .now))
        let cellFaces = signposter.withIntervalSignpost("Fluent faces per cell") { faces.perCell(cellTotal) }
        try Task.checkCancellation()
        phases.append(("faces per cell", .now))
        let (types, offsets, nodes, polyhedra) = try signposter.withIntervalSignpost("Fluent cell shapes") {
            try shapes(faces, cellFaces, cellTotal: cellTotal)
        }
        phases.append(("shapes", .now))

        var zoneNames: [String] = []
        var runs: [CellRun] = []
        for zone in scan.cellZones.sorted(by: { $0.cells.lowerBound < $1.cells.lowerBound }) {
            runs.append(CellRun(first: zone.cells.lowerBound - 1, count: zone.cells.count, zone: zoneNames.count))
            zoneNames.append(scan.zoneNames[zone.zone] ?? String(localized: "Zone \(zone.zone)"))
        }
        try Task.checkCancellation()
        let cells = try VolumeCellBuilder.finish(positions: positions, types: types, offsets: offsets, nodes: nodes,
                                                 polyhedronFaces: polyhedra, zoneNames: zoneNames, runs: runs)
        phases.append(("check", .now))
        var last = start
        let times = phases.map { name, time in
            defer { last = time }
            return "\(name) \((time - last) / .milliseconds(1))"
        }.joined(separator: ", ")
        Diagnostics.log.info("Fluent cells: \(faces.count) faces, \(cellTotal) cells (\(times, privacy: .public) ms)")
        return cells
    }

    /// Each cell's type and entries, in parallel: a first pass finds the types and sizes, a second
    /// writes the corners (or faces). The polyhedra's faces are every face of the file, if there are any.
    /// OpenFOAM's cells are rebuilt the same way (`OpenFOAMCells`).
    static func shapes(_ faces: FaceRecords, _ cellFaces: (starts: SharedArray<UInt32>, entries: SharedArray<UInt32>),
                               cellTotal: Int) throws
        -> (SharedArray<UInt8>, SharedArray<UInt32>, SharedArray<UInt32>, PolyhedronFaces?) {
        let types = SharedArray<UInt8>(count: cellTotal)
        let offsets = SharedArray<UInt32>(count: cellTotal + 1)
        let starts = cellFaces.starts.pointer, entries = cellFaces.entries.pointer
        let t = SharedPointer(types.pointer), o = SharedPointer(offsets.pointer)
        let ranges = Parallel.ranges(cellTotal)
        // 1. Types and sizes; a cell with fewer than 4 faces is invalid.
        let sums = Parallel.map(ranges.count) { r -> (size: Int, polyhedra: Int, bad: Int?) in
            withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 8) { corners in
                var size = 0, polyhedra = 0
                for c in ranges[r] {
                    let first = Int(starts[c]), count = Int(starts[c + 1]) - first
                    guard count >= 4 else { return (0, 0, c + 1) }
                    let type = faces.shape(entries + first, count, corners.baseAddress!)
                    t[c] = type.rawValue
                    let n = type == .polyhedron ? count : type.cornerCount
                    o[c] = UInt32(truncatingIfNeeded: n)
                    size += n
                    if type == .polyhedron { polyhedra += 1 }
                }
                return (size, polyhedra, nil)
            }
        }
        if let bad = sums.lazy.compactMap(\.bad).first {
            throw MeshReadError.invalidFluent(String(localized: "cell \(bad) has fewer than 4 faces."))
        }
        let total = sums.reduce(0) { $0 + $1.size }
        guard total < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        var rangeStarts: [Int] = []
        var running = 0
        for sum in sums { rangeStarts.append(running); running += sum.size }
        // 2. Offsets, then the entries.
        let nodes = SharedArray<UInt32>(count: total)
        let out = SharedPointer(nodes.pointer)
        Parallel.forEach(ranges.count) { r in
            withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 8) { corners in
                var at = rangeStarts[r]
                for c in ranges[r] {
                    let n = Int(o[c])
                    o[c] = UInt32(at)
                    let first = Int(starts[c])
                    if t[c] == CellType.polyhedron.rawValue {
                        for k in 0..<n { out[at + k] = entries[first + k] }
                    } else {
                        _ = faces.shape(entries + first, Int(starts[c + 1]) - first, corners.baseAddress!)
                        for k in 0..<n { out[at + k] = corners[k] }
                    }
                    at += n
                }
            }
        }
        offsets[cellTotal] = UInt32(total)
        let polyhedra = sums.contains { $0.polyhedra > 0 } ? faces.polyhedronFaces() : nil
        return (types, offsets, nodes, polyhedra)
    }
}

/// Every face of the file as records `n, node…, c0, c1` (zero-based nodes, one-based cells, 0 for
/// none), with where each starts. Fluent's right-hand normal points into c0 (`FluentReader.keep`).
struct FaceRecords: @unchecked Sendable {
    let records: SharedArray<UInt32>
    let starts: SharedArray<UInt32>
    var count: Int { starts.count - 1 }

    /// Records already made (OpenFOAM).
    init(records: SharedArray<UInt32>, starts: SharedArray<UInt32>) {
        self.records = records
        self.starts = starts
    }

    init(_ base: UnsafePointer<UInt8>, _ sections: [FluentScan.Section], nodeTotal: Int, cellTotal: Int) throws {
        var jobs: [(section: Int, range: Range<Int>)] = []
        for (i, section) in sections.enumerated() {
            if !section.binary {
                jobs += TextChunks.split(base, section.body).map { (i, $0) }
            } else if section.pieces.isEmpty {
                jobs += Parallel.ranges(section.count, minimum: 16_384).map { (i, $0) }
            } else {
                jobs += zip(section.pieces, section.pieces.dropFirst()).map { (i, $0..<$1) }
            }
        }
        let pieces = Parallel.map(jobs.count) { j -> (records: [UInt32], faces: Int, error: MeshReadError?) in
            Self.parse(base, sections[jobs[j].section], jobs[j].range, nodeTotal: nodeTotal, cellTotal: cellTotal)
        }
        if let error = pieces.lazy.compactMap(\.error).first { throw error }
        let length = pieces.reduce(0) { $0 + $1.records.count }, faceCount = pieces.reduce(0) { $0 + $1.faces }
        guard length < Int(UInt32.max), faceCount < Int(Int32.max) else { throw MeshReadError.tooLarge }
        records = SharedArray(count: length)
        starts = SharedArray(count: faceCount + 1)
        MSHReader.concatenate(pieces.map(\.records), into: records)
        var bases: [(record: Int, face: Int)] = []
        var record = 0, face = 0
        for piece in pieces {
            bases.append((record, face))
            record += piece.records.count
            face += piece.faces
        }
        let s = SharedPointer(starts.pointer), r = records.pointer
        Parallel.forEach(pieces.count) { i in
            var at = bases[i].record
            for f in bases[i].face..<(bases[i].face + pieces[i].faces) {
                s[f] = UInt32(at)
                at += Int(r[at]) + 3
            }
        }
        starts[faceCount] = UInt32(length)
    }

    /// One piece of a face section as records; errors for node or cell numbers out of range.
    private static func parse(_ base: UnsafePointer<UInt8>, _ section: FluentScan.Section, _ range: Range<Int>,
                              nodeTotal: Int, cellTotal: Int) -> (records: [UInt32], faces: Int, error: MeshReadError?) {
        var out: [UInt32] = []
        var faces = 0
        func checkCells(_ c0: Int, _ c1: Int) -> MeshReadError? {
            guard c0 >= 0, c1 >= 0, c0 <= cellTotal, c1 <= cellTotal, c0 > 0 || c1 > 0 else {
                return .invalidFluent(String(localized: "a face of zone \(section.zone) has cells \(c0) and \(c1); the file has \(cellTotal)."))
            }
            return nil
        }
        if !section.binary {
            var c = TextCursor(base, range)
            let fixed = section.kind == 0 || section.kind == 5 ? 0 : section.kind
            out.reserveCapacity(range.count / 4)
            while true {
                c.skipWhitespace()
                if c.isAtEnd { break }
                var n = fixed
                if n == 0 {
                    guard let x = c.hexInteger() else {
                        return ([], 0, TextError(offset: c.p - base, message: String(localized: "A face’s node count isn’t a number.")).error(in: base))
                    }
                    n = x
                }
                guard n >= 2, n <= 4096 else {
                    return ([], 0, TextError(offset: c.p - base, message: String(localized: "A face has \(n) nodes.")).error(in: base))
                }
                out.append(UInt32(n))
                for _ in 0..<n {
                    guard let v = c.hexInteger() else {
                        return ([], 0, TextError(offset: c.p - base, message: String(localized: "A face’s node number isn’t a number.")).error(in: base))
                    }
                    guard v >= 1, v <= nodeTotal else { return ([], 0, .vertexIndexOutOfRange(index: v, vertexCount: nodeTotal)) }
                    out.append(UInt32(v - 1))
                }
                guard let c0 = c.hexInteger(), let c1 = c.hexInteger() else {
                    return ([], 0, TextError(offset: c.p - base, message: String(localized: "A face doesn’t give its two cells.")).error(in: base))
                }
                if let error = checkCells(c0, c1) { return ([], 0, error) }
                out.append(UInt32(c0)); out.append(UInt32(c1))
                faces += 1
            }
            return (out, faces, nil)
        }
        let body = UnsafeRawPointer(base)
        @inline(__always) func int(_ q: UnsafeRawPointer, _ k: Int) -> Int {
            Int(q.loadUnaligned(fromByteOffset: k * 4, as: Int32.self).littleEndian)
        }
        /// A face whose `n` nodes start at `q`, then its two cells.
        @inline(__always) func add(_ q: UnsafeRawPointer, _ n: Int) -> MeshReadError? {
            out.append(UInt32(n))
            for k in 0..<n {
                let v = int(q, k)
                guard v >= 1, v <= nodeTotal else { return .vertexIndexOutOfRange(index: v, vertexCount: nodeTotal) }
                out.append(UInt32(v - 1))
            }
            let c0 = int(q, n), c1 = int(q, n + 1)
            if let error = checkCells(c0, c1) { return error }
            out.append(UInt32(c0)); out.append(UInt32(c1))
            faces += 1
            return nil
        }
        if section.pieces.isEmpty {
            let n = section.kind, stride = (n + 2) * 4
            out.reserveCapacity(range.count * (n + 3))
            for f in range {
                if let error = add(body + section.body.lowerBound + f * stride, n) { return ([], 0, error) }
            }
        } else {
            var offset = range.lowerBound
            while offset < range.upperBound {
                let n = int(body + offset, 0) // checked by the scan
                if let error = add(body + offset + 4, n) { return ([], 0, error) }
                offset += (n + 3) * 4
            }
        }
        return (out, faces, nil)
    }

    /// Each cell's faces (CSR): face number, with `PolyhedronFaces.reversed` when its normal points
    /// into the cell (the cell is its c0). Counted then scattered in one pass each over the faces.
    func perCell(_ cellTotal: Int) -> (starts: SharedArray<UInt32>, entries: SharedArray<UInt32>) {
        let ends = SharedArray<UInt32>(count: cellTotal + 1)
        let r = records.pointer, s = starts.pointer, e = ends.pointer
        var sides = 0
        for f in 0..<count {
            let at = Int(s[f]), n = Int(r[at])
            let c0 = Int(r[at + n + 1]), c1 = Int(r[at + n + 2])
            if c0 > 0 { e[c0 - 1] += 1; sides += 1 }
            if c1 > 0 { e[c1 - 1] += 1; sides += 1 }
        }
        var running: UInt32 = 0
        for c in 0..<cellTotal {
            running += e[c]
            e[c] = running // where the cell's faces end; the scatter moves it back to their start
        }
        e[cellTotal] = running
        let entries = SharedArray<UInt32>(count: sides)
        let out = entries.pointer
        for f in 0..<count {
            let at = Int(s[f]), n = Int(r[at])
            let c0 = Int(r[at + n + 1]), c1 = Int(r[at + n + 2])
            if c0 > 0 { e[c0 - 1] -= 1; out[Int(e[c0 - 1])] = UInt32(f) | PolyhedronFaces.reversed }
            if c1 > 0 { e[c1 - 1] -= 1; out[Int(e[c1 - 1])] = UInt32(f) }
        }
        return (ends, entries)
    }

    /// The cell's type from its faces; for a fixed type, its corners in `corners` (CGNS order).
    @inline(__always)
    func shape(_ entries: UnsafePointer<UInt32>, _ count: Int, _ corners: UnsafeMutablePointer<UInt32>) -> CellType {
        let r = records.pointer, s = starts.pointer
        @inline(__always) func at(_ k: Int) -> Int { Int(s[Int(entries[k] & ~PolyhedronFaces.reversed)]) }
        var triangles = 0, quads = 0, firstTriangle = -1, firstQuad = -1
        for k in 0..<count {
            switch r[at(k)] {
            case 3: triangles += 1; if firstTriangle < 0 { firstTriangle = k }
            case 4: quads += 1; if firstQuad < 0 { firstQuad = k }
            default: return .polyhedron
            }
        }
        let type: CellType
        let baseFace: Int
        switch (count, triangles, quads) {
        case (4, 4, 0): (type, baseFace) = (.tetrahedron, firstTriangle)
        case (5, 4, 1): (type, baseFace) = (.pyramid, firstQuad)
        case (5, 2, 3): (type, baseFace) = (.prism, firstTriangle)
        case (6, 0, 6): (type, baseFace) = (.hexahedron, firstQuad)
        default: return .polyhedron
        }
        // The base, turned so its normal points into the cell (toward the other corners).
        let b = at(baseFace), m = Int(r[b])
        let inward = entries[baseFace] & PolyhedronFaces.reversed != 0
        for k in 0..<m { corners[k] = r[b + 1 + (inward ? k : (m - k) % m)] }
        @inline(__always) func inBase(_ v: UInt32) -> Bool {
            for k in 0..<m where corners[k] == v { return true }
            return false
        }
        if type == .tetrahedron || type == .pyramid {
            // The apex: a node of a triangle that isn't in the base.
            for k in 0..<count where k != baseFace {
                let q = at(k)
                guard r[q] == 3 else { continue }
                for j in 1...3 where !inBase(r[q + j]) {
                    corners[m] = r[q + j]
                    return type
                }
            }
            return .polyhedron
        }
        // Prism and hexahedron: each base corner's top corner is its neighbor, in a side face, off the base.
        for i in 0..<m {
            let v = corners[i]
            var top: UInt32?
            search: for k in 0..<count where k != baseFace {
                let q = at(k), n = Int(r[q])
                for j in 0..<n where r[q + 1 + j] == v {
                    // No array literal here: it would allocate per cell (Lessons §2).
                    let next = r[q + 1 + (j + 1) % n], previous = r[q + 1 + (j + n - 1) % n]
                    if !inBase(next) { top = next; break search }
                    if !inBase(previous) { top = previous; break search }
                }
            }
            guard let top else { return .polyhedron }
            corners[m + i] = top
        }
        return type
    }

    /// Every face's nodes, for polyhedra: same numbers as the records.
    func polyhedronFaces() -> PolyhedronFaces {
        let offsets = SharedArray<UInt32>(count: count + 1)
        let nodes = SharedArray<UInt32>(count: records.count - 3 * count)
        let r = records.pointer, s = starts.pointer
        // A face's nodes start where its record does, less 3 per face before it.
        let o = SharedPointer(offsets.pointer), out = SharedPointer(nodes.pointer)
        let ranges = Parallel.ranges(count)
        Parallel.forEach(ranges.count) { k in
            for f in ranges[k] {
                let at = Int(s[f]), n = Int(r[at]), to = at - 3 * f
                o[f] = UInt32(to)
                for j in 0..<n { out[to + j] = r[at + 1 + j] }
            }
        }
        offsets[count] = UInt32(nodes.count)
        return PolyhedronFaces(offsets: offsets, nodes: nodes)
    }
}
