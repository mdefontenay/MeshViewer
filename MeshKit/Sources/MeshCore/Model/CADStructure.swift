import simd

/// What a CAD file (STEP) adds to a model (DESIGN.md §5.3):
///
/// - **Shapes**: geometry stored once. The model's nodes, normals and triangles are the shapes'
///   own, one after the other, each shape's positions relative to its own center.
/// - **Parts** are placed copies of shapes: repeated parts share one shape and are drawn with
///   their own transform (Lessons §3). Each part is drawn separately, so `triangleParts` and
///   `triangleRuns` aren't used for CAD models.
/// - **Faces**: each triangle knows its CAD face (Lessons §1); a face's triangles are consecutive.
/// - **Borders**: the feature edges are the file's face borders (Lessons §6), as segments
///   between nodes, each with the one or two faces it borders.
///
/// Parts, shapes and faces keep their numbers when the file is meshed again at another level.
public struct CADStructure: Sendable {
    public struct Shape: Sendable, Equatable {
        public let nodes: Range<Int>
        public let triangles: Range<Int>
        public let faces: Range<Int>
        public let borders: Range<Int>

        public init(nodes: Range<Int>, triangles: Range<Int>, faces: Range<Int>, borders: Range<Int>) {
            self.nodes = nodes
            self.triangles = triangles
            self.faces = faces
            self.borders = borders
        }
    }

    public let shapes: [Shape]
    /// Per part: the shape it's a copy of.
    public let partShapes: [Int]
    /// Per part: the shape's stored positions → the model's positions (relative to its origin).
    public let partTransforms: [simd_double4x4]
    /// Per triangle: its face.
    public let triangleFaces: SharedArray<UInt32>
    /// Per face: its triangles are `faceFirstTriangle[f] ..< faceFirstTriangle[f + 1]`.
    public let faceFirstTriangle: [Int]
    /// 2 nodes per border segment.
    public let borderNodes: SharedArray<UInt32>
    /// 2 faces per border segment; `noFace` when it borders only one.
    public let borderFaces: SharedArray<UInt32>

    public static let noFace = UInt32.max

    /// What the file holds beyond the geometry; nil when it wasn't read (previews) or isn't STEP.
    public var extras: CADExtras?

    public init(shapes: [Shape], partShapes: [Int], partTransforms: [simd_double4x4],
                triangleFaces: SharedArray<UInt32>, faceFirstTriangle: [Int],
                borderNodes: SharedArray<UInt32>, borderFaces: SharedArray<UInt32>, extras: CADExtras? = nil) {
        self.extras = extras
        self.shapes = shapes
        self.partShapes = partShapes
        self.partTransforms = partTransforms
        self.triangleFaces = triangleFaces
        self.faceFirstTriangle = faceFirstTriangle
        self.borderNodes = borderNodes
        self.borderFaces = borderFaces
    }

    public var faceCount: Int { faceFirstTriangle.count - 1 }
    public var borderCount: Int { borderNodes.count / 2 }

    public func triangles(ofFace face: Int) -> Range<Int> {
        faceFirstTriangle[face]..<faceFirstTriangle[face + 1]
    }

    /// The faces of a part (they're its shape's faces).
    public func faces(ofPart part: Int) -> Range<Int> {
        shapes[partShapes[part]].faces
    }

    /// The part's transform for the GPU.
    public func floatTransform(ofPart part: Int) -> simd_float4x4 {
        let m = partTransforms[part]
        return simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                                       SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }

    /// Triangles drawn for a part's shape: what the part shows.
    public func triangleCount(ofPart part: Int) -> Int {
        shapes[partShapes[part]].triangles.count
    }
}
