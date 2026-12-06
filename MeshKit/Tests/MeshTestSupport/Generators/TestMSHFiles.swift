import Foundation

extension TestMeshes {
    /// A box of `n × n × n` cubes, each split into 6 tetrahedra, as a binary Gmsh 4.1 file with
    /// volume elements only (physical volume 1 "Fluid"): readers must find the outer faces themselves.
    public static func tetBoxGmsh(cellsPerSide n: Int) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshViewerPerf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "tetbox-\(n).msh")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let side = n + 1
        let nodeCount = side * side * side
        let tetCount = 6 * n * n * n
        func node(_ i: Int, _ j: Int, _ k: Int) -> UInt64 { UInt64(1 + i + side * (j + side * k)) }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var chunk = Data()
        chunk.reserveCapacity(1 << 22)
        func flush(_ force: Bool = false) throws {
            if force || chunk.count >= 1 << 22 { try handle.write(contentsOf: chunk); chunk.removeAll(keepingCapacity: true) }
        }
        func text(_ s: String) { chunk.append(contentsOf: Array(s.utf8)) }
        func int(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { chunk.append(contentsOf: $0) } }
        func size(_ v: Int) { withUnsafeBytes(of: UInt64(v).littleEndian) { chunk.append(contentsOf: $0) } }
        func double(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { chunk.append(contentsOf: $0) } }

        text("$MeshFormat\n4.1 1 8\n"); int(1); text("\n$EndMeshFormat\n")
        text("$PhysicalNames\n1\n3 1 \"Fluid\"\n$EndPhysicalNames\n")
        text("$Entities\n"); size(0); size(0); size(0); size(1)
        int(1); for _ in 0..<6 { double(0) }; size(1); int(1); size(0)
        text("\n$EndEntities\n")
        text("$Nodes\n"); size(1); size(nodeCount); size(1); size(nodeCount)
        int(3); int(1); int(0); size(nodeCount)
        for t in 1...nodeCount { size(t); try flush() }
        for k in 0..<side {
            for j in 0..<side {
                for i in 0..<side { double(Double(i) * 0.01); double(Double(j) * 0.01); double(Double(k) * 0.01) }
                try flush()
            }
        }
        text("\n$EndNodes\n")
        text("$Elements\n"); size(1); size(tetCount); size(1); size(tetCount)
        int(3); int(1); int(4); size(tetCount)
        // Each cube along its 0–6 diagonal (corners in Gmsh hexahedron order), positive volumes.
        let tets = [[0, 1, 2, 6], [0, 2, 3, 6], [0, 3, 7, 6], [0, 7, 4, 6], [0, 4, 5, 6], [0, 5, 1, 6]]
        let offsets = [(0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0), (0, 0, 1), (1, 0, 1), (1, 1, 1), (0, 1, 1)]
        var tag = 1
        for k in 0..<n {
            for j in 0..<n {
                for i in 0..<n {
                    let corners = offsets.map { node(i + $0.0, j + $0.1, k + $0.2) }
                    for tet in tets {
                        size(tag); tag += 1
                        for c in tet { size(Int(corners[c])) }
                    }
                }
                try flush()
            }
        }
        text("\n$EndElements\n")
        try flush(true)
        return url
    }
}
