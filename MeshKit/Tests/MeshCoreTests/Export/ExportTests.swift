import Foundation
import MeshTestSupport
import simd
import Testing
@testable import MeshCore

/// File ▸ Export… (DESIGN.md §8.11): each format written and read back with our own readers (a
/// small VTU parser for VTU), with names, colors, edits and hidden parts; quads stay whole.
@Suite struct ExportTests {
    // MARK: - Fixtures

    /// Two OBJ unit cubes of quads: "Cube 1" from (0, 0, 0), "Cube 2" from (2, 0, 0).
    static func twoCubes() throws -> MeshModel {
        var text = ""
        for i in 0..<2 {
            text += "g Cube \(i + 1)\n"
            for p in Fixtures.cubeCorners { text += "v \(p.x + Double(i) * 2) \(p.y) \(p.z)\n" }
            for q in Fixtures.cubeQuads { text += "f " + q.map { String(i * 8 + $0 + 1) }.joined(separator: " ") + "\n" }
        }
        return try MeshFileReader.read(try Fixtures.write("export-cubes-\(UUID()).obj", text))
    }

    /// The unit cube as UGRID (one hexahedron, boundaries "Boundary 1…3"), with a .mapbc if asked.
    static func cubeUGRID(mapbc: String? = nil) throws -> MeshModel {
        let name = "export-cube-\(UUID())"
        let url = try Fixtures.write(name + ".lb8.ugrid", UGRIDReaderTests.cubeUGRID(bigEndian: false, double: true))
        if let mapbc { _ = try Fixtures.write(name + ".mapbc", mapbc) }
        return try MeshFileReader.read(url)
    }

    static func destination(_ name: String) -> URL {
        let folder = Fixtures.directory.appending(path: "export-\(UUID())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    /// Triangles in file coordinates, each turned to start at its smallest corner (winding kept),
    /// sorted: the same surface gives the same list whatever the order or numbering.
    static func triangles(_ model: MeshModel, parts: Set<Int>? = nil) -> [[SIMD3<Double>]] {
        var list: [[SIMD3<Double>]] = []
        for run in model.triangleRuns where parts?.contains(run.part) ?? true {
            for t in run.first..<(run.first + run.count) {
                let p = (0..<3).map { k in
                    let node = Int(model.vertexNodes[Int(model.indices[t * 3 + k])])
                    return round4(model.filePosition(ofNode: node))
                }
                list.append(canonical(p))
            }
        }
        return list.sorted(by: less)
    }

    /// To 0.1 mm of a unit: Float32 files read back the same.
    static func round4(_ p: SIMD3<Double>) -> SIMD3<Double> {
        (p * 1e4).rounded(.toNearestOrEven) / 1e4
    }

    static func canonical(_ p: [SIMD3<Double>]) -> [SIMD3<Double>] {
        let first = (0..<3).min { less([p[$0]], [p[$1]]) }!
        return (0..<3).map { p[(first + $0) % 3] }
    }

    static func less(_ a: [SIMD3<Double>], _ b: [SIMD3<Double>]) -> Bool {
        for (u, v) in zip(a, b) {
            for c in 0..<3 where u[c] != v[c] { return u[c] < v[c] }
        }
        return a.count < b.count
    }

    static func moved(_ list: [[SIMD3<Double>]], _ m: simd_double4x4) -> [[SIMD3<Double>]] {
        list.map { t in
            let q = t.map { round4(m.point($0)) }
            return canonical(m.isMirror ? [q[0], q[2], q[1]] : q)
        }.sorted(by: less)
    }

    @discardableResult
    static func export(_ scene: ExportScene, _ format: ExportFormat, _ name: String) async throws -> URL {
        let url = destination(name)
        _ = try await MeshExporter.export(scene, as: format, to: url)
        return url
    }

    // MARK: - Round trips

    @Test(arguments: [ExportFormat.stlBinary, .stlText, .obj, .ply])
    func surfaceRoundTrip(_ format: ExportFormat) async throws {
        let model = try Self.twoCubes()
        let url = try await Self.export(ExportScene(model: model), format, "cubes.\(format.fileExtension)")
        let read = try MeshFileReader.read(url)
        #expect(Self.triangles(read) == Self.triangles(model))
        #expect(read.fileBounds == model.fileBounds)
        switch format {
        case .stlBinary:
            #expect(read.parts.count == 1)
        case .stlText:
            #expect(read.parts.map(\.name) == ["Cube 1", "Cube 2"])
        case .obj:
            #expect(read.parts.map(\.name) == ["Cube 1", "Cube 2"])
            #expect(read.faceCount == 12) // the quads stay whole
        default:
            #expect(read.faceCount == 12)
        }
    }

    @Test func renamedPartsAndColors() async throws {
        let model = try Self.twoCubes()
        let red = SIMD3<Float>(1, 0, 0), teal = SIMD3<Float>(0, 0.5, 0.5)
        let scene = ExportScene(model: model, names: ["Base", "Lid Part"], colors: [red, teal])
        let stl = try MeshFileReader.read(try await Self.export(scene, .stlText, "named.stl"))
        #expect(stl.parts.map(\.name) == ["Base", "Lid Part"])

        let obj = try await Self.export(scene, .obj, "named.obj")
        #expect(try MeshFileReader.read(obj).parts.map(\.name) == ["Base", "Lid Part"])
        let text = try String(contentsOf: obj, encoding: .utf8)
        #expect(text.contains("mtllib named.mtl\n") && text.contains("usemtl Lid_Part\n"))
        let mtl = try String(contentsOf: obj.deletingPathExtension().appendingPathExtension("mtl"), encoding: .utf8)
        #expect(mtl.contains("newmtl Base\nKd 1.0 0.0 0.0\n"))
        #expect(mtl.contains("newmtl Lid_Part\nKd 0.0 0.5 0.5\n"))

        // PLY: a color per face, the part's.
        let ply = try Data(contentsOf: try await Self.export(scene, .ply, "named.ply"))
        let colors = try Self.plyFaceColors(ply)
        #expect(colors.count == 12)
        #expect(colors.prefix(6).allSatisfy { $0 == [255, 0, 0] })
        #expect(colors.suffix(6).allSatisfy { $0 == [0, 128, 128] })
    }

    @Test(arguments: [ExportFormat.stlBinary, .stlText, .obj, .ply])
    func editsAreApplied(_ format: ExportFormat) async throws {
        let model = try Self.twoCubes()
        // Cube 2 up 5, then the whole model a quarter turn about Z, then mirrored across YZ.
        let edits = [ModelEdit(kind: .move([0, 0, 5]), parts: [1]),
                     ModelEdit(kind: .rotate(axis: .z, degrees: 90)),
                     ModelEdit(kind: .mirror(axis: .x))]
        let transforms = EditTransforms(edits: edits, partCount: 2, origin: model.origin)
        let scene = ExportScene(model: model, edits: transforms)
        let read = try MeshFileReader.read(try await Self.export(scene, format, "edited.\(format.fileExtension)"))
        let quarter = simd_double4x4(rows: [[0, -1, 0, 0], [1, 0, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]])
        let mirror = simd_double4x4(diagonal: [-1, 1, 1, 1])
        let up = ModelEdit.translation([0, 0, 5])
        let expected = (Self.moved(Self.triangles(model, parts: [0]), mirror * quarter)
            + Self.moved(Self.triangles(model, parts: [1]), mirror * quarter * up)).sorted(by: Self.less)
        #expect(Self.triangles(read) == expected)
        // Mirrored, the winding is turned back: each closed cube still encloses a positive volume.
        #expect(Self.enclosedVolume(read) > 1.99 && Self.enclosedVolume(read) < 2.01)
    }

    @Test func hiddenPartsAreLeftOut() async throws {
        let model = try Self.twoCubes()
        var scene = ExportScene(model: model, hidden: [1])
        let shown = try MeshFileReader.read(try await Self.export(scene, .stlText, "shown.stl"))
        #expect(shown.parts.map(\.name) == ["Cube 1"])
        #expect(Self.triangles(shown) == Self.triangles(model, parts: [0]))
        scene.includesHidden = true
        let all = try MeshFileReader.read(try await Self.export(scene, .obj, "all.obj"))
        #expect(all.parts.map(\.name) == ["Cube 1", "Cube 2"])
        // OBJ numbers only the vertices of the parts written.
        let obj = try await Self.export(ExportScene(model: model, hidden: [0]), .obj, "second.obj")
        let text = try String(contentsOf: obj, encoding: .utf8)
        #expect(text.split(separator: "\n").filter { $0.hasPrefix("v ") }.count == 8)
        #expect(try MeshFileReader.read(obj).fileBounds == BoundingBox(min: [2, 0, 0], max: [3, 1, 1]))
        // Nothing shown: an error, and no file.
        let none = Self.destination("none.stl")
        await #expect(throws: ExportError.nothingToExport) {
            try await MeshExporter.export(ExportScene(model: model, hidden: [0, 1]), as: .stlBinary, to: none)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: none.deletingLastPathComponent().path).isEmpty)
    }

    // MARK: - Volume meshes

    @Test func ugridRoundTrip() async throws {
        let model = try Self.cubeUGRID(mapbc: "3\n1 4000 wall\n2 5050 farfield\n3 3000 symmetry\n")
        #expect(model.parts.map(\.name) == ["wall", "farfield", "symmetry"])
        var scene = ExportScene(model: model, names: ["wall", "far field", "symmetry"])
        scene.boundaryCodes = [0: 4000, 1: 5050, 2: 3000]
        let url = try await Self.export(scene, .ugrid, "cube_edited.lb8.ugrid")
        let mapbc = try String(contentsOf: url.deletingLastPathComponent().appending(path: "cube_edited.mapbc"), encoding: .utf8)
        #expect(mapbc == "3\n1 4000 wall\n2 5050 far_field\n3 3000 symmetry\n")
        let read = try MeshFileReader.read(url)
        #expect(read.parts.map(\.name) == ["wall", "far_field", "symmetry"])
        #expect(read.volumeInfo == model.volumeInfo)
        #expect(Self.triangles(read) == Self.triangles(model))
        #expect(read.faceCount == model.faceCount) // quads stay quads
        let before = try #require(model.volumeCells).cells(), after = try #require(read.volumeCells).cells()
        #expect(after.cellCount == 1 && after.types.array == before.types.array)
        #expect(Self.cellCorners(after, read.origin) == Self.cellCorners(before, model.origin))
    }

    @Test func ugridFollowsWholeModelEdits() async throws {
        let model = try Self.cubeUGRID()
        let edits = [ModelEdit(kind: .mirror(axis: .y)), ModelEdit(kind: .move([10, 0, 0]))]
        let scene = ExportScene(model: model, edits: EditTransforms(edits: edits, partCount: model.parts.count, origin: model.origin))
        let read = try MeshFileReader.read(try await Self.export(scene, .ugrid, "moved.lb8.ugrid"))
        let m = ModelEdit.translation([10, 0, 0]) * simd_double4x4(diagonal: [1, -1, 1, 1])
        #expect(Self.triangles(read) == Self.moved(Self.triangles(model), m))
        let cells = try #require(read.volumeCells).cells()
        let corners = Self.cellCorners(cells, read.origin)[0]
        let expected = Self.cellCorners(try #require(model.volumeCells).cells(), model.origin)[0].map { m.point($0) }
        #expect(Set(corners.map(Self.round4)) == Set(expected.map(Self.round4)))
    }

    @Test func vtuOfAVolumeMesh() async throws {
        let model = try Self.cubeUGRID()
        let scene = ExportScene(model: model, names: ["A", "B", "C"])
        let vtu = try Self.readVTU(try await Self.export(scene, .vtu, "cube.vtu"))
        #expect(vtu.points.count == 8)
        // The hexahedron, then the 8 boundary faces by part: 2 triangles each for the first two,
        // the 4 quads of the third; the names: the parts', then the cell zone's.
        #expect(vtu.types == [12, 5, 5, 5, 5, 9, 9, 9, 9])
        #expect(vtu.partIDs == [3, 0, 0, 1, 1, 2, 2, 2, 2])
        #expect(vtu.names.count == 4 && vtu.names.prefix(3) == ["A", "B", "C"])
        #expect(vtu.offsets == [8, 11, 14, 17, 20, 24, 28, 32, 36])
        // Every cell's points are the file's: the hexahedron's 8 corners, a VTK-ordered hexahedron
        // (its first face's normal points into the cell).
        let hex = (0..<8).map { vtu.points[vtu.connectivity[$0]] }
        #expect(Set(hex) == Set(Fixtures.cubeCorners))
        #expect(Self.firstFaceTowardRest(hex, faceCorners: 4))
    }

    @Test(arguments: [false, true])
    func vtuCellOrder(mirrored: Bool) async throws {
        // One prism (VTK's wedge winds the other way) and one tetrahedron.
        let model = try Self.prismAndTetUGRID()
        let edits = mirrored ? [ModelEdit(kind: .mirror(axis: .z))] : []
        let scene = ExportScene(model: model, edits: EditTransforms(edits: edits, partCount: model.parts.count, origin: model.origin))
        let vtu = try Self.readVTU(try await Self.export(scene, .vtu, "cells.vtu"))
        #expect(Array(vtu.types.prefix(2)) == [10, 13])
        let tet = (0..<4).map { vtu.points[vtu.connectivity[$0]] }
        let wedge = (4..<10).map { vtu.points[vtu.connectivity[$0]] }
        #expect(Self.firstFaceTowardRest(tet, faceCorners: 3))
        #expect(!Self.firstFaceTowardRest(wedge, faceCorners: 3)) // VTK: the wedge's first face points out
    }

    @Test func vtuOfASurface() async throws {
        let model = try Self.twoCubes()
        let vtu = try Self.readVTU(try await Self.export(ExportScene(model: model, names: ["P", "Q"]), .vtu, "cubes.vtu"))
        #expect(vtu.points.count == 16)
        #expect(vtu.types == [UInt8](repeating: 9, count: 12))
        #expect(vtu.partIDs == [Int32](repeating: 0, count: 6) + [Int32](repeating: 1, count: 6))
        #expect(vtu.names == ["P", "Q"])
        let second: [SIMD3<Double>] = Fixtures.cubeCorners.map { $0 + SIMD3(2, 0, 0) }
        #expect(Set(vtu.points) == Set(Fixtures.cubeCorners + second))
    }

    // MARK: - Files

    @Test func fileNames() {
        #expect(ExportFormat.stlBinary.defaultFileName(for: "wing.lb8.ugrid", edited: true) == "wing_edited.stl")
        #expect(ExportFormat.ugrid.defaultFileName(for: "Nose Cone.step", edited: false) == "Nose Cone.lb8.ugrid")
        #expect(ExportFormat.obj.defaultFileName(for: "part", edited: false) == "part.obj")
        let url = URL(filePath: "/tmp/wing_edited.lb8.ugrid")
        #expect(MeshExporter.companionURL(for: url, format: .ugrid).lastPathComponent == "wing_edited.mapbc")
        #expect(MeshExporter.companionURL(for: URL(filePath: "/tmp/a.obj"), format: .obj).lastPathComponent == "a.mtl")
    }

    @Test func formatsOffered() throws {
        #expect(ExportFormat.offered(for: try Self.twoCubes(), exactCAD: false) == [.stlBinary, .stlText, .obj, .ply, .vtu, .cgns])
        #expect(ExportFormat.offered(for: try Self.cubeUGRID(), exactCAD: false) == [.stlBinary, .stlText, .obj, .ply, .vtu, .cgns, .ugrid, .fluentMSH, .gmshMSH])
    }

    @Test func replacesTheFileOnlyWhenDone() async throws {
        let model = try Self.twoCubes()
        let url = Self.destination("old.stl")
        try Data("old".utf8).write(to: url)
        // Cancelled before it starts: the old file stays, nothing else is left.
        let task = Task { try await MeshExporter.export(ExportScene(model: model), as: .stlText, to: url) }
        task.cancel()
        _ = await task.result
        #expect(try Data(contentsOf: url) == Data("old".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["old.stl"])
        _ = try await MeshExporter.export(ExportScene(model: model), as: .stlText, to: url)
        #expect(try MeshFileReader.read(url).triangleCount == 24)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["old.stl"])
    }

    // MARK: - Speed (the speed pass only)

    @Test(.speed) func bigSTL() async throws {
        let model = try MeshFileReader.read(try TestMeshes.torusSTL(triangles: 10_000_000))
        for format in [ExportFormat.stlBinary, .stlText] {
            try await Self.measure("10 M triangles", format, ExportScene(model: model))
        }
    }

    @Test(.speed) func bigVolumeMesh() async throws {
        // 215³ ≈ 9.9 M hexahedra.
        let model = try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 215, cells: true))
        _ = try model.volumeCells?.cells()
        for format in [ExportFormat.vtu, .ugrid, .stlBinary] {
            try await Self.measure("9.9 M hexahedra", format, ExportScene(model: model))
        }
    }

    /// Prints the export's time, size and the memory it adds at its peak (sampled every millisecond).
    static func measure(_ name: String, _ format: ExportFormat, _ scene: ExportScene) async throws {
        let url = destination("big.\(format.fileExtension)")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let before = ProcessMeasure.footprint().now
        let sampler = Task.detached {
            var peak: UInt64 = 0
            while !Task.isCancelled {
                peak = max(peak, ProcessMeasure.footprint().now)
                try? await Task.sleep(for: .milliseconds(1))
            }
            return peak
        }
        let result = try await MeshExporter.export(scene, as: format, to: url)
        sampler.cancel()
        let peak = max(await sampler.value, ProcessMeasure.footprint().now)
        print("Export \(name) as \(format.rawValue): \(Int(result.duration / .milliseconds(1))) ms, \(result.bytes / 1_000_000) MB, memory +\((peak - min(peak, before)) / 1_000_000) MB at peak")
    }

    // MARK: - Helpers

    /// A prism (bottom 0-1-2 at z = 0, top 3-4-5 at z = 1) and a tetrahedron on its top, as UGRID.
    static func prismAndTetUGRID() throws -> MeshModel {
        let nodes: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [0, 1, 1], [0.3, 0.3, 2]]
        // Boundary: the prism's bottom, three sides, the tetrahedron's three sides (one-based).
        let triangles: [[Int32]] = [[1, 3, 2], [4, 5, 7], [5, 6, 7], [6, 4, 7]]
        let quads: [[Int32]] = [[1, 2, 5, 4], [2, 3, 6, 5], [3, 1, 4, 6]]
        var data = Data()
        func int(_ v: Int32) { data.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        for v in [7, triangles.count, quads.count, 1, 0, 1, 0] { int(Int32(v)) }
        for p in nodes { for c in 0..<3 { data.append(contentsOf: withUnsafeBytes(of: p[c].bitPattern.littleEndian) { Array($0) }) } }
        for t in triangles { t.forEach(int) }
        for q in quads { q.forEach(int) }
        for _ in 0..<(triangles.count + quads.count) { int(1) }
        [4, 5, 6, 7].forEach(int)            // the tetrahedron on the prism's top
        [1, 2, 3, 4, 5, 6].forEach(int)      // the prism
        return try MeshFileReader.read(try Fixtures.write("cells-\(UUID()).lb8.ugrid", data))
    }

    /// Each cell's corners in file coordinates.
    static func cellCorners(_ cells: VolumeCells, _ origin: SIMD3<Double>) -> [[SIMD3<Double>]] {
        (0..<cells.cellCount).map { c in
            cells.entries(of: c).map { n in
                let p = cells.position(ofNode: Int(n))
                return origin + SIMD3(Double(p.x), Double(p.y), Double(p.z))
            }
        }
    }

    /// The right-hand normal of the first face points toward the cell's other corners.
    static func firstFaceTowardRest(_ corners: [SIMD3<Double>], faceCorners: Int) -> Bool {
        let n = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
        let face = corners[..<faceCorners].reduce(.zero, +) / Double(faceCorners)
        let rest = corners[faceCorners...].reduce(.zero, +) / Double(corners.count - faceCorners)
        return simd_dot(n, rest - face) > 0
    }

    /// The volume a closed surface encloses (positive when its triangles face out).
    static func enclosedVolume(_ model: MeshModel) -> Double {
        triangles(model).reduce(0) { $0 + simd_dot($1[0], simd_cross($1[1], $1[2])) / 6 }
    }

    /// The faces' colors of a PLY written by `PLYWriter`.
    static func plyFaceColors(_ data: Data) throws -> [[UInt8]] {
        let bytes = [UInt8](data)
        let end = try #require(data.range(of: Data("end_header\n".utf8))).upperBound
        let header = String(decoding: bytes[..<end], as: UTF8.self)
        let count = { (element: String) -> Int in
            Int(header.split(separator: "\n").first { $0.hasPrefix("element \(element) ") }!.split(separator: " ")[2])!
        }
        var i = end + count("vertex") * 12
        var colors: [[UInt8]] = []
        for _ in 0..<count("face") {
            i += 1 + Int(bytes[i]) * 4
            colors.append(Array(bytes[i..<(i + 3)]))
            i += 3
        }
        return colors
    }

    struct VTU {
        var points: [SIMD3<Double>] = []
        var connectivity: [Int] = []
        var offsets: [Int] = []
        var types: [UInt8] = []
        var partIDs: [Int32] = []
        var names: [String] = []
    }

    /// Reads what `VTUWriter` writes: the XML's arrays and their raw appended data.
    static func readVTU(_ url: URL) throws -> VTU {
        let data = try Data(contentsOf: url)
        let marker = try #require(data.range(of: Data("<AppendedData encoding=\"raw\">\n_".utf8)))
        let xml = String(decoding: data[..<marker.lowerBound], as: UTF8.self)
        let base = marker.upperBound
        var vtu = VTU()
        let namesText = try #require(xml.range(of: "format=\"ascii\">").map { xml[$0.upperBound...] }?.split(separator: "<").first)
        var current: [UInt8] = []
        for word in namesText.split(whereSeparator: \.isWhitespace) {
            let code = UInt8(word)!
            if code == 0 { vtu.names.append(String(decoding: current, as: UTF8.self)); current = [] } else { current.append(code) }
        }
        for line in xml.split(separator: "\n") where line.contains("<DataArray") {
            func attribute(_ name: String) -> String? {
                guard let r = line.range(of: " \(name)=\"") else { return nil }
                return String(line[r.upperBound...].prefix { $0 != "\"" })
            }
            let type = attribute("type")!, offset = Int(attribute("offset")!)!
            let start = base + offset
            let size = Int(data[start..<(start + 8)].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })
            let body = data[(start + 8)..<(start + 8 + size)]
            func values<T: BitwiseCopyable>(_: T.Type) -> [T] {
                body.withUnsafeBytes { raw in (0..<(size / MemoryLayout<T>.size)).map { raw.loadUnaligned(fromByteOffset: $0 * MemoryLayout<T>.size, as: T.self) } }
            }
            func integers() -> [Int] { type == "Int64" ? values(Int64.self).map(Int.init) : values(Int32.self).map(Int.init) }
            switch attribute("Name") {
            case nil:
                let xyz = values(Double.self)
                vtu.points = stride(from: 0, to: xyz.count, by: 3).map { SIMD3(xyz[$0], xyz[$0 + 1], xyz[$0 + 2]) }
            case "connectivity": vtu.connectivity = integers()
            case "offsets": vtu.offsets = integers()
            case "types": vtu.types = values(UInt8.self)
            case "PartID": vtu.partIDs = values(Int32.self)
            default: break
            }
        }
        return vtu
    }
}
