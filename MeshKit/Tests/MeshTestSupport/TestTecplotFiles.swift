import Foundation

extension TestMeshes {
    /// A FUN3D-style boundary file: an `n × n` grid of quads on each of the six sides of a box
    /// (one zone each), FEBLOCK with 11 variables in fixed-width Fortran lines of 7 values, so 8 of
    /// the 11 variable blocks are what the reader must skip.
    public static func boundaryTecplot(quadsPerSide n: Int) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MeshViewerPerf")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "boundary-\(n).dat")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var chunk = [UInt8]()
        chunk.reserveCapacity(1 << 22)
        func flush(_ force: Bool = false) throws {
            if force || chunk.count >= 1 << 22 { try handle.write(contentsOf: Data(chunk)); chunk.removeAll(keepingCapacity: true) }
        }
        func text(_ s: String) { chunk.append(contentsOf: Array(s.utf8)) }
        /// "  0.123456789012E+00": 20 characters.
        func value(_ v: Double) {
            var m = abs(v), e = 0
            if m != 0 { while m >= 1 { m /= 10; e += 1 }; while m < 0.1 { m *= 10; e -= 1 } }
            var digits = UInt64((m * 1e12).rounded())
            if digits >= 1_000_000_000_000 { digits /= 10; e += 1 }
            chunk.append(contentsOf: v < 0 ? Array(" -0.".utf8) : Array("  0.".utf8))
            var d = [UInt8](repeating: 0x30, count: 12)
            for k in (0..<12).reversed() { d[k] = 0x30 + UInt8(digits % 10); digits /= 10 }
            chunk.append(contentsOf: d)
            chunk.append(contentsOf: Array("E\(e < 0 ? "-" : "+")".utf8))
            chunk.append(0x30 + UInt8(abs(e) / 10)); chunk.append(0x30 + UInt8(abs(e) % 10))
        }
        text("title=\"tecplot geometry and solution file\"\nvariables = x y z rho u v w p mach cp yplus\n")
        let side = n + 1, nodes = side * side
        for face in 0..<6 {
            let axis = face / 2, high = face % 2 == 1
            text("zone t=\"boundary \(face + 1) SIDE\(face + 1)\", solutiontime= 0.5000000E+03, strandid=\(1001 + face), i=\(nodes), j=\(n * n), f=feblock\n")
            for variable in 0..<11 {
                var column = 0
                for b in 0..<side {
                    for a in 0..<side {
                        let u = Double(a) / Double(n), w = Double(b) / Double(n)
                        var p = [0.0, 0.0, 0.0]
                        p[axis] = high ? 1 : 0; p[(axis + 1) % 3] = u; p[(axis + 2) % 3] = w
                        value(variable < 3 ? p[variable] : Double(variable) * 0.01 + u * 0.1 - w)
                        column += 1
                        if column == 7 { text("\n"); column = 0 }
                    }
                    try flush()
                }
                if column > 0 { text("\n") }
            }
            for b in 0..<n {
                for a in 0..<n {
                    let p = 1 + a + b * side
                    text(high ? "\(p) \(p + 1) \(p + side + 1) \(p + side)\n" : "\(p) \(p + side) \(p + side + 1) \(p + 1)\n")
                }
                try flush()
            }
        }
        try flush(true)
        return url
    }
}
