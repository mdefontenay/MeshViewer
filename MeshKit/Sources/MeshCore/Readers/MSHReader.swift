import Foundation

/// `.msh` files: Fluent or Gmsh meshes, told apart from their first bytes (DESIGN.md §5.6).
/// Only the boundary surface is read; volume cells are counted, not kept.
enum MSHReader {
    enum Kind { case fluent, gmsh }

    static func read(url: URL) throws -> MeshModel {
        // No read-ahead: Fluent files are mostly interior faces and cells, which are skipped.
        let file = try MappedFile(url: url, readAhead: false)
        switch try kind(of: file) {
        case .fluent:
            return try FluentReader.read(file)
        case .gmsh:
            file.prefetch(first: file.count) // every section is read
            return try GmshReader.read(file)
        }
    }

    /// Fluent files are S-expressions: they start with "(". Gmsh files start with "$MeshFormat".
    static func kind(of file: MappedFile) throws -> Kind {
        let base = file.base
        let n = min(file.count, 4096)
        if n >= 4, base[0] == 0x89, base[1] == UInt8(ascii: "H"), base[2] == UInt8(ascii: "D"), base[3] == UInt8(ascii: "F") {
            throw MeshReadError.fluentHDF5
        }
        var i = 0
        while i < n, base[i] <= 0x20 { i += 1 }
        guard i < n else { throw MeshReadError.unknownMSH }
        if base[i] == UInt8(ascii: "(") { return .fluent }
        if base[i] == UInt8(ascii: "$") { return .gmsh }
        throw MeshReadError.unknownMSH
    }

    /// Parses text ranges in parallel, cut at line ends; the results of each piece come back in order.
    static func parseText<T>(_ base: UnsafePointer<UInt8>, _ ranges: [Range<Int>],
                             _ parse: (inout TextCursor, inout [T]) -> TextError?) throws -> [[T]] {
        let pieces = ranges.flatMap { TextChunks.split(base, $0) }
        let results = Parallel.map(pieces.count) { i -> (values: [T], error: TextError?) in
            var cursor = TextCursor(base, pieces[i])
            var values: [T] = []
            let error = parse(&cursor, &values)
            return (values, error)
        }
        if let error = results.lazy.compactMap(\.error).first { throw error.error(in: base) }
        return results.map(\.values)
    }

    /// Copies pieces into one shared array, in parallel, each at its place.
    static func concatenate<T>(_ pieces: [[T]], into array: SharedArray<T>, at start: Int = 0) {
        var offsets: [Int] = []
        var running = start
        for piece in pieces {
            offsets.append(running)
            running += piece.count
        }
        let out = SharedPointer(array.pointer)
        Parallel.forEach(pieces.count) { i in
            pieces[i].withUnsafeBufferPointer { source in
                guard let from = source.baseAddress, !source.isEmpty else { return }
                (out.base + offsets[i]).update(from: from, count: source.count)
            }
        }
    }
}

/// One part of a `.msh` surface: its triangles (zero-based node numbers, with their flags), in pieces, in order.
struct MSHPart {
    var name: String
    var pieces: [TriangleList]
    var triangleCount: Int { pieces.reduce(0) { $0 + $1.count } }
}

enum MSHSurface {
    /// Joins the parts' triangles into one corner list (each part one run) and builds the surface.
    static func build(nodes: SharedArray<Double>, parts: [MSHPart], volumeInfo: VolumeMeshInfo) throws -> MeshModel {
        let parts = parts.filter { $0.triangleCount > 0 }
        let total = parts.reduce(0) { $0 + $1.triangleCount }
        guard total > 0 else { throw MeshReadError.noBoundaryFaces }
        guard total * 3 < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }
        var runs: [PartRun] = []
        var first = 0
        for (index, part) in parts.enumerated() {
            runs.append(PartRun(firstTriangle: first, part: index))
            first += part.triangleCount
        }
        let pieces = parts.flatMap(\.pieces)
        let corners = SharedArray<UInt32>(count: total * 3)
        MSHReader.concatenate(pieces.map(\.corners), into: corners)
        let flags = TriangleList.joinedFlags(pieces)
        try Task.checkCancellation()
        return try SurfaceBuilder.build(IndexedCorners(vertices: nodes, corners: corners),
                                        partNames: parts.map(\.name), runs: runs, volumeInfo: volumeInfo,
                                        triangleFlags: flags)
    }
}

/// Gmsh node tags → zero-based node numbers. Dense tags (the usual 1…N) need no table; others use
/// a table indexed by tag, in lazily-zeroed shared memory (only the pages of used tags are touched).
struct NodeTags: @unchecked Sendable {
    private let first: Int
    private let table: SharedArray<Int32>? // tag → number + 1; 0 for none
    let count: Int

    init(_ tags: SharedArray<Int>) throws {
        count = tags.count
        let t = tags.pointer
        let ranges = Parallel.ranges(count)
        let first = count > 0 ? t[0] : 0
        let stats = Parallel.map(ranges.count) { r -> (dense: Bool, low: Int, high: Int) in
            var dense = true, low = Int.max, high = Int.min
            for i in ranges[r] {
                let tag = t[i]
                dense = dense && tag == first + i
                low = min(low, tag)
                high = max(high, tag)
            }
            return (dense, low, high)
        }
        if stats.allSatisfy(\.dense) {
            self.first = first
            table = nil
            return
        }
        let low = stats.map(\.low).min() ?? 0, high = stats.map(\.high).max() ?? 0
        guard low >= 0, high < Int(Int32.max) else {
            throw MeshReadError.invalidGmsh(String(localized: "its node numbers range from \(low) to \(high)."))
        }
        let table = SharedArray<Int32>(count: high + 1) // zero-filled anonymous memory
        let out = SharedPointer(table.pointer)
        Parallel.forEach(ranges.count) { r in
            for i in ranges[r] { out[t[i]] = Int32(i + 1) }
        }
        self.first = 0
        self.table = table
    }

    /// The node's number, or -1 if no node has this tag.
    @inline(__always)
    func index(_ tag: Int) -> Int {
        if let table {
            return tag >= 0 && tag < table.count ? Int(table.pointer[tag]) - 1 : -1
        }
        let i = tag - first
        return i >= 0 && i < count ? i : -1
    }
}
