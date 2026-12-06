import simd

/// STL: binary (all parts in one solid, 50 bytes a triangle, Float32) or text (one named solid
/// per part). Normals are worked out from the moved corners.
enum STLWriter {
    static func writeBinary(_ scene: ExportScene, to file: ExportFile, progress: @escaping ExportProgress) throws {
        let surface = ExportSurface(scene, indexed: false)
        let triangleCounts = Parallel.map(surface.pieces.count) { p in
            var n = 0
            surface.forEachTriangle(surface.pieces[p]) { _, _, _ in n += 1 }
            return n
        }
        let total = triangleCounts.reduce(0, +)
        guard total > 0 else { throw ExportError.nothingToExport }
        guard total <= Int(UInt32.max) else { throw ExportError.tooLarge }
        // 80 bytes of header: never "solid" first, which would make it look like text.
        var header = ByteBuffer(capacity: 84)
        header.bytes = Array("Mesh Viewer export. \(scene.unitComment)".utf8.prefix(80))
        header.bytes += [UInt8](repeating: 0x20, count: 80 - header.bytes.count)
        header.append(binary: UInt32(total))
        try file.write(header.bytes)

        var meter = ExportMeter(total: total, report: progress)
        try BatchWriter.write(surface.pieces.count, to: file, meter: &meter, work: { triangleCounts[$0] }) { p in
            let piece = surface.pieces[p]
            let matrix = surface.blocks[piece.block].matrix
            return [UInt8](unsafeUninitializedCapacity: triangleCounts[p] * 50) { buffer, written in
                let out = UnsafeMutableRawPointer(buffer.baseAddress!)
                var offset = 0
                @inline(__always) func store(_ v: SIMD3<Float>) {
                    out.storeBytes(of: v.x.bitPattern.littleEndian, toByteOffset: offset, as: UInt32.self)
                    out.storeBytes(of: v.y.bitPattern.littleEndian, toByteOffset: offset + 4, as: UInt32.self)
                    out.storeBytes(of: v.z.bitPattern.littleEndian, toByteOffset: offset + 8, as: UInt32.self)
                    offset += 12
                }
                surface.forEachTriangle(piece) { a, b, c in
                    let p0 = matrix.point(surface.stored(Int(a)))
                    let p1 = matrix.point(surface.stored(Int(b)))
                    let p2 = matrix.point(surface.stored(Int(c)))
                    let cross = simd_cross(p1 - p0, p2 - p0)
                    let length = simd_length(cross)
                    store(length > 0 ? SIMD3<Float>(cross / length) : .zero) // degenerate: no normal
                    store(SIMD3<Float>(p0))
                    store(SIMD3<Float>(p1))
                    store(SIMD3<Float>(p2))
                    out.storeBytes(of: UInt16(0), toByteOffset: offset, as: UInt16.self)
                    offset += 2
                }
                written = offset
            }
        }
    }

    static func writeText(_ scene: ExportScene, to file: ExportFile, progress: @escaping ExportProgress) throws {
        let surface = ExportSurface(scene, indexed: false)
        guard !surface.pieces.isEmpty else { throw ExportError.nothingToExport }
        let total = surface.pieces.reduce(0) { $0 + $1.triangles.count }
        var meter = ExportMeter(total: total, report: progress)
        let pieces = surface.pieces
        try BatchWriter.write(pieces.count, to: file, meter: &meter, work: { pieces[$0].triangles.count }) { p in
            let piece = pieces[p]
            let name = Self.solidName(scene.names[piece.part])
            let matrix = surface.blocks[piece.block].matrix
            var out = ByteBuffer(capacity: piece.triangles.count * 260 + 128)
            if p == 0 || pieces[p - 1].part != piece.part {
                out.append("solid ")
                out.append(name)
                out.append(byte: 0x0A)
            }
            surface.forEachTriangle(piece) { a, b, c in
                let p0 = matrix.point(surface.stored(Int(a)))
                let p1 = matrix.point(surface.stored(Int(b)))
                let p2 = matrix.point(surface.stored(Int(c)))
                let cross = simd_cross(p1 - p0, p2 - p0)
                let length = simd_length(cross)
                let n = length > 0 ? SIMD3<Float>(cross / length) : .zero
                out.append("facet normal ")
                appendVector(n, to: &out)
                out.append("\n  outer loop\n")
                for q in [p0, p1, p2] {
                    out.append("    vertex ")
                    appendVector(SIMD3<Float>(q), to: &out)
                    out.append(byte: 0x0A)
                }
                out.append("  endloop\nendfacet\n")
            }
            if p == pieces.count - 1 || pieces[p + 1].part != piece.part {
                out.append("endsolid ")
                out.append(name)
                out.append(byte: 0x0A)
            }
            return out.bytes
        }
    }

    @inline(__always)
    private static func appendVector(_ v: SIMD3<Float>, to out: inout ByteBuffer) {
        out.append(v.x)
        out.append(byte: 0x20)
        out.append(v.y)
        out.append(byte: 0x20)
        out.append(v.z)
    }

    /// A name on one line (an STL solid's name runs to the end of its line).
    static func solidName(_ name: String) -> String {
        let line = name.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.isEmpty ? "part" : line
    }
}
