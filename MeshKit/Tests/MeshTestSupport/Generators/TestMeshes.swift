import Foundation

/// Large test files, generated once into the temporary folder (never committed) and reused.
public enum TestMeshes {
    private static func ringSegments(_ triangles: Int) -> Int {
        Int((Double(triangles) / 2 / 0.5).squareRoot().rounded(.up))
    }

    /// A smooth torus as a binary STL with at least `triangles` triangles.
    public static func torusSTL(triangles: Int) throws -> URL {
        try torusSTL(triangles: triangles, tubeSegments: nil)
    }

    /// A torus whose tube has only 6 sides: every seam along the tube bends 60°, so it's full of
    /// sharp edges (about one per two triangles) — a stress test for feature edges.
    public static func facetedTorusSTL(triangles: Int) throws -> URL {
        try torusSTL(triangles: triangles, tubeSegments: 6)
    }

    private static func torusSTL(triangles: Int, tubeSegments: Int?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshViewerPerf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: tubeSegments.map { "torus-\(triangles)-tube\($0).stl" } ?? "torus-\(triangles).stl")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let tube = tubeSegments ?? (triangles / 2 + Self.ringSegments(triangles) - 1) / Self.ringSegments(triangles)
        let around = tubeSegments.map { (triangles / 2 + $0 - 1) / $0 } ?? Self.ringSegments(triangles)
        let count = 2 * around * tube
        func point(_ i: Int, _ j: Int) -> SIMD3<Float> {
            let u = 2 * Float.pi * Float(i % around) / Float(around)
            let v = 2 * Float.pi * Float(j % tube) / Float(tube)
            let r = 10 + 3 * cos(v)
            return SIMD3(r * cos(u), r * sin(u), 3 * sin(v))
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var header = Data(count: 80)
        withUnsafeBytes(of: UInt32(count).littleEndian) { header.append(contentsOf: $0) }
        try handle.write(contentsOf: header)
        var row = [UInt8](repeating: 0, count: tube * 2 * 50)
        for i in 0..<around {
            row.withUnsafeMutableBytes { raw in
                var offset = 0
                func put(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) {
                    offset += 12 // normal left at zero
                    for p in [a, b, c] {
                        for k in 0..<3 { raw.storeBytes(of: p[k], toByteOffset: offset + 4 * k, as: Float.self) }
                        offset += 12
                    }
                    offset += 2
                }
                for j in 0..<tube {
                    let p00 = point(i, j), p10 = point(i + 1, j), p11 = point(i + 1, j + 1), p01 = point(i, j + 1)
                    put(p00, p10, p11)
                    put(p00, p11, p01)
                }
            }
            try handle.write(contentsOf: row)
        }
        return url
    }

    /// A box of `n × n × n` hexahedra as a little-endian Float64 UGRID (`.lb8.ugrid`): six boundaries
    /// (tags 1…6, quads). The cell block is left as a sparse hole (opening must never touch it),
    /// unless `cells` asks for the real hexahedra.
    public static func hexBoxUGRID(cellsPerSide n: Int, cells: Bool = false) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshViewerPerf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "box-\(n)\(cells ? "-cells" : "").lb8.ugrid")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let side = n + 1
        let nodeCount = side * side * side
        let cellCount = n * n * n
        func node(_ i: Int, _ j: Int, _ k: Int) -> UInt32 { UInt32(1 + i + side * (j + side * k)) }
        // Boundary quads, ordered by direction so the tags aren't one run per face: (tag, 4 nodes).
        var quads: [(UInt32, [UInt32])] = []
        for a in 0..<n {
            for b in 0..<n {
                quads.append((1, [node(0, a, b), node(0, a + 1, b), node(0, a + 1, b + 1), node(0, a, b + 1)]))
                quads.append((2, [node(n, a, b), node(n, a, b + 1), node(n, a + 1, b + 1), node(n, a + 1, b)]))
                quads.append((3, [node(a, 0, b), node(a, 0, b + 1), node(a + 1, 0, b + 1), node(a + 1, 0, b)]))
                quads.append((4, [node(a, n, b), node(a + 1, n, b), node(a + 1, n, b + 1), node(a, n, b + 1)]))
                quads.append((5, [node(a, b, 0), node(a + 1, b, 0), node(a + 1, b + 1, 0), node(a, b + 1, 0)]))
                quads.append((6, [node(a, b, n), node(a, b + 1, n), node(a + 1, b + 1, n), node(a + 1, b, n)]))
            }
        }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var header = Data()
        for value in [nodeCount, 0, quads.count, 0, 0, 0, cellCount] { header.append(contentsOf: littleEndianBytes(UInt32(value))) }
        try handle.write(contentsOf: header)

        var chunk = Data()
        chunk.reserveCapacity(1 << 22)
        for k in 0..<side {
            for j in 0..<side {
                for i in 0..<side {
                    for c in [i, j, k] { chunk.append(contentsOf: littleEndianBytes(Double(c) * 0.01)) }
                }
                if chunk.count >= 1 << 22 { try handle.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
            }
        }
        for (_, corners) in quads { for c in corners { chunk.append(contentsOf: littleEndianBytes(c)) } }
        for (tag, _) in quads { chunk.append(contentsOf: littleEndianBytes(tag)) }
        try handle.write(contentsOf: chunk)
        guard cells else {
            try handle.truncate(atOffset: UInt64(try handle.offset()) + UInt64(cellCount) * 32) // the cells: a hole
            return url
        }
        // One layer of hexahedra at a time, little-endian like the machine.
        let corners = [0, 1, 1 + side, side, side * side, 1 + side * side, 1 + side + side * side, side + side * side]
        var layer = [UInt32](repeating: 0, count: n * n * 8)
        for k in 0..<n {
            var w = 0
            for j in 0..<n {
                for i in 0..<n {
                    let first = Int(node(i, j, k))
                    for c in corners { layer[w] = UInt32(first + c); w += 1 }
                }
            }
            try layer.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        }
        return url
    }

    private static func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
        withUnsafeBytes(of: value.littleEndian) { Array($0) }
    }

    private static func littleEndianBytes(_ value: Double) -> [UInt8] { littleEndianBytes(value.bitPattern) }
}
