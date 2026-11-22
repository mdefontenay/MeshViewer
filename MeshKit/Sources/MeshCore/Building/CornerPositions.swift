/// Where the surface builder reads triangle corner positions from: corner `3t + k` is corner `k`
/// of triangle `t`. Each reader provides the cheapest view of what it parsed, so nothing is
/// copied just to feed the builder.
package protocol CornerPositions: Sendable {
    var cornerCount: Int { get }
    /// Position in file coordinates. Only called with `0 ..< cornerCount`.
    func position(_ corner: Int) -> SIMD3<Double>
}

/// Binary STL straight from the mapped file: 50-byte records, Float32 little-endian.
struct STLBinaryCorners: CornerPositions, @unchecked Sendable {
    let records: UnsafeRawPointer // first triangle record (file start + 84)
    let cornerCount: Int

    @inline(__always)
    func position(_ corner: Int) -> SIMD3<Double> {
        let t = corner / 3
        let p = records + (t * 50 + 12 + (corner - t * 3) * 12)
        return SIMD3(Double(p.loadUnaligned(as: Float.self)),
                     Double(p.loadUnaligned(fromByteOffset: 4, as: Float.self)),
                     Double(p.loadUnaligned(fromByteOffset: 8, as: Float.self)))
    }
}

/// Three Doubles per corner (ASCII STL).
struct SoupCorners: CornerPositions {
    let xyz: SharedArray<Double>
    var cornerCount: Int { xyz.count / 3 }

    @inline(__always)
    func position(_ corner: Int) -> SIMD3<Double> {
        let p = xyz.pointer + corner * 3
        return SIMD3(p[0], p[1], p[2])
    }
}

/// A vertex list plus one vertex index per corner (OBJ, PLY). Indices are already validated.
struct IndexedCorners: CornerPositions {
    let vertices: SharedArray<Double> // 3 per vertex
    let corners: SharedArray<UInt32>
    var cornerCount: Int { corners.count }

    @inline(__always)
    func position(_ corner: Int) -> SIMD3<Double> {
        let p = vertices.pointer + Int(corners.pointer[corner]) * 3
        return SIMD3(p[0], p[1], p[2])
    }
}

/// Consecutive triangles belonging to one part, as readers find them in the file.
package struct PartRun: Sendable, Equatable {
    package var firstTriangle: Int
    package var part: Int

    package init(firstTriangle: Int, part: Int) {
        self.firstTriangle = firstTriangle
        self.part = part
    }
}
