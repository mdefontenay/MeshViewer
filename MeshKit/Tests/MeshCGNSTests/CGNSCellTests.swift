@preconcurrency import CHDF5
import Foundation
import MeshCore
import MeshTestSupport
import Testing
@testable import MeshCGNS

private func ids(_ nodes: [Int]) -> [Int32] { CGNSReaderTests.ids(nodes) }

/// The volume cells of CGNS files, read on first use: fixed-type sections, MIXED, NFACE_n polyhedra, several zones.
@Suite(.serialized) // HDF5 has one lock
struct CGNSCellTests {
    static let directory = CGNSReaderTests.directory

    /// The fixture's nodes and, after them, the 6 mid-edge nodes of a TETRA_10 on the tetrahedron.
    static let nodes: [SIMD3<Double>] = {
        var nodes = CellFixtures.nodes
        let t = CellFixtures.tetrahedron.corners
        for (a, b) in [(0, 1), (1, 2), (2, 0), (0, 3), (1, 3), (2, 3)] { nodes.append((nodes[t[a]] + nodes[t[b]]) / 2) }
        return nodes
    }()

    /// The tetrahedron's bottom: the boundary face every file has (a file needs one to open).
    static func floor(_ w: CGNSTestWriter, _ zone: hid_t, at element: Int) {
        w.section(zone, "Floor", type: 5, range: element...element, connectivity: ids([0, 2, 1]))
    }

    @Test(arguments: [false, true])
    func fixedTypeSections(compressed: Bool) throws {
        let url = Self.directory.appending(path: "cells-fixed-\(compressed).cgns")
        let w = CGNSTestWriter(url: url, compressed: compressed)
        let base = w.base()
        let zone = w.zone(base, "Block", nodes: Self.nodes, cells: 6)
        w.section(zone, "Tetra", type: 10, range: 1...1, connectivity: ids(CellFixtures.tetrahedron.corners))
        w.section(zone, "Pyra", type: 12, range: 2...2, connectivity: ids(CellFixtures.pyramid.corners))
        w.section(zone, "Penta", type: 14, range: 3...3, connectivity: ids(CellFixtures.prism.corners))
        w.section(zone, "Hexa", type: 17, range: 4...5,
                  connectivity: ids(CellFixtures.hexahedron.corners + CellFixtures.secondHexahedron.corners))
        w.section(zone, "Tetra10", type: 11, range: 6...6, connectivity: ids(CellFixtures.tetrahedron.corners + Array(35..<41)))
        Self.floor(w, zone, at: 7)
        H5Gclose(zone); H5Gclose(base); w.close()

        let model = try CGNSReader.read(url)
        let loader = try #require(model.volumeCells)
        #expect(loader.loaded == nil)
        let cells = try loader.cells()
        CellFixtures.check(cells, origin: model.origin, expected: [CellFixtures.tetrahedron, CellFixtures.pyramid, CellFixtures.prism,
                                                                   CellFixtures.hexahedron, CellFixtures.secondHexahedron, CellFixtures.tetrahedron])
        #expect(cells.typeCounts == [2, 1, 1, 2, 0])
        #expect(cells.zoneNames == ["Block"])
        #expect(cells.runs == [CellRun(first: 0, count: 6, zone: 0)])
        #expect(cells.nodeCount == Self.nodes.count)
    }

    /// Every type in one MIXED section, with a face among them (skipped), and the offsets as
    /// written by the CGNS library, missing, or wrong (type codes: Lessons §2).
    @Test(arguments: CGNSReaderTests.Offsets.allCases)
    func mixedSection(offsets: CGNSReaderTests.Offsets) throws {
        let url = Self.directory.appending(path: "cells-mixed-\(offsets).cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let zone = w.zone(base, "Block", nodes: Self.nodes, cells: 5)
        let elements: [(Int32, [Int])] = [
            (10, CellFixtures.tetrahedron.corners), (12, CellFixtures.pyramid.corners), (5, [0, 1, 3]),
            (14, CellFixtures.prism.corners), (17, CellFixtures.hexahedron.corners),
            (11, CellFixtures.tetrahedron.corners + Array(35..<41)),
        ]
        var connectivity: [Int32] = [], starts: [Int32] = [0]
        for (type, nodes) in elements {
            connectivity += [type] + ids(nodes)
            starts.append(Int32(connectivity.count))
        }
        let written: [Int32]? = switch offsets {
        case .none: nil
        case .correct: starts
        case .typeCodes: [Int32](repeating: 7, count: starts.count)
        }
        w.section(zone, "Mixed", type: 20, range: 1...6, connectivity: connectivity, offsets: written)
        Self.floor(w, zone, at: 7)
        H5Gclose(zone); H5Gclose(base); w.close()

        let model = try CGNSReader.read(url)
        let cells = try #require(model.volumeCells).cells()
        CellFixtures.check(cells, origin: model.origin, expected: [CellFixtures.tetrahedron, CellFixtures.pyramid, CellFixtures.prism,
                                                                   CellFixtures.hexahedron, CellFixtures.tetrahedron])
    }

    /// NFACE_n cells on NGON_n faces: the polyhedron and a hexahedron given as faces (some stored
    /// inward, with a negative number); CGNS 4 offsets or CGNS 3 inline counts.
    @Test(arguments: [false, true])
    func polyhedra(cgns3: Bool) throws {
        let url = Self.directory.appending(path: "cells-nface-\(cgns3).cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let zone = w.zone(base, "Block", nodes: Self.nodes, cells: 2)
        let cellFaces = [CellFixtures.faces(of: CellFixtures.polyhedron), CellFixtures.faces(of: CellFixtures.hexahedron)]
        var faces: [[Int]] = [], cells: [[Int32]] = [[], []]
        for (c, list) in cellFaces.enumerated() {
            for (f, face) in list.enumerated() {
                let inward = f % 2 == 1 // every other face stored the other way round
                faces.append(inward ? face.reversed() : face)
                cells[c].append(Int32(faces.count) * (inward ? -1 : 1))
            }
        }
        var connectivity: [Int32] = [], starts: [Int32] = [0]
        for face in faces {
            if cgns3 { connectivity.append(Int32(face.count)) }
            connectivity += ids(face)
            starts.append(Int32(connectivity.count))
        }
        let faceRange = 1...faces.count
        w.section(zone, "Faces", type: 22, range: faceRange, connectivity: connectivity, offsets: cgns3 ? nil : starts)
        let cellRange = (faces.count + 1)...(faces.count + 2)
        if cgns3 {
            w.section(zone, "Cells", type: 23, range: cellRange,
                      connectivity: [Int32(cells[0].count)] + cells[0] + [Int32(cells[1].count)] + cells[1])
        } else {
            w.section(zone, "Cells", type: 23, range: cellRange, connectivity: cells[0] + cells[1],
                      offsets: [0, Int32(cells[0].count), Int32(cells[0].count + cells[1].count)])
        }
        H5Gclose(zone); H5Gclose(base); w.close()

        let model = try CGNSReader.read(url)
        let cellsRead = try #require(model.volumeCells).cells()
        let hexAsFaces = CellFixtures.Cell(type: .polyhedron, corners: CellFixtures.hexahedron.corners,
                                           faces: cellFaces[1], volume: 1)
        CellFixtures.check(cellsRead, origin: model.origin, expected: [CellFixtures.polyhedron, hexAsFaces])
        #expect(cellsRead.typeCounts == [0, 0, 0, 0, 2])
        #expect(cellsRead.polyhedronFaces?.count == 13)
    }

    /// Two zones, each with its own node numbers: cells and nodes one zone after the other.
    @Test func twoZones() throws {
        let url = Self.directory.appending(path: "cells-zones.cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let first = w.zone(base, "Left", nodes: Self.nodes, cells: 2)
        w.section(first, "Tetra", type: 10, range: 1...1, connectivity: ids(CellFixtures.tetrahedron.corners))
        w.section(first, "Pyra", type: 12, range: 2...2, connectivity: ids(CellFixtures.pyramid.corners))
        Self.floor(w, first, at: 3)
        H5Gclose(first)
        // The second zone: only the hexahedron's 8 nodes, numbered 1…8.
        let hexNodes = CellFixtures.hexahedron.corners.map { CellFixtures.nodes[$0] }
        let second = w.zone(base, "Right", nodes: hexNodes, cells: 1)
        w.section(second, "Hexa", type: 17, range: 1...1, connectivity: ids(Array(0..<8)))
        w.section(second, "Bottom", type: 7, range: 2...2, connectivity: ids([0, 3, 2, 1]))
        H5Gclose(second); H5Gclose(base); w.close()

        let model = try CGNSReader.read(url)
        let cells = try #require(model.volumeCells).cells()
        CellFixtures.check(cells, origin: model.origin, expected: [CellFixtures.tetrahedron, CellFixtures.pyramid, CellFixtures.hexahedron])
        #expect(cells.zoneNames == ["Left", "Right"])
        #expect(cells.runs == [CellRun(first: 0, count: 2, zone: 0), CellRun(first: 2, count: 1, zone: 1)])
        #expect(cells.nodeCount == Self.nodes.count + 8)
        #expect(Array(cells.entries(of: 2)) == (0..<8).map { UInt32(Self.nodes.count + $0) })
    }

    @Test func nodeOutsideItsZoneIsReported() throws {
        let url = Self.directory.appending(path: "cells-bad-node.cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base()
        let zone = w.zone(base, "Block", nodes: Self.nodes, cells: 1)
        w.section(zone, "Tetra", type: 10, range: 1...1, connectivity: [1, 2, 3, 999])
        Self.floor(w, zone, at: 2)
        H5Gclose(zone); H5Gclose(base); w.close()
        let model = try CGNSReader.read(url)
        #expect(throws: MeshReadError.invalidCells) { try model.volumeCells?.cells() }
    }

    @Test func surfaceFileHasNoCells() throws {
        let url = Self.directory.appending(path: "cells-surface.cgns")
        let w = CGNSTestWriter(url: url)
        let base = w.base(cellDimension: 2)
        let zone = w.zone(base, "Skin", nodes: Self.nodes, cells: 1)
        w.section(zone, "Tri", type: 5, range: 1...1, connectivity: ids([0, 2, 1]))
        H5Gclose(zone); H5Gclose(base); w.close()
        #expect(try CGNSReader.read(url).volumeCells == nil)
    }

    /// The real files in TestFiles/: open (as before), then the first read of the cells.
    @Test(.speed) func oneraM6Full() throws {
        let url = CGNSFileMeasurements.folder.appending(path: "onera_m6_full.cgns")
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/onera_m6_full.cgns is missing: not measured.")
            return
        }
        let (model, cells) = try CellMeasurement.measure("onera_m6_full.cgns") { try CGNSReader.read(url) }
        #expect(cells.cellCount == model.volumeInfo?.cellCount)
        #expect(cells.nodeCount == model.volumeInfo?.nodeCount)
        #expect(cells.typeCounts[4] == 0)
    }

    /// A surface mesh whose base says 3D: its "cells" are its faces, so it has no volume cells.
    @Test func oneraM6() throws {
        let url = CGNSFileMeasurements.folder.appending(path: "onera_m6.cgns")
        guard FileManager.default.fileExists(atPath: url.path) else {
            Issue.record("TestFiles/onera_m6.cgns is missing: not tested.")
            return
        }
        #expect(try CGNSReader.read(url).volumeCells == nil)
    }
}
