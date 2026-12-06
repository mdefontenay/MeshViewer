import Foundation

/// OBJ: the vertices (Float32 text), then one group per part (`g` with its name, `usemtl` with
/// its material) and its faces, quads and polygons kept whole. The `.mtl` beside it gives each
/// material the part's color.
enum OBJWriter {
    static func write(_ scene: ExportScene, to file: ExportFile, materials: ExportFile,
                      progress: @escaping ExportProgress) throws {
        let surface = ExportSurface(scene, indexed: true)
        let pieces = surface.pieces
        guard !pieces.isEmpty else { throw ExportError.nothingToExport }
        let parts = scene.exportedParts
        let materialNames = Self.materialNames(parts.map { scene.names[$0] })
        let materialOfPart = Dictionary(uniqueKeysWithValues: zip(parts, materialNames))

        var header = "# Mesh Viewer export. \(scene.unitComment)\n"
        header += "mtllib \(materials.destination.lastPathComponent)\n"
        try file.write(header)

        let vertexTotal = surface.vertexCount
        let triangleTotal = pieces.reduce(0) { $0 + $1.triangles.count }
        var meter = ExportMeter(total: vertexTotal + triangleTotal, report: progress)
        for block in surface.blocks {
            try BatchWriter.write(items: block.vertexCount, to: file, meter: &meter) { range, out in
                out.bytes.reserveCapacity(range.count * 40)
                for v in range {
                    let p = SIMD3<Float>(surface.position(ofVertex: v, in: block))
                    out.append("v ")
                    out.append(p.x)
                    out.append(byte: 0x20)
                    out.append(p.y)
                    out.append(byte: 0x20)
                    out.append(p.z)
                    out.append(byte: 0x0A)
                }
            }
        }

        try BatchWriter.write(pieces.count, to: file, meter: &meter, work: { pieces[$0].triangles.count }) { p in
            let piece = pieces[p]
            let block = surface.blocks[piece.block]
            var out = ByteBuffer(capacity: piece.triangles.count * 40 + 128)
            if p == 0 || pieces[p - 1].part != piece.part {
                out.append("g ")
                out.append(STLWriter.solidName(scene.names[piece.part]))
                out.append("\nusemtl ")
                out.append(materialOfPart[piece.part] ?? "default")
                out.append(byte: 0x0A)
            }
            surface.forEachFace(piece, maxCorners: 1024) { face in
                out.append(byte: UInt8(ascii: "f"))
                for node in face {
                    out.append(byte: 0x20)
                    out.append(block.vertex(ofNode: node) + 1)
                }
                out.append(byte: 0x0A)
            }
            return out.bytes
        }

        var mtl = "# Mesh Viewer export: the part colors.\n"
        for (part, name) in zip(parts, materialNames) {
            let c = scene.colors[part]
            mtl += "\nnewmtl \(name)\nKd \(c.x) \(c.y) \(c.z)\nKa 0 0 0\nKs 0 0 0\nd 1\nillum 1\n"
        }
        try materials.write(mtl)
    }

    /// Material names: the part names without spaces (some programs stop at a space), each used once.
    static func materialNames(_ names: [String]) -> [String] {
        var used: Set<String> = []
        return names.map { name in
            var base = String(name.map { $0.isWhitespace ? "_" : $0 })
            if base.isEmpty { base = "part" }
            var candidate = base, n = 2
            while used.contains(candidate) {
                candidate = "\(base)_\(n)"
                n += 1
            }
            used.insert(candidate)
            return candidate
        }
    }
}
