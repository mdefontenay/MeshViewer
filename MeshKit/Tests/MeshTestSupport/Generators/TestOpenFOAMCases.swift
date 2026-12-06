import Foundation
import zlib

/// OpenFOAM cases written by the tests: a box of `nx × ny × nz` hexahedra in `constant/polyMesh`
/// (ASCII or binary, `faceList` or `faceCompactList`, gzipped or not), patches inlet (x min),
/// outlet (x max), walls (y min and max, wall group), frontAndBack (z: `empty` in 2D cases), and
/// time directories with fields.
///
/// Fields of time `t` (nonuniform unless `uniform`): p = cell + t per cell, U = (cell, 2 cell, t)
/// with inlet `fixedValue uniform (10 0 0)` and walls `noSlip`, k uniform 0.5, pointT = point
/// number per point, and phi (a face field, never offered).
public enum TestOpenFOAMCases {
    public struct Options: Sendable {
        public var nx = 3, ny = 2, nz = 2
        public var binary = false
        public var gzip = false
        public var compactFaces = false
        /// z faces are `empty` (nz should be 1).
        public var twoD = false
        public var times: [String] = ["0", "0.5"]
        /// Fields of the first time are uniform (as initial conditions are).
        public var firstTimeUniform = true
        /// Processor directories instead of a serial case (split along x).
        public var processors = 0
        /// p in Pa (a compressible solver's) rather than p/ρ in m²/s² (an incompressible one's).
        public var compressible = false
        /// A moving mesh: every time but the first has `polyMesh/points`, y moved by
        /// `amplitude × sin(2π t) × max(0, 1 − x / 2)` (the inlet, then the points behind it, up to
        /// x = 2; the rest static). 0: the points written unchanged.
        public var movingAmplitude: Double?
        /// That time's points have one more point (a topology change).
        public var topologyChangeAt: String?
        /// `system/controlDict`'s application ("simpleFoam": a steady run, its steps iterations); nil: none written.
        public var application: String?
        public init() {}

        /// How far a point at `x` is moved in y at time `t`.
        public func displacement(x: Double, time t: Double) -> Double {
            (movingAmplitude ?? 0) * sin(2 * .pi * t) * max(0, 1 - x / 2)
        }
    }

    /// Writes a case into a new folder named `name` (in the temporary folder) and returns it.
    public static func write(_ name: String, _ options: Options) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "MeshTestOpenFOAM-\(ProcessInfo.processInfo.processIdentifier)/\(name)")
        try? FileManager.default.removeItem(at: root)
        if options.processors > 0 {
            let per = options.nx / options.processors
            for p in 0..<options.processors {
                var o = options
                o.nx = p == options.processors - 1 ? options.nx - per * p : per
                try writeBox(root.appending(path: "processor\(p)"), o, xOffset: per * p, processor: (p, options.processors))
            }
            try writeDictionary(root.appending(path: "system/controlDict"), "dictionary", "application icoFoam;\n", options)
        } else {
            try writeBox(root, options, xOffset: 0, processor: nil)
            if let application = options.application {
                try writeDictionary(root.appending(path: "system/controlDict"), "dictionary", "application \(application);\n", options)
            }
        }
        return root
    }

    private static func writeBox(_ root: URL, _ o: Options, xOffset: Int, processor: (Int, Int)?) throws {
        let (nx, ny, nz) = (o.nx, o.ny, o.nz)
        func node(_ i: Int, _ j: Int, _ k: Int) -> Int { i + (nx + 1) * (j + (ny + 1) * k) }
        func cell(_ i: Int, _ j: Int, _ k: Int) -> Int { i + nx * (j + ny * k) }
        var points: [[Double]] = []
        for k in 0...nz { for j in 0...ny { for i in 0...nx { points.append([Double(i + xOffset), Double(j), Double(k) * (o.twoD ? 0.1 : 1)]) } } }
        func xFace(_ i: Int, _ j: Int, _ k: Int) -> [Int] { [node(i, j, k), node(i, j + 1, k), node(i, j + 1, k + 1), node(i, j, k + 1)] }
        func yFace(_ i: Int, _ j: Int, _ k: Int) -> [Int] { [node(i, j, k), node(i, j, k + 1), node(i + 1, j, k + 1), node(i + 1, j, k)] }
        func zFace(_ i: Int, _ j: Int, _ k: Int) -> [Int] { [node(i, j, k), node(i + 1, j, k), node(i + 1, j + 1, k), node(i, j + 1, k)] }
        var faces: [[Int]] = [], owner: [Int] = [], neighbour: [Int] = []
        for k in 0..<nz { for j in 0..<ny { for i in 0..<nx {
            let c = cell(i, j, k)
            if i + 1 < nx { faces.append(xFace(i + 1, j, k)); owner.append(c); neighbour.append(cell(i + 1, j, k)) }
            if j + 1 < ny { faces.append(yFace(i, j + 1, k)); owner.append(c); neighbour.append(cell(i, j + 1, k)) }
            if k + 1 < nz { faces.append(zFace(i, j, k + 1)); owner.append(c); neighbour.append(cell(i, j, k + 1)) }
        } } }
        let internalCount = faces.count
        var patches: [(name: String, type: String, start: Int, count: Int)] = []
        func patch(_ name: String, _ type: String, _ add: () -> Void) {
            let start = faces.count
            add()
            patches.append((name, type, start, faces.count - start))
        }
        let isFirst = processor.map { $0.0 == 0 } ?? true, isLast = processor.map { $0.0 == $0.1 - 1 } ?? true
        patch("inlet", "patch") {
            guard isFirst else { return }
            for k in 0..<nz { for j in 0..<ny { faces.append(xFace(0, j, k).reversed()); owner.append(cell(0, j, k)) } }
        }
        patch("outlet", "patch") {
            guard isLast else { return }
            for k in 0..<nz { for j in 0..<ny { faces.append(xFace(nx, j, k)); owner.append(cell(nx - 1, j, k)) } }
        }
        patch("walls", "wall") {
            for k in 0..<nz { for i in 0..<nx {
                faces.append(yFace(i, 0, k).reversed()); owner.append(cell(i, 0, k))
                faces.append(yFace(i, ny, k)); owner.append(cell(i, ny - 1, k))
            } }
        }
        patch("frontAndBack", o.twoD ? "empty" : "patch") {
            for j in 0..<ny { for i in 0..<nx {
                faces.append(zFace(i, j, 0).reversed()); owner.append(cell(i, j, 0))
                faces.append(zFace(i, j, nz)); owner.append(cell(i, j, nz - 1))
            } }
        }
        if let (p, n) = processor {
            if p > 0 {
                patch("procBoundary\(p)to\(p - 1)", "processor") {
                    for k in 0..<nz { for j in 0..<ny { faces.append(xFace(0, j, k).reversed()); owner.append(cell(0, j, k)) } }
                }
            }
            if p < n - 1 {
                patch("procBoundary\(p)to\(p + 1)", "processor") {
                    for k in 0..<nz { for j in 0..<ny { faces.append(xFace(nx, j, k)); owner.append(cell(nx - 1, j, k)) } }
                }
            }
        }
        let mesh = root.appending(path: "constant/polyMesh")
        let note = "nPoints:\(points.count)  nCells:\(nx * ny * nz)  nFaces:\(faces.count)  nInternalFaces:\(internalCount)"
        try writeList(mesh.appending(path: "points"), "vectorField", points.map { $0 }, labels: false, o)
        try writeList(mesh.appending(path: "owner"), "labelList", owner.map { [Double($0)] }, labels: true, o, note: note)
        try writeList(mesh.appending(path: "neighbour"), "labelList", neighbour.map { [Double($0)] }, labels: true, o, note: note)
        if o.binary || o.compactFaces {
            var offsets = [0]
            for f in faces { offsets.append(offsets.last! + f.count) }
            let text = list(offsets.map { [Double($0)] }, labels: true, o) + list(faces.flatMap { $0 }.map { [Double($0)] }, labels: true, o)
            try writeFile(mesh.appending(path: "faces"), "faceCompactList", text, o)
        } else {
            var text = "\(faces.count)\n(\n"
            for f in faces { text += "\(f.count)(" + f.map(String.init).joined(separator: " ") + ")\n" }
            try writeFile(mesh.appending(path: "faces"), "faceList", Data((text + ")\n").utf8), o)
        }
        var boundary = "\(patches.count)\n(\n"
        for p in patches {
            boundary += "    \(p.name)\n    {\n        type            \(p.type);\n"
            if p.type == "wall" { boundary += "        inGroups        List<word> 1(wall);\n" }
            if p.type == "processor" { boundary += "        myProcNo 0;\n        neighbProcNo 1;\n" }
            boundary += "        nFaces          \(p.count);\n        startFace       \(p.start);\n    }\n"
        }
        // The boundary dictionary is always text, even in binary cases.
        var ascii = o
        ascii.gzip = false
        try writeFile(mesh.appending(path: "boundary"), "polyBoundaryMesh", Data((boundary + ")\n").utf8), ascii)

        // Fields.
        let cellCount = nx * ny * nz
        for (index, time) in o.times.enumerated() {
            let t = Double(time) ?? 0, uniform = index == 0 && o.firstTimeUniform
            let dir = root.appending(path: time)
            func boundaryField(_ inlet: String, _ walls: String) -> String {
                var b = "boundaryField\n{\n    inlet { type fixedValue; value \(inlet); }\n    outlet { type zeroGradient; }\n"
                b += "    wall { type \(walls); }\n    \"front.*\" { type \(o.twoD ? "empty" : "zeroGradient"); }\n"
                b += "    \"procBoundary.*\" { type processor; value \(inlet); }\n}\n"
                return b
            }
            let p = uniform ? Data("internalField uniform \(t);\n".utf8)
                : Data("internalField nonuniform List<scalar> ".utf8) + list((0..<cellCount).map { [Double($0) + t] }, labels: false, o) + Data(";\n".utf8)
            try writeFile(dir.appending(path: "p"), "volScalarField", Data("dimensions [\(o.compressible ? "1 -1 -2" : "0 2 -2") 0 0 0 0];\n\n".utf8) + p
                          + Data(boundaryField("uniform 0", "zeroGradient").utf8), o)
            let u = uniform ? Data("internalField uniform (1 2 \(t));\n".utf8)
                : Data("internalField nonuniform List<vector> ".utf8) + list((0..<cellCount).map { [Double($0), Double(2 * $0), t] }, labels: false, o) + Data(";\n".utf8)
            try writeFile(dir.appending(path: "U"), "volVectorField", Data("dimensions [0 1 -1 0 0 0 0];\n".utf8) + u
                          + Data(boundaryField("uniform (10 0 0)", "noSlip").utf8), o)
            try writeFile(dir.appending(path: "k"), "volScalarField",
                          Data("dimensions [0 2 -2 0 0 0 0];\ninternalField uniform 0.5;\n".utf8)
                          + Data(boundaryField("uniform 0.5", "zeroGradient").utf8), o)
            if !uniform {
                let pt = Data("internalField nonuniform List<scalar> ".utf8) + list((0..<points.count).map { [Double($0)] }, labels: false, o) + Data(";\n".utf8)
                try writeFile(dir.appending(path: "pointT"), "pointScalarField", Data("dimensions [0 0 0 1 0 0 0];\n".utf8) + pt
                              + Data("boundaryField\n{\n    \".*\" { type calculated; }\n}\n".utf8), o)
                try writeFile(dir.appending(path: "phi"), "surfaceScalarField",
                              Data("dimensions [0 3 -1 0 0 0 0];\ninternalField uniform 0;\nboundaryField { }\n".utf8), o)
            }
        }
        try writeMovingPoints(root, points, o)
    }

    /// Moving meshes: the points of every time but the first.
    private static func writeMovingPoints(_ root: URL, _ points: [[Double]], _ o: Options) throws {
        guard o.movingAmplitude != nil else { return }
        for time in o.times.dropFirst() {
            let t = Double(time) ?? 0
            var moved = points.map { p in [p[0], p[1] + o.displacement(x: p[0], time: t), p[2]] }
            if time == o.topologyChangeAt { moved.append([0, 0, 0]) }
            try writeList(root.appending(path: "\(time)/polyMesh/points"), "vectorField", moved, labels: false, o)
        }
    }

    // MARK: - Writing

    /// A list `N (…)`: entries of 1 (labels, scalars) or 3 values; binary bytes or a line each.
    static func list(_ entries: [[Double]], labels: Bool, _ o: Options) -> Data {
        var data = Data("\(entries.count)\n(".utf8)
        if o.binary {
            for e in entries {
                for v in e {
                    if labels {
                        withUnsafeBytes(of: Int32(v).littleEndian) { data.append(contentsOf: $0) }
                    } else {
                        withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) }
                    }
                }
            }
            data.append(Data(")\n".utf8))
            return data
        }
        var text = "\n"
        for e in entries {
            let values = e.map { labels ? String(Int($0)) : String($0) }
            text += e.count == 1 ? values[0] + "\n" : "(" + values.joined(separator: " ") + ")\n"
        }
        data.append(Data((text + ")\n").utf8))
        return data
    }

    private static func writeList(_ url: URL, _ className: String, _ entries: [[Double]], labels: Bool, _ o: Options,
                                  note: String? = nil) throws {
        try writeFile(url, className, list(entries, labels: labels, o), o, note: note)
    }

    private static func writeDictionary(_ url: URL, _ className: String, _ text: String, _ o: Options) throws {
        var ascii = o
        ascii.binary = false
        ascii.gzip = false
        try writeFile(url, className, Data(text.utf8), ascii)
    }

    private static func writeFile(_ url: URL, _ className: String, _ body: Data, _ o: Options, note: String? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var text = "/*--------------------------------*- C++ -*----------------------------------*\\\n  test case\n\\*---------------------------------------------------------------------------*/\n"
        text += "FoamFile\n{\n    version     2.0;\n    format      \(o.binary ? "binary" : "ascii");\n"
        text += "    arch        \"LSB;label=32;scalar=64\";\n"
        if let note { text += "    note        \"\(note)\";\n" }
        text += "    class       \(className);\n    object      \(url.lastPathComponent);\n}\n// * * * //\n\n"
        let data = Data(text.utf8) + body
        if o.gzip {
            try gzip(data).write(to: url.appendingPathExtension("gz"))
        } else {
            try data.write(to: url)
        }
    }

    private static func writeFile(_ url: URL, _ className: String, _ body: String, _ o: Options) throws {
        try writeFile(url, className, Data(body.utf8), o)
    }

    /// gzip with zlib (window bits 31: a gzip header and trailer).
    public static func gzip(_ data: Data) throws -> Data {
        var stream = z_stream()
        guard deflateInit2_(&stream, 6, Z_DEFLATED, 31, 8, Z_DEFAULT_STRATEGY, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { deflateEnd(&stream) }
        var out = Data(count: Int(deflateBound(&stream, UInt(data.count))) + 64)
        var input = data
        let written = input.withUnsafeMutableBytes { (inp: UnsafeMutableRawBufferPointer) -> Int in
            out.withUnsafeMutableBytes { (outp: UnsafeMutableRawBufferPointer) -> Int in
                stream.next_in = inp.baseAddress?.assumingMemoryBound(to: Bytef.self)
                stream.avail_in = UInt32(inp.count)
                stream.next_out = outp.baseAddress?.assumingMemoryBound(to: Bytef.self)
                stream.avail_out = UInt32(outp.count)
                _ = deflate(&stream, Z_FINISH)
                return outp.count - Int(stream.avail_out)
            }
        }
        return out.prefix(written)
    }
}
