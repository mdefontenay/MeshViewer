import Foundation
import MeshCore
import MeshHDF5

/// The volume cells of a CGNS file's 3D unstructured zones, read on first use (DESIGN.md §5.5):
/// fixed-type cell sections (higher orders: corners only), the cells among a MIXED section's
/// elements, and NFACE_n polyhedra (their faces from the zone's NGON_n sections). Zones one after
/// the other, sections in file order, elements in order. Every section is cut into chunks: a
/// parallel pass counts each chunk's cells, a second writes them at their place.
enum CGNSCells {
    /// Where each element starts in its connectivity: ElementStartOffset as stored, or rebuilt.
    private struct Starts: @unchecked Sendable {
        let stored: RawNumbers?
        let built: UnsafeMutablePointer<Int>?

        @inline(__always) func at(_ e: Int) -> Int { stored?.int(e) ?? built![e] }
    }

    /// A section that may hold cells, as the hot loops see it (no references).
    private struct Source: @unchecked Sendable {
        enum Kind { case fixed(nodes: Int, type: CellType), mixed, nface(skip: Int) }
        let kind: Kind
        let count: Int
        let data: RawNumbers
        let starts: Starts
        let nodeBase: Int
        let zoneNodes: Int
        /// NFACE_n: the zone's NGON sections, (first element, last element, first global face).
        let faceSections: [(first: Int, last: Int, base: Int)]
    }

    /// Whether the 3D zones have cells, from what opening found, without reading any: a cell
    /// section (fixed 3D type, NFACE_n), or a MIXED section with more elements than faces (or
    /// skipped as cells only). A surface file whose base says 3D has only faces: no cells.
    static func present(in zones: [CGNSZone], faces: [FaceList]) -> Bool {
        for (z, zone) in zones.enumerated() where zone.cellDimension == 3 {
            for (s, section) in zone.sections.enumerated() {
                if section.holdsOnlyCells { return true }
                guard section.type == CGNSElementType.mixed else { continue }
                let found = faces.first { $0.zone == z && $0.section == s }?.count ?? 0
                if found < section.count { return true }
            }
        }
        return false
    }

    static func read(_ hdf5: HDF5File, _ file: MappedFile, origin: SIMD3<Double>) throws -> VolumeCells {
        guard file.isUnchanged else { throw MeshReadError.fileChanged }
        let signposter = Diagnostics.io
        let start = ContinuousClock.now
        var phases: [(String, ContinuousClock.Instant)] = []
        let root = try CGNSNode(hdf5.root(), name: "/")
        let zones = try CGNSZone.read(root, file).zones.filter { $0.cellDimension == 3 }
        var nodeBases: [Int] = []
        var nodeCount = 0
        for zone in zones {
            nodeBases.append(nodeCount)
            nodeCount += zone.nodeCount
        }
        guard nodeCount < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        for zone in zones {
            for array in [zone.x, zone.y, zone.z] { prefetch(array, file) }
        }
        let positions = signposter.withIntervalSignpost("CGNS cell nodes") {
            VolumeCellBuilder.positions(blocks: zones.map(\.geometry), counts: zones.map(\.nodeCount), origin: origin)
        }
        try Task.checkCancellation()
        phases.append(("nodes", .now))

        // The sections, and what keeps their memory alive.
        var owners: [AnyObject] = []
        var sources: [(source: Source, zone: Int)] = []
        var faceLists: [(connectivity: StoredArray, starts: [Int], sizes: [Int], nodeBase: Int)] = []
        var faceCount = 0
        for (z, zone) in zones.enumerated() {
            // NGON sections first: NFACE cells refer to their faces.
            var zoneFaces: [(first: Int, last: Int, base: Int)] = []
            if zone.sections.contains(where: { $0.type == CGNSElementType.nface }) {
                for section in zone.sections where section.type == CGNSElementType.ngon {
                    let connectivity = try connectivity(of: section, file)
                    let (starts, sizes) = try CGNSFaces.polygonOffsets(section, connectivity, offsets: section.array("ElementStartOffset", file))
                    zoneFaces.append((section.first, section.last, faceCount))
                    faceLists.append((connectivity, starts, sizes, nodeBases[z]))
                    faceCount += section.count
                }
            }
            for section in zone.sections {
                try Task.checkCancellation()
                let kind: Source.Kind
                var starts = Starts(stored: nil, built: nil)
                if let info = CGNSElementType.info(section.type), info.dimension == 3 {
                    kind = .fixed(nodes: info.nodes, type: CellType(corners: info.corners)!)
                } else if section.type == CGNSElementType.mixed {
                    kind = .mixed
                } else if section.type == CGNSElementType.nface {
                    kind = .nface(skip: try section.array("ElementStartOffset", file) == nil ? 1 : 0)
                } else {
                    continue
                }
                let connectivity = try connectivity(of: section, file)
                owners += [connectivity.owner].compactMap { $0 }
                switch kind {
                case .fixed(let nodes, _):
                    guard connectivity.count == section.count * nodes else {
                        throw MeshReadError.invalidCGNS(String(localized: "the section “\(section.name)” has \(connectivity.count) connectivity values for \(section.count) elements of \(nodes) nodes."))
                    }
                case .mixed:
                    starts = try mixedStarts(section, connectivity, section.array("ElementStartOffset", file), owners: &owners)
                case .nface(let skip):
                    starts = try faceListStarts(section, connectivity, skip == 0 ? section.array("ElementStartOffset", file) : nil, owners: &owners)
                }
                let source = Source(kind: kind, count: section.count, data: connectivity.raw, starts: starts,
                                    nodeBase: nodeBases[z], zoneNodes: zone.nodeCount, faceSections: zoneFaces)
                sources.append((source, z))
            }
        }

        phases.append(("sections", .now))
        // 1. Cells and entries per chunk.
        var jobs: [(source: Int, range: Range<Int>)] = []
        for (s, item) in sources.enumerated() {
            jobs += Parallel.ranges(item.source.count, minimum: 16_384).map { (s, $0) }
        }
        let list = sources.map(\.source)
        let counts = Parallel.map(jobs.count) { j in count(list[jobs[j].source], jobs[j].range) }
        let cellTotal = counts.reduce(0) { $0 + $1.cells }, entryTotal = counts.reduce(0) { $0 + $1.entries }
        guard entryTotal < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        phases.append(("count", .now))
        var at: [(cell: Int, entry: Int)] = []
        var cell = 0, entry = 0
        var zoneCells = [Int](repeating: 0, count: zones.count)
        for (j, job) in jobs.enumerated() {
            at.append((cell, entry))
            cell += counts[j].cells
            entry += counts[j].entries
            zoneCells[sources[job.source].zone] += counts[j].cells
        }

        // 2. The cells, each chunk at its place.
        let types = SharedArray<UInt8>(count: cellTotal)
        let offsets = SharedArray<UInt32>(count: cellTotal + 1)
        let nodes = SharedArray<UInt32>(count: entryTotal)
        nonisolated(unsafe) let t = types.pointer, o = offsets.pointer, n = nodes.pointer
        let failed = signposter.withIntervalSignpost("CGNS cells") {
            Parallel.map(jobs.count) { j in
                write(list[jobs[j].source], jobs[j].range, types: t + at[j].cell, offsets: o + at[j].cell,
                      nodes: n, entry: at[j].entry)
            }.contains(false)
        }
        if failed { throw MeshReadError.invalidCells }
        offsets[cellTotal] = UInt32(entryTotal)
        try Task.checkCancellation()
        phases.append(("cells", .now))

        let faces = faceLists.isEmpty ? nil : try polyhedronFaces(faceLists, count: faceCount)
        var runs: [CellRun] = []
        var first = 0
        for (z, count) in zoneCells.enumerated() where count > 0 {
            runs.append(CellRun(first: first, count: count, zone: z))
            first += count
        }
        withExtendedLifetime(owners) {}
        let cells = try VolumeCellBuilder.finish(positions: positions, types: types, offsets: offsets, nodes: nodes,
                                                 polyhedronFaces: faces, zoneNames: zones.map(\.name), runs: runs)
        phases.append(("check", .now))
        var last = start
        let times = phases.map { name, time in
            defer { last = time }
            return "\(name) \((time - last) / .milliseconds(1))"
        }.joined(separator: ", ")
        Diagnostics.log.info("CGNS cells: \(sources.count) sections, \(cellTotal) cells (\(times, privacy: .public) ms)")
        return cells
    }

    private static func connectivity(of section: CGNSSection, _ file: MappedFile) throws -> StoredArray {
        guard let array = try section.array("ElementConnectivity", file, prefetch: true) else {
            throw MeshReadError.invalidCGNS(String(localized: "the section “\(section.name)” has no connectivity."))
        }
        return array
    }

    /// Coordinates are mapped without read-ahead at open (only the boundary's are used); every node is read now.
    private static func prefetch(_ array: StoredArray, _ file: MappedFile) {
        guard !array.viaHDF5, array.count > 0 else { return }
        let start = UnsafeRawPointer(array.base) - UnsafeRawPointer(file.base)
        file.prefetch(start..<(start + array.byteCount))
    }

    // MARK: - Element starts

    /// MIXED: ElementStartOffset if it agrees with the element types all the way (Lessons §2),
    /// else the starts found by walking the connectivity.
    private static func mixedStarts(_ section: CGNSSection, _ connectivity: StoredArray, _ offsets: StoredArray?,
                                    owners: inout [AnyObject]) throws -> Starts {
        let count = section.count, length = connectivity.count
        let data = connectivity.raw
        if let offsets, offsets.count == count + 1, offsets.int(0) == 0, offsets.int(count) == length {
            let stored = offsets.raw
            let ranges = Parallel.ranges(count)
            let valid = Parallel.map(ranges.count) { r in
                ranges[r].allSatisfy { e in
                    let o = stored.int(e)
                    guard o >= 0, o < length, let info = CGNSElementType.info(data.int(o)) else { return false }
                    return stored.int(e + 1) - o == 1 + info.nodes
                }
            }.allSatisfy { $0 }
            if valid {
                owners += [offsets.owner].compactMap { $0 }
                return Starts(stored: stored, built: nil)
            }
            Diagnostics.log.info("CGNS: ElementStartOffset of “\(section.name, privacy: .public)” doesn’t match its element types; walking the connectivity")
        }
        let built = SharedArray<Int>(count: count + 1)
        owners.append(built)
        // One element after the other (each start depends on the one before): typed loads and a
        // local table of node counts, no per-element switch (10 M elements: 260 → 60 ms).
        let nodesPerType = (0..<64).map { CGNSElementType.info($0)?.nodes ?? -1 }
        let end: Int? = nodesPerType.withUnsafeBufferPointer { table in
            func walk<T: FixedWidthInteger>(_: T.Type) -> Int? {
                let p = built.pointer, raw = data.base, swap = data.swap
                var o = 0
                for e in 0..<count {
                    guard o < length else { return nil }
                    let value = raw.loadUnaligned(fromByteOffset: o * MemoryLayout<T>.size, as: T.self)
                    let type = Int(swap ? value.byteSwapped : value)
                    guard type >= 0, type < 64 else { return nil }
                    let nodes = table[type]
                    guard nodes >= 0 else { return nil }
                    p[e] = o
                    o += 1 + nodes
                }
                return o
            }
            return data.kind == .int64 ? walk(Int64.self) : data.kind == .int32 ? walk(Int32.self) : nil
        }
        guard let end, end == length else {
            throw MeshReadError.invalidCGNS(String(localized: "the MIXED section “\(section.name)” has an unknown element type or ends early."))
        }
        built.pointer[count] = end
        return Starts(stored: nil, built: built.pointer)
    }

    /// NFACE_n: ElementStartOffset (CGNS 4, checked to rise from 0 to the end), or each cell's face
    /// count followed by its faces (CGNS 3), walked.
    private static func faceListStarts(_ section: CGNSSection, _ connectivity: StoredArray, _ offsets: StoredArray?,
                                       owners: inout [AnyObject]) throws -> Starts {
        let count = section.count, length = connectivity.count
        let invalid = MeshReadError.invalidCGNS(String(localized: "the NFACE section “\(section.name)” has invalid cell offsets."))
        if let offsets {
            guard offsets.count == count + 1, offsets.int(0) == 0, offsets.int(count) == length else { throw invalid }
            let stored = offsets.raw
            let ranges = Parallel.ranges(count)
            let rising = Parallel.map(ranges.count) { r in ranges[r].allSatisfy { stored.int($0 + 1) > stored.int($0) } }
            guard rising.allSatisfy({ $0 }) else { throw invalid }
            owners += [offsets.owner].compactMap { $0 }
            return Starts(stored: stored, built: nil)
        }
        let built = SharedArray<Int>(count: count + 1)
        owners.append(built)
        let p = built.pointer, data = connectivity.raw
        var o = 0
        for e in 0..<count {
            guard o < length else { throw invalid }
            let n = data.int(o)
            guard n > 0, o + 1 + n <= length else { throw invalid }
            p[e] = o
            o += 1 + n
        }
        p[count] = o
        return Starts(stored: nil, built: p)
    }

    // MARK: - Chunks

    private static func count(_ s: Source, _ range: Range<Int>) -> (cells: Int, entries: Int) {
        switch s.kind {
        case .fixed(_, let type):
            return (range.count, range.count * type.cornerCount)
        case .mixed:
            var cells = 0, entries = 0
            for e in range {
                guard let info = CGNSElementType.info(s.data.int(s.starts.at(e))), info.dimension == 3 else { continue }
                cells += 1
                entries += info.corners
            }
            return (cells, entries)
        case .nface(let skip):
            var entries = 0
            for e in range { entries += s.starts.at(e + 1) - s.starts.at(e) - skip }
            return (range.count, entries)
        }
    }

    /// Writes a chunk's cells; false if a node or face number is outside its zone.
    private static func write(_ s: Source, _ range: Range<Int>, types: UnsafeMutablePointer<UInt8>,
                              offsets: UnsafeMutablePointer<UInt32>, nodes: UnsafeMutablePointer<UInt32>, entry: Int) -> Bool {
        var cell = 0, at = entry
        let base = s.nodeBase, limit = s.zoneNodes
        @inline(__always) func corners(_ type: CellType, from start: Int) -> Bool {
            types[cell] = type.rawValue
            offsets[cell] = UInt32(at)
            for k in 0..<type.cornerCount {
                let v = s.data.int(start + k)
                guard v >= 1, v <= limit else { return false }
                nodes[at + k] = UInt32(base + v - 1)
            }
            at += type.cornerCount
            cell += 1
            return true
        }
        switch s.kind {
        case .fixed(let n, let type):
            for e in range where !corners(type, from: e * n) { return false }
        case .mixed:
            for e in range {
                let o = s.starts.at(e)
                guard let info = CGNSElementType.info(s.data.int(o)), info.dimension == 3 else { continue }
                guard corners(CellType(corners: info.corners)!, from: o + 1) else { return false }
            }
        case .nface(let skip):
            for e in range {
                types[cell] = CellType.polyhedron.rawValue
                offsets[cell] = UInt32(at)
                for k in (s.starts.at(e) + skip)..<s.starts.at(e + 1) {
                    let face = s.data.int(k), number = abs(face)
                    guard let section = s.faceSections.first(where: { $0.first <= number && number <= $0.last }) else { return false }
                    // A negative face number: the face's normal points into this cell.
                    nodes[at] = UInt32(section.base + number - section.first) | (face < 0 ? PolyhedronFaces.reversed : 0)
                    at += 1
                }
                cell += 1
            }
        }
        return true
    }

    /// The NGON sections' faces in one CSR, node numbers made global (checked by `finish`).
    private static func polyhedronFaces(_ lists: [(connectivity: StoredArray, starts: [Int], sizes: [Int], nodeBase: Int)],
                                        count: Int) throws -> PolyhedronFaces {
        let offsets = SharedArray<UInt32>(count: count + 1)
        var total = 0, face = 0
        for list in lists {
            for size in list.sizes {
                offsets[face] = UInt32(truncatingIfNeeded: total)
                total += size
                face += 1
            }
        }
        guard total < Int(UInt32.max) else { throw MeshReadError.tooLarge }
        offsets[count] = UInt32(total)
        let nodes = SharedArray<UInt32>(count: total)
        nonisolated(unsafe) let out = nodes.pointer, o = offsets.pointer
        var first = 0
        for list in lists {
            let data = list.connectivity.raw, base = list.nodeBase, starts = list.starts, sizes = list.sizes
            let ranges = Parallel.ranges(sizes.count)
            let firstFace = first
            Parallel.forEach(ranges.count) { r in
                for f in ranges[r] {
                    let to = Int(o[firstFace + f])
                    // 0 or negative wraps around and fails the range check.
                    for k in 0..<sizes[f] { out[to + k] = UInt32(truncatingIfNeeded: base + data.int(starts[f] + k) - 1) }
                }
            }
            first += sizes.count
        }
        withExtendedLifetime(lists) {}
        return PolyhedronFaces(offsets: offsets, nodes: nodes)
    }
}
