import Foundation

extension TestMeshes {
    /// A wavy `n × n` grid of 3DFACE quads on 8 layers, a LINE along each grid row and column,
    /// and a block of 2 faces inserted `n` times: an ASCII DXF for the speed pass.
    public static func dxfGrid(facesPerSide n: Int) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshViewerPerf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "grid-\(n).dxf")
        if FileManager.default.fileExists(atPath: url.path) { return url }

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var chunk = ""
        chunk.reserveCapacity(1 << 22)
        func flush(_ force: Bool = false) throws {
            if force || chunk.utf8.count >= 1 << 22 { try handle.write(contentsOf: Data(chunk.utf8)); chunk.removeAll(keepingCapacity: true) }
        }
        func pair(_ code: Int, _ value: String) { chunk += "\(code < 10 ? "  " : code < 100 ? " " : "")\(code)\n\(value)\n" }
        func point(_ k: Int, _ x: Double, _ y: Double, _ z: Double) {
            pair(10 + k, String(x)); pair(20 + k, String(y)); pair(30 + k, String(z))
        }
        func height(_ i: Int, _ j: Int) -> Double { sin(Double(i) * 0.05) * cos(Double(j) * 0.05) }

        pair(0, "SECTION"); pair(2, "HEADER"); pair(9, "$INSUNITS"); pair(70, "6"); pair(0, "ENDSEC")
        pair(0, "SECTION"); pair(2, "TABLES"); pair(0, "TABLE"); pair(2, "LAYER"); pair(70, "8")
        for l in 0..<8 { pair(0, "LAYER"); pair(2, "Layer \(l)"); pair(70, "0"); pair(62, "\(l + 1)") }
        pair(0, "ENDTAB"); pair(0, "ENDSEC")
        pair(0, "SECTION"); pair(2, "BLOCKS")
        pair(0, "BLOCK"); pair(8, "0"); pair(2, "Tile"); pair(70, "0"); point(0, 0, 0, 0)
        pair(0, "3DFACE"); pair(8, "0"); point(0, 0, 0, 0); point(1, 1, 0, 0); point(2, 1, 1, 0); point(3, 0, 1, 0)
        pair(0, "3DFACE"); pair(8, "0"); point(0, 0, 0, 1); point(1, 1, 0, 1); point(2, 1, 1, 1); point(3, 1, 1, 1)
        pair(0, "ENDBLK"); pair(8, "0"); pair(0, "ENDSEC")
        pair(0, "SECTION"); pair(2, "ENTITIES")
        for i in 0..<n {
            for j in 0..<n {
                pair(0, "3DFACE"); pair(8, "Layer \(i * 8 / n)")
                point(0, Double(i), Double(j), height(i, j)); point(1, Double(i + 1), Double(j), height(i + 1, j))
                point(2, Double(i + 1), Double(j + 1), height(i + 1, j + 1)); point(3, Double(i), Double(j + 1), height(i, j + 1))
            }
            pair(0, "LINE"); pair(8, "Lines"); point(0, Double(i), 0, 2); point(1, Double(i), Double(n), 2)
            pair(0, "LINE"); pair(8, "Lines"); point(0, 0, Double(i), 2); point(1, Double(n), Double(i), 2)
            pair(0, "INSERT"); pair(8, "Tiles"); pair(2, "Tile"); point(0, Double(i), -3, 0); pair(50, "15")
            try flush()
        }
        pair(0, "ENDSEC"); pair(0, "EOF")
        try flush(true)
        return url
    }
}
