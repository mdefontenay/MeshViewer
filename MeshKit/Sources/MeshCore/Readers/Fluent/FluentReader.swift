import Foundation

/// Fluent mesh files (legacy `.msh`, ASCII or binary sections): the boundary faces, one part per
/// face zone, named from the zone definitions (DESIGN.md §5.6). Boundary faces are those with one
/// cell (the other cell number is 0); interior zones are skipped without being parsed. Cells are
/// counted from the cell zones' headers; 3D cells are rebuilt from the faces on first use (`FluentCells`).
enum FluentReader {
    static func read(_ file: MappedFile) throws -> MeshModel {
        let start = ContinuousClock.now
        let base = file.base
        let signposter = Diagnostics.io
        let scan = try signposter.withIntervalSignpost("Fluent sections") { try FluentScan(base, count: file.count) }
        let scanned = ContinuousClock.now
        let nodeTotal = max(scan.declaredNodes, scan.nodeSections.map(\.last).max() ?? 0)
        guard nodeTotal > 0, !scan.faceSections.isEmpty || scan.interiorFaces > 0 else {
            throw scan.hasCaseSettings ? MeshReadError.fluentCaseFile
                : MeshReadError.invalidFluent(String(localized: "it has no nodes or faces."))
        }
        let flat = scan.dimension == 2
        guard flat || !scan.faceSections.isEmpty else { throw MeshReadError.noBoundaryFaces }
        for section in scan.nodeSections + scan.faceSections + (flat ? scan.interiorSections : []) { file.prefetch(section.body) }
        try Task.checkCancellation()

        // 2D: room for one more node per cell (its center, see `FluentFlat`).
        let cellTotal = max(scan.declaredCells, scan.cellZones.map(\.cells.upperBound).max() ?? 0)
        let nodes = try signposter.withIntervalSignpost("Fluent nodes") {
            try readNodes(base, scan.nodeSections, total: nodeTotal, extra: flat ? cellTotal : 0)
        }
        try Task.checkCancellation()
        if flat { return try FluentFlat.build(base, scan, nodes: nodes, nodeTotal: nodeTotal, cellTotal: cellTotal) }
        let faces = try signposter.withIntervalSignpost("Fluent faces") { try readFaces(base, scan.faceSections, nodeTotal: nodeTotal) }
        try Task.checkCancellation()

        // One part per face zone, in file order (a zone written in several sections is one part).
        var zones: [Int] = []
        var pieces: [Int: [TriangleList]] = [:]
        var boundaryFaces = 0
        for (section, result) in zip(scan.faceSections, faces) {
            if pieces[section.zone] == nil { zones.append(section.zone) }
            pieces[section.zone, default: []] += result.pieces
            boundaryFaces += result.faces
        }
        let parts = zones.map { zone in
            MSHPart(name: scan.zoneNames[zone] ?? String(localized: "Zone \(zone)"), pieces: pieces[zone] ?? [])
        }
        let cells = scan.zoneCells > 0 ? scan.zoneCells : scan.declaredCells
        var model = try MSHSurface.build(
            nodes: nodes, parts: parts,
            volumeInfo: VolumeMeshInfo(formatName: "Fluent", nodeCount: nodeTotal, cellCount: cells, boundaryFaceCount: boundaryFaces))
        if cellTotal > 0 {
            // The cells are rebuilt from every face on first use (`FluentCells`).
            model = model.withVolumeCells { origin in try Self.cells(file, scan, origin: origin) }
        }
        let ms = { (from: ContinuousClock.Instant) in (ContinuousClock.now - from) / .milliseconds(1) }
        Diagnostics.log.info("Read Fluent mesh: \(nodeTotal) nodes, \(cells) cells, \(boundaryFaces) boundary faces in \(parts.count) zones, \(scan.interiorFaces) interior faces skipped; \(ms(start)) ms (sections \((scanned - start) / .milliseconds(1)) ms)")
        return model
    }

    // MARK: - Nodes

    /// Every node section into one array of x y z (Double; z = 0 in 2D), at the node numbers the
    /// headers give, with room for `extra` nodes after them.
    static func readNodes(_ base: UnsafePointer<UInt8>, _ sections: [FluentScan.Section], total: Int,
                          extra: Int = 0) throws -> SharedArray<Double> {
        let nodes = SharedArray<Double>(count: (total + extra) * 3)
        for section in sections {
            guard section.first >= 1, section.last <= total, section.kind == 3 || section.kind == 2 else {
                throw MeshReadError.invalidFluent(String(localized: "node zone \(section.zone) has an invalid header."))
            }
            let at = (section.first - 1) * 3
            let nd = section.kind
            let values = section.count * nd
            if section.binary {
                let source = UnsafeRawPointer(base + section.body.lowerBound)
                let out = SharedPointer(nodes.pointer + at)
                let double = section.double
                let ranges = Parallel.ranges(values, minimum: 65_536)
                Parallel.forEach(ranges.count) { r in
                    for i in ranges[r] {
                        out[nd == 3 ? i : i / 2 * 3 + i % 2] = double
                            ? Double(bitPattern: source.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self).littleEndian)
                            : Double(Float(bitPattern: source.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self).littleEndian))
                    }
                }
            } else {
                let pieces = try MSHReader.parseText(base, [section.body]) { (c: inout TextCursor, values: inout [Double]) -> TextError? in
                    while true {
                        c.skipWhitespace()
                        if c.isAtEnd { return nil }
                        guard let v = c.double() else {
                            return TextError(offset: c.p - base, message: String(localized: "A node coordinate isn’t a number."))
                        }
                        values.append(v)
                    }
                }
                let parsed = pieces.reduce(0) { $0 + $1.count }
                guard parsed == values else {
                    throw MeshReadError.invalidFluent(String(localized: "node zone \(section.zone) has \(parsed / nd) nodes; its header announces \(section.count)."))
                }
                if nd == 3 {
                    MSHReader.concatenate(pieces, into: nodes, at: at)
                } else {
                    var i = 0
                    for piece in pieces {
                        for v in piece {
                            nodes.pointer[at + i / 2 * 3 + i % 2] = v
                            i += 1
                        }
                    }
                }
            }
        }
        return nodes
    }

    // MARK: - Faces

    /// The boundary faces of one piece of a face section, as triangles (2D: as edges, 4 numbers
    /// each in `triangles.corners`, see `keep`).
    struct FacePiece {
        var triangles = TriangleList()
        var faces = 0
        var error: MeshReadError?
    }

    /// What each section's boundary faces became: triangle pieces in order, and the face count.
    /// - Parameter edges: 2D files: every face (an edge) is kept as its two nodes and two cells.
    static func readFaces(_ base: UnsafePointer<UInt8>, _ sections: [FluentScan.Section],
                          nodeTotal: Int, edges: Bool = false) throws -> [(pieces: [TriangleList], faces: Int)] {
        // Pieces of every section, parsed together: text cut at line ends, binary by face ranges.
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
        let results = Parallel.map(jobs.count) { j -> FacePiece in
            faces(base, sections[jobs[j].section], jobs[j].range, nodeTotal: nodeTotal, edges: edges)
        }
        if let error = results.lazy.compactMap(\.error).first { throw error }
        var out = Array(repeating: (pieces: [TriangleList](), faces: 0), count: sections.count)
        for (job, result) in zip(jobs, results) {
            out[job.section].pieces.append(result.triangles)
            out[job.section].faces += result.faces
        }
        return out
    }

    /// Fluent orders a face's nodes so that their right-hand normal points to cell c0. A boundary
    /// face has c1 = 0, so its normal points into the domain: it's flipped to point out (like CGNS).
    @inline(__always)
    static func keep(_ face: UnsafeMutablePointer<UInt32>, _ n: Int, c0: Int, c1: Int, edges: Bool, into piece: inout FacePiece) {
        if edges {
            guard n == 2 else { return }
            piece.triangles.corners.append(face[0]); piece.triangles.corners.append(face[1])
            piece.triangles.corners.append(UInt32(truncatingIfNeeded: c0)); piece.triangles.corners.append(UInt32(truncatingIfNeeded: c1))
            if c0 == 0 || c1 == 0 { piece.faces += 1 }
            return
        }
        guard c0 == 0 || c1 == 0 else { return } // interior face
        piece.faces += 1
        piece.triangles.appendFan(face, n, reversed: c1 == 0)
    }

    /// Parses one piece with a face buffer on this thread's stack: small heap buffers of parallel
    /// jobs can share cache lines, and every write then bounces between cores (Lessons §2).
    static func faces(_ base: UnsafePointer<UInt8>, _ section: FluentScan.Section, _ range: Range<Int>,
                      nodeTotal: Int, edges: Bool) -> FacePiece {
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 4096) { buffer in
            section.binary
                ? binaryFaces(base, section, range, nodeTotal: nodeTotal, edges: edges, face: buffer.baseAddress!)
                : textFaces(base, section, range, nodeTotal: nodeTotal, edges: edges, face: buffer.baseAddress!)
        }
    }

    static func textFaces(_ base: UnsafePointer<UInt8>, _ section: FluentScan.Section, _ range: Range<Int>,
                          nodeTotal: Int, edges: Bool, face: UnsafeMutablePointer<UInt32>) -> FacePiece {
        var piece = FacePiece()
        var c = TextCursor(base, range)
        let fixed = section.kind == 0 || section.kind == 5 ? 0 : section.kind
        // Captures nothing (a captured `piece` would be boxed, Lessons §2).
        func fail(_ message: String, _ c: TextCursor) -> MeshReadError {
            TextError(offset: c.p - base, message: message).error(in: base)
        }
        while true {
            c.skipWhitespace()
            if c.isAtEnd { return piece }
            var n = fixed
            if n == 0 {
                guard let x = c.hexInteger() else { piece.error = fail(String(localized: "A face’s node count isn’t a number."), c); return piece }
                n = x
            }
            guard n >= 2, n <= 4096 else { piece.error = fail(String(localized: "A face has \(n) nodes."), c); return piece }
            for k in 0..<n {
                guard let v = c.hexInteger() else { piece.error = fail(String(localized: "A face’s node number isn’t a number."), c); return piece }
                guard v >= 1, v <= nodeTotal else {
                    piece.error = .vertexIndexOutOfRange(index: v, vertexCount: nodeTotal)
                    return piece
                }
                face[k] = UInt32(v - 1)
            }
            guard let c0 = c.hexInteger(), let c1 = c.hexInteger() else {
                piece.error = fail(String(localized: "A face doesn’t give its two cells."), c); return piece
            }
            keep(face, n, c0: c0, c1: c1, edges: edges, into: &piece)
        }
    }

    /// `range`: face numbers for fixed-size faces, byte offsets for faces of varying size.
    static func binaryFaces(_ base: UnsafePointer<UInt8>, _ section: FluentScan.Section, _ range: Range<Int>,
                            nodeTotal: Int, edges: Bool, face: UnsafeMutablePointer<UInt32>) -> FacePiece {
        var piece = FacePiece()
        @inline(__always) func int(_ q: UnsafeRawPointer, _ k: Int) -> Int {
            Int(q.loadUnaligned(fromByteOffset: k * 4, as: Int32.self).littleEndian)
        }
        /// Reads `n` nodes from `q` into `face`; the bad node number if one is out of range.
        @inline(__always) func nodes(_ q: UnsafeRawPointer, _ n: Int) -> Int? {
            for k in 0..<n {
                let v = int(q, k)
                guard v >= 1, v <= nodeTotal else { return v }
                face[k] = UInt32(v - 1)
            }
            return nil
        }
        let body = UnsafeRawPointer(base)
        if section.pieces.isEmpty {
            let n = section.kind, stride = (n + 2) * 4
            for f in range {
                let q = body + section.body.lowerBound + f * stride
                if let bad = nodes(q, n) {
                    piece.error = .vertexIndexOutOfRange(index: bad, vertexCount: nodeTotal)
                    return piece
                }
                keep(face, n, c0: int(q, n), c1: int(q, n + 1), edges: edges, into: &piece)
            }
        } else {
            var offset = range.lowerBound
            while offset < range.upperBound {
                let q = body + offset
                let n = int(q, 0) // checked by the scan
                if let bad = nodes(q + 4, n) {
                    piece.error = .vertexIndexOutOfRange(index: bad, vertexCount: nodeTotal)
                    return piece
                }
                keep(face, n, c0: int(q, n + 1), c1: int(q, n + 2), edges: edges, into: &piece)
                offset += (n + 3) * 4
            }
        }
        return piece
    }
}
