import Foundation
import MeshTestSupport
import simd
import Testing
@testable import MeshCore

/// MSH export (DESIGN.md §8.11): Fluent and Gmsh files written and read back with our own readers
/// (same nodes, cells, zones, volume and boundary areas), and parsed directly to check what the
/// readers would forgive: every face's orientation (Fluent: the normal points to c0; Gmsh: cells
/// right-handed, boundary faces out of their cell), cell types, zone numbers and names.
@Suite struct MSHExportTests {
    static let formats = [ExportFormat.fluentMSH, .gmshMSH]

    // MARK: - Fixtures

    /// One cell of each type, sharing faces: a hexahedron (unit cube), a prism on its x = 1 side,
    /// a pyramid under it, a tetrahedron on the pyramid's y = 0 face; three nodes no cell uses. As UGRID,
    /// the boundary of each cell a part ("hex", "prism", "pyramid", "tet").
    static func mixedUGRID() throws -> MeshModel {
        let nodes: [SIMD3<Double>] = [
            [0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1],
            [2, 0, 0], [2, 0, 1], [2, 1, 0], [2, 1, 1], [0.5, 0.5, -1], [0.5, -1, -0.5], [5, 5, 5],
        ]
        let cells: [(CellType, [Int])] = [
            (.tetrahedron, [0, 12, 1, 13]), (.pyramid, [0, 3, 2, 1, 12]),
            (.prism, [1, 5, 8, 2, 6, 10]), (.hexahedron, [0, 1, 2, 3, 4, 5, 6, 7]),
        ]
        // The boundary: faces only one cell has, outward, tagged by their cell.
        var count: [[Int]: Int] = [:]
        for (type, corners) in cells {
            for face in SectionCut.faces[Int(type.rawValue)] { count[face.map { corners[$0] }.sorted(), default: 0] += 1 }
        }
        var triangles: [([Int], Int32)] = [], quads: [([Int], Int32)] = []
        for (tag, (type, corners)) in cells.enumerated() {
            for face in SectionCut.faces[Int(type.rawValue)] {
                let f = face.map { corners[$0] }
                guard count[f.sorted()] == 1 else { continue }
                if f.count == 3 { triangles.append((f, Int32(tag + 1))) } else { quads.append((f, Int32(tag + 1))) }
            }
        }
        var data = Data()
        func int(_ v: Int) { data.append(contentsOf: withUnsafeBytes(of: Int32(v).littleEndian) { Array($0) }) }
        for v in [nodes.count, triangles.count, quads.count, 1, 1, 1, 1] { int(v) }
        for p in nodes { for c in 0..<3 { data.append(contentsOf: withUnsafeBytes(of: p[c].bitPattern.littleEndian) { Array($0) }) } }
        for (f, _) in triangles + quads { f.forEach { int($0 + 1) } }
        for (_, tag) in triangles + quads { int(Int(tag)) }
        for (type, corners) in cells {
            if type == .pyramid {
                var file = [Int](repeating: 0, count: 5)
                for k in 0..<5 { file[UGRIDReader.pyramidOrder[k]] = corners[k] }
                file.forEach { int($0 + 1) }
            } else {
                corners.forEach { int($0 + 1) }
            }
        }
        let name = "msh-mixed-\(UUID())"
        let url = try Fixtures.write(name + ".lb8.ugrid", data)
        _ = try Fixtures.write(name + ".mapbc", "4\n1 0 tet\n2 0 pyramid\n3 0 prism\n4 0 hex\n")
        return try MeshFileReader.read(url)
    }

    /// The same model with its cells in two zones; `interleaved`: zone "front" is cells 0 and 3,
    /// so the cells must be renumbered zone by zone.
    static func twoZones(_ model: MeshModel, interleaved: Bool) throws -> MeshModel {
        let cells = try #require(try model.volumeCells?.cells())
        let runs = interleaved
            ? [CellRun(first: 0, count: 1, zone: 0), CellRun(first: 1, count: 2, zone: 1), CellRun(first: 3, count: 1, zone: 0)]
            : [CellRun(first: 0, count: 2, zone: 0), CellRun(first: 2, count: 2, zone: 1)]
        let zoned = VolumeCells(positions: cells.positions, types: cells.types, offsets: cells.offsets, nodes: cells.nodes,
                                polyhedronFaces: nil, zoneNames: ["front", "back"], runs: runs, typeCounts: cells.typeCounts)
        return model.withVolumeCells { _ in zoned }
    }

    static func export(_ scene: ExportScene, _ format: ExportFormat) async throws -> URL {
        let url = ExportTests.destination("mesh.msh")
        _ = try await MeshExporter.export(scene, as: format, to: url)
        return url
    }

    // MARK: - Read back

    @Test(arguments: formats)
    func readsBackTheSameMesh(_ format: ExportFormat) async throws {
        let model = try Self.mixedUGRID()
        let url = try await Self.export(ExportScene(model: model), format)
        let read = try MeshFileReader.read(url)
        let before = try #require(try model.volumeCells?.cells()), after = try #require(try read.volumeCells?.cells())
        #expect(after.cellCount == 4)
        #expect(after.nodeCount == before.nodeCount - 3) // the unused nodes left out
        #expect(after.typeCounts == [1, 1, 1, 1, 0])
        #expect(abs(Self.totalVolume(after) - Self.totalVolume(before)) < 1e-9)
        #expect(Set(read.parts.map(\.name)) == ["tet", "pyramid", "prism", "hex"])
        let areasBefore = Self.areas(model), areasAfter = Self.areas(read)
        for (name, area) in areasBefore { #expect(abs((areasAfter[name] ?? 0) - area) < 1e-9, "\(name)") }
        #expect(read.volumeInfo?.boundaryFaceCount == 14)
    }

    @Test(arguments: formats, [false, true])
    func zonesKeepTheirCellsAndNames(_ format: ExportFormat, interleaved: Bool) async throws {
        let model = try Self.twoZones(try Self.mixedUGRID(), interleaved: interleaved)
        let url = try await Self.export(ExportScene(model: model), format)
        let after = try #require(try MeshFileReader.read(url).volumeCells?.cells())
        var cellsOfZone: [String: [CellType]] = [:]
        for run in after.runs {
            for c in run.first..<(run.first + run.count) { cellsOfZone[after.zoneNames[run.zone], default: []].append(after.type(of: c)) }
        }
        let front: [CellType] = interleaved ? [.tetrahedron, .hexahedron] : [.tetrahedron, .pyramid]
        let back: [CellType] = interleaved ? [.pyramid, .prism] : [.prism, .hexahedron]
        #expect(Set(cellsOfZone["front"] ?? []) == Set(front))
        #expect(Set(cellsOfZone["back"] ?? []) == Set(back))
        #expect(try MSHFileCheck.read(url, format).orientationErrors.isEmpty)
    }

    /// Every face of the file as written, not as a reader would fix it.
    @Test(arguments: formats, [false, true])
    func facesAreOrientedAsTheFormatSays(_ format: ExportFormat, mirrored: Bool) async throws {
        let model = try Self.mixedUGRID()
        let mirror = mirrored ? [ModelEdit(kind: .mirror(axis: .x))] : []
        let edits = EditTransforms(edits: mirror, partCount: model.parts.count, origin: model.origin)
        let check = try MSHFileCheck.read(try await Self.export(ExportScene(model: model, edits: edits), format), format)
        #expect(check.orientationErrors.isEmpty, "\(check.orientationErrors)")
        #expect(check.cellCount == 4)
        #expect(check.interiorFaces == (format == .fluentMSH ? 3 : 0))
        #expect(check.boundaryFaces == 14)
        // Interior faces: each shared by two cells, turned opposite ways (Gmsh: from the cells' corners).
        #expect(check.sharedFaces == 3)
        if format == .gmshMSH { #expect(check.elementTypes == [4: 1, 5: 1, 6: 1, 7: 1, 2: 8, 3: 6]) }
        if format == .fluentMSH { #expect(check.cellZoneTypes == [0]) } // mixed
    }

    @Test(arguments: formats)
    func renamedHiddenAndTypedBoundaries(_ format: ExportFormat) async throws {
        let model = try Self.mixedUGRID()
        let hex = try #require(model.parts.firstIndex { $0.name == "hex" })
        let tet = try #require(model.parts.firstIndex { $0.name == "tet" })
        var names = model.parts.map(\.name)
        names[hex] = "Hex Skin"
        let msh = MSHOptions(boundaryTypes: [hex: .velocityInlet])
        let scene = ExportScene(model: model, names: names, hidden: [tet], msh: msh)
        let url = try await Self.export(scene, format)
        let read = try MeshFileReader.read(url)
        let check = try MSHFileCheck.read(url, format)
        if format == .fluentMSH {
            // Fluent zone names are one word; the hidden part's faces still need a zone.
            #expect(Set(read.parts.map(\.name)) == ["Hex_Skin", "pyramid", "prism", "unassigned_boundary"])
            #expect(check.zoneTypes["Hex_Skin"] == "velocity-inlet")
            #expect(check.zoneTypes["prism"] == "wall")
            #expect(check.zoneTypes["unassigned_boundary"] == "wall")
            #expect(check.boundaryCodes["Hex_Skin"] == 10)
            #expect(check.boundaryFaces == 14)
        } else {
            #expect(Set(read.parts.map(\.name)) == ["Hex Skin", "pyramid", "prism"])
            #expect(check.boundaryFaces == 14 - 3) // the tetrahedron's three faces left out
        }
        #expect(check.orientationErrors.isEmpty)
    }

    @Test(arguments: formats)
    func unitScaleAppliesToEveryNode(_ format: ExportFormat) async throws {
        let model = try Self.mixedUGRID()
        let scene = ExportScene(model: model, msh: MSHOptions(scale: 1000, unitName: "millimeters"))
        let url = try await Self.export(scene, format)
        let before = try #require(try model.volumeCells?.cells())
        let after = try #require(try MeshFileReader.read(url).volumeCells?.cells())
        #expect(abs(Self.totalVolume(after) / Self.totalVolume(before) - 1e9) < 1)
        #expect(try String(contentsOf: url, encoding: .utf8).contains("Lengths in millimeters."))
    }

    @Test(arguments: formats)
    func aBoxOfHexahedra(_ format: ExportFormat) async throws {
        let model = try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 12, cells: true))
        let url = try await Self.export(ExportScene(model: model), format)
        let read = try MeshFileReader.read(url)
        let after = try #require(try read.volumeCells?.cells())
        #expect(after.cellCount == 12 * 12 * 12)
        #expect(after.nodeCount == 13 * 13 * 13)
        #expect(read.parts.count == 6)
        let check = try MSHFileCheck.read(url, format)
        #expect(check.orientationErrors.isEmpty)
        #expect(check.boundaryFaces == 6 * 144)
        if format == .fluentMSH {
            #expect(check.interiorFaces == 3 * 12 * 12 * 11)
            #expect(check.declaredFaces == check.interiorFaces + check.boundaryFaces)
        }
    }

    // MARK: - Cancel, offered

    @Test(arguments: formats)
    func cancelLeavesNoFile(_ format: ExportFormat) async throws {
        let model = try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 40, cells: true))
        let url = ExportTests.destination("cancelled.msh")
        let task = Task {
            try await MeshExporter.export(ExportScene(model: model), as: format, to: url) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let left = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        #expect(left.isEmpty, "\(left)")
    }

    @Test func offeredOnlyForThreeDimensionalVolumeMeshes() throws {
        let volume = try Self.mixedUGRID()
        #expect(ExportFormat.offered(for: volume, exactCAD: false).contains(.fluentMSH))
        #expect(!ExportFormat.offered(for: volume, exactCAD: false, is2D: true).contains(.gmshMSH))
        let surface = try ExportTests.twoCubes()
        #expect(!ExportFormat.offered(for: surface, exactCAD: false).contains(.fluentMSH))
    }

    // MARK: - Speed

    @Test(.speed) func bigVolumeMesh() async throws {
        // 215³ ≈ 9.9 M hexahedra.
        let model = try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 215, cells: true))
        _ = try model.volumeCells?.cells()
        for format in Self.formats {
            try await ExportTests.measure("9.9 M hexahedra", format, ExportScene(model: model))
        }
    }

    // MARK: - Helpers

    static func totalVolume(_ cells: VolumeCells) -> Double {
        (0..<cells.cellCount).reduce(0) { $0 + SectionCut.volume(of: $1, in: cells).volume }
    }

    /// Each part's area by name, in file coordinates.
    static func areas(_ model: MeshModel) -> [String: Double] {
        var areas: [String: Double] = [:]
        for run in model.triangleRuns {
            for t in run.first..<(run.first + run.count) {
                let p = (0..<3).map { model.filePosition(ofNode: Int(model.vertexNodes[Int(model.indices[t * 3 + $0])])) }
                areas[model.parts[run.part].name, default: 0] += simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
            }
        }
        return areas
    }
}
