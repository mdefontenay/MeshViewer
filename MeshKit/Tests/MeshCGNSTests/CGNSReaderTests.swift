@preconcurrency import CHDF5
import Foundation
import MeshCore
import simd
import Testing
@testable import MeshCGNS
import MeshHDF5

/// CGNS files written by the test (CGNSTestWriter), read back through CGNSReader.
@Suite(.serialized) // HDF5 has one lock; writing fixtures in parallel would only queue
struct CGNSReaderTests {
    static let directory: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "MeshCGNSTests-\(ProcessInfo.processInfo.processIdentifier)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    // MARK: - Geometry

    /// The unit cube's corners, then its faces counter-clockwise seen from outside (0-based).
    static let cube: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]
    static let cubeQuads: [[Int]] = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]

    static func ids(_ nodes: [Int]) -> [Int32] { nodes.map { Int32($0 + 1) } }

    /// Every triangle's normal points away from the model's center (a convex model).
    static func normalsPointOutward(_ model: MeshModel) -> Bool {
        let center = model.fileBounds.center
        return (0..<model.triangleCount).allSatisfy { t in
            let p = (0..<3).map { model.filePosition(ofNode: Int(model.vertexNodes[Int(model.indices[t * 3 + $0])])) }
            let normal = simd_cross(p[1] - p[0], p[2] - p[0])
            return simd_dot(normal, (p[0] + p[1] + p[2]) / 3 - center) > 0
        }
    }

    // MARK: - MIXED

    /// One zone: a HEXA_8 section whose connectivity is junk (it must never be read), and a MIXED
    /// section with the cube's faces as QUAD_4, QUAD_9, QUAD_8, two TRI_6 and a TETRA_10 among
    /// them; extra (higher-order) nodes point at node 1. Boundary conditions Floor (a list) and Lid (a range).
    static func mixedFile(offsets: Offsets, compressed: Bool = false) -> URL {
        let url = directory.appending(path: "mixed-\(offsets)-\(compressed).cgns")
        let w = CGNSTestWriter(url: url, compressed: compressed)
        defer { w.close() }
        let base = w.base()
        let zone = w.zone(base, "Box", nodes: cube, cells: 2)
        w.section(zone, "Cells", type: 17, range: 1...1, connectivity: [Int32](repeating: 999, count: 8))
        let q = cubeQuads
        let elements: [(type: Int32, nodes: [Int32])] = [
            (7, ids(q[0])),                                                // QUAD_4 bottom
            (9, ids(q[1]) + [Int32](repeating: 1, count: 5)),              // QUAD_9 top
            (8, ids(q[2]) + [Int32](repeating: 1, count: 4)),              // QUAD_8 front
            (6, ids([q[3][0], q[3][1], q[3][2]]) + [1, 1, 1]),             // TRI_6 back, half
            (6, ids([q[3][0], q[3][2], q[3][3]]) + [1, 1, 1]),             // TRI_6 back, other half
            (11, ids([0, 1, 2, 4]) + [Int32](repeating: 1, count: 6)),     // TETRA_10: a cell, skipped
            (7, ids(q[4])),                                                // QUAD_4 right
            (7, ids(q[5])),                                                // QUAD_4 left
        ]
        var connectivity: [Int32] = [], starts: [Int32] = [0]
        for element in elements {
            connectivity += [element.type] + element.nodes
            starts.append(Int32(connectivity.count))
        }
        let written: [Int32]? = switch offsets {
        case .none: nil
        case .correct: starts
        case .typeCodes: [Int32](repeating: 7, count: starts.count) // what some exporters write
        }
        w.section(zone, "Skin", type: 20, range: 2...9, connectivity: connectivity, offsets: written)
        let zoneBC = w.node(zone, "ZoneBC", "ZoneBC_t", close: false)
        w.boundaryCondition(zoneBC, "Floor", location: "FaceCenter", list: [2])
        w.boundaryCondition(zoneBC, "Lid", location: "FaceCenter", range: 3...3)
        H5Gclose(zoneBC); H5Gclose(zone); H5Gclose(base)
        return url
    }

    enum Offsets: CaseIterable { case none, correct, typeCodes }

    @Test(arguments: Offsets.allCases)
    func mixedSection(offsets: Offsets) throws {
        let model = try CGNSReader.read(Self.mixedFile(offsets: offsets))
        #expect(model.parts.map(\.name) == ["Floor", "Lid", "Skin"])
        #expect(model.parts.map(\.triangleCount) == [2, 2, 8])
        #expect(model.nodeCount == 8) // corner nodes only: higher-order nodes point at node 1
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(repeating: 1)))
        #expect(model.volumeInfo == VolumeMeshInfo(formatName: "CGNS", nodeCount: 8, cellCount: 2, boundaryFaceCount: 7))
        #expect(model.assemblies.isEmpty) // one zone: no grouping
        #expect(Self.normalsPointOutward(model))
    }

    @Test func compressedArraysGoThroughHDF5() throws {
        let plain = try CGNSReader.read(Self.mixedFile(offsets: .correct))
        let compressed = try CGNSReader.read(Self.mixedFile(offsets: .correct, compressed: true))
        #expect(compressed.parts.map(\.triangleCount) == plain.parts.map(\.triangleCount))
        #expect(compressed.positions.array == plain.positions.array)
        #expect(compressed.indices.array == plain.indices.array)
    }

    @Test(arguments: [false, true])
    func uncompressedArraysAreReadInPlace(compressed: Bool) throws {
        let url = Self.mixedFile(offsets: .correct, compressed: compressed)
        let file = try MappedFile(url: url, readAhead: false)
        let root = try CGNSNode(HDF5File(url: url).root(), name: "/")
        let zone = try #require(try CGNSZone.read(root, file).zones.first)
        #expect([zone.x, zone.y, zone.z].map(\.viaHDF5) == [compressed, compressed, compressed])
        let faces = try CGNSFaces.faces(of: zone, index: 0, file)
        #expect(faces.map(\.connectivity.viaHDF5) == [compressed])
        if !compressed { #expect(zone.x.base >= UnsafeRawPointer(file.base)) } // inside the mapped file
    }

    /// The volume cells in a MIXED section, the faces in their own (one of them MIXED too): the
    /// cells-only section's count plus the other cells make the zone's cell count, so it holds no
    /// face and isn't read beyond its first element (here the rest is junk that reading would reject).
    @Test func mixedCellsAreNotRead() throws {
        let url = Self.directory.appending(path: "mixed-cells.cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let zone = w.zone(base, "Box", nodes: Self.cube, cells: 3)
        // A cell first (HEXA_8), then junk that reading would reject (type code 77).
        w.section(zone, "Volume", type: 20, range: 1...2, connectivity: [17] + Self.ids(Array(0..<8)) + [77, 77, 77])
        w.section(zone, "Hexa", type: 17, range: 3...3, connectivity: Self.ids(Array(0..<8)))
        w.section(zone, "Skin", type: 7, range: 4...8, connectivity: Self.cubeQuads.prefix(5).flatMap { Self.ids($0) })
        // A second MIXED section with a face: it's read (the counts leave no room for cells in it).
        w.section(zone, "Left", type: 20, range: 9...9, connectivity: [7] + Self.ids(Self.cubeQuads[5]))
        H5Gclose(zone); H5Gclose(base); w.close()
        let model = try CGNSReader.read(url)
        #expect(model.parts.map(\.name) == ["Skin", "Left"])
        #expect(model.triangleCount == 12)
        #expect(model.volumeInfo?.cellCount == 3)
    }

    // MARK: - NGON

    /// Two unit cubes side by side as NGON_n faces: 10 boundary faces and the shared one.
    /// A's bottom and B's top are stored inward. Boundary faces come from the NFACE_n cells
    /// (CGNS 4 layout) or from ParentElements (CGNS 3 layout: counts inline, no NFACE).
    static func ngonFile(cgns3: Bool) -> URL {
        let url = directory.appending(path: "ngon-\(cgns3 ? 3 : 4).cgns")
        let w = CGNSTestWriter(url: url)
        defer { w.close() }
        let nodes = (0..<12).map { (n: Int) -> SIMD3<Double> in
            let x = Double(n % 3), y = Double((n / 3) % 2), z = Double(n / 6)
            return SIMD3(x, y, z)
        }
        func node(_ cell: Int, _ corner: Int) -> Int {
            let c = cube[corner]
            let x = Int(c.x) + cell, y = Int(c.y), z = Int(c.z)
            return x + 3 * (y + 2 * z)
        }
        // (nodes, cell, stored inward)
        var faces: [(nodes: [Int], cell: Int, inward: Bool)] = []
        for (i, quad) in cubeQuads.enumerated() {
            let nodesA = quad.map { node(0, $0) }
            faces.append(i == 0 ? (nodesA.reversed(), 0, true) : (nodesA, 0, false))
        }
        for (i, quad) in cubeQuads.enumerated() where i != 5 { // B's left face is A's right one
            let nodesB = quad.map { node(1, $0) }
            faces.append(i == 1 ? (nodesB.reversed(), 1, true) : (nodesB, 1, false))
        }
        let shared = 4 // A's right face, outward for A, inward for B
        let base = w.base()
        let zone = w.zone(base, "Blocks", nodes: nodes, cells: 2)
        var connectivity: [Int32] = [], starts: [Int32] = [0]
        for face in faces {
            if cgns3 { connectivity.append(Int32(face.nodes.count)) }
            connectivity += ids(face.nodes)
            starts.append(Int32(connectivity.count))
        }
        if cgns3 {
            // Left / right parents: cells 12 (A) and 13 (B); a face stored inward has its cell on the right.
            var left = [Int32](), right = [Int32]()
            for (f, face) in faces.enumerated() {
                if f == shared { left.append(12); right.append(13) }
                else if face.inward { left.append(0); right.append(Int32(12 + face.cell)) }
                else { left.append(Int32(12 + face.cell)); right.append(0) }
            }
            w.section(zone, "Faces", type: 22, range: 1...11, connectivity: connectivity, parents: left + right)
        } else {
            w.section(zone, "Faces", type: 22, range: 1...11, connectivity: connectivity, offsets: starts)
            var cells: [[Int32]] = [[], []]
            for (f, face) in faces.enumerated() {
                let id = Int32(f + 1)
                if f == shared { cells[0].append(id); cells[1].append(-id) }
                else { cells[face.cell].append(face.inward ? -id : id) }
            }
            w.section(zone, "Cells", type: 23, range: 12...13, connectivity: cells[0] + cells[1],
                      offsets: [0, Int32(cells[0].count), Int32(cells[0].count + cells[1].count)])
        }
        H5Gclose(zone); H5Gclose(base)
        return url
    }

    @Test(arguments: [false, true])
    func ngonBoundaryFacesOnly(cgns3: Bool) throws {
        let model = try CGNSReader.read(Self.ngonFile(cgns3: cgns3))
        #expect(model.parts.map(\.name) == ["Faces"])
        #expect(model.triangleCount == 20) // 10 boundary quads; the shared face isn't drawn
        #expect(model.volumeInfo?.boundaryFaceCount == 10)
        #expect(model.volumeInfo?.cellCount == 2)
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(2, 1, 1)))
        #expect(Self.normalsPointOutward(model)) // faces stored inward were flipped
    }

    // MARK: - Two zones

    /// Zone Left: the cube as QUAD_4 with a boundary condition on the bottom's nodes (Vertex).
    /// Zone Right: the cube moved by 2 in x, in Float32, as TRI_3 plus two triangles to drop:
    /// one with a repeated node, one flat within Float32 rounding.
    static let twoZonesFile: URL = {
        let url = directory.appending(path: "two-zones.cgns")
        let w = CGNSTestWriter(url: url)
        defer { w.close() }
        let base = w.base()
        let left = w.zone(base, "Left", nodes: cube, cells: 1)
        w.section(left, "Boundary", type: 7, range: 1...6, connectivity: cubeQuads.flatMap { ids($0) })
        w.section(left, "Cells", type: 17, range: 7...7, connectivity: ids(Array(0..<8)))
        let zoneBC = w.node(left, "ZoneBC", "ZoneBC_t", close: false)
        w.boundaryCondition(zoneBC, "Wall", location: "Vertex", list: ids([0, 1, 2, 3]))
        H5Gclose(zoneBC); H5Gclose(left)

        // Node 8 lies on the line from corner 0 to corner 6, a third of the way, rounded to Float32.
        let moved = cube.map { $0 + SIMD3(2, 0, 0) }
        let onDiagonal = moved[0] + (moved[6] - moved[0]) / 3
        let right = w.zone(base, "Right", nodes: moved + [onDiagonal], cells: 1, single: true)
        let triangles = cubeQuads.flatMap { q in [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] } + [[0, 6, 8], [1, 1, 2]]
        w.section(right, "Boundary", type: 5, range: 1...14, connectivity: triangles.flatMap { ids($0) })
        H5Gclose(right); H5Gclose(base)
        return url
    }()

    @Test func twoZonesAreGroupedByZone() throws {
        let model = try CGNSReader.read(Self.twoZonesFile)
        #expect(model.assemblies.map(\.name) == ["Left", "Right"])
        #expect(model.parts.map(\.name) == ["Wall", "Boundary", "Boundary"])
        #expect(model.parts.map(\.assembly) == [0, 0, 1])
        #expect(model.parts.map(\.triangleCount) == [2, 10, 12]) // Right's two bad triangles are dropped
        #expect(model.volumeInfo == VolumeMeshInfo(formatName: "CGNS", nodeCount: 17, cellCount: 2, boundaryFaceCount: 18))
        #expect(model.fileBounds == BoundingBox(min: .zero, max: SIMD3(3, 1, 1)))
    }

    @Test func flatWithinPrecision() {
        let a = SIMD3<Double>(2, 0, 0), b = SIMD3<Double>(3, 1, 1)
        let third = SIMD3<Double>(SIMD3<Float>(a + (b - a) / 3)) // rounded to Float32: not exactly on the line
        #expect(simd_length(simd_cross(b - a, third - a)) > 0)
        #expect(CGNSSurface.isFlat(a, b, third, Double(Float.ulpOfOne) * 8))
        #expect(!CGNSSurface.isFlat(a, b, SIMD3(2.3, 0.4, 0.3), Double(Float.ulpOfOne) * 8))
    }

    // MARK: - What isn't supported, and broken files

    @Test func structuredZonesAreNamed() throws {
        let url = Self.directory.appending(path: "structured.cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let zone = w.node(base, "Block", "Zone_t", .i4([3, 3, 3, 2, 2, 2, 0, 0, 0], shape: [3, 3]), close: false)
        w.node(zone, "ZoneType", "ZoneType_t", .c1("Structured"))
        H5Gclose(zone); H5Gclose(base); w.close()
        #expect(throws: MeshReadError.structuredCGNS) { try CGNSReader.read(url) }
    }

    @Test func adfFilesAreNamed() throws {
        let url = Self.directory.appending(path: "old.cgns")
        try (Data("@(#)ADF Database Version A02011>".utf8) + Data(count: 2000)).write(to: url)
        #expect(throws: MeshReadError.oldCGNSFormat) { try CGNSReader.read(url) }
        #expect(MeshReadError.oldCGNSFormat.localizedDescription.contains("ADF"))
    }

    @Test func notACGNSFile() throws {
        let url = Self.directory.appending(path: "text.cgns")
        try Data("hello".utf8).write(to: url)
        #expect(throws: MeshReadError.self) { try CGNSReader.read(url) }
        let empty = Self.directory.appending(path: "empty.cgns")
        let w = CGNSTestWriter(url: empty)
        w.close()
        #expect(throws: MeshReadError.self) { try CGNSReader.read(empty) }
    }

    /// A zone with only volume cells: the boundary would have to be extracted from them (later, with the Section tool).
    @Test func volumeCellsOnly() throws {
        let url = Self.directory.appending(path: "cells-only.cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let zone = w.zone(base, "Box", nodes: Self.cube, cells: 1)
        w.section(zone, "Cells", type: 17, range: 1...1, connectivity: Self.ids(Array(0..<8)))
        H5Gclose(zone); H5Gclose(base); w.close()
        #expect(throws: MeshReadError.noBoundaryFaces) { try CGNSReader.read(url) }
    }

    @Test func brokenSections() throws {
        func file(_ name: String, type: Int32, connectivity: [Int32]) -> URL {
            let url = Self.directory.appending(path: name)
            let w = CGNSTestWriter(url: url)
            let base = w.base()
            let zone = w.zone(base, "Box", nodes: Self.cube, cells: 0)
            w.section(zone, "Skin", type: type, range: 1...2, connectivity: connectivity)
            H5Gclose(zone); H5Gclose(base); w.close()
            return url
        }
        #expect(throws: MeshReadError.vertexIndexOutOfRange(index: 99, vertexCount: 8)) {
            try CGNSReader.read(file("bad-node.cgns", type: 5, connectivity: [1, 2, 3, 1, 3, 99]))
        }
        #expect(throws: MeshReadError.self) { // unknown type code 77 in a MIXED section
            try CGNSReader.read(file("bad-mixed.cgns", type: 20, connectivity: [5, 1, 2, 3, 77, 1, 2, 3]))
        }
        #expect(throws: MeshReadError.self) { // a TRI_3 section with too few values
            try CGNSReader.read(file("short.cgns", type: 5, connectivity: [1, 2, 3, 1]))
        }
    }
}
