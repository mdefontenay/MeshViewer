import simd

/// An axis-aligned box in Double (file coordinates or model-relative coordinates).
public struct BoundingBox: Sendable, Equatable {
    public var min: SIMD3<Double>
    public var max: SIMD3<Double>

    public init(min: SIMD3<Double>, max: SIMD3<Double>) {
        self.min = min
        self.max = max
    }

    /// The empty box: grows from the first point added.
    public static let empty = BoundingBox(min: SIMD3(repeating: .infinity), max: SIMD3(repeating: -.infinity))

    public var isEmpty: Bool { any(min .> max) }
    public var center: SIMD3<Double> { (min + max) / 2 }
    public var size: SIMD3<Double> { isEmpty ? .zero : max - min }
    /// Radius of the sphere around the box.
    public var radius: Double { simd_length(size) / 2 }

    public mutating func formUnion(_ point: SIMD3<Double>) {
        min = simd_min(min, point)
        max = simd_max(max, point)
    }

    public mutating func formUnion(_ other: BoundingBox) {
        min = simd_min(min, other.min)
        max = simd_max(max, other.max)
    }
}

/// A level of the file's own structure: a STEP assembly, an OBJ object that holds groups.
/// The parts list shows it as a row with its parts and sub-assemblies inside.
public struct PartAssembly: Sendable, Equatable {
    public let name: String
    /// The assembly it's in; nil at the top.
    public let parent: Int?

    public init(name: String, parent: Int?) {
        self.name = name
        self.parent = parent
    }
}

/// What a volume mesh file holds beyond the surface that's drawn, known from its header.
public struct VolumeMeshInfo: Sendable, Equatable {
    /// "UGRID" or "CGNS", shown as "UGRID mesh".
    public let formatName: String
    /// The file's nodes (all of them, not only the boundary's).
    public let nodeCount: Int
    public let cellCount: Int
    /// Boundary faces as the file stores them (a quad is one face, drawn as two triangles).
    public let boundaryFaceCount: Int
    /// Time steps in the file or case (Tecplot zones repeated over time, a case's steps).
    public let timeStepCount: Int
    /// The one shown: Tecplot's first, a case's last.
    public let shownTimeStep: Int

    public init(formatName: String, nodeCount: Int, cellCount: Int, boundaryFaceCount: Int, timeStepCount: Int = 1,
                shownTimeStep: Int = 0) {
        self.formatName = formatName
        self.nodeCount = nodeCount
        self.cellCount = cellCount
        self.boundaryFaceCount = boundaryFaceCount
        self.timeStepCount = timeStepCount
        self.shownTimeStep = shownTimeStep
    }
}

/// One part of a model: an STL solid, an OBJ group or object, a whole PLY file.
public struct MeshPart: Sendable, Identifiable, Equatable {
    /// Index in the model's part table (and in the GPU part table).
    public let id: Int
    /// The name from the file (kept even if the part is renamed later, Lessons §1).
    public let name: String
    public let triangleCount: Int
    /// Faces as the file stores them: a quad or a polygon is one face, drawn as several triangles.
    public let faceCount: Int
    /// Index into `PartPalette`.
    public let colorIndex: Int
    /// Bounds relative to the model's origin.
    public let bounds: BoundingBox
    /// The assembly it's in (`MeshModel.assemblies`); nil at the top.
    public let assembly: Int?
    /// Segments drawn as lines (`MeshModel.lines`).
    public let lineCount: Int
    /// The file's own color for the part (sRGB 0–1), like a DXF layer's; nil: `PartPalette`.
    public let fileColor: SIMD3<Float>?
    /// Hidden when the file opens (a DXF layer that's off or frozen, a STEP part hidden in the CAD program).
    public let startsHidden: Bool
    /// 1 is opaque; a STEP part with a see-through color is drawn blended (Lessons §4).
    public let opacity: Float

    public init(id: Int, name: String, triangleCount: Int, faceCount: Int? = nil, colorIndex: Int, bounds: BoundingBox = .empty,
                assembly: Int? = nil, lineCount: Int = 0, fileColor: SIMD3<Float>? = nil, startsHidden: Bool = false,
                opacity: Float = 1) {
        self.id = id
        self.name = name
        self.triangleCount = triangleCount
        self.faceCount = faceCount ?? triangleCount
        self.colorIndex = colorIndex
        self.bounds = bounds
        self.assembly = assembly
        self.lineCount = lineCount
        self.fileColor = fileColor
        self.startsHidden = startsHidden
        self.opacity = opacity
    }

    /// sRGB 0–1: the file's color, else the palette's.
    public var color: SIMD3<Float> { fileColor ?? PartPalette.color(colorIndex) }
    /// The same color in linear light, for shading.
    public var linearColor: SIMD3<Float> { PartPalette.linear(color) }
}

/// Consecutive triangles of one part. Hiding a part skips its runs when drawing.
public struct TriangleRun: Sendable, Equatable {
    public var first: Int
    public var count: Int
    public var part: Int

    public init(first: Int, count: Int, part: Int) {
        self.first = first
        self.count = count
        self.part = part
    }
}

/// A triangle surface as the GPU draws it (DESIGN.md §2.2–2.4). Immutable once built, but for a
/// moving case's moving nodes and their normals, written in place between frames (`MotionGeometry`, §5.13).
///
/// - `positions`: 3 Float per node, relative to `origin` (DESIGN.md §2.3).
/// - Render vertices: `vertexNodes[v]` is the node of render vertex `v`, `normals` has 3 Float per
///   render vertex. Nodes on sharp edges have one render vertex per smooth side.
/// - `indices`: 3 render vertices per triangle, all parts in one buffer.
/// - `triangleParts`: the part of each triangle in the low 28 bits, and in the top 4 bits its
///   place in the file's face (`TriangleFlags`: cut edges, same face as the triangle before);
///   `triangleRuns`: the parts as runs, in file order.
public final class MeshModel: Sendable {
    public let origin: SIMD3<Double>
    /// Bounds relative to `origin` (so centered on zero).
    public let bounds: BoundingBox
    public let positions: SharedArray<Float>
    public let vertexNodes: SharedArray<UInt32>
    public let normals: SharedArray<Float>
    public let indices: SharedArray<UInt32>
    public let triangleParts: SharedArray<UInt32>
    public let triangleRuns: [TriangleRun]
    /// First triangle of each piece the file draws inside a part (OBJ `o` objects in a group), in
    /// increasing order; empty if there are none. A piece's border is a feature edge, whatever its angle.
    public let pieceStarts: [Int]
    public let parts: [MeshPart]
    /// The file's structure above the parts (STEP assemblies, OBJ objects); empty if flat.
    public let assemblies: [PartAssembly]
    /// CAD files: shapes drawn as placed copies, faces and their borders. Nil for meshes.
    public let cad: CADStructure?
    /// Volume meshes: the cells in the file, as its header counts them (the boundary is what's drawn). Nil otherwise.
    public let volumeInfo: VolumeMeshInfo?
    /// Volume meshes: reads the cells the first time they're asked for (the Section tool). Nil
    /// for surfaces and 2D meshes.
    public let volumeCells: VolumeCellLoader?
    /// Segments drawn as lines (DXF lines, 2D mesh boundaries); nil if there are none.
    public let lines: ModelLines?
    /// What the file says beyond its geometry (DXF units, items not drawn); nil if nothing.
    public let details: FileDetails?
    /// A CAD drawing (DXF): drawn white on black, without a parts list.
    public let isDrawing: Bool
    /// Result files (Tecplot): where each solution variable sits in the file, not read yet. Nil otherwise.
    public let fields: SolutionFields?
    /// Nastran files: grid and element IDs, parts' properties and materials (DESIGN.md §5.15). Nil otherwise.
    public let nastran: NastranData?

    public init(origin: SIMD3<Double>, bounds: BoundingBox, positions: SharedArray<Float>,
                vertexNodes: SharedArray<UInt32>, normals: SharedArray<Float>,
                indices: SharedArray<UInt32>, triangleParts: SharedArray<UInt32>,
                triangleRuns: [TriangleRun], parts: [MeshPart], assemblies: [PartAssembly] = [],
                cad: CADStructure? = nil, volumeInfo: VolumeMeshInfo? = nil, volumeCells: VolumeCellLoader? = nil,
                lines: ModelLines? = nil, details: FileDetails? = nil, isDrawing: Bool = false,
                pieceStarts: [Int] = [], fields: SolutionFields? = nil, nastran: NastranData? = nil) {
        self.origin = origin
        self.bounds = bounds
        self.positions = positions
        self.vertexNodes = vertexNodes
        self.normals = normals
        self.indices = indices
        self.triangleParts = triangleParts
        self.triangleRuns = triangleRuns
        self.pieceStarts = pieceStarts
        self.parts = parts
        self.assemblies = assemblies
        self.cad = cad
        self.volumeInfo = volumeInfo
        self.volumeCells = volumeCells
        self.lines = lines
        self.details = details
        self.isDrawing = isDrawing
        self.fields = fields
        self.nastran = nastran
    }

    /// The same model whose volume cells `read` gives, on first use, relative to `origin`.
    public func withVolumeCells(_ read: @escaping @Sendable (_ origin: SIMD3<Double>) throws -> VolumeCells) -> MeshModel {
        copy(volumeCells: VolumeCellLoader(origin: origin, read: read))
    }

    /// The same model with the file's solution variables located (`fields`).
    public func withFields(_ fields: SolutionFields?) -> MeshModel {
        copy(fields: .some(fields))
    }

    /// The same model with a Nastran file's numbering and parts' properties.
    public func withNastran(_ nastran: NastranData?) -> MeshModel {
        copy(nastran: .some(nastran))
    }

    /// The same model with what the file says beyond its geometry (its unit).
    public func withDetails(_ details: FileDetails?) -> MeshModel {
        copy(details: .some(details))
    }

    /// The same model with another origin: coordinates shown are `positions + origin`. Positions
    /// stay as they are, so nothing is rebuilt.
    public func withOrigin(_ origin: SIMD3<Double>) -> MeshModel {
        copy(origin: origin)
    }

    /// The same model at other positions (a moving mesh's step, made off the main thread for a plot),
    /// its volume cells those given.
    public func withPositions(_ positions: SharedArray<Float>, volumeCells cells: VolumeCells?) -> MeshModel {
        MeshModel(origin: origin, bounds: bounds, positions: positions, vertexNodes: vertexNodes, normals: normals,
                  indices: indices, triangleParts: triangleParts, triangleRuns: triangleRuns, parts: parts,
                  assemblies: assemblies, cad: cad, volumeInfo: volumeInfo,
                  volumeCells: cells.map { cells in VolumeCellLoader(origin: origin) { _ in cells } } ?? volumeCells,
                  lines: lines, details: details, isDrawing: isDrawing, pieceStarts: pieceStarts, fields: fields,
                  nastran: nastran)
    }

    private func copy(origin: SIMD3<Double>? = nil, volumeCells: VolumeCellLoader?? = nil, details: FileDetails?? = nil,
                      fields: SolutionFields?? = nil, nastran: NastranData?? = nil) -> MeshModel {
        MeshModel(origin: origin ?? self.origin, bounds: bounds, positions: positions, vertexNodes: vertexNodes, normals: normals,
                  indices: indices, triangleParts: triangleParts, triangleRuns: triangleRuns, parts: parts,
                  assemblies: assemblies, cad: cad, volumeInfo: volumeInfo, volumeCells: volumeCells ?? self.volumeCells,
                  lines: lines, details: details ?? self.details, isDrawing: isDrawing, pieceStarts: pieceStarts,
                  fields: fields ?? self.fields, nastran: nastran ?? self.nastran)
    }

    /// The unit the coordinates are in; nil when the file doesn't say (DESIGN.md §8.8).
    public var lengthUnit: LengthUnit? { details?.unit }
    /// The unit to show lengths in at first: the one the file was made in.
    public var madeInUnit: LengthUnit? { details?.madeIn ?? details?.unit }

    public var nodeCount: Int { positions.count / 3 }
    public var renderVertexCount: Int { vertexNodes.count }
    public var triangleCount: Int { indices.count / 3 }
    /// Faces as the file stores them (a quad is one face); CAD models: their triangles.
    public var faceCount: Int { parts.reduce(0) { $0 + $1.faceCount } }
    public var lineCount: Int { lines?.count ?? 0 }

    /// Only lines to show (a Nastran file of bars, rods, rigid elements): selected as a drawing's are
    /// (parts, lines, nodes), there being no faces or cells to pick (DESIGN.md §5.15).
    public var isLinesOnly: Bool { cad == nil && !isDrawing && triangleCount == 0 && lines != nil }

    /// Bounds in file coordinates (Double), for display and measurements.
    public var fileBounds: BoundingBox {
        BoundingBox(min: bounds.min + origin, max: bounds.max + origin)
    }

    /// The union of some parts' bounds (relative to the origin).
    public func bounds(ofParts ids: some Sequence<Int>) -> BoundingBox {
        var box = BoundingBox.empty
        for id in ids where parts.indices.contains(id) { box.formUnion(parts[id].bounds) }
        return box
    }

    /// Position of a node in file coordinates, in Double. In a CAD model, nodes belong to shapes:
    /// `part` says which placed copy.
    public func filePosition(ofNode node: Int, inPart part: Int = 0) -> SIMD3<Double> {
        let p = positions.pointer + node * 3
        let local = SIMD3(Double(p[0]), Double(p[1]), Double(p[2]))
        guard let cad else { return origin + local }
        let placed = cad.partTransforms[part] * SIMD4(local, 1)
        return origin + SIMD3(placed.x, placed.y, placed.z)
    }

    /// Triangles drawn: for a CAD model, each copy of a shape counts.
    public var drawnTriangleCount: Int {
        cad == nil ? triangleCount : parts.reduce(0) { $0 + $1.triangleCount }
    }
}
