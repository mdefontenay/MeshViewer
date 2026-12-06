import Foundation

/// The `$Elements` section of a Gmsh file: surface elements become triangles grouped by part,
/// volume elements are kept (corners only) in case the file has no surface to show.
/// Element blocks are located in one sequential pass, then parsed in parallel pieces.
enum GmshElements {
    enum Shape { case point, line, triangle, quad, tet, pyramid, prism, hex }

    /// Nodes per element and shape, by Gmsh element type (higher orders: the corners come first).
    static func type(_ t: Int) -> (nodes: Int, shape: Shape)? {
        switch t {
        case 15: (1, .point)
        case 1: (2, .line)
        case 8: (3, .line)
        case 26, 27, 28: (t - 22, .line)
        case 2: (3, .triangle)
        case 9: (6, .triangle)
        case 20: (9, .triangle)
        case 21: (10, .triangle)
        case 22: (12, .triangle)
        case 23, 24: (15, .triangle)
        case 25: (21, .triangle)
        case 3: (4, .quad)
        case 10: (9, .quad)
        case 16: (8, .quad)
        case 4: (4, .tet)
        case 11: (10, .tet)
        case 29: (20, .tet)
        case 30: (35, .tet)
        case 31: (56, .tet)
        case 7: (5, .pyramid)
        case 14: (14, .pyramid)
        case 19: (13, .pyramid)
        case 6: (6, .prism)
        case 13: (18, .prism)
        case 18: (15, .prism)
        case 5: (8, .hex)
        case 12: (27, .hex)
        case 17: (20, .hex)
        case 92: (64, .hex)
        case 93: (125, .hex)
        default: nil
        }
    }

    /// Volume families in `OuterFaces` order (tet, pyramid, prism, hex) and their corner counts.
    static func family(_ shape: Shape) -> Int? {
        switch shape {
        case .tet: 0
        case .pyramid: 1
        case .prism: 2
        case .hex: 3
        default: nil
        }
    }

    static func corners(_ shape: Shape) -> Int {
        switch shape {
        case .point: 1
        case .line: 2
        case .triangle: 3
        case .quad, .tet: 4
        case .pyramid: 5
        case .prism: 6
        case .hex: 8
        }
    }

    struct Group {
        var key: Int
        var pieces: [TriangleList]
    }

    struct Result {
        /// Physical groups (keys ≥ 1) first, then entities (keys ≤ 0), by tag.
        var surfaces: [Group]
        var surfaceFaces: Int
        var volumes: OuterFaces.Cells
        var cells: Int
    }

    /// A piece of elements: `text22` lines, `text41` lines of one block, `binary` elements of one block.
    enum Job {
        case text22(Range<Int>)
        case text41(Range<Int>, type: Int, key: Int)
        /// `tags`: tags per element (format 2.2), −1 for format 4.1. `at`: where its volume
        /// cells go in the preallocated arrays, −1 for none.
        case binary(offset: Int, elements: Range<Int>, type: Int, key: Int, tags: Int, at: Int)
    }

    /// What one piece found. The loops fill local arrays and pointers and build this once at the
    /// end: a per-element method on a struct of arrays made the element pass 6× slower (Lessons §2).
    struct Piece {
        var surfaces: [(key: Int, triangles: TriangleList)] = []
        var surfaceFaces = 0
        var volumes = [[UInt32]](repeating: [], count: 4)
        var groups = [[Int32]](repeating: [], count: 4)
        var cells = 0
        var error: MeshReadError?
    }

    /// - Parameter cellsOnly: read every volume element and no surface element (volume cells on first use).
    static func read(_ c: inout TextCursor, _ context: GmshReader.Context, tags: NodeTags,
                     base: UnsafePointer<UInt8>, cellsOnly: Bool = false) throws -> Result {
        let header = context.header
        var jobs: [Job] = []
        var keepVolumes = true
        var skippedCells = 0
        func number() throws -> Int {
            c.skipWhitespace()
            guard let v = c.integer() else { throw GmshReader.invalid(String(localized: "the elements’ header is incomplete"), c, base) }
            return v
        }
        func known(_ t: Int) throws -> (nodes: Int, shape: Shape) {
            guard let info = type(t) else {
                throw MeshReadError.invalidGmsh(String(localized: "it has elements of type \(t), which Mesh Viewer doesn’t know."))
            }
            return info
        }

        if !header.version4 && !header.binary {
            _ = try number()
            c.skipLine()
            guard let end = memchr(c.p, Int32(UInt8(ascii: "$")), c.end - c.p) else { throw MeshReadError.unexpectedEnd }
            let stop = UnsafePointer(end.assumingMemoryBound(to: UInt8.self))
            jobs = TextChunks.split(base, (c.p - base)..<(stop - base)).map { .text22($0) }
            c.p = stop
        } else if !header.version4 {
            // Blocks of (type, count, tags per element), then count × (number, tags, nodes), Int32.
            let total = try number()
            c.skipLine()
            var b = GmshBinary(c, sizeT: 4)
            var read = 0
            var blocks: [(type: Int, count: Int, tags: Int, start: Int)] = []
            while read < total {
                let t = Int(try b.int32()), n = Int(try b.int32()), tagCount = Int(try b.int32())
                guard n > 0, tagCount >= 0 else { throw MeshReadError.invalidGmsh(String(localized: "an element block is invalid.")) }
                let info = try known(t)
                blocks.append((t, n, tagCount, b.cursor - base))
                try b.skip(n * (1 + tagCount + info.nodes) * 4)
                read += n
            }
            c.p = b.cursor
            keepVolumes = cellsOnly || !blocks.contains { [.triangle, .quad].contains(type($0.type)?.shape) }
            for block in blocks {
                if cellsOnly, type(block.type).flatMap({ family($0.shape) }) == nil { continue }
                if !keepVolumes, type(block.type).flatMap({ family($0.shape) }) != nil {
                    skippedCells += block.count
                    continue
                }
                jobs += Parallel.ranges(block.count, minimum: 16_384).map {
                    .binary(offset: block.start, elements: $0, type: block.type, key: 0, tags: block.tags, at: -1)
                }
            }
        } else {
            // Blocks of (entity dimension, entity tag, type, count), then count × (number, nodes).
            var blocks: [(dimension: Int, entity: Int, type: Int, count: Int, start: Int)] = []
            var textRanges: [Range<Int>] = []
            var b = GmshBinary(c, sizeT: header.sizeT)
            if header.binary {
                let blockCount = try b.size()
                try b.skip(3 * header.sizeT)
                for _ in 0..<blockCount {
                    let dimension = Int(try b.int32()), entity = Int(try b.int32()), t = Int(try b.int32())
                    let n = try b.size()
                    let info = try known(t)
                    blocks.append((dimension, entity, t, n, b.cursor - base))
                    try b.skip(n * (1 + info.nodes) * header.sizeT)
                }
                c.p = b.cursor
            } else {
                let blockCount = try number()
                c.skipLine()
                for _ in 0..<blockCount {
                    let dimension = try number(), entity = try number(), t = try number(), n = try number()
                    c.skipLine()
                    _ = try known(t)
                    let start = c.p - base
                    for _ in 0..<n { c.skipLine() }
                    blocks.append((dimension, entity, t, n, start))
                    textRanges.append(start..<(c.p - base))
                }
            }
            // Surfaces first: when there are some, volume blocks are only counted.
            keepVolumes = cellsOnly || !blocks.contains { $0.dimension == 2 && $0.count > 0 }
            for (i, block) in blocks.enumerated() {
                let groups = block.dimension == 3 ? context.volumeGroups : context.surfaceGroups
                let key = groups[block.entity] ?? -block.entity
                if block.dimension == 3 && !keepVolumes {
                    skippedCells += block.count
                    continue
                }
                guard block.dimension >= (cellsOnly ? 3 : 2) else { continue }
                if header.binary {
                    jobs += Parallel.ranges(block.count, minimum: 16_384).map {
                        .binary(offset: block.start, elements: $0, type: block.type, key: key, tags: -1, at: -1)
                    }
                } else {
                    jobs += TextChunks.split(base, textRanges[i]).map { .text41($0, type: block.type, key: key) }
                }
            }
        }

        // Binary volume cells: counted per family from the blocks, written in place by the jobs.
        var direct: OuterFaces.Cells?
        if header.binary && keepVolumes {
            var totals = [0, 0, 0, 0]
            for (j, job) in jobs.enumerated() {
                guard case .binary(let offset, let elements, let t, let key, let tagCount, _) = job,
                      let f = type(t).flatMap({ family($0.shape) }) else { continue }
                jobs[j] = .binary(offset: offset, elements: elements, type: t, key: key, tags: tagCount, at: totals[f])
                totals[f] += elements.count
            }
            var cells = OuterFaces.Cells()
            for f in 0..<4 {
                cells.corners[f] = SharedArray(count: totals[f] * OuterFaces.cornerCounts[f])
                cells.groups[f] = SharedArray(count: totals[f])
            }
            direct = cells
        }
        let sizeT = header.sizeT
        let pieces = Parallel.map(jobs.count) { j in
            parse(jobs[j], base: base, tags: tags, sizeT: sizeT, keepVolumes: keepVolumes, cellsOnly: cellsOnly, direct: direct)
        }
        if let error = pieces.lazy.compactMap(\.error).first { throw error }
        return try merge(pieces, skippedCells: skippedCells, direct: direct, cellsOnly: cellsOnly)
    }

    private static func merge(_ pieces: [Piece], skippedCells: Int, direct: OuterFaces.Cells?, cellsOnly: Bool) throws -> Result {
        var groups: [Int: [TriangleList]] = [:]
        var surfaceFaces = 0, cells = skippedCells
        for piece in pieces {
            for run in piece.surfaces { groups[run.key, default: []].append(run.triangles) }
            surfaceFaces += piece.surfaceFaces
            cells += piece.cells
        }
        let keys = groups.keys.sorted { a, b in (a >= 1) != (b >= 1) ? a >= 1 : abs(a) < abs(b) }
        var volumes = direct ?? OuterFaces.Cells()
        if (surfaceFaces == 0 || cellsOnly) && direct == nil {
            for f in 0..<4 {
                let corners = SharedArray<UInt32>(count: pieces.reduce(0) { $0 + $1.volumes[f].count })
                let keys = SharedArray<Int32>(count: pieces.reduce(0) { $0 + $1.groups[f].count })
                MSHReader.concatenate(pieces.map { $0.volumes[f] }, into: corners)
                MSHReader.concatenate(pieces.map { $0.groups[f] }, into: keys)
                volumes.corners[f] = corners
                volumes.groups[f] = keys
            }
        }
        return Result(surfaces: keys.map { Group(key: $0, pieces: groups[$0] ?? []) }, surfaceFaces: surfaceFaces,
                      volumes: volumes, cells: cells)
    }

    private static func parse(_ job: Job, base: UnsafePointer<UInt8>, tags: NodeTags, sizeT: Int, keepVolumes: Bool,
                              cellsOnly: Bool, direct: OuterFaces.Cells?) -> Piece {
        // The element's nodes, on this thread's stack: small heap buffers of parallel jobs can
        // share cache lines, and every write then bounces between cores (Lessons §2).
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 128) { buffer in
            parse(job, base: base, tags: tags, sizeT: sizeT, keepVolumes: keepVolumes, cellsOnly: cellsOnly, direct: direct,
                  nodes: buffer.baseAddress!)
        }
    }

    private static func parse(_ job: Job, base: UnsafePointer<UInt8>, tags: NodeTags, sizeT: Int, keepVolumes: Bool,
                              cellsOnly: Bool, direct: OuterFaces.Cells?, nodes: UnsafeMutablePointer<UInt32>) -> Piece {
        var piece = Piece()
        // Surface triangles, as runs of one part key each.
        var runs: [(key: Int, triangles: TriangleList)] = []
        var runKey = Int.min
        var triangles = TriangleList()
        var surfaceFaces = 0
        // Volume cells: into the preallocated arrays (binary), else into local arrays.
        var volumes: [[UInt32]] = [[], [], [], []], groups: [[Int32]] = [[], [], [], []]
        var cells = 0

        func missing(_ tag: Int) -> MeshReadError {
            .invalidGmsh(String(localized: "an element uses node \(tag), which the file doesn’t define."))
        }
        func bad(_ c: TextCursor) -> MeshReadError {
            TextError(offset: c.p - base, message: String(localized: "An element is incomplete.")).error(in: base)
        }
        func unknown(_ t: Int) -> MeshReadError {
            .invalidGmsh(String(localized: "it has elements of type \(t), which Mesh Viewer doesn’t know."))
        }

        /// Elements of one type: `count` of them, `tag(e, k)` the node tag of corner `k` of element
        /// `e`, `key(e)` its part key. Nil, or the error that stopped it.
        @inline(__always)
        func block(_ info: (nodes: Int, shape: Shape), _ elements: Range<Int>, at: Int,
                   tag: (Int, Int) -> Int?, key: (Int) -> Int) -> MeshReadError? {
            let n = corners(info.shape)
            switch info.shape {
            case .triangle, .quad:
                if cellsOnly { return nil }
                let quad = info.shape == .quad
                triangles.corners.reserveCapacity(triangles.corners.count + elements.count * (quad ? 6 : 3))
                for e in elements {
                    for k in 0..<n {
                        guard let t = tag(e, k) else { return .unexpectedEnd }
                        let i = tags.index(t)
                        guard i >= 0 else { return missing(t) }
                        nodes[k] = UInt32(i)
                    }
                    let k = key(e)
                    if k != runKey {
                        if !triangles.corners.isEmpty { runs.append((runKey, triangles)); triangles = TriangleList() }
                        runKey = k
                    }
                    triangles.appendFan(nodes, n, reversed: false)
                }
                surfaceFaces += elements.count
            case .tet, .pyramid, .prism, .hex:
                cells += elements.count
                guard keepVolumes, let f = family(info.shape) else { return nil }
                if let direct, at >= 0 {
                    let out = direct.corners[f].pointer, keys = direct.groups[f].pointer
                    var cell = at
                    for e in elements {
                        let o = out + cell * n
                        for k in 0..<n {
                            guard let t = tag(e, k) else { return .unexpectedEnd }
                            let i = tags.index(t)
                            guard i >= 0 else { return missing(t) }
                            o[k] = UInt32(i)
                        }
                        keys[cell] = Int32(truncatingIfNeeded: key(e))
                        cell += 1
                    }
                } else {
                    var local = volumes[f], localGroups = groups[f]
                    volumes[f] = []; groups[f] = []
                    for e in elements {
                        for k in 0..<n {
                            guard let t = tag(e, k) else { return .unexpectedEnd }
                            let i = tags.index(t)
                            guard i >= 0 else { return missing(t) }
                            local.append(UInt32(i))
                        }
                        localGroups.append(Int32(truncatingIfNeeded: key(e)))
                    }
                    volumes[f] = local; groups[f] = localGroups
                }
            case .point, .line:
                break
            }
            return nil
        }

        var error: MeshReadError?
        switch job {
        case .text22(let range):
            // Element types and keys change from line to line: one element at a time.
            var c = TextCursor(base, range)
            let tagBuffer = UnsafeMutablePointer<Int>.allocate(capacity: 128)
            defer { tagBuffer.deallocate() }
            lines: while true {
                c.skipWhitespace()
                if c.isAtEnd { break }
                guard c.integer() != nil, let t = c.integer(), let tagCount = c.integer(), tagCount >= 0 else { error = bad(c); break }
                var physical = 0, entity = 0
                for k in 0..<tagCount {
                    guard let v = c.integer() else { error = bad(c); break lines }
                    if k == 0 { physical = v } else if k == 1 { entity = v }
                }
                guard let info = type(t) else { error = unknown(t); break }
                for k in 0..<info.nodes {
                    guard let v = c.integer() else { error = bad(c); break lines }
                    if k < 128 { tagBuffer[k] = v }
                }
                let key = physical > 0 ? physical : -entity
                if let failure = block(info, 0..<1, at: -1, tag: { tagBuffer[$1] }, key: { _ in key }) { error = failure; break }
            }
        case .text41(let range, let t, let key):
            guard let info = type(t) else { return piece }
            // Text: the elements are read one line at a time into a small buffer of tags.
            var c = TextCursor(base, range)
            let tagBuffer = UnsafeMutablePointer<Int>.allocate(capacity: 128)
            defer { tagBuffer.deallocate() }
            lines: while true {
                c.skipWhitespace()
                if c.isAtEnd { break }
                guard c.integer() != nil else { error = bad(c); break }
                for k in 0..<info.nodes {
                    guard let v = c.integer() else { error = bad(c); break lines }
                    if k < 128 { tagBuffer[k] = v }
                }
                if let failure = block(info, 0..<1, at: -1, tag: { tagBuffer[$1] }, key: { _ in key }) { error = failure; break }
            }
        case .binary(let offset, let elements, let t, let key, let tagCount, let at):
            guard let info = type(t) else { return piece }
            let raw = UnsafeRawPointer(base + offset)
            if tagCount < 0 { // format 4.1: number and nodes, size_t each
                let stride = (1 + info.nodes) * sizeT
                if sizeT == 8 {
                    error = block(info, elements, at: at, tag: { e, k in
                        Int(truncatingIfNeeded: raw.loadUnaligned(fromByteOffset: e * stride + 8 + k * 8, as: UInt64.self))
                    }, key: { _ in key })
                } else {
                    error = block(info, elements, at: at, tag: { e, k in
                        Int(raw.loadUnaligned(fromByteOffset: e * stride + 4 + k * 4, as: UInt32.self))
                    }, key: { _ in key })
                }
            } else { // format 2.2: number, tags, nodes, Int32 each
                let stride = (1 + tagCount + info.nodes) * 4
                error = block(info, elements, at: at, tag: { e, k in
                    Int(raw.loadUnaligned(fromByteOffset: e * stride + (1 + tagCount + k) * 4, as: Int32.self))
                }, key: { e in
                    let physical = tagCount > 0 ? Int(raw.loadUnaligned(fromByteOffset: e * stride + 4, as: Int32.self)) : 0
                    let entity = tagCount > 1 ? Int(raw.loadUnaligned(fromByteOffset: e * stride + 8, as: Int32.self)) : 0
                    return physical > 0 ? physical : -entity
                })
            }
        }
        if !triangles.corners.isEmpty { runs.append((runKey, triangles)) }
        piece.surfaces = runs
        piece.surfaceFaces = surfaceFaces
        piece.volumes = volumes
        piece.groups = groups
        piece.cells = cells
        piece.error = error
        return piece
    }
}
