@preconcurrency import CHDF5
import Foundation
import MeshHDF5
import MeshTestSupport
import simd
import Testing
@testable import MeshCGNS
@testable import MeshCore

/// File ▸ Export To ▸ CGNS (DESIGN.md §8.11): written, then read back with our CGNS reader and
/// checked node by node in the HDF5 tree (the CGNS library's layout).
@Suite(.serialized) // HDF5 has one lock
struct CGNSExportTests {
    static let directory = CGNSReaderTests.directory
    static let cells = [CellFixtures.tetrahedron, CellFixtures.pyramid, CellFixtures.prism,
                        CellFixtures.hexahedron, CellFixtures.secondHexahedron]

    /// Every fixed cell type in one zone, a triangle "Floor" (the tetrahedron's bottom) and a
    /// quad "Side" (the hexahedron's first face).
    static func volumeSource() throws -> MeshModel {
        let url = directory.appending(path: "export-source-\(UUID()).cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let zone = w.zone(base, "Block", nodes: CellFixtures.nodes, cells: cells.count)
        for (i, (name, code)) in [("Tetra", 10), ("Pyra", 12), ("Penta", 14), ("Hexa", 17), ("Hexa2", 17)].enumerated() {
            w.section(zone, name, type: Int32(code), range: (i + 1)...(i + 1), connectivity: CGNSReaderTests.ids(cells[i].corners))
        }
        w.section(zone, "Floor", type: 5, range: 6...6, connectivity: CGNSReaderTests.ids([0, 2, 1]))
        w.section(zone, "Side", type: 7, range: 7...7, connectivity: CGNSReaderTests.ids(CellFixtures.faces(of: CellFixtures.hexahedron)[0]))
        H5Gclose(zone); H5Gclose(base); w.close()
        return try CGNSReader.read(url)
    }

    static func export(_ scene: ExportScene, _ name: String) async throws -> URL {
        let folder = directory.appending(path: "export-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        let result = try await CGNSExporter.export(scene, to: url)
        #expect(result.files == [url] && result.bytes > 0)
        // Nothing left beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [name])
        return url
    }

    /// Triangles as sorted lists of rounded file positions, whatever the numbering.
    static func triangles(_ model: MeshModel) -> [String] {
        (0..<model.triangleCount).map { t in
            (0..<3).map { k in
                let p = model.filePosition(ofNode: Int(model.vertexNodes[Int(model.indices[t * 3 + k])]))
                return "\((p * 1e4).rounded(.toNearestOrEven))"
            }.sorted().joined()
        }.sorted()
    }

    static func node(_ url: URL, _ path: String) throws -> CGNSNode {
        var node = try CGNSNode(HDF5File(url: url).root(), name: "/")
        for name in path.split(separator: "/") { node = try #require(try node.child(named: String(name))) }
        return node
    }

    // MARK: - Volume meshes

    @Test func volumeRoundTrip() async throws {
        let model = try Self.volumeSource()
        let url = try await Self.export(ExportScene(model: model, unit: .millimeter), "block.cgns")
        let read = try CGNSReader.read(url)
        #expect(read.parts.map(\.name) == ["Floor", "Side"])
        #expect(Self.triangles(read) == Self.triangles(model))
        #expect(read.lengthUnit == .millimeter)
        let cells = try #require(read.volumeCells).cells()
        CellFixtures.check(cells, origin: read.origin, expected: Self.cells)
        #expect(cells.zoneNames == ["Block"])

        // The tree: one zone named after the cell zone, its cells in one MIXED section (several
        // types), the boundaries as sections and conditions of the same names.
        let zone = try Self.node(url, "Base/Block")
        #expect(zone.label == "Zone_t")
        #expect(try zone.integers() == [CellFixtures.nodes.count, 5, 0])
        #expect(try Self.node(url, "Base").integers() == [3, 3])
        #expect(try Self.node(url, "Base/Block/Block").integers() == [20, 0])
        #expect(try Self.node(url, "Base/Block/Block/ElementStartOffset").integers() == [0, 5, 11, 18, 27, 36])
        #expect(try Self.node(url, "Base/Block/Floor").integers() == [5, 0])
        #expect(try Self.node(url, "Base/Block/Side/ElementRange").integers() == [7, 7])
        let bc = try Self.node(url, "Base/Block/ZoneBC/Side")
        #expect(bc.label == "BC_t")
        #expect(try bc.text() == "BCTypeNull")
        #expect(try Self.node(url, "Base/Block/ZoneBC/Side/GridLocation").text() == "FaceCenter")
        #expect(try Self.node(url, "Base/Block/ZoneBC/Side/PointRange").integers() == [7, 7])
        #expect(try Self.node(url, "Base/Block/ZoneBC/Side/PointRange").dataset().shape == [2, 1]) // CGNS [1, 2], reversed
        // CGNS's node attributes and the root's markers.
        let coordinate = try Self.node(url, "Base/Block/GridCoordinates/CoordinateX").group
        #expect(try coordinate.stringAttribute("name") == "CoordinateX")
        #expect(try coordinate.stringAttribute("type") == "R8")
        #expect(try coordinate.attribute("flags", as: Int32.self) == [1])
        let root = try HDF5File(url: url).root()
        for name in [" format", " hdf5version", "CGNSLibraryVersion"] { #expect(try root.contains(name)) }
    }

    /// A mirror turns the cells over (else they'd be inside out) and moves the boundary with them.
    @Test func mirroredVolume() async throws {
        let model = try Self.volumeSource()
        let edits = [ModelEdit(kind: .mirror(axis: .z))]
        let scene = ExportScene(model: model, edits: EditTransforms(edits: edits, partCount: model.parts.count, origin: model.origin))
        let read = try CGNSReader.read(try await Self.export(scene, "mirrored.cgns"))
        let mirrored = CellFixtures.nodes.map { SIMD3($0.x, $0.y, -$0.z) }
        CellFixtures.check(try #require(read.volumeCells).cells(), origin: read.origin, expected: Self.cells, nodes: mirrored)
        #expect(read.triangleCount == 3)
    }

    /// Hidden boundaries are left out (their cells stay); renamed ones take their new name.
    @Test func hiddenAndRenamedBoundaries() async throws {
        let model = try Self.volumeSource()
        let scene = ExportScene(model: model, names: ["Ground/Plane", "Side"], hidden: [1])
        let url = try await Self.export(scene, "hidden.cgns")
        let read = try CGNSReader.read(url)
        #expect(read.parts.map(\.name) == ["Ground_Plane"])
        #expect(read.triangleCount == 1)
        #expect(try #require(read.volumeCells).cells().cellCount == 5)
    }

    // MARK: - Surfaces

    /// A surface: cell dimension 2, a section per part (quads whole, MIXED when both kinds), no
    /// boundary conditions; read back with the same names and faces.
    @Test func surfaceRoundTrip() async throws {
        let corners = (0..<8).map { SIMD3(Double($0 & 1), Double($0 >> 1 & 1), Double($0 >> 2)) }
        var text = corners.map { "v \($0.x) \($0.y) \($0.z)\n" }.joined()
        text += "g Quads\nf 1 3 4 2\nf 5 6 8 7\n"
        text += "g Mixed\nf 1 2 6 5\nf 3 7 8\n"
        let source = Self.directory.appending(path: "surface-\(UUID()).obj")
        try text.write(to: source, atomically: true, encoding: .utf8)
        let model = try MeshFileReader.read(source)
        let url = try await Self.export(ExportScene(model: model), "surface.cgns")
        let read = try CGNSReader.read(url)
        #expect(read.parts.map(\.name) == ["Quads", "Mixed"])
        #expect(Self.triangles(read) == Self.triangles(model))
        #expect(read.volumeCells == nil)
        #expect(try Self.node(url, "Base").integers() == [2, 3])
        #expect(try Self.node(url, "Base/Zone").integers() == [8, 4, 0])
        #expect(try Self.node(url, "Base/Zone/Quads").integers() == [7, 0])
        #expect(try Self.node(url, "Base/Zone/Mixed").integers() == [20, 0])
        #expect(try Self.node(url, "Base/Zone/Mixed/ElementConnectivity").integers().count == 9)
        #expect(try !Self.node(url, "Base/Zone").group.contains("ZoneBC"))
    }

    /// Nothing shown: an error, and no file (nor temporary one) left.
    @Test func nothingToExport() async throws {
        let obj = Self.directory.appending(path: "tri-\(UUID()).obj")
        try "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".write(to: obj, atomically: true, encoding: .utf8)
        let scene = ExportScene(model: try MeshFileReader.read(obj), hidden: [0])
        let folder = Self.directory.appending(path: "export-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await #expect(throws: ExportError.nothingToExport) {
            _ = try await CGNSExporter.export(scene, to: folder.appending(path: "none.cgns"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    // MARK: - Names

    @Test func names() {
        #expect(CGNSWriter.cgnsName("  Wing / Flap  ", fallback: "X") == "Wing _ Flap")
        #expect(CGNSWriter.cgnsName("", fallback: "Boundary") == "Boundary")
        #expect(CGNSWriter.cgnsName("..", fallback: "Boundary") == "Boundary")
        let long = String(repeating: "é", count: 20) // 40 bytes: 16 whole characters fit
        #expect(CGNSWriter.cgnsName(long, fallback: "X") == String(repeating: "é", count: 16))
        var taken: Set<String> = ["ZoneBC"]
        #expect(CGNSWriter.unique("ZoneBC", &taken) == "ZoneBC 2")
        #expect(CGNSWriter.unique("ZoneBC", &taken) == "ZoneBC 3")
        let full = String(repeating: "a", count: 32)
        #expect(CGNSWriter.unique(full, &taken) == full)
        #expect(CGNSWriter.unique(full, &taken) == String(repeating: "a", count: 30) + " 2")
    }

    // MARK: - Speed

    @Test(.speed) func bigVolumeMesh() async throws {
        // 215³ ≈ 9.9 M hexahedra.
        let model = try MeshFileReader.read(try TestMeshes.hexBoxUGRID(cellsPerSide: 215, cells: true))
        _ = try model.volumeCells?.cells()
        let folder = Self.directory.appending(path: "export-big")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let before = ProcessMeasure.footprint().now
        let sampler = Task.detached {
            var peak: UInt64 = 0
            while !Task.isCancelled {
                peak = max(peak, ProcessMeasure.footprint().now)
                try? await Task.sleep(for: .milliseconds(1))
            }
            return peak
        }
        let result = try await CGNSExporter.export(ExportScene(model: model), to: folder.appending(path: "big.cgns"))
        sampler.cancel()
        let peak = max(await sampler.value, ProcessMeasure.footprint().now)
        print("Export 9.9 M hexahedra as cgns: \(Int(result.duration / .milliseconds(1))) ms, \(result.bytes / 1_000_000) MB, memory +\((peak - min(peak, before)) / 1_000_000) MB at peak")
        let start = ContinuousClock.now
        let read = try CGNSReader.read(folder.appending(path: "big.cgns"))
        let cells = try #require(read.volumeCells).cells()
        print("Read back: \(cells.cellCount) cells in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
        #expect(cells.cellCount == 215 * 215 * 215)
    }
}
