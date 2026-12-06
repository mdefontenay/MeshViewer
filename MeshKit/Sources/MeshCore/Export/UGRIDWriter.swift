import Foundation

/// AFLR3 / FUN3D UGRID, little-endian Float64 (`.lb8.ugrid`), the layout `UGRIDReader` reads:
/// counts, nodes, boundary triangles then quads (one-based), one tag per face (the part's place
/// in the list, from 1), then the cells by type. The `.mapbc` beside it lists the boundaries.
enum UGRIDWriter {
    static func write(_ scene: ExportScene, cells: VolumeCells, to file: ExportFile, mapbc: ExportFile,
                      progress: @escaping ExportProgress) throws {
        let model = scene.model
        guard cells.typeCounts[Int(CellType.polyhedron.rawValue)] == 0 else { throw ExportError.polyhedraInUGRID }
        let surface = ExportSurface(scene, indexed: false)
        let pieces = surface.pieces
        let parts = scene.exportedParts
        let nodeMap = try VolumeBoundary.nodeMap(model, cells)
        let matrix = scene.volumeFileMatrix
        let mirrored = matrix.isMirror
        let counts = surface.faceCounts(maxCorners: 4)
        let total = counts.reduce(FaceCount(), +)
        guard cells.nodeCount < Int(Int32.max), cells.offsets.count < Int(Int32.max) else { throw ExportError.tooLarge }

        var header = ByteBuffer(capacity: 28)
        for v in [cells.nodeCount, total.triangles, total.quads] + (0..<4).map({ cells.typeCounts[$0] }) {
            header.append(binary: Int32(v))
        }
        try file.write(header.bytes)
        var meter = ExportMeter(total: cells.nodeCount + total.faces * 3 + cells.cellCount * 4, report: progress)

        try BatchWriter.write(items: cells.nodeCount, to: file, meter: &meter) { range, out in
            out.bytes.reserveCapacity(range.count * 24)
            for n in range {
                let p = cells.position(ofNode: n)
                let q = matrix.point(SIMD3(Double(p.x), Double(p.y), Double(p.z)))
                out.append(binary: q.x); out.append(binary: q.y); out.append(binary: q.z)
            }
        }

        // Triangles, then quads, then their tags in the same order.
        let tagOfPart = Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1, Int32($0 + 1)) })
        for corners in [3, 4] {
            try BatchWriter.write(pieces.count, to: file, meter: &meter, work: { counts[$0].faces }) { p in
                var out = ByteBuffer(capacity: counts[p].corners * 4)
                surface.forEachFace(pieces[p], maxCorners: 4) { face in
                    guard face.count == corners else { return }
                    for node in face { out.append(binary: Int32(nodeMap.pointer[Int(node)]) + 1) }
                }
                return out.bytes
            }
        }
        try BatchWriter.write(pieces.count, to: file, meter: &meter, work: { counts[$0].faces }) { p in
            var out = ByteBuffer(capacity: counts[p].faces * 4)
            let tag = tagOfPart[pieces[p].part] ?? 1
            for _ in 0..<counts[p].triangles { out.append(binary: tag) }
            return out.bytes
        }
        // Quads' tags after every triangle's.
        try BatchWriter.write(pieces.count, to: file, meter: &meter, work: { _ in 0 }) { p in
            var out = ByteBuffer(capacity: counts[p].quads * 4)
            let tag = tagOfPart[pieces[p].part] ?? 1
            for _ in 0..<counts[p].quads { out.append(binary: tag) }
            return out.bytes
        }

        // Cells by type: tetrahedra, pyramids (UGRID lists their apex third), prisms, hexahedra.
        let ranges = BatchWriter.ranges(cells.cellCount)
        for type in [CellType.tetrahedron, .pyramid, .prism, .hexahedron] {
            let order = Self.cornerOrder(type, mirrored: mirrored)
            try BatchWriter.write(ranges.count, to: file, meter: &meter, work: { ranges[$0].count }) { r in
                var out = ByteBuffer(capacity: ranges[r].count * type.cornerCount * 4)
                for c in ranges[r] where cells.types[c] == type.rawValue {
                    let corners = cells.entries(of: c)
                    for k in order { out.append(binary: Int32(corners[k]) + 1) }
                }
                return out.bytes
            }
        }

        var text = "\(parts.count)\n"
        for (i, part) in parts.enumerated() {
            let name = scene.names[part].split(whereSeparator: \.isWhitespace).joined(separator: "_")
            text += "\(i + 1) \(scene.boundaryCodes[part] ?? 0) \(name.isEmpty ? "boundary_\(i + 1)" : name)\n"
        }
        try mapbc.write(text)
    }

    /// UGRID's corner order from ours (CGNS): the same except the pyramid's, with the cell turned
    /// over first when the export mirrors it.
    static func cornerOrder(_ type: CellType, mirrored: Bool) -> [Int] {
        let base = mirrored ? VolumeCellBuilder.flips[Int(type.rawValue)] : Array(0..<type.cornerCount)
        guard type == .pyramid else { return base }
        // The reader takes ours[k] = file[pyramidOrder[k]], so file[pyramidOrder[k]] = ours[k].
        var order = [Int](repeating: 0, count: 5)
        for k in 0..<5 { order[UGRIDReader.pyramidOrder[k]] = base[k] }
        return order
    }

    /// Boundary codes from the `.mapbc` beside a UGRID file, by boundary name.
    static func boundaryCodes(for url: URL) -> [String: Int] {
        var stem = url.deletingPathExtension().lastPathComponent
        let withVariant = stem
        if let dot = stem.lastIndex(of: "."), UGRIDReader.variant(of: url) != nil { stem = String(stem[..<dot]) }
        let folder = url.deletingLastPathComponent()
        for candidate in [stem, withVariant] {
            guard let text = try? String(contentsOf: folder.appending(path: candidate + ".mapbc"), encoding: .utf8) else { continue }
            var codes: [String: Int] = [:]
            for line in text.split(whereSeparator: \.isNewline) {
                let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard words.count >= 3, Int(words[0]) != nil, let code = Int(words[1]) else { continue }
                codes[words[2...].joined(separator: " ")] = code
            }
            return codes
        }
        return [:]
    }
}
