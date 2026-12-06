import Foundation

/// PLY, binary little-endian: Float32 vertices, then the faces (quads and polygons kept whole,
/// up to 255 corners) with the color of their part.
enum PLYWriter {
    static func write(_ scene: ExportScene, to file: ExportFile, progress: @escaping ExportProgress) throws {
        let surface = ExportSurface(scene, indexed: true)
        let pieces = surface.pieces
        guard !pieces.isEmpty else { throw ExportError.nothingToExport }
        let counts = surface.faceCounts(maxCorners: 255)
        let faceTotal = counts.reduce(0) { $0 + $1.faces }
        let vertexTotal = surface.vertexCount
        guard faceTotal > 0 else { throw ExportError.nothingToExport }
        guard vertexTotal <= Int(Int32.max) else { throw ExportError.tooLarge }

        try file.write("""
            ply
            format binary_little_endian 1.0
            comment Mesh Viewer export. \(scene.unitComment)
            element vertex \(vertexTotal)
            property float x
            property float y
            property float z
            element face \(faceTotal)
            property list uchar int vertex_indices
            property uchar red
            property uchar green
            property uchar blue
            end_header

            """)

        var meter = ExportMeter(total: vertexTotal + faceTotal, report: progress)
        for block in surface.blocks {
            try BatchWriter.write(items: block.vertexCount, to: file, meter: &meter) { range, out in
                out.bytes = [UInt8](unsafeUninitializedCapacity: range.count * 12) { buffer, written in
                    let raw = UnsafeMutableRawPointer(buffer.baseAddress!)
                    for (i, v) in range.enumerated() {
                        let p = SIMD3<Float>(surface.position(ofVertex: v, in: block))
                        raw.storeBytes(of: p.x.bitPattern.littleEndian, toByteOffset: i * 12, as: UInt32.self)
                        raw.storeBytes(of: p.y.bitPattern.littleEndian, toByteOffset: i * 12 + 4, as: UInt32.self)
                        raw.storeBytes(of: p.z.bitPattern.littleEndian, toByteOffset: i * 12 + 8, as: UInt32.self)
                    }
                    written = range.count * 12
                }
            }
        }

        try BatchWriter.write(pieces.count, to: file, meter: &meter, work: { counts[$0].faces }) { p in
            let piece = pieces[p]
            let block = surface.blocks[piece.block]
            let color = Self.bytes(scene.colors[piece.part])
            let size = counts[p].faces * 4 + counts[p].corners * 4
            return [UInt8](unsafeUninitializedCapacity: size) { buffer, written in
                let raw = UnsafeMutableRawPointer(buffer.baseAddress!)
                var offset = 0
                surface.forEachFace(piece, maxCorners: 255) { face in
                    raw.storeBytes(of: UInt8(face.count), toByteOffset: offset, as: UInt8.self)
                    offset += 1
                    for node in face {
                        raw.storeBytes(of: Int32(block.vertex(ofNode: node)).littleEndian, toByteOffset: offset, as: Int32.self)
                        offset += 4
                    }
                    raw.storeBytes(of: color.0, toByteOffset: offset, as: UInt8.self)
                    raw.storeBytes(of: color.1, toByteOffset: offset + 1, as: UInt8.self)
                    raw.storeBytes(of: color.2, toByteOffset: offset + 2, as: UInt8.self)
                    offset += 3
                }
                written = offset
            }
        }
    }

    /// sRGB 0–1 → 0–255.
    static func bytes(_ c: SIMD3<Float>) -> (UInt8, UInt8, UInt8) {
        func byte(_ v: Float) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return (byte(c.x), byte(c.y), byte(c.z))
    }
}
