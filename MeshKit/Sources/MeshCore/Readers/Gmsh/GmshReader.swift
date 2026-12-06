import Foundation

/// Gmsh meshes, formats 2.2 and 4.1, ASCII or binary (DESIGN.md §5.6). Parts are the surface
/// physical groups with their names (Lessons §2), or the surfaces themselves when there are no
/// groups; a file with no surface elements shows the outer faces of its volume elements
/// (`OuterFaces`). Higher-order elements use their corner nodes only.
enum GmshReader {
    struct Header {
        var version4 = false
        var binary = false
        var sizeT = 8
    }

    /// What the reader learns before the elements.
    struct Context {
        var header = Header()
        /// Physical group names by (dimension, tag).
        var physicalNames: [Int: String] = [:]
        /// First physical group of each surface and volume entity (format 4.1), by tag.
        var surfaceGroups: [Int: Int] = [:]
        var volumeGroups: [Int: Int] = [:]
        var nodes = SharedArray<Double>(count: 0)
        var tags: NodeTags?

        static func key(_ dimension: Int, _ tag: Int) -> Int { dimension << 40 | (tag & 0xFF_FFFF_FFFF) }
    }

    static func read(_ file: MappedFile) throws -> MeshModel {
        let start = ContinuousClock.now
        var phases: [(String, ContinuousClock.Instant)] = []
        let signposter = Diagnostics.io
        let (context, elements, tags) = try sections(file, cellsOnly: false, phases: &phases)
        try Task.checkCancellation()

        let parts: [MSHPart]
        let faceCount: Int
        if elements.surfaceFaces > 0 {
            parts = elements.surfaces.map { group in
                MSHPart(name: name(of: group.key, dimension: 2, context), pieces: group.pieces)
            }
            faceCount = elements.surfaceFaces
        } else if elements.cells > 0 {
            let outer = try signposter.withIntervalSignpost("Gmsh outer faces") {
                try OuterFaces.extract(elements.volumes)
            }
            phases.append(("outer faces", .now))
            parts = outer.groups.map { MSHPart(name: name(of: Int($0.key), dimension: 3, context), pieces: $0.pieces) }
            faceCount = outer.faceCount
        } else {
            throw MeshReadError.invalidGmsh(String(localized: "it has no surface or volume elements to show."))
        }
        var model = try MSHSurface.build(
            nodes: context.nodes, parts: parts,
            volumeInfo: VolumeMeshInfo(formatName: "Gmsh", nodeCount: tags.count, cellCount: elements.cells, boundaryFaceCount: faceCount))
        if elements.cells > 0 {
            // The cells are read on first use: the sections are walked again (DESIGN.md §5.6).
            model = model.withVolumeCells { origin in try Self.cells(file, origin: origin) }
        }
        phases.append(("surface", .now))
        var last = start
        let times = phases.map { name, time in
            defer { last = time }
            return "\(name) \((time - last) / .milliseconds(1))"
        }.joined(separator: ", ")
        Diagnostics.log.info("Read Gmsh \(context.header.version4 ? "4.1" : "2.2", privacy: .public) \(context.header.binary ? "binary" : "ASCII", privacy: .public) mesh: \(tags.count) nodes, \(elements.cells) cells, \(faceCount) boundary faces\(elements.surfaceFaces > 0 ? "" : " (outer faces of the cells)", privacy: .public) in \(parts.count) parts; \((ContinuousClock.now - start) / .milliseconds(1)) ms (\(times, privacy: .public))")
        return model
    }

    /// The volume cells, on first use: nodes and volume elements read again (surfaces skipped),
    /// cells by type (tetrahedra, pyramids, prisms, hexahedra), a zone per volume physical group
    /// (or volume without a group).
    static func cells(_ file: MappedFile, origin: SIMD3<Double>) throws -> VolumeCells {
        guard file.isUnchanged else { throw MeshReadError.fileChanged }
        file.prefetch(first: file.count)
        var phases: [(String, ContinuousClock.Instant)] = []
        let (context, elements, tags) = try sections(file, cellsOnly: true, phases: &phases)
        try Task.checkCancellation()
        let nodes = context.nodes.pointer
        let positions = VolumeCellBuilder.positions(count: tags.count, origin: origin) { i in
            SIMD3(nodes[i * 3], nodes[i * 3 + 1], nodes[i * 3 + 2])
        }
        let order: [CellType] = [.tetrahedron, .pyramid, .prism, .hexahedron]
        let blocks = order.enumerated().map { f, type in (type: type, count: elements.volumes.groups[f].count) }
        let (types, offsets, out, starts) = try VolumeCellBuilder.fixedLayout(blocks)
        var runs: [CellRun] = []
        var zoneKeys: [Int32] = []
        for f in 0..<4 {
            let corners = elements.volumes.corners[f]
            if corners.count > 0 {
                (out.pointer + starts[f].entry).update(from: corners.pointer, count: corners.count)
            }
            // Zones: runs of one group key (blocks of one volume keep theirs).
            let keys = elements.volumes.groups[f].pointer
            var i = 0
            while i < blocks[f].count {
                var j = i + 1
                while j < blocks[f].count, keys[j] == keys[i] { j += 1 }
                let zone = zoneKeys.firstIndex(of: keys[i]) ?? { zoneKeys.append(keys[i]); return zoneKeys.count - 1 }()
                if let last = runs.last, last.zone == zone, last.first + last.count == starts[f].cell + i {
                    runs[runs.count - 1].count += j - i
                } else {
                    runs.append(CellRun(first: starts[f].cell + i, count: j - i, zone: zone))
                }
                i = j
            }
        }
        try Task.checkCancellation()
        return try VolumeCellBuilder.finish(positions: positions, types: types, offsets: offsets, nodes: out,
                                            zoneNames: zoneKeys.map { name(of: Int($0), dimension: 3, context) }, runs: runs)
    }

    /// Walks the sections: names, entities, nodes, elements (`cellsOnly`: volume elements only, all kept).
    private static func sections(_ file: MappedFile, cellsOnly: Bool, phases: inout [(String, ContinuousClock.Instant)])
        throws -> (Context, GmshElements.Result, NodeTags) {
        let base = file.base
        var c = TextCursor(base, 0..<file.count)
        var context = Context()
        context.header = try header(&c)
        var elements: GmshElements.Result?
        let signposter = Diagnostics.io
        while true {
            c.skipWhitespace()
            if c.isAtEnd { break }
            let name = c.word().text
            guard name.hasPrefix("$") else { throw invalid(String(localized: "a section doesn’t start with its name"), c, base) }
            c.skipLine()
            switch name {
            case "$PhysicalNames":
                try physicalNames(&c, &context, base)
            case "$Entities" where context.header.version4:
                try entities(&c, &context, base)
            case "$Nodes":
                try signposter.withIntervalSignpost("Gmsh nodes") { try nodes(&c, &context, base) }
                phases.append(("nodes", .now))
            case "$Elements":
                guard let tags = context.tags else { throw invalid(String(localized: "its elements come before its nodes"), c, base) }
                elements = try signposter.withIntervalSignpost("Gmsh elements") {
                    try GmshElements.read(&c, context, tags: tags, base: base, cellsOnly: cellsOnly)
                }
                phases.append(("elements", .now))
            default:
                break
            }
            // Up to the section's end line (other sections are skipped whole).
            let end = "$End" + name.dropFirst()
            guard let found = find(end, from: c.p, in: base, count: file.count) else {
                throw MeshReadError.invalidGmsh(String(localized: "its \(String(name.dropFirst())) section has no end."))
            }
            c.p = base + found + end.utf8.count
        }
        guard let elements, let tags = context.tags else {
            throw MeshReadError.invalidGmsh(String(localized: "it has no nodes or no elements."))
        }
        return (context, elements, tags)
    }

    /// A part's name: its physical group's name, "Physical Surface 3", or "Surface 3" for an entity.
    /// Keys ≥ 1 are physical groups; keys ≤ 0 are entities (tag = −key).
    static func name(of key: Int, dimension: Int, _ context: Context) -> String {
        if key >= 1 {
            if let name = context.physicalNames[Context.key(dimension, key)] { return name }
            return dimension == 2 ? String(localized: "Physical Surface \(key)") : String(localized: "Physical Volume \(key)")
        }
        return dimension == 2 ? String(localized: "Surface \(-key)") : String(localized: "Volume \(-key)")
    }

    // MARK: - Sections

    private static func header(_ c: inout TextCursor) throws -> Header {
        c.skipWhitespace()
        let first = c.word().text
        guard first == "$MeshFormat" else {
            if first == "$NOD" || first == "$PTS" { throw MeshReadError.gmshVersion("1.0") }
            throw MeshReadError.invalidGmsh(String(localized: "it doesn’t start with $MeshFormat."))
        }
        c.skipLine()
        let version = c.word().text
        guard let fileType = c.integer(), let dataSize = c.integer() else {
            throw MeshReadError.invalidGmsh(String(localized: "its $MeshFormat section is incomplete."))
        }
        var header = Header(version4: version.hasPrefix("4"), binary: fileType == 1, sizeT: dataSize)
        guard version == "4.1" || (version.hasPrefix("2.") && (!header.binary || version == "2.2")) else {
            throw MeshReadError.gmshVersion(version)
        }
        guard dataSize == 8 || dataSize == 4 else {
            throw MeshReadError.invalidGmsh(String(localized: "its data size is \(dataSize)."))
        }
        header.sizeT = dataSize
        c.skipLine()
        if header.binary {
            // The number 1, written in binary: tells the byte order.
            guard c.end - c.p >= 4 else { throw MeshReadError.unexpectedEnd }
            let one = UnsafeRawPointer(c.p).loadUnaligned(as: Int32.self)
            guard one == 1 else {
                throw MeshReadError.invalidGmsh(String(localized: "it was written on a computer with another byte order."))
            }
            c.p += 4
        }
        c.skipWhitespace()
        guard c.word().equals("$EndMeshFormat") else {
            throw MeshReadError.invalidGmsh(String(localized: "its $MeshFormat section has no end."))
        }
        c.skipLine()
        return header
    }

    private static func physicalNames(_ c: inout TextCursor, _ context: inout Context, _ base: UnsafePointer<UInt8>) throws {
        c.skipWhitespace()
        let count = c.integer() ?? 0
        for _ in 0..<count {
            c.skipWhitespace()
            guard let dimension = c.integer(), let tag = c.integer() else {
                throw invalid(String(localized: "a physical name is incomplete"), c, base)
            }
            var name = c.restOfLine()
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
            context.physicalNames[Context.key(dimension, tag)] = name
        }
    }

    /// Format 4.1: which physical groups each surface and volume belongs to (the first is used).
    private static func entities(_ c: inout TextCursor, _ context: inout Context, _ base: UnsafePointer<UInt8>) throws {
        var b = GmshBinary(c, sizeT: context.header.sizeT)
        let binary = context.header.binary
        func int() throws -> Int {
            if binary { return Int(try b.int32()) }
            c.skipWhitespace()
            guard let v = c.integer() else { throw invalid(String(localized: "an entity is incomplete"), c, base) }
            return v
        }
        func size() throws -> Int { binary ? try b.size() : try int() }
        func doubles(_ n: Int) throws {
            if binary { try b.skip(n * 8); return }
            for _ in 0..<n {
                c.skipWhitespace()
                guard c.double() != nil else { throw invalid(String(localized: "an entity is incomplete"), c, base) }
            }
        }
        let counts = [try size(), try size(), try size(), try size()]
        for dimension in 0..<4 {
            for _ in 0..<counts[dimension] {
                let tag = try int()
                try doubles(dimension == 0 ? 3 : 6)
                let groups = try size()
                var first: Int?
                for _ in 0..<groups {
                    let group = try int()
                    if first == nil { first = abs(group) }
                }
                if let first, first > 0 {
                    if dimension == 2 { context.surfaceGroups[tag] = first }
                    if dimension == 3 { context.volumeGroups[tag] = first }
                }
                if dimension > 0 {
                    for _ in 0..<(try size()) { _ = try int() }
                }
            }
        }
        if binary { c.p = b.cursor }
    }

    // MARK: - Nodes

    private static func nodes(_ c: inout TextCursor, _ context: inout Context, _ base: UnsafePointer<UInt8>) throws {
        let header = context.header
        var b = GmshBinary(c, sizeT: header.sizeT)
        func number() throws -> Int {
            c.skipWhitespace()
            guard let v = c.integer() else { throw invalid(String(localized: "the nodes’ header is incomplete"), c, base) }
            return v
        }
        // Where the tags and coordinates are; binary: (offset, count, stride) per block.
        var tagRanges: [Range<Int>] = [], coordinateRanges: [Range<Int>] = []
        var binaryBlocks: [(tags: Int, coordinates: Int, count: Int, values: Int)] = []
        let count: Int
        if !header.version4 {
            count = try number()
            c.skipLine()
            if header.binary {
                binaryBlocks.append((c.p - base, c.p - base, count, 0))
                c.p += count * 28
                guard c.p <= c.end else { throw MeshReadError.unexpectedEnd }
            } else {
                guard let end = memchr(c.p, Int32(UInt8(ascii: "$")), c.end - c.p) else { throw MeshReadError.unexpectedEnd }
                let stop = UnsafePointer(end.assumingMemoryBound(to: UInt8.self))
                tagRanges = [(c.p - base)..<(stop - base)]
                c.p = stop
            }
        } else if header.binary {
            let blocks = try b.size()
            count = try b.size()
            try b.skip(2 * header.sizeT)
            for _ in 0..<blocks {
                let dimension = Int(try b.int32())
                try b.skip(4)
                let parametric = try b.int32() != 0
                let n = try b.size()
                let tags = b.cursor - base
                try b.skip(n * header.sizeT)
                let values = 3 + (parametric ? dimension : 0)
                binaryBlocks.append((tags, b.cursor - base, n, values))
                try b.skip(n * values * 8)
            }
            c.p = b.cursor
        } else {
            let blocks = try number()
            count = try number()
            c.skipLine()
            for _ in 0..<blocks {
                c.skipWhitespace()
                _ = try number(); _ = try number(); _ = try number()
                let n = try number()
                c.skipLine()
                let tags = c.p - base
                for _ in 0..<n { c.skipLine() }
                let coordinates = c.p - base
                for _ in 0..<n { c.skipLine() }
                tagRanges.append(tags..<coordinates)
                coordinateRanges.append(coordinates..<(c.p - base))
            }
        }
        guard count > 0 else { throw MeshReadError.invalidGmsh(String(localized: "it has no nodes.")) }
        let tags = SharedArray<Int>(count: count)
        let nodes = SharedArray<Double>(count: count * 3)
        if header.binary {
            try binaryNodes(base, binaryBlocks, version4: header.version4, sizeT: header.sizeT, tags: tags, nodes: nodes)
        } else if header.version4 {
            let tagPieces = try MSHReader.parseText(base, tagRanges) { (c: inout TextCursor, out: inout [Int]) -> TextError? in
                while true {
                    c.skipWhitespace()
                    if c.isAtEnd { return nil }
                    guard let v = c.integer() else { return TextError(offset: c.p - base, message: String(localized: "A node number isn’t a number.")) }
                    out.append(v)
                }
            }
            let xyzPieces = try MSHReader.parseText(base, coordinateRanges) { (c: inout TextCursor, out: inout [Double]) -> TextError? in
                while true {
                    c.skipWhitespace()
                    if c.isAtEnd { return nil }
                    for _ in 0..<3 {
                        guard let v = c.double() else { return TextError(offset: c.p - base, message: String(localized: "A node coordinate isn’t a number.")) }
                        out.append(v)
                    }
                    c.skipLine() // parametric coordinates
                }
            }
            guard tagPieces.reduce(0, { $0 + $1.count }) == count, xyzPieces.reduce(0, { $0 + $1.count }) == count * 3 else {
                throw MeshReadError.invalidGmsh(String(localized: "it doesn’t have the \(count) nodes its header announces."))
            }
            MSHReader.concatenate(tagPieces, into: tags)
            MSHReader.concatenate(xyzPieces, into: nodes)
        } else {
            // "tag x y z" per line.
            let pieces = try MSHReader.parseText(base, tagRanges) { (c: inout TextCursor, out: inout [Double]) -> TextError? in
                while true {
                    c.skipWhitespace()
                    if c.isAtEnd { return nil }
                    guard let tag = c.integer() else { return TextError(offset: c.p - base, message: String(localized: "A node number isn’t a number.")) }
                    out.append(Double(tag))
                    for _ in 0..<3 {
                        guard let v = c.double() else { return TextError(offset: c.p - base, message: String(localized: "A node coordinate isn’t a number.")) }
                        out.append(v)
                    }
                }
            }
            guard pieces.reduce(0, { $0 + $1.count }) == count * 4 else {
                throw MeshReadError.invalidGmsh(String(localized: "it doesn’t have the \(count) nodes its header announces."))
            }
            var starts: [Int] = [], running = 0
            for piece in pieces { starts.append(running); running += piece.count / 4 }
            let t = SharedPointer(tags.pointer), xyz = SharedPointer(nodes.pointer)
            Parallel.forEach(pieces.count) { i in
                let piece = pieces[i]
                for k in 0..<(piece.count / 4) {
                    let n = starts[i] + k
                    t[n] = Int(piece[k * 4])
                    xyz[n * 3] = piece[k * 4 + 1]; xyz[n * 3 + 1] = piece[k * 4 + 2]; xyz[n * 3 + 2] = piece[k * 4 + 3]
                }
            }
        }
        context.nodes = nodes
        context.tags = try NodeTags(tags)
    }

    private static func binaryNodes(_ base: UnsafePointer<UInt8>, _ blocks: [(tags: Int, coordinates: Int, count: Int, values: Int)],
                                    version4: Bool, sizeT: Int, tags: SharedArray<Int>, nodes: SharedArray<Double>) throws {
        var jobs: [(block: Int, range: Range<Int>, first: Int)] = []
        var first = 0
        for (i, block) in blocks.enumerated() {
            jobs += Parallel.ranges(block.count, minimum: 65_536).map { (i, $0, first) }
            first += block.count
        }
        guard first == tags.count else {
            throw MeshReadError.invalidGmsh(String(localized: "it doesn’t have the \(tags.count) nodes its header announces."))
        }
        let raw = UnsafeRawPointer(base), t = SharedPointer(tags.pointer), xyz = SharedPointer(nodes.pointer)
        Parallel.forEach(jobs.count) { j in
            let job = jobs[j], block = blocks[job.block]
            for k in job.range {
                let n = job.first + k
                let p: UnsafeRawPointer
                if version4 {
                    let tag = raw + block.tags + k * sizeT
                    t[n] = sizeT == 8 ? Int(tag.loadUnaligned(as: UInt64.self)) : Int(tag.loadUnaligned(as: UInt32.self))
                    p = raw + block.coordinates + k * block.values * 8
                } else {
                    let record = raw + block.tags + k * 28 // int tag, 3 doubles
                    t[n] = Int(record.loadUnaligned(as: Int32.self))
                    p = record + 4
                }
                xyz[n * 3] = p.loadUnaligned(as: Double.self)
                xyz[n * 3 + 1] = p.loadUnaligned(fromByteOffset: 8, as: Double.self)
                xyz[n * 3 + 2] = p.loadUnaligned(fromByteOffset: 16, as: Double.self)
            }
        }
    }

    // MARK: - Helpers

    static func find(_ text: String, from p: UnsafePointer<UInt8>, in base: UnsafePointer<UInt8>, count: Int) -> Int? {
        let found = text.utf8CString.withUnsafeBufferPointer { m in
            memmem(p, base + count - p, m.baseAddress, m.count - 1)
        }
        return found.map { UnsafePointer($0.assumingMemoryBound(to: UInt8.self)) - base }
    }

    static func invalid(_ detail: String, _ c: TextCursor, _ base: UnsafePointer<UInt8>) -> MeshReadError {
        .invalidGmsh(String(localized: "\(detail) (line \(TextChunks.lineNumber(base, offset: c.p - base))).", comment: "A Gmsh file problem, then its line number"))
    }
}

/// Little-endian binary values from the mapped file, with bounds checks (Gmsh headers and blocks).
struct GmshBinary {
    var cursor: UnsafePointer<UInt8>
    let end: UnsafePointer<UInt8>
    let sizeT: Int

    init(_ c: TextCursor, sizeT: Int) {
        cursor = c.p
        end = c.end
        self.sizeT = sizeT
    }

    mutating func skip(_ bytes: Int) throws {
        guard bytes >= 0, end - cursor >= bytes else { throw MeshReadError.unexpectedEnd }
        cursor += bytes
    }

    mutating func int32() throws -> Int32 {
        guard end - cursor >= 4 else { throw MeshReadError.unexpectedEnd }
        defer { cursor += 4 }
        return UnsafeRawPointer(cursor).loadUnaligned(as: Int32.self)
    }

    mutating func size() throws -> Int {
        guard end - cursor >= sizeT else { throw MeshReadError.unexpectedEnd }
        defer { cursor += sizeT }
        let raw = UnsafeRawPointer(cursor)
        let value = sizeT == 8 ? Int(truncatingIfNeeded: raw.loadUnaligned(as: UInt64.self)) : Int(raw.loadUnaligned(as: UInt32.self))
        guard value >= 0, value < 1 << 40 else { throw MeshReadError.invalidGmsh(String(localized: "a count is \(value).")) }
        return value
    }
}
