import Foundation
import MeshCore
import simd

/// The cheap drawing of a binary STL too heavy to read whole (DESIGN.md §6): vertex clustering.
/// Every corner snaps to the middle of its cell in a grid finer than the image's pixels
/// (1024 cells along the longest side, coarser while more than `maxTriangles` remain); triangles
/// with two corners in one cell vanish. The surface stays closed (neighbours share the snapped
/// corners, so normals are smooth again) and costs one parallel pass over the mapped file and a
/// model of at most `maxTriangles`, whatever the file's size. Sampling every k-th triangle
/// instead leaves gaps and spikes on CAD tessellations (long slivers; Lessons §2).
enum DecimatedSTL {
    /// Triangles kept at most.
    static let maxTriangles = 500_000
    /// Cells along the bounds' longest side to start with (2× a 512-pixel image).
    static let startingCells = 2048

    /// The triangle count a binary STL's header announces, when the file's size agrees; nil for
    /// ASCII STL (or a damaged file).
    static func triangleCount(of url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 84), head.count == 84,
              let size = try? handle.seekToEnd() else { return nil }
        let count = Int(head.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self).littleEndian })
        return count > 0 && UInt64(84 + 50 * count) == size ? count : nil
    }

    /// The clustered surface of a binary STL; nil for ASCII STL. Checks cancellation between passes.
    static func read(_ url: URL, name: String, maxTriangles: Int = maxTriangles) throws -> MeshModel? {
        guard let count = triangleCount(of: url) else { return nil }
        let file = try MappedFile(url: url)
        let records = UnsafeRawPointer(file.base + 84)
        func corner(_ t: Int, _ v: Int) -> SIMD3<Float> {
            let p = records + (t * 50 + 12 + v * 12)
            return SIMD3(p.loadUnaligned(as: Float.self), p.loadUnaligned(fromByteOffset: 4, as: Float.self),
                         p.loadUnaligned(fromByteOffset: 8, as: Float.self))
        }

        // 1. Bounds.
        let ranges = Parallel.ranges(count)
        let boxes = Parallel.map(ranges.count) { r in
            var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
            for t in ranges[r] {
                for v in 0..<3 {
                    let p = corner(t, v)
                    lo = simd_min(lo, p)
                    hi = simd_max(hi, p)
                }
            }
            return (lo, hi)
        }
        let lo = boxes.map(\.0).reduce(SIMD3(repeating: .infinity), simd_min)
        let hi = boxes.map(\.1).reduce(SIMD3(repeating: -.infinity), simd_max)
        let extent = (hi - lo).max()
        guard extent.isFinite, extent > 0 else { throw MeshReadError.invalidCoordinates }
        try Task.checkCancellation()

        // 2. The grid: the finest one on which every 64th triangle says the cap holds.
        let cell = extent / Float(startingCells)
        let sampleStride = 64
        let sampleKeys = Swift.stride(from: 0, to: count, by: sampleStride).map { t in
            (Cell.key(corner(t, 0), lo, cell), Cell.key(corner(t, 1), lo, cell), Cell.key(corner(t, 2), lo, cell))
        }
        var start: UInt64 = 0
        while start < 10, sampleKeys.lazy.filter({ Cell.triangle($0.0, $0.1, $0.2, shift: start) != nil }).count * sampleStride > maxTriangles {
            start += 1
        }

        // 3. Each chunk keeps its triangles' cells. One that alone keeps more than the cap (the
        // sample misjudged) coarsens its own grid; a smaller share would coarsen every chunk for
        // one dense one, since files keep a detail's triangles together.
        let perChunk = maxTriangles
        let chunks = Parallel.map(ranges.count) { r in
            var keys: [UInt64] = []
            var shift = start
            keys.reserveCapacity(min(ranges[r].count, perChunk) * 3)
            for t in ranges[r] {
                let a = Cell.key(corner(t, 0), lo, cell), b = Cell.key(corner(t, 1), lo, cell),
                    c = Cell.key(corner(t, 2), lo, cell)
                if let kept = Cell.triangle(a, b, c, shift: shift) {
                    keys.append(kept.0); keys.append(kept.1); keys.append(kept.2)
                    if keys.count > perChunk * 3 {
                        shift += 1
                        keys = Cell.coarsen(keys, by: 1)
                    }
                }
            }
            return (keys: keys, shift: shift)
        }
        try Task.checkCancellation()

        // 4. One grid for all, coarser until the triangles fit.
        var shift = chunks.map(\.shift).max() ?? start
        var keys = chunks.flatMap { Cell.coarsen($0.keys, by: shift - $0.shift) }
        while keys.count / 3 > maxTriangles {
            shift += 1
            keys = Cell.coarsen(keys, by: 1)
        }
        guard !keys.isEmpty else { throw MeshReadError.noTriangles }
        let size = cell * Float(1 << shift)
        let xyz = SharedArray<Float>(count: keys.count * 3)
        let out = xyz.pointer
        for (i, key) in keys.enumerated() {
            let p = lo + (Cell.coordinates(key) + 0.5) * size
            (out[i * 3], out[i * 3 + 1], out[i * 3 + 2]) = (p.x, p.y, p.z)
        }
        withExtendedLifetime(file) {}
        try Task.checkCancellation()
        return try SurfaceBuilder.build(FloatCorners(xyz: xyz), partNames: [name], runs: [PartRun(firstTriangle: 0, part: 0)])
    }
}

/// Grid cells packed in a UInt64: 21 bits per axis.
private enum Cell {
    static let mask: UInt64 = (1 << 21) - 1

    @inline(__always)
    static func key(_ p: SIMD3<Float>, _ lo: SIMD3<Float>, _ size: Float) -> UInt64 {
        let c = simd_clamp((p - lo) / size, SIMD3(repeating: 0), SIMD3(repeating: Float(mask)))
        return UInt64(c.x) | UInt64(c.y) << 21 | UInt64(c.z) << 42
    }

    @inline(__always)
    static func coarsen(_ key: UInt64, by shift: UInt64) -> UInt64 {
        guard shift > 0 else { return key }
        let x = (key & mask) >> shift, y = (key >> 21 & mask) >> shift, z = (key >> 42 & mask) >> shift
        return x | y << 21 | z << 42
    }

    /// The triangle's cells on the grid coarsened by `shift`; nil when two corners share one.
    @inline(__always)
    static func triangle(_ a: UInt64, _ b: UInt64, _ c: UInt64, shift: UInt64) -> (UInt64, UInt64, UInt64)? {
        let a = coarsen(a, by: shift), b = coarsen(b, by: shift), c = coarsen(c, by: shift)
        return a == b || b == c || a == c ? nil : (a, b, c)
    }

    /// Triangles (3 keys each) on a grid coarsened by `shift`, without the ones that collapse.
    static func coarsen(_ keys: [UInt64], by shift: UInt64) -> [UInt64] {
        guard shift > 0 else { return keys }
        var out: [UInt64] = []
        out.reserveCapacity(keys.count)
        for t in 0..<(keys.count / 3) {
            if let kept = triangle(keys[t * 3], keys[t * 3 + 1], keys[t * 3 + 2], shift: shift) {
                out.append(kept.0); out.append(kept.1); out.append(kept.2)
            }
        }
        return out
    }

    static func coordinates(_ key: UInt64) -> SIMD3<Float> {
        SIMD3(Float(key & mask), Float(key >> 21 & mask), Float(key >> 42 & mask))
    }
}

/// Three Floats per corner.
private struct FloatCorners: CornerPositions {
    let xyz: SharedArray<Float>
    var cornerCount: Int { xyz.count / 3 }

    @inline(__always)
    func position(_ corner: Int) -> SIMD3<Double> {
        let p = xyz.pointer + corner * 3
        return SIMD3(Double(p[0]), Double(p[1]), Double(p[2]))
    }
}
