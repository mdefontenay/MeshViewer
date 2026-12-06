import Foundation
import MeshCore
import simd
import Testing

/// One cell of every type, side by side, for the cell readers' tests: each format's test writes
/// them in its own way, and `check` compares what was read by shape (faces as sets of positions)
/// and volume, whatever corner the reader starts from.
public enum CellFixtures {
    public struct Cell: Sendable {
        public let type: CellType
        /// Node numbers (zero-based) in the CGNS order; for the polyhedron, its nodes.
        public let corners: [Int]
        /// Polyhedron only: its faces, outward.
        public let faces: [[Int]]
        public let volume: Double

        public init(type: CellType, corners: [Int], faces: [[Int]], volume: Double) {
            self.type = type
            self.corners = corners
            self.faces = faces
            self.volume = volume
        }
    }

    /// Faces of each fixed type, outward (right-hand normal out of the cell), as corner indices (CGNS SIDS).
    public static let outwardFaces: [[[Int]]] = [
        [[0, 2, 1], [0, 1, 3], [1, 2, 3], [2, 0, 3]],
        [[0, 3, 2, 1], [0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]],
        [[0, 2, 1], [3, 4, 5], [0, 1, 4, 3], [1, 2, 5, 4], [2, 0, 3, 5]],
        [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]],
    ]

    public static let nodes: [SIMD3<Double>] = {
        var p: [SIMD3<Double>] = [[0, 0, 0], [1, 0, 0], [0, 1, 0], [0, 0, 1]]           // tet 0–3
        p += [[2, 0, 0], [3, 0, 0], [3, 1, 0], [2, 1, 0], [2.5, 0.5, 1]]               // pyramid 4–8
        p += [[4, 0, 0], [5, 0, 0], [4, 1, 0], [4, 0, 1], [5, 0, 1], [4, 1, 1]]         // prism 9–14
        p += [[6, 0, 0], [7, 0, 0], [7, 1, 0], [6, 1, 0], [6, 0, 1], [7, 0, 1], [7, 1, 1], [6, 1, 1]] // hex 15–22
        p += [[8, 0, 0], [8, 1, 0], [8, 0, 1], [8, 1, 1]]                               // second hex 23–26
        p += [[10, 0, 0], [11, 0, 0], [11, 1, 0], [10, 1, 0], [10, 0, 1], [11, 0, 1], [11, 1, 1], [10, 1, 1]] // polyhedron 27–34
        return p
    }()

    public static let tetrahedron = Cell(type: .tetrahedron, corners: [0, 1, 2, 3], faces: [], volume: 1.0 / 6)
    public static let pyramid = Cell(type: .pyramid, corners: [4, 5, 6, 7, 8], faces: [], volume: 1.0 / 3)
    public static let prism = Cell(type: .prism, corners: [9, 10, 11, 12, 13, 14], faces: [], volume: 0.5)
    public static let hexahedron = Cell(type: .hexahedron, corners: Array(15...22), faces: [], volume: 1)
    /// Shares the first hexahedron's +x face (an interior face).
    public static let secondHexahedron = Cell(type: .hexahedron, corners: [16, 23, 24, 17, 20, 25, 26, 21], faces: [], volume: 1)
    /// A box whose top is split in two triangles: 7 faces, so no fixed type.
    public static let polyhedron = Cell(
        type: .polyhedron, corners: Array(27...34),
        faces: [[27, 30, 29, 28], [27, 28, 32, 31], [28, 29, 33, 32], [29, 30, 34, 33], [30, 27, 31, 34], [31, 32, 33], [31, 33, 34]],
        volume: 1)

    /// The four fixed types, in reader order (tetrahedra, pyramids, prisms, hexahedra).
    public static let fixed = [tetrahedron, pyramid, prism, hexahedron]

    /// A cell's faces, outward, as node numbers.
    public static func faces(of cell: Cell) -> [[Int]] {
        if cell.type == .polyhedron { return cell.faces }
        return outwardFaces[Int(cell.type.rawValue)].map { $0.map { cell.corners[$0] } }
    }

    /// The cells as a reader would give them (positions relative to `origin`), for the cut's tests.
    public static func volumeCells(_ list: [Cell], origin: SIMD3<Double> = .zero) -> VolumeCells {
        let positions = SharedArray<Float>(nodes.flatMap { p in (0..<3).map { Float(p[$0] - origin[$0]) } })
        var types: [UInt8] = [], offsets: [UInt32] = [0], entries: [UInt32] = []
        var faceOffsets: [UInt32] = [0], faceNodes: [UInt32] = []
        for cell in list {
            types.append(cell.type.rawValue)
            if cell.type == .polyhedron {
                for face in cell.faces {
                    entries.append(UInt32(faceOffsets.count - 1))
                    faceNodes += face.map { UInt32($0) }
                    faceOffsets.append(UInt32(faceNodes.count))
                }
            } else {
                entries += cell.corners.map { UInt32($0) }
            }
            offsets.append(UInt32(entries.count))
        }
        var counts = [Int](repeating: 0, count: 5)
        for t in types { counts[Int(t)] += 1 }
        let faces = faceNodes.isEmpty ? nil : PolyhedronFaces(offsets: SharedArray(faceOffsets), nodes: SharedArray(faceNodes))
        return VolumeCells(positions: positions, types: SharedArray(types), offsets: SharedArray(offsets),
                           nodes: SharedArray(entries), polyhedronFaces: faces, zoneNames: ["cells"],
                           runs: [CellRun(first: 0, count: list.count, zone: 0)], typeCounts: counts)
    }

    // MARK: - Checks

    private static func key(_ p: SIMD3<Double>) -> SIMD3<Int> { SIMD3<Int>((p * 1000).rounded(.toNearestOrAwayFromZero)) }

    /// Checks `cells` against `expected`, in order: same type, same faces, same volume (so the
    /// corners are in a right order and the cell isn't inside out).
    public static func check(_ cells: VolumeCells, origin: SIMD3<Double>, expected: [Cell], nodes: [SIMD3<Double>] = nodes,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(cells.cellCount == expected.count, sourceLocation: sourceLocation)
        func position(_ node: UInt32) -> SIMD3<Double> { origin + SIMD3<Double>(cells.position(ofNode: Int(node))) }
        for (c, cell) in expected.enumerated() where c < cells.cellCount {
            let type = cells.type(of: c)
            #expect(type == cell.type, "cell \(c)", sourceLocation: sourceLocation)
            guard type == cell.type else { continue }
            let read: [[SIMD3<Double>]]
            let entries = Array(cells.entries(of: c))
            if type == .polyhedron {
                guard let faces = cells.polyhedronFaces else {
                    Issue.record("no polyhedron faces", sourceLocation: sourceLocation)
                    continue
                }
                read = entries.map { entry in
                    let face = Array(faces.nodes(of: Int(entry & ~PolyhedronFaces.reversed))).map(position)
                    return entry & PolyhedronFaces.reversed != 0 ? face.reversed() : face
                }
            } else {
                read = outwardFaces[Int(type.rawValue)].map { $0.map { position(entries[$0]) } }
            }
            let want = faces(of: cell).map { $0.map { nodes[$0] } }
            #expect(Set(read.map { Set($0.map(key)) }) == Set(want.map { Set($0.map(key)) }), "faces of cell \(c)", sourceLocation: sourceLocation)
            #expect(abs(volume(read) - cell.volume) < 1e-5, "volume of cell \(c): \(volume(read))", sourceLocation: sourceLocation)
        }
    }

    /// The volume inside outward faces (each fanned from its first corner).
    public static func volume(_ faces: [[SIMD3<Double>]]) -> Double {
        let reference = faces.first?.first ?? .zero
        var sum = 0.0
        for face in faces where face.count >= 3 {
            for i in 1..<(face.count - 1) {
                sum += simd_dot(face[0] - reference, simd_cross(face[i] - reference, face[i + 1] - reference))
            }
        }
        return sum / 6
    }
}
