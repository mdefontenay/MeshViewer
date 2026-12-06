import simd

/// What hovering highlights and a click selects in the 3D view (DESIGN.md §8.5).
public enum SelectionMode: String, CaseIterable, Sendable {
    /// A whole part.
    case part
    /// A face as the file stores it (triangle, quad or polygon). Volume meshes: their boundary
    /// faces, and on the Section tool's cut, the volume cell.
    case cell
    /// Meshes: a region of a part bounded by feature edges. CAD: a face of the file.
    case featureFace
    /// Meshes: a chain of feature edges between feature nodes. CAD: an edge of the file.
    /// Drawings: a straight line (its segments in a row).
    case featureEdge
    /// Meshes: a node where feature edges end, meet or turn. CAD: a vertex. Drawings: a line's end, or where two lines cross.
    case featureNode
    /// A triangle as drawn.
    case meshFace
    /// An edge of a cell (not the cuts inside quads and polygons).
    case meshEdge
    case meshNode

    /// The modes a model offers: STEP has only display triangles (no cells, no mesh elements);
    /// a drawing has its lines and their ends (no sidebar, so no parts), or layers if it has no lines.
    public static func available(for model: MeshModel) -> [SelectionMode] {
        if model.cad != nil { return [.part, .featureFace, .featureEdge, .featureNode] }
        if model.isLinesOnly { return [.part, .featureEdge, .featureNode] }
        if model.isDrawing { return model.lines != nil ? [.featureEdge, .featureNode] : [.part] }
        return allCases
    }

    /// How far (points) a node is picked from the pointer: the same as Measure's snapping.
    public static let nodeReach = 28.0

    /// Picked within this distance of the pointer (points) rather than right under it (Lessons §6).
    public var tolerance: Double {
        switch self {
        case .featureEdge, .meshEdge: 10
        case .featureNode, .meshNode: Self.nodeReach
        default: 0
        }
    }

    /// Needs `FeatureTopology` on a mesh (built in the background on first use).
    public var needsFeatureTopology: Bool {
        self == .featureFace || self == .featureEdge || self == .featureNode
    }
}

/// One selected or hovered item. Parts and nodes are model numbers; ranges are consecutive
/// triangles or segments, so drawing and measuring them never searches the model.
public enum MeshElement: Hashable, Sendable {
    case part(Int)
    /// A face as the file stores it: its triangles.
    case cell(part: Int, triangles: Range<Int>)
    case meshFace(part: Int, triangle: Int)
    /// Nodes in increasing order.
    case meshEdge(part: Int, a: UInt32, b: UInt32)
    case meshNode(part: Int, node: UInt32)
    /// Meshes: a `FeatureTopology` face. CAD: the file's face, in that part's copy of its shape.
    case featureFace(part: Int, face: Int)
    /// Meshes: a `FeatureTopology` chain.
    case featureEdge(part: Int, chain: Int)
    /// CAD: an edge of the file, its border segments.
    case cadEdge(part: Int, segments: Range<Int>)
    /// Drawings: a straight line, its segments in a row.
    case line(part: Int, segments: Range<Int>)
    /// Drawings: where two lines cross, not at an end of either. In the model's coordinates
    /// (relative to its center, like `positions`).
    case lineCrossing(part: Int, at: SIMD3<Double>)
    case featureNode(part: Int, node: UInt32)
    /// A volume cell, picked on the Section tool's cut (`VolumeCells` number). It has no part: −1.
    case volumeCell(Int)

    public var part: Int {
        switch self {
        case .part(let p): p
        case .volumeCell: -1
        case .cell(let p, _), .meshFace(let p, _), .meshEdge(let p, _, _), .meshNode(let p, _),
             .featureFace(let p, _), .featureEdge(let p, _), .cadEdge(let p, _), .line(let p, _),
             .lineCrossing(let p, _), .featureNode(let p, _): p
        }
    }
}
