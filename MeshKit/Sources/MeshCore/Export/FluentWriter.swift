/// Fluent mesh, ASCII (DESIGN.md §8.11), the layout `FluentReader` reads: a comment, the
/// dimension, declarations of the node, cell and face counts, then the nodes (zone 1), the cell
/// zones (one per zone, its element type, or a type per cell when mixed), the interior faces, a
/// face zone per boundary, and the zone names and types (section 45). Numbers in hexadecimal.
///
/// Faces (`VolumeFaces`): each interior face once, with its corners ordered so that their
/// right-hand normal points to c0 (the right cell) and c1 the other cell; a boundary face's
/// normal points into its cell (c0), c1 = 0. Zone numbers: 1 nodes, then cell zones, interior,
/// boundaries. The interior zone's size is known only once its faces are written: its header has
/// a fixed-width count, filled in at the end with the total of the declaration.
public enum FluentWriter {
    /// Hexadecimal digits of the counts filled in at the end (leading zeros: Fluent reads them).
    static let countDigits = 10

    /// Fluent's element types: tetrahedron 2, pyramid 5, wedge 6, hexahedron 4 (by `CellType`).
    static let cellTypes = [2, 5, 6, 4]

    static func write(_ scene: ExportScene, cells: VolumeCells, to file: ExportFile,
                      progress: @escaping ExportProgress) throws {
        let volume = try MSHVolume(scene, cells: cells)
        let faces = volume.faces
        let cellFaces = faces.cells
        let bands = max(1, (faces.faceTotal + VolumeFaces.bandFaces - 1) / VolumeFaces.bandFaces)
        // Nodes, the passes over the cells (a count, then a band each), the cell zones, the boundary.
        var meter = ExportMeter(total: cells.nodeCount + cells.cellCount * (bands + 3), report: progress)
        var quiet = ExportMeter(total: 1) { _ in }
        let numbers = volume.cellNumbers()
        let cellNumber: (Int) -> Int = { c in numbers.map { Int($0.pointer[c]) } ?? c + 1 }
        let mirrored = volume.mirrored

        // Zone numbers and names (made unique over all zones).
        let interiorZone = 2 + volume.zones.count
        var head = ByteBuffer()
        head.append("(0 \"Fluent mesh written by Mesh Viewer. \(scene.msh.unitComment)\")\n")
        head.append("(0 \"Dimension\")\n(2 3)\n")
        head.append("(10 (0 1 "); head.append(hex: volume.nodeCount); head.append(" 0 3))\n")
        head.append("(12 (0 1 "); head.append(hex: volume.cellCount); head.append(" 0 0))\n")
        head.append("(13 (0 1 ")
        let totalAt = file.bytesWritten + head.bytes.count
        head.append(placeholder); head.append(" 0 0))\n")
        head.append("(10 (1 1 "); head.append(hex: volume.nodeCount); head.append(" 1 3)(\n")
        try file.write(head.bytes)
        try volume.writeNodes(to: file, meter: &meter)
        try file.write("))\n")

        // Cell zones, numbered zone by zone.
        var first = 1
        for (z, zone) in volume.zones.enumerated() {
            let counts = typeCounts(zone, cells)
            let single = counts.firstIndex(of: zone.cellCount)
            var out = ByteBuffer()
            out.append("(12 ("); out.append(hex: 2 + z); out.append(" "); out.append(hex: first); out.append(" ")
            out.append(hex: first + zone.cellCount - 1); out.append(" 1 ")
            out.append(hex: single.map { cellTypes[$0] } ?? 0)
            if single != nil {
                out.append("))\n")
                try file.write(out.bytes)
            } else {
                out.append(")(\n")
                try file.write(out.bytes)
                for run in zone.runs {
                    try BatchWriter.write(items: run.count, to: file, meter: &quiet) { range, out in
                        for c in range { out.append(cellTypes[cellFaces.type(of: run.lowerBound + c)]); out.append(byte: 10) }
                    }
                }
                try file.write("))\n")
            }
            first += zone.cellCount
        }
        try meter.advance(cells.cellCount)

        // Interior faces, as they're matched; the header is written before the first.
        let onlyTets = cells.typeCounts[0] == cells.cellCount, onlyHexes = cells.typeCounts[3] == cells.cellCount
        let interiorType = onlyTets ? 3 : onlyHexes ? 4 : 0
        var interiorCount = 0
        var interiorLastAt: Int?
        let boundary = try faces.match(interior: { pairs in
            var out = ByteBuffer(capacity: pairs.count * 48)
            withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 4) { corners in
                let p = corners.baseAddress!
                for pair in pairs {
                    let a = UInt32(truncatingIfNeeded: pair >> 32), b = UInt32(truncatingIfNeeded: pair)
                    let n = cellFaces.corners(a, p)
                    appendFace(&out, p, n, mixed: interiorType == 0, intoCell: !mirrored, volume)
                    out.append(byte: 32); out.append(hex: cellNumber(Int(a >> 3)))
                    out.append(byte: 32); out.append(hex: cellNumber(Int(b >> 3))); out.append(byte: 10)
                }
            }
            return out.bytes
        }, write: { bytes, pairs in
            if interiorLastAt == nil {
                var header = ByteBuffer()
                header.append("(13 ("); header.append(hex: interiorZone); header.append(" 1 ")
                interiorLastAt = file.bytesWritten + header.bytes.count
                header.append(placeholder); header.append(" 2 "); header.append(hex: interiorType); header.append(")(\n")
                try file.write(header.bytes)
            }
            interiorCount += pairs
            try file.write(bytes)
        }, passes: { try meter.advance(cells.cellCount) })
        if let at = interiorLastAt {
            try file.write("))\n")
            try file.write(Array(hex(interiorCount).utf8), at: at)
        }

        // A face zone per boundary.
        let zones = try volume.boundaries(boundary)
        let names = MSHVolume.uniqueNames(
            volume.zones.map(\.name) + ["default-interior"] + zones.map { $0.part.map { scene.names[$0] } ?? "unassigned_boundary" },
            clean: fluentName)
        let types = zones.map { zone in zone.part.flatMap { scene.msh.boundaryTypes[$0] } ?? .wall }
        var next = interiorCount + 1
        for (i, zone) in zones.enumerated() {
            let sizes = Set(zone.faces.map { cellFaces.cornerCount($0) })
            let faceType = sizes.count == 1 ? sizes.first! : 0
            var out = ByteBuffer()
            out.append("(13 ("); out.append(hex: interiorZone + 1 + i); out.append(" "); out.append(hex: next); out.append(" ")
            out.append(hex: next + zone.faces.count - 1); out.append(" "); out.append(hex: types[i].code); out.append(" ")
            out.append(hex: faceType); out.append(")(\n")
            try file.write(out.bytes)
            let list = zone.faces
            try BatchWriter.write(items: list.count, to: file, meter: &quiet) { range, out in
                out.bytes.reserveCapacity(range.count * 40)
                withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 4) { corners in
                    let p = corners.baseAddress!
                    for f in range {
                        let n = cellFaces.corners(list[f], p)
                        appendFace(&out, p, n, mixed: faceType == 0, intoCell: !mirrored, volume)
                        out.append(byte: 32); out.append(hex: cellNumber(Int(list[f] >> 3))); out.append(" 0\n")
                    }
                }
            }
            try file.write("))\n")
            next += zone.faces.count
        }
        try file.write(Array(hex(next - 1).utf8), at: totalAt)

        // Zone names and types.
        var tail = ByteBuffer()
        for z in volume.zones.indices {
            tail.append("(45 ("); tail.append(2 + z); tail.append(" fluid "); tail.append(names[z]); tail.append(")())\n")
        }
        if interiorLastAt != nil {
            tail.append("(45 ("); tail.append(interiorZone); tail.append(" interior ")
            tail.append(names[volume.zones.count]); tail.append(")())\n")
        }
        for i in zones.indices {
            tail.append("(45 ("); tail.append(interiorZone + 1 + i); tail.append(" "); tail.append(types[i].fluentName)
            tail.append(" "); tail.append(names[volume.zones.count + 1 + i]); tail.append(")())\n")
        }
        try file.write(tail.bytes)
        try meter.advance(cells.cellCount)
    }

    /// A face's corners (as file node numbers), with the count first when the zone is mixed.
    /// `intoCell`: reversed from the cell's outward order (first corner kept), so the normal points into it.
    @inline(__always)
    private static func appendFace(_ out: inout ByteBuffer, _ corners: UnsafeMutablePointer<UInt32>, _ n: Int,
                                   mixed: Bool, intoCell: Bool, _ volume: MSHVolume) {
        if mixed { out.append(hex: n); out.append(byte: 32) }
        out.append(hex: volume.number(ofNode: corners[0]))
        for k in 1..<n {
            out.append(byte: 32)
            out.append(hex: volume.number(ofNode: corners[intoCell ? n - k : k]))
        }
    }

    /// Cells of each fixed type in a zone.
    private static func typeCounts(_ zone: MSHVolume.Zone, _ cells: VolumeCells) -> [Int] {
        var counts = [0, 0, 0, 0]
        let types = SharedPointer(cells.types.pointer)
        for run in zone.runs {
            let ranges = Parallel.ranges(run.count, minimum: 65_536)
            let parts = Parallel.map(ranges.count) { r -> [Int] in
                var c = [0, 0, 0, 0]
                for i in ranges[r] { c[Int(types[run.lowerBound + i]) & 3] += 1 }
                return c
            }
            for p in parts { for t in 0..<4 { counts[t] += p[t] } }
        }
        return counts
    }

    private static var placeholder: String { String(repeating: "0", count: countDigits) }

    /// A count in fixed-width hexadecimal, to write over its placeholder.
    private static func hex(_ value: Int) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: max(0, countDigits - digits.count)) + digits
    }

    /// A zone name as Fluent keeps it: one word (spaces and parentheses become "_").
    public static func fluentName(_ name: String) -> String {
        let cleaned = String(name.map { $0.isWhitespace || "()\"'".contains($0) ? "_" : $0 })
        return cleaned.isEmpty ? "zone" : cleaned
    }
}
