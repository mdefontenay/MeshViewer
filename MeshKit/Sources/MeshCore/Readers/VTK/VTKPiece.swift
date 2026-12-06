import Foundation

/// One dataset of a VTK file, located but not read (DESIGN.md §5.14): an unstructured grid or
/// polydata piece, its points, its cells' arrays, and its point, cell and field data.
struct VTKPiece: Sendable {
    enum Kind: Sendable, Equatable {
        case unstructuredGrid
        case polyData
    }

    /// The cells of an unstructured grid.
    enum GridCells: Sendable {
        /// XML: `connectivity`, `offsets` (where each cell ends), `types`; polyhedra: `faces` and
        /// `faceoffsets` (VTK < 9.4) or the four face arrays of VTK 9.4.
        case xml(connectivity: VTKArray, offsets: VTKArray, types: VTKArray, polyhedra: Polyhedra?)
        /// Legacy before 5.1: `CELLS` (each cell's size then its points), `CELL_TYPES`.
        case legacy(cells: VTKArray, types: VTKArray)
        /// Legacy 5.1: `OFFSETS` (where each cell starts, one more than cells), `CONNECTIVITY`, `CELL_TYPES`.
        case legacyOffsets(offsets: VTKArray, connectivity: VTKArray, types: VTKArray)
    }

    enum Polyhedra: Sendable {
        /// Per cell: face count, then each face's size and points; `faceoffsets` where each cell's
        /// stream ends (−1: not a polyhedron).
        case stream(faces: VTKArray, faceOffsets: VTKArray)
        /// VTK 9.4: faces in CSR (`FaceConnectivity`, `FaceOffsets`), each polyhedron's faces in CSR
        /// (`PolyhedronToFaces`, `PolyhedronOffsets`).
        case lists(connectivity: VTKArray, offsets: VTKArray, cellFaces: VTKArray, cellOffsets: VTKArray)
    }

    /// Polydata cells of one kind (verts, lines, polys, strips).
    enum PolyCells: Sendable {
        /// XML: `connectivity` and `offsets` (where each cell ends).
        case xml(connectivity: VTKArray, offsets: VTKArray)
        /// Legacy before 5.1: each cell's size then its points.
        case legacy(VTKArray)
        /// Legacy 5.1: `OFFSETS` (starts, one more than cells) and `CONNECTIVITY`.
        case legacyOffsets(offsets: VTKArray, connectivity: VTKArray)
    }

    let kind: Kind
    let file: MappedFile
    let pointCount: Int
    let cellCount: Int
    let points: VTKArray?
    let grid: GridCells?
    /// Polydata: cells numbered verts, lines, polys, strips (so cell data follows that order).
    let verts: (count: Int, cells: PolyCells?)
    let lines: (count: Int, cells: PolyCells?)
    let polys: (count: Int, cells: PolyCells?)
    let strips: (count: Int, cells: PolyCells?)
    let pointData: [VTKArray]
    let cellData: [VTKArray]
    let fieldData: [VTKArray]

    init(kind: Kind, file: MappedFile, pointCount: Int, cellCount: Int, points: VTKArray?, grid: GridCells? = nil,
         verts: (Int, PolyCells?) = (0, nil), lines: (Int, PolyCells?) = (0, nil), polys: (Int, PolyCells?) = (0, nil),
         strips: (Int, PolyCells?) = (0, nil), pointData: [VTKArray], cellData: [VTKArray], fieldData: [VTKArray]) {
        self.kind = kind
        self.file = file
        self.pointCount = pointCount
        self.cellCount = cellCount
        self.points = points
        self.grid = grid
        self.verts = verts
        self.lines = lines
        self.polys = polys
        self.strips = strips
        self.pointData = pointData
        self.cellData = cellData
        self.fieldData = fieldData
    }

    /// The time the file gives itself (a `TIME` or `TimeValue` field-data array); nil if none.
    func time() -> Double? {
        guard let array = fieldData.first(where: { ["TIME", "TimeValue", "time"].contains($0.name) }) else { return nil }
        guard let values = try? array.doubles(), values.count >= 1 else { return nil }
        return values[0].isFinite ? values[0] : nil
    }

    /// The names a `PartNames` string array gives (Mesh Viewer's own VTU export); empty if none.
    func partNames() -> [String] {
        guard let array = fieldData.first(where: { $0.name == "PartNames" }), array.type == .uint8 || array.type == .int8,
              let bytes = try? array.values(expected: nil, { UInt8(clamping: Int($0)) }) else { return [] }
        return bytes.array.split(separator: 0, omittingEmptySubsequences: false).dropLast(bytes.array.last == 0 ? 1 : 0)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// What tells two steps' meshes apart without reading them: points, cells (and polydata's kinds).
    var signature: [Int] { [pointCount, cellCount, verts.count, lines.count, polys.count, strips.count] }

    /// The arrays a contour can show: floating point, at points or cells, with a name.
    var fieldArrays: [(array: VTKArray, atPoints: Bool)] {
        pointData.filter { $0.type.isFloat && !$0.name.isEmpty }.map { ($0, true) }
            + cellData.filter { $0.type.isFloat && !$0.name.isEmpty }.map { ($0, false) }
    }
}
