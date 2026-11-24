import MeshCore
import Metal

/// What the viewport draws. Changing any of it only changes uniforms or which passes run:
/// the next frame shows it, nothing is rebuilt.
public struct DisplayOptions: Sendable, Equatable {
    public var faces = true
    public var meshEdges = false
    public var featureEdges = false
    /// Line widths, points: the most they get, while the model is large on screen (`fullWidthModelSize`).
    public var meshEdgeWidth = DisplayOptions.defaultMeshEdgeWidth
    public var featureEdgeWidth = DisplayOptions.defaultFeatureEdgeWidth
    /// The model's size on screen (its visible parts' diagonal, points) from which edges have their
    /// full width; smaller, they thin out with it, down to a pixel (0: always full width).
    public var fullWidthModelSize = DisplayOptions.defaultFullWidthModelSize
    /// Whether edges hide while the camera moves, back `MeshRenderer.edgesDelay` after it stops.
    public var meshEdgesWhileMoving = EdgeHiding.automatic
    public var featureEdgesWhileMoving = EdgeHiding.automatic
    /// Axis, grid, bounding box, origin, axis indicator (none unless the window asks).
    public var helpers: SceneHelperSet = []

    public init(faces: Bool = true, meshEdges: Bool = false, featureEdges: Bool = false,
                meshEdgeWidth: Double = DisplayOptions.defaultMeshEdgeWidth,
                featureEdgeWidth: Double = DisplayOptions.defaultFeatureEdgeWidth,
                meshEdgesWhileMoving: EdgeHiding = .automatic, featureEdgesWhileMoving: EdgeHiding = .automatic) {
        self.faces = faces
        self.meshEdges = meshEdges
        self.featureEdges = featureEdges
        self.meshEdgeWidth = meshEdgeWidth
        self.featureEdgeWidth = featureEdgeWidth
        self.meshEdgesWhileMoving = meshEdgesWhileMoving
        self.featureEdgesWhileMoving = featureEdgesWhileMoving
    }

    /// Thin dark lines, as in the Python app (Lessons §4).
    public static let defaultMeshEdgeWidth = 0.5
    public static let defaultFeatureEdgeWidth = 1.0
    public static let defaultFullWidthModelSize = 500.0
    /// How dark edges drawn on faces are: 0 the face's color, 1 black.
    static let meshEdgeDarkness: Float = 0.75
    static let featureEdgeDarkness: Float = 0.92
    /// Width of a model's lines (DXF lines, 2D mesh boundaries), points.
    public static let lineWidth = 1.5

    /// Auto hides edges while moving from these sizes on (drawn triangles, drawn feature edges),
    /// measured at full Retina size (Lessons §4): from 1 M triangles frames can miss 60 Hz; feature
    /// edges cost ~10 ms per million, so from 300 k they take a fifth of a 60 Hz frame.
    public static let autoHideMeshEdgeTriangles = 1_000_000
    public static let autoHideFeatureEdges = 300_000

    /// Edge half width in pixels: `width` points while the model is `fullWidthModelSize` or more on
    /// screen, proportionally thinner below, never under one pixel (or `width`, if thinner).
    func edgeHalfWidth(_ width: Double, modelSize: Double, pixelsPerPoint: Double) -> Float {
        let full = width * 0.5 * pixelsPerPoint
        guard fullWidthModelSize > 0 else { return Float(full) }
        return Float(max(full * min(modelSize / fullWidthModelSize, 1), min(full, 0.5)))
    }
}

/// Whether a kind of edge hides while the camera moves.
public enum EdgeHiding: String, Sendable, CaseIterable {
    /// Only on models big enough to slow the frames (`DisplayOptions.autoHide…`).
    case automatic
    case always
    case never

    func hides(count: Int, threshold: Int) -> Bool {
        switch self {
        case .automatic: count >= threshold
        case .always: true
        case .never: false
        }
    }
}

/// A model's feature edges as Metal buffers (wrapping the arrays, no copy).
final class FeatureEdgeBuffers {
    let edges: FeatureEdges
    let nodes: any MTLBuffer
    let parts: any MTLBuffer

    init?(_ edges: FeatureEdges, context: RenderContext) {
        guard let nodes = context.buffer(wrapping: edges.nodes, label: "Feature edge nodes"),
              let parts = context.buffer(wrapping: edges.parts, label: "Feature edge parts")
        else { return nil }
        self.edges = edges
        self.nodes = nodes
        self.parts = parts
    }
}

extension RenderContext {
    /// An `MTLBuffer` on a `SharedArray`'s own memory (DESIGN.md §2.1): no copy.
    func buffer<T>(wrapping array: SharedArray<T>, label: String) -> (any MTLBuffer)? {
        let buffer = device.makeBuffer(bytesNoCopy: array.rawPointer, length: array.byteCapacity,
                                       options: .storageModeShared, deallocator: nil)
        buffer?.label = label
        return buffer
    }
}

extension MeshRenderer {
    /// Feature edges computed (in the background) for the current mesh's model.
    public func setFeatureEdges(_ edges: FeatureEdges, for model: MeshModel) {
        guard mesh?.model === model, let buffers = FeatureEdgeBuffers(edges, context: context) else { return }
        featureEdges = buffers
        updatePartTable()
        if display.featureEdges { drawNowIfPossible() }
    }

    /// Whether the feature edges are ready to draw (a CAD model's face borders always are).
    public var hasFeatureEdges: Bool { featureEdges != nil || mesh?.model.cad != nil }

    /// Which edges are drawn: while moving, those the options hide are left out, unless that
    /// would leave nothing on screen (faces off), then feature edges stay (or mesh edges).
    func edgesShown(moving: Bool) -> (mesh: Bool, feature: Bool) {
        let mesh = display.meshEdges, feature = display.featureEdges && hasFeatureEdges
        guard moving else { return (mesh, feature) }
        let meshStays = mesh && !display.meshEdgesWhileMoving.hides(
            count: drawnTriangles, threshold: DisplayOptions.autoHideMeshEdgeTriangles)
        let featureStays = feature && !display.featureEdgesWhileMoving.hides(
            count: drawnFeatureEdges, threshold: DisplayOptions.autoHideFeatureEdges)
        if !display.faces && !meshStays && !featureStays { return (mesh && !feature, feature) }
        return (meshStays, featureStays)
    }

    var meshEdgesVisible: Bool { edgesShown(moving: isMoving).mesh }

    /// The visible parts' diagonal on screen, in points (at the target's depth in perspective).
    func modelSizeOnScreen(_ geometry: ViewportGeometry) -> Double {
        visibleDiagonal / (2 * camera.halfHeight) * geometry.visibleHeight
    }
}
