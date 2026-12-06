import Foundation

/// AFLR3 / FUN3D UGRID volume meshes. Only the boundary is read at first (DESIGN.md §5.4): the
/// node coordinates and boundary faces are used straight from the mapped file; the volume cells
/// (most of the file) are read on first use (`UGRIDCells`). Each boundary tag is a part, named from the `.mapbc` file.
///
/// File layout (all integers 32 bits): 7 counts (nodes, triangles, quads, tets, pyramids, prisms,
/// hexahedra), the nodes (x y z each, Float64 or Float32), the triangles (3 one-based node
/// numbers each), the quads (4 each), one boundary tag per triangle then per quad, then the cells.
package enum UGRIDReader {
    struct Layout: Equatable {
        var bigEndian: Bool
        var doublePrecision: Bool
        var nodes = 0, triangles = 0, quads = 0
        var tets = 0, pyramids = 0, prisms = 0, hexes = 0

        static let headerSize = 28
        var coordinateSize: Int { doublePrecision ? 8 : 4 }
        var nodesOffset: Int { Self.headerSize }
        var trianglesOffset: Int { nodesOffset + nodes * 3 * coordinateSize }
        var quadsOffset: Int { trianglesOffset + triangles * 12 }
        var tagsOffset: Int { quadsOffset + quads * 16 }
        var cellsOffset: Int { tagsOffset + (triangles + quads) * 4 }
        var endOffset: Int { cellsOffset + (tets * 4 + pyramids * 5 + prisms * 6 + hexes * 8) * 4 }
        var cellCount: Int { tets + pyramids + prisms + hexes }
        var faceCount: Int { triangles + quads }
    }

    static func read(url: URL) throws -> MeshModel {
        let file = try MappedFile(url: url, readAhead: false)
        let layout = try layout(of: file, variant: variant(of: url))
        // Only the nodes and boundary faces: they're the start of the file, the cells follow.
        file.prefetch(first: layout.cellsOffset)
        let names = boundaryNames(for: url)
        let model = try build(file, layout, names: names)
        guard layout.cellCount > 0 else { return model }
        // The cells are read on first use, from the same mapping (DESIGN.md §5.4).
        var zone = url.deletingPathExtension().lastPathComponent
        if variant(of: url) != nil, let dot = zone.lastIndex(of: ".") { zone = String(zone[..<dot]) }
        return model.withVolumeCells { [zone] origin in try Self.cells(file, layout, origin: origin, zoneName: zone) }
    }

    // MARK: - Header

    /// The header's counts alone (28 bytes read), for previews (DESIGN.md §6); nil when it isn't a UGRID header.
    package static func headerCounts(of url: URL) -> (nodes: Int, boundaryFaces: Int, cells: Int)? {
        guard let file = try? MappedFile(url: url, readAhead: false),
              let layout = try? layout(of: file, variant: variant(of: url)) else { return nil }
        return (layout.nodes, layout.faceCount, layout.cellCount)
    }

    /// What the file name says: nil for a plain `.ugrid`.
    static func variant(of url: URL) -> (bigEndian: Bool, doublePrecision: Bool)? {
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".lb8.ugrid") { return (false, true) }
        if name.hasSuffix(".b8.ugrid") { return (true, true) }
        if name.hasSuffix(".lb4.ugrid") { return (false, false) }
        if name.hasSuffix(".b4.ugrid") { return (true, false) }
        return nil
    }

    static func layout(of file: MappedFile, variant: (bigEndian: Bool, doublePrecision: Bool)?) throws -> Layout {
        guard file.count >= Layout.headerSize else {
            throw MeshReadError.incompleteFile(expectedBytes: Layout.headerSize, actualBytes: file.count)
        }
        let candidates = variant.map { [$0] } ?? [(false, true), (false, false), (true, true), (true, false)]
        let layouts = candidates.map { header(file, bigEndian: $0.0, doublePrecision: $0.1) }
        // Plausible: no negative count, some nodes, and room for their coordinates.
        let plausible = layouts.filter {
            $0.nodes > 0 && $0.faceCount >= 0 && $0.cellCount >= 0 && $0.nodes * 3 * 4 <= file.count
        }
        guard let layout = plausible.first(where: { $0.endOffset == file.count })
                ?? plausible.first(where: { $0.endOffset < file.count })
                ?? plausible.first
        else {
            throw MeshReadError.badHeader(String(localized: "it doesn’t look like a UGRID header. Check the file name: .lb8.ugrid, .b8.ugrid, .lb4.ugrid or .b4.ugrid."))
        }
        guard layout.faceCount > 0 else { throw MeshReadError.noTriangles }
        guard layout.tagsOffset + layout.faceCount * 4 <= file.count else {
            throw MeshReadError.incompleteFile(expectedBytes: layout.endOffset, actualBytes: file.count)
        }
        // Cells aren't read, but a file that stops inside them is damaged.
        guard layout.endOffset <= file.count else {
            throw MeshReadError.incompleteFile(expectedBytes: layout.endOffset, actualBytes: file.count)
        }
        return layout
    }

    private static func header(_ file: MappedFile, bigEndian: Bool, doublePrecision: Bool) -> Layout {
        let raw = UnsafeRawPointer(file.base)
        func count(_ i: Int) -> Int { Int(loadInt32(raw + i * 4, swap: bigEndian)) }
        var layout = Layout(bigEndian: bigEndian, doublePrecision: doublePrecision)
        layout.nodes = count(0)
        layout.triangles = count(1)
        layout.quads = count(2)
        layout.tets = count(3)
        layout.pyramids = count(4)
        layout.prisms = count(5)
        layout.hexes = count(6)
        if [layout.triangles, layout.quads, layout.tets, layout.pyramids, layout.prisms, layout.hexes].contains(where: { $0 < 0 }) {
            layout.nodes = -1 // marks the header implausible
        }
        return layout
    }

    @inline(__always)
    static func loadInt32(_ p: UnsafeRawPointer, swap: Bool) -> Int32 {
        let value = p.loadUnaligned(as: UInt32.self)
        return Int32(bitPattern: swap ? value.byteSwapped : value)
    }

    // MARK: - Boundary names (.mapbc)

    /// Boundary names by tag, from the `.mapbc` file next to the mesh. Empty if there is none or
    /// it can't be understood: the parts are then called "Boundary 1", "Boundary 2"…
    static func boundaryNames(for url: URL) -> [Int: String] {
        var stem = url.deletingPathExtension().lastPathComponent // "wing.lb8"
        let withVariant = stem
        if let dot = stem.lastIndex(of: "."), variant(of: url) != nil { stem = String(stem[..<dot]) }
        let directory = url.deletingLastPathComponent()
        for candidate in [stem, withVariant] {
            let mapbc = directory.appending(path: candidate + ".mapbc")
            if let text = (try? String(contentsOf: mapbc, encoding: .utf8)) ?? (try? String(contentsOf: mapbc, encoding: .isoLatin1)) {
                return parseMapbc(text)
            }
        }
        return [:]
    }

    /// A first line with the number of boundaries, then "tag type name" per line (the name is optional).
    static func parseMapbc(_ text: String) -> [Int: String] {
        var names: [Int: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard words.count >= 3, let tag = Int(words[0]), Int(words[1]) != nil else { continue }
            names[tag] = words[2...].joined(separator: " ")
        }
        return names
    }

    // MARK: - Boundary surface

    /// Boundary faces → triangles grouped by tag (a quad is two triangles), in parallel:
    /// tag range, then triangles per tag per chunk, then each chunk writes its corners at its place.
    private static func build(_ file: MappedFile, _ layout: Layout, names: [Int: String]) throws -> MeshModel {
        let raw = UnsafeRawPointer(file.base)
        let swap = layout.bigEndian
        let faceCount = layout.faceCount
        let tags = raw + layout.tagsOffset
        let ranges = Parallel.ranges(faceCount)
        let signposter = Diagnostics.io

        // 1. Tag range.
        let limits = Parallel.map(ranges.count) { r -> (low: Int32, high: Int32) in
            var low = Int32.max, high = Int32.min
            for f in ranges[r] {
                let tag = loadInt32(tags + f * 4, swap: swap)
                low = min(low, tag)
                high = max(high, tag)
            }
            return (low, high)
        }
        let low = Int(limits.map(\.low).min() ?? 0), high = Int(limits.map(\.high).max() ?? 0)
        let tagCount = high - low + 1
        guard tagCount <= 65_536 else {
            throw MeshReadError.badHeader(String(localized: "the boundary numbers range from \(low) to \(high)."))
        }
        try Task.checkCancellation()

        // 2. Triangles per tag per chunk, then where each chunk's triangles of a tag go.
        let triangleCountPerFace: (Int) -> Int = { $0 < layout.triangles ? 1 : 2 }
        var starts = [Int](repeating: 0, count: ranges.count * tagCount)
        var totals = [Int](repeating: 0, count: tagCount)
        let counts = signposter.withIntervalSignpost("UGRID tags") {
            Parallel.map(ranges.count) { r -> [Int] in
                var row = [Int](repeating: 0, count: tagCount)
                for f in ranges[r] {
                    row[Int(loadInt32(tags + f * 4, swap: swap)) - low] += triangleCountPerFace(f)
                }
                return row
            }
        }
        var running = 0
        for t in 0..<tagCount {
            for r in 0..<ranges.count {
                starts[r * tagCount + t] = running
                running += counts[r][t]
                totals[t] += counts[r][t]
            }
        }
        let triangleCount = running
        guard triangleCount > 0 else { throw MeshReadError.noTriangles }
        guard triangleCount * 3 < Int(UInt32.max) - 1 else { throw MeshReadError.tooLarge }

        // Parts: the tags that have faces, in order. Triangles of a part are consecutive.
        var partNames: [String] = []
        var runs: [PartRun] = []
        var first = 0
        for t in 0..<tagCount where totals[t] > 0 {
            runs.append(PartRun(firstTriangle: first, part: partNames.count))
            partNames.append(names[t + low] ?? String(localized: "Boundary \(t + low)"))
            first += totals[t]
        }

        // 3. Write the corners (zero-based node numbers), checking every node number; a quad's
        // two triangles get flags for its diagonal (`TriangleFlags`).
        let corners = SharedArray<UInt32>(count: triangleCount * 3)
        let flags = layout.quads > 0 ? SharedArray<UInt8>(count: triangleCount) : nil
        let firstHalf = TriangleFlags.fan(earlier: false, later: true)
        let secondHalf = TriangleFlags.fan(earlier: true, later: false)
        let nodeCount = layout.nodes
        let triangleNodes = raw + layout.trianglesOffset, quadNodes = raw + layout.quadsOffset
        let badNode = try signposter.withIntervalSignpost("UGRID faces") { () throws -> Int? in
            let startsCopy = starts
            let bad = Parallel.map(ranges.count) { r -> Int? in
                var next = Array(startsCopy[(r * tagCount)..<((r + 1) * tagCount)])
                let out = corners.pointer, flag = flags?.pointer
                @inline(__always) func node(_ p: UnsafeRawPointer, _ k: Int) -> Int {
                    Int(loadInt32(p + k * 4, swap: swap))
                }
                for f in ranges[r] {
                    let tag = Int(loadInt32(tags + f * 4, swap: swap)) - low
                    let a: Int, b: Int, c: Int, d: Int
                    if f < layout.triangles {
                        let p = triangleNodes + f * 12
                        (a, b, c, d) = (node(p, 0), node(p, 1), node(p, 2), 1)
                    } else {
                        let p = quadNodes + (f - layout.triangles) * 16
                        (a, b, c, d) = (node(p, 0), node(p, 1), node(p, 2), node(p, 3))
                    }
                    for index in [a, b, c, d] where index < 1 || index > nodeCount { return index }
                    var t = next[tag]
                    out[t * 3] = UInt32(a - 1); out[t * 3 + 1] = UInt32(b - 1); out[t * 3 + 2] = UInt32(c - 1)
                    t += 1
                    if f >= layout.triangles, let flag {
                        flag[t - 1] = firstHalf
                        flag[t] = secondHalf
                        out[t * 3] = UInt32(a - 1); out[t * 3 + 1] = UInt32(c - 1); out[t * 3 + 2] = UInt32(d - 1)
                        t += 1
                    }
                    next[tag] = t
                }
                return nil
            }
            return bad.lazy.compactMap { $0 }.first
        }
        if let badNode { throw MeshReadError.vertexIndexOutOfRange(index: badNode, vertexCount: nodeCount) }
        try Task.checkCancellation()

        let source = UGRIDCorners(coordinates: raw + layout.nodesOffset, corners: corners,
                                  doublePrecision: layout.doublePrecision, swap: swap)
        return try SurfaceBuilder.build(
            source, partNames: partNames, runs: runs,
            volumeInfo: VolumeMeshInfo(formatName: "UGRID", nodeCount: layout.nodes, cellCount: layout.cellCount,
                                       boundaryFaceCount: layout.faceCount),
            triangleFlags: flags)
    }
}

/// Corner positions read straight from the mapped file's node coordinates, through the corner → node list.
struct UGRIDCorners: CornerPositions, @unchecked Sendable {
    let coordinates: UnsafeRawPointer
    let corners: SharedArray<UInt32> // zero-based node numbers
    let doublePrecision: Bool
    let swap: Bool
    var cornerCount: Int { corners.count }

    @inline(__always)
    func position(_ corner: Int) -> SIMD3<Double> {
        let node = Int(corners.pointer[corner])
        if doublePrecision {
            let p = coordinates + node * 24
            return SIMD3(load64(p), load64(p + 8), load64(p + 16))
        }
        let p = coordinates + node * 12
        return SIMD3(load32(p), load32(p + 4), load32(p + 8))
    }

    @inline(__always)
    private func load64(_ p: UnsafeRawPointer) -> Double {
        let bits = p.loadUnaligned(as: UInt64.self)
        return Double(bitPattern: swap ? bits.byteSwapped : bits)
    }

    @inline(__always)
    private func load32(_ p: UnsafeRawPointer) -> Double {
        let bits = p.loadUnaligned(as: UInt32.self)
        return Double(Float(bitPattern: swap ? bits.byteSwapped : bits))
    }
}
