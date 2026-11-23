import Foundation

extension TestMeshes {
    /// A box of `n × n × n` hexahedra as a binary (double precision) 3D Fluent mesh: one interior
    /// face zone and one wall zone, all quads, each face's normal pointing into its c0.
    public static func hexBoxFluent(cellsPerSide n: Int) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshViewerPerf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "hexbox-\(n).msh")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let side = n + 1
        let nodeCount = side * side * side, cellCount = n * n * n
        func node(_ i: Int, _ j: Int, _ k: Int) -> Int32 { Int32(1 + i + side * (j + side * k)) }
        func cell(_ i: Int, _ j: Int, _ k: Int) -> Int32 {
            i < 0 || j < 0 || k < 0 || i >= n || j >= n || k >= n ? 0 : Int32(1 + i + n * (j + n * k))
        }
        // Faces of each direction at layer `l`: nodes (normal toward +axis), cell on the + side, cell on the − side.
        var interior: [Int32] = [], wall: [Int32] = []
        func add(_ q: [Int32], plus: Int32, minus: Int32) {
            if plus > 0 && minus > 0 { interior += q + [plus, minus] }
            else if plus > 0 { wall += q + [plus, 0] }
            else { wall += [q[0], q[3], q[2], q[1], minus, 0] } // turned to point into its cell
        }
        for k in 0..<n { for j in 0..<n { for i in 0...n {
            add([node(i, j, k), node(i, j + 1, k), node(i, j + 1, k + 1), node(i, j, k + 1)], plus: cell(i, j, k), minus: cell(i - 1, j, k))
        } } }
        for k in 0..<n { for j in 0...n { for i in 0..<n {
            add([node(i, j, k), node(i, j, k + 1), node(i + 1, j, k + 1), node(i + 1, j, k)], plus: cell(i, j, k), minus: cell(i, j - 1, k))
        } } }
        for k in 0...n { for j in 0..<n { for i in 0..<n {
            add([node(i, j, k), node(i + 1, j, k), node(i + 1, j + 1, k), node(i, j + 1, k)], plus: cell(i, j, k), minus: cell(i, j, k - 1))
        } } }
        let interiorCount = interior.count / 6, wallCount = wall.count / 6
        func hex(_ v: Int) -> String { String(v, radix: 16) }

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        func text(_ s: String) throws { try handle.write(contentsOf: Data(s.utf8)) }
        try text("(0 \"generated\")\n(2 3)\n(10 (0 1 \(hex(nodeCount)) 0 3))\n(12 (0 1 \(hex(cellCount)) 0 0))\n")
        try text("(13 (0 1 \(hex(interiorCount + wallCount)) 0 0))\n(12 (1 1 \(hex(cellCount)) 1 4))\n")
        try text("(3010 (2 1 \(hex(nodeCount)) 1 3)(")
        var coordinates = [Double]()
        coordinates.reserveCapacity(side * side * 3)
        for k in 0..<side {
            coordinates.removeAll(keepingCapacity: true)
            for j in 0..<side { for i in 0..<side { coordinates += [Double(i) * 0.01, Double(j) * 0.01, Double(k) * 0.01] } }
            try coordinates.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        }
        try text(")End of Binary Section 3010)\n")
        try text("(3013 (3 1 \(hex(interiorCount)) 2 4)(")
        try interior.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        try text(")End of Binary Section 3013)\n")
        try text("(3013 (4 \(hex(interiorCount + 1)) \(hex(interiorCount + wallCount)) 3 4)(")
        try wall.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        try text(")End of Binary Section 3013)\n")
        try text("(45 (1 fluid fluid)())\n(45 (3 interior default-interior)())\n(45 (4 wall walls)())\n")
        return url
    }
}
