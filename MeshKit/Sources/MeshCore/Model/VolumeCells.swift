import os
import Synchronization
import simd

/// The kind of a volume cell. Fixed types list their corners in the CGNS (and VTK, Gmsh) order:
/// the right-hand normal of the first face (1-2-3, or 1-2-3-4) points into the cell, toward the
/// other corners; a prism's and a hexahedron's top corners follow their bottom ones in the same order.
/// Higher-order cells keep their corners only.
public enum CellType: UInt8, Sendable, CaseIterable {
    case tetrahedron = 0, pyramid = 1, prism = 2, hexahedron = 3
    /// Its entries in `VolumeCells.nodes` are faces (`PolyhedronFaces`), not corners.
    case polyhedron = 4

    /// Corners of a fixed type; 0 for polyhedra.
    public var cornerCount: Int {
        switch self {
        case .tetrahedron: 4
        case .pyramid: 5
        case .prism: 6
        case .hexahedron: 8
        case .polyhedron: 0
        }
    }

    /// The fixed type with this many corners.
    public init?(corners: Int) {
        switch corners {
        case 4: self = .tetrahedron
        case 5: self = .pyramid
        case 6: self = .prism
        case 8: self = .hexahedron
        default: return nil
        }
    }
}

/// Consecutive cells of one zone (a UGRID file, a CGNS zone, a Fluent cell zone, a Gmsh volume group).
public struct CellRun: Sendable, Equatable {
    public var first: Int
    public var count: Int
    public var zone: Int

    public init(first: Int, count: Int, zone: Int) {
        self.first = first
        self.count = count
        self.zone = zone
    }
}

/// The faces of polyhedral cells (CGNS NFACE_n, Fluent polyhedra): node lists in CSR.
public final class PolyhedronFaces: Sendable {
    /// `count + 1` entries: face `f`'s nodes are `nodes[offsets[f]..<offsets[f + 1]]`.
    public let offsets: SharedArray<UInt32>
    public let nodes: SharedArray<UInt32>

    /// Set on a cell's face entry when the face's right-hand normal points into the cell.
    public static let reversed: UInt32 = 1 << 31

    public init(offsets: SharedArray<UInt32>, nodes: SharedArray<UInt32>) {
        self.offsets = offsets
        self.nodes = nodes
    }

    public var count: Int { offsets.count - 1 }

    public func nodes(of face: Int) -> UnsafeBufferPointer<UInt32> {
        let start = Int(offsets[face])
        return UnsafeBufferPointer(start: nodes.pointer + start, count: Int(offsets[face + 1]) - start)
    }
}

/// The volume cells of a mesh file, read on first use (DESIGN.md §2.2). Immutable once built.
///
/// Numbering, kept for solution fields: nodes and cells are in file order (zones one after the
/// other), so a field per node indexes `positions`, a field per cell indexes `types`.
/// - `positions`: every node of the file (not only the boundary's), 3 Float each, relative to
///   the model's origin (DESIGN.md §2.3).
/// - Cells in CSR: `types[c]`, and its entries `nodes[offsets[c]..<offsets[c + 1]]`: corners for
///   fixed types, face numbers into `polyhedronFaces` for polyhedra (with `PolyhedronFaces.reversed`).
public final class VolumeCells: Sendable {
    public let positions: SharedArray<Float>
    public let types: SharedArray<UInt8>
    public let offsets: SharedArray<UInt32>
    public let nodes: SharedArray<UInt32>
    public let polyhedronFaces: PolyhedronFaces?
    public let zoneNames: [String]
    public let runs: [CellRun]
    /// Cells of each `CellType`, by raw value.
    public let typeCounts: [Int]

    public init(positions: SharedArray<Float>, types: SharedArray<UInt8>, offsets: SharedArray<UInt32>,
                nodes: SharedArray<UInt32>, polyhedronFaces: PolyhedronFaces?, zoneNames: [String],
                runs: [CellRun], typeCounts: [Int]) {
        self.positions = positions
        self.types = types
        self.offsets = offsets
        self.nodes = nodes
        self.polyhedronFaces = polyhedronFaces
        self.zoneNames = zoneNames
        self.runs = runs
        self.typeCounts = typeCounts
    }

    /// The same cells at other positions (shared connectivity).
    public func withPositions(_ positions: SharedArray<Float>) -> VolumeCells {
        VolumeCells(positions: positions, types: types, offsets: offsets, nodes: nodes, polyhedronFaces: polyhedronFaces,
                    zoneNames: zoneNames, runs: runs, typeCounts: typeCounts)
    }

    public var cellCount: Int { types.count }
    public var nodeCount: Int { positions.count / 3 }

    public func type(of cell: Int) -> CellType { CellType(rawValue: types[cell]) ?? .polyhedron }

    /// A cell's entries: its corners, or for a polyhedron its faces.
    public func entries(of cell: Int) -> UnsafeBufferPointer<UInt32> {
        let start = Int(offsets[cell])
        return UnsafeBufferPointer(start: nodes.pointer + start, count: Int(offsets[cell + 1]) - start)
    }

    public func position(ofNode node: Int) -> SIMD3<Float> {
        let p = positions.pointer + node * 3
        return SIMD3(p[0], p[1], p[2])
    }

    /// Bytes held by the arrays.
    public var byteCount: Int {
        positions.byteCount + types.byteCount + offsets.byteCount + nodes.byteCount
            + (polyhedronFaces.map { $0.offsets.byteCount + $0.nodes.byteCount } ?? 0)
    }
}

/// Reads a model's volume cells the first time something asks for them, then keeps them
/// (DESIGN.md §5). Opening a file never reads cells; the reader keeps only what it needs to find
/// them again (the mapped file, section offsets).
public final class VolumeCellLoader: Sendable {
    private let origin: SIMD3<Double>
    private let read: @Sendable (SIMD3<Double>) throws -> VolumeCells
    private let cached = Mutex<VolumeCells?>(nil)
    /// Held while reading: a second caller waits for the first one's cells.
    private let reading = Mutex<Void>(())

    public init(origin: SIMD3<Double>, read: @escaping @Sendable (SIMD3<Double>) throws -> VolumeCells) {
        self.origin = origin
        self.read = read
    }

    /// The cells if they were read already.
    public var loaded: VolumeCells? { cached.withLock { $0 } }

    /// Reads the cells (once) on the calling thread with all cores; call it off the main actor.
    public func cells() throws -> VolumeCells {
        if let cells = loaded { return cells }
        return try reading.withLock { _ throws -> VolumeCells in
            if let cells = loaded { return cells }
            let signposter = Diagnostics.io
            let state = signposter.beginInterval("Read cells", id: signposter.makeSignpostID())
            defer { signposter.endInterval("Read cells", state) }
            let start = ContinuousClock.now
            let cells = try read(origin)
            cached.withLock { $0 = cells }
            Diagnostics.log.info("Read \(cells.cellCount) volume cells (\(cells.typeCounts.map(String.init).joined(separator: "/"), privacy: .public) tet/pyramid/prism/hex/polyhedron), \(cells.nodeCount) nodes, \(cells.byteCount / 1_000_000) MB in \((ContinuousClock.now - start) / .milliseconds(1)) ms")
            return cells
        }
    }

    /// The cells, read on a background thread the first time.
    @concurrent public func load() async throws -> VolumeCells { try cells() }
}
