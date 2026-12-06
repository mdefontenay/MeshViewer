import Foundation

/// The type of a CGNS node's data (SIDS "type": C1 text, I4/I8 integers, R4/R8 reals).
public enum CGNSDataType: String, Sendable {
    case c1 = "C1", i4 = "I4", i8 = "I8", r4 = "R4", r8 = "R8"
}

/// Where `CGNSWriter` puts the tree: MeshCGNS writes it to HDF5 (MeshCore knows CGNS's layout,
/// not HDF5). Paths are "/Base/Zone/…" (names never hold "/"), shapes in CGNS (Fortran) order,
/// values little-endian.
public protocol CGNSTree: AnyObject {
    /// A node and its data in full; `type` nil: no data (MT).
    func node(_ path: String, label: String, type: CGNSDataType?, shape: [Int], bytes: [UInt8]) throws
    /// A node whose data, `shape` values of `type`, comes next through `append`, in order.
    func array(_ path: String, label: String, type: CGNSDataType, shape: [Int]) throws
    func append(_ bytes: [UInt8]) throws
}

/// CGNS 4 (DESIGN.md §8.11): one base and one unstructured zone. Float64 coordinates; volume
/// meshes: a section per cell zone (fixed type when it has one, else MIXED), then a section per
/// boundary part with a boundary condition (`ZoneBC`, FaceCenter, PointRange) of the same name;
/// surface meshes (cell dimension 2): a section per part. Faces: triangles and quads (larger
/// polygons as triangles). 32-bit integers unless the mesh needs 64.
enum CGNSWriter {
    /// CGNS element type codes, by `CellType` (tetrahedron, pyramid, prism, hexahedron).
    static let cellCodes = [10, 12, 14, 17]
    static let triangle = 5, quad = 7, mixed = 20

    static func write(_ scene: ExportScene, cells: VolumeCells?, to tree: CGNSTree,
                      progress: @escaping ExportProgress) throws {
        let model = scene.model
        if let cells, cells.typeCounts[Int(CellType.polyhedron.rawValue)] > 0 { throw ExportError.polyhedraInCGNS }
        let surface = ExportSurface(scene, indexed: cells == nil)
        let pieces = surface.pieces
        guard !pieces.isEmpty || (cells?.cellCount ?? 0) > 0 else { throw ExportError.nothingToExport }
        let nodeMap = try cells.map { try VolumeBoundary.nodeMap(model, $0) }
        let volumeMatrix = scene.volumeFileMatrix

        // Boundary sections: the parts with faces, each its pieces and counts.
        let faceCounts = surface.faceCounts(maxCorners: 4)
        var piecesOfPart: [Int: [Int]] = [:]
        for p in pieces.indices { piecesOfPart[pieces[p].part, default: []].append(p) }
        let boundaries = scene.exportedParts.compactMap { part -> Section? in
            guard let list = piecesOfPart[part] else { return nil }
            let count = list.reduce(FaceCount()) { $0 + faceCounts[$1] }
            guard count.faces > 0 else { return nil }
            let code = count.triangles == count.faces ? triangle : count.quads == count.faces ? quad : mixed
            return Section(name: scene.names[part], code: code, count: count.faces,
                           size: count.corners + (code == mixed ? count.faces : 0), pieces: list)
        }

        // Cell sections: one per cell zone, its cells in pieces of the file's order.
        let groups = cells.map(cellGroups) ?? []
        let pointCount = cells?.nodeCount ?? surface.vertexCount
        let elementCount = (groups + boundaries).reduce(0) { $0 + $1.count }
        let connectivity = (groups + boundaries).reduce(0) { $0 + $1.size }
        let wide = max(pointCount, elementCount, connectivity) >= Int(Int32.max)
        let mixedCount = (groups + boundaries).filter { $0.code == mixed }.reduce(0) { $0 + $1.count }
        var meter = ExportMeter(total: pointCount * 3 + elementCount + mixedCount, report: progress)
        let out = Output(tree: tree, wide: wide)

        // Base and zone.
        let cellDimension = cells == nil ? 2 : 3
        try out.node("/CGNSLibraryVersion", "CGNSLibraryVersion_t", type: .r4, bytes: bytes([Float(4.0)]))
        try out.node("/Base", "CGNSBase_t", type: .i4, bytes: bytes([Int32(cellDimension), 3]))
        try out.text("/Base/Description", "Descriptor_t", "Mesh Viewer export. \(scene.unitComment)")
        if let unit = scene.unit.flatMap(unitName) {
            let names = ["Null", unit, "Null", "Null", "Null"].map { Array($0.utf8) + [UInt8](repeating: 32, count: 32 - $0.utf8.count) }
            try out.node("/Base/DimensionalUnits", "DimensionalUnits_t", type: .c1, shape: [32, 5], bytes: names.flatMap { $0 })
        }
        let cellTotal = cells?.cellCount ?? elementCount
        let zoneName = groups.count == 1 ? cgnsName(groups[0].name, fallback: "Zone") : "Zone"
        let zone = "/Base/" + zoneName
        try out.integers(zone, "Zone_t", [pointCount, cellTotal, 0], shape: [1, 3])
        try out.text(zone + "/ZoneType", "ZoneType_t", "Unstructured")

        // Coordinates, one axis after the other.
        try out.node(zone + "/GridCoordinates", "GridCoordinates_t")
        for (k, axis) in ["X", "Y", "Z"].enumerated() {
            try tree.array(zone + "/GridCoordinates/Coordinate" + axis, label: "DataArray_t", type: .r8, shape: [pointCount])
            if let cells {
                try BatchWriter.write(items: pointCount, to: out, meter: &meter) { range, buffer in
                    buffer.bytes.reserveCapacity(range.count * 8)
                    for n in range {
                        let p = cells.position(ofNode: n)
                        buffer.append(binary: volumeMatrix.point(SIMD3(Double(p.x), Double(p.y), Double(p.z)))[k])
                    }
                }
            } else {
                for block in surface.blocks {
                    try BatchWriter.write(items: block.vertexCount, to: out, meter: &meter) { range, buffer in
                        buffer.bytes.reserveCapacity(range.count * 8)
                        for v in range { buffer.append(binary: surface.position(ofVertex: v, in: block)[k]) }
                    }
                }
            }
        }

        // Sections: cells first, then the boundaries; element numbers run on from one to the next.
        var taken: Set<String> = ["ZoneType", "GridCoordinates", "ZoneBC"]
        var first = 1
        var ranges: [ClosedRange<Int>] = []
        for section in groups + boundaries {
            let path = zone + "/" + unique(cgnsName(section.name, fallback: "Elements"), &taken)
            ranges.append(first...(first + section.count - 1))
            first += section.count
            try out.node(path, "Elements_t", type: .i4, bytes: bytes([Int32(section.code), 0]))
            try out.integers(path + "/ElementRange", "IndexRange_t", [ranges.last!.lowerBound, ranges.last!.upperBound], shape: [2])
            if section.code == mixed {
                try tree.array(path + "/ElementStartOffset", label: "DataArray_t", type: out.integerType, shape: [section.count + 1])
                try out.write([0])
                if let cells, !section.cellRanges.isEmpty {
                    try writeCellOffsets(section, cells, out, &meter)
                } else {
                    try writeFaceOffsets(section, surface, faceCounts, out, &meter) { face, buffer, running in
                        running += face.count + 1
                        out.append(running, &buffer)
                    }
                }
            }
            try tree.array(path + "/ElementConnectivity", label: "DataArray_t", type: out.integerType, shape: [section.size])
            if let cells, !section.cellRanges.isEmpty {
                try writeCells(section, cells, mirrored: volumeMatrix.isMirror, out, &meter)
            } else {
                let blocks = surface.blocks
                try writeFaces(section, surface, faceCounts, out, &meter) { face, buffer, piece in
                    if section.code == mixed { out.append(face.count == 3 ? triangle : quad, &buffer) }
                    for node in face {
                        let point = nodeMap.map { Int($0.pointer[Int(node)]) } ?? blocks[pieces[piece].block].vertex(ofNode: node)
                        out.append(point + 1, &buffer)
                    }
                }
            }
        }

        // Volume meshes: a boundary condition per boundary section, on its faces.
        guard cells != nil, !boundaries.isEmpty else { return }
        try out.node(zone + "/ZoneBC", "ZoneBC_t")
        var takenBC: Set<String> = []
        for (i, section) in boundaries.enumerated() {
            let path = zone + "/ZoneBC/" + unique(cgnsName(section.name, fallback: "Boundary"), &takenBC)
            let range = ranges[groups.count + i]
            try out.text(path, "BC_t", "BCTypeNull")
            try out.text(path + "/GridLocation", "GridLocation_t", "FaceCenter")
            try out.integers(path + "/PointRange", "IndexRange_t", [range.lowerBound, range.upperBound], shape: [1, 2])
        }
    }

    // MARK: - Sections

    /// An element section: cells of a zone (`cellRanges`) or a boundary part's faces (`pieces`).
    struct Section {
        let name: String
        let code: Int
        let count: Int
        /// Connectivity values (MIXED: a type code before each element's nodes).
        let size: Int
        var pieces: [Int] = []
        var cellRanges: [Range<Int>] = []
        /// Per cell range: its connectivity values.
        var rangeSizes: [Int] = []
    }

    /// One section per cell zone, from the runs (all the cells in one if there are none).
    static func cellGroups(_ cells: VolumeCells) -> [Section] {
        var zones: [[Range<Int>]] = Array(repeating: [], count: max(cells.zoneNames.count, 1))
        if cells.runs.isEmpty {
            zones[0] = [0..<cells.cellCount]
        } else {
            for run in cells.runs where run.count > 0 {
                if run.zone >= zones.count { zones += Array(repeating: [], count: run.zone + 1 - zones.count) }
                zones[run.zone].append(run.first..<(run.first + run.count))
            }
        }
        return zones.enumerated().compactMap { z, runs -> Section? in
            let ranges = runs.flatMap { run in BatchWriter.ranges(run.count).map { ($0.lowerBound + run.lowerBound)..<($0.upperBound + run.lowerBound) } }
            let counts = Parallel.map(ranges.count) { r -> [Int] in
                var count = [0, 0, 0, 0]
                for c in ranges[r] { count[Int(cells.types[c])] += 1 }
                return count
            }
            let total = (0..<4).map { t in counts.reduce(0) { $0 + $1[t] } }
            let cellCount = total.reduce(0, +)
            guard cellCount > 0 else { return nil }
            let types = total.indices.filter { total[$0] > 0 }
            let code = types.count == 1 ? cellCodes[types[0]] : mixed
            let extra = code == mixed ? 1 : 0
            let rangeSizes = counts.map { count in (0..<4).reduce(0) { $0 + count[$1] * (cornerCounts[$1] + extra) } }
            let name = z < cells.zoneNames.count ? cells.zoneNames[z] : "Cells"
            return Section(name: name, code: code, count: cellCount, size: rangeSizes.reduce(0, +),
                           cellRanges: ranges, rangeSizes: rangeSizes)
        }
    }

    private static let cornerCounts = [4, 5, 6, 8]

    private static func writeCells(_ section: Section, _ cells: VolumeCells, mirrored: Bool, _ out: Output,
                                   _ meter: inout ExportMeter) throws {
        let orders = (0..<4).map { mirrored ? VolumeCellBuilder.flips[$0] : Array(0..<cornerCounts[$0]) }
        let ranges = section.cellRanges
        try BatchWriter.write(ranges.count, to: out, meter: &meter, work: { ranges[$0].count }) { r in
            var buffer = ByteBuffer(capacity: section.rangeSizes[r] * (out.wide ? 8 : 4))
            for c in ranges[r] {
                let type = Int(cells.types[c])
                if section.code == mixed { out.append(cellCodes[type], &buffer) }
                let corners = cells.entries(of: c)
                for k in orders[type] { out.append(Int(corners[k]) + 1, &buffer) }
            }
            return buffer.bytes
        }
    }

    /// MIXED cells: where each one's values end.
    private static func writeCellOffsets(_ section: Section, _ cells: VolumeCells, _ out: Output,
                                         _ meter: inout ExportMeter) throws {
        let ranges = section.cellRanges
        var starts = [0]
        for size in section.rangeSizes { starts.append(starts.last! + size) }
        try BatchWriter.write(ranges.count, to: out, meter: &meter, work: { ranges[$0].count }) { r in
            var buffer = ByteBuffer(capacity: ranges[r].count * (out.wide ? 8 : 4))
            var running = starts[r]
            for c in ranges[r] {
                running += cornerCounts[Int(cells.types[c])] + 1
                out.append(running, &buffer)
            }
            return buffer.bytes
        }
    }

    /// A boundary section's faces, piece by piece; `body` gets the piece's index.
    private static func writeFaces(_ section: Section, _ surface: ExportSurface, _ counts: [FaceCount], _ out: Output,
                                   _ meter: inout ExportMeter,
                                   _ body: (UnsafeBufferPointer<UInt32>, inout ByteBuffer, Int) -> Void) throws {
        let list = section.pieces
        try BatchWriter.write(list.count, to: out, meter: &meter, work: { counts[list[$0]].faces }) { i in
            let p = list[i]
            var buffer = ByteBuffer(capacity: (counts[p].corners + counts[p].faces) * (out.wide ? 8 : 4))
            surface.forEachFace(surface.pieces[p], maxCorners: 4) { face in body(face, &buffer, p) }
            return buffer.bytes
        }
    }

    /// MIXED faces: `body` adds each one's end to the running total.
    private static func writeFaceOffsets(_ section: Section, _ surface: ExportSurface, _ counts: [FaceCount], _ out: Output,
                                         _ meter: inout ExportMeter,
                                         _ body: (UnsafeBufferPointer<UInt32>, inout ByteBuffer, inout Int) -> Void) throws {
        let list = section.pieces
        var starts = [0]
        for p in list { starts.append(starts.last! + counts[p].corners + counts[p].faces) }
        try BatchWriter.write(list.count, to: out, meter: &meter, work: { counts[list[$0]].faces }) { i in
            var buffer = ByteBuffer(capacity: counts[list[i]].faces * (out.wide ? 8 : 4))
            var running = starts[i]
            surface.forEachFace(surface.pieces[list[i]], maxCorners: 4) { face in body(face, &buffer, &running) }
            return buffer.bytes
        }
    }

    // MARK: - Names and values

    /// A CGNS node name: at most 32 bytes, no "/", not "." or "..", not starting with a space.
    static func cgnsName(_ name: String, fallback: String) -> String {
        let result = truncated(name.replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: .whitespacesAndNewlines), to: 32)
            .trimmingCharacters(in: .whitespaces)
        return result.isEmpty || result == "." || result == ".." ? fallback : result
    }

    /// The first whole characters of `text` that fit in `bytes` UTF-8 bytes.
    static func truncated(_ text: String, to bytes: Int) -> String {
        var result = ""
        for character in text {
            guard result.utf8.count + String(character).utf8.count <= bytes else { break }
            result.append(character)
        }
        return result
    }

    /// `name`, or "name 2", "name 3"… (still 32 bytes at most) if a sibling has it.
    static func unique(_ name: String, _ taken: inout Set<String>) -> String {
        var candidate = name
        var n = 2
        while taken.contains(candidate) {
            let suffix = " \(n)"
            candidate = truncated(name, to: 32 - suffix.utf8.count) + suffix
            n += 1
        }
        taken.insert(candidate)
        return candidate
    }

    /// The length unit's CGNS name (`LengthUnits_t`), if CGNS has one.
    static func unitName(_ unit: LengthUnit) -> String? {
        switch unit {
        case .meter: "Meter"
        case .centimeter: "Centimeter"
        case .millimeter: "Millimeter"
        case .foot: "Foot"
        case .inch: "Inch"
        default: nil
        }
    }

    static func bytes<T: BitwiseCopyable>(_ values: [T]) -> [UInt8] {
        values.withUnsafeBytes { Array($0) }
    }

    /// The tree with the integer width chosen once, and the current array as a sink for `BatchWriter`.
    struct Output: ExportSink {
        let tree: CGNSTree
        let wide: Bool

        var integerType: CGNSDataType { wide ? .i8 : .i4 }

        func write(_ bytes: [UInt8]) throws { try tree.append(bytes) }

        func write(_ values: [Int]) throws {
            var buffer = ByteBuffer(capacity: values.count * 8)
            for v in values { append(v, &buffer) }
            try tree.append(buffer.bytes)
        }

        @inline(__always)
        func append(_ value: Int, _ buffer: inout ByteBuffer) {
            if wide { buffer.append(binary: Int64(value)) } else { buffer.append(binary: Int32(truncatingIfNeeded: value)) }
        }

        func node(_ path: String, _ label: String, type: CGNSDataType? = nil, shape: [Int]? = nil, bytes: [UInt8] = []) throws {
            let count = type.map { bytes.count / ($0 == .c1 ? 1 : $0 == .i4 || $0 == .r4 ? 4 : 8) } ?? 0
            try tree.node(path, label: label, type: type, shape: shape ?? [count], bytes: bytes)
        }

        func text(_ path: String, _ label: String, _ text: String) throws {
            try node(path, label, type: .c1, bytes: Array(text.utf8))
        }

        func integers(_ path: String, _ label: String, _ values: [Int], shape: [Int]) throws {
            try node(path, label, type: integerType, shape: shape,
                     bytes: wide ? CGNSWriter.bytes(values.map { Int64($0) }) : CGNSWriter.bytes(values.map { Int32($0) }))
        }
    }
}
