import MeshCore

/// What the viewport draws. Changing any of it only changes uniforms or which passes run:
/// the next frame shows it, nothing is rebuilt.
public struct DisplayOptions: Sendable, Equatable {
    public var faces = true
    public var meshEdges = false
    public var featureEdges = false
    /// Line widths, points: the most they get, while the model is large on screen (`fullWidthModelSize`).
    public var meshEdgeWidth = DisplayOptions.defaultMeshEdgeWidth
    public var featureEdgeWidth = DisplayOptions.defaultFeatureEdgeWidth
    /// Width of a model's lines (DXF drawing lines, and the bounding box of a drawing), points.
    public var lineWidth = DisplayOptions.defaultLineWidth
    /// Draw the model's lines (1D models can hide them; always true otherwise).
    public var showsLines = true
    /// A round marker on every node of the lines (1D models, DESIGN.md §5.15).
    public var nodeMarkers = false
    /// Diameter of node markers and of point items (Nastran CONM2), points.
    public var nodeMarkerSize = DisplayOptions.defaultNodeMarkerSize
    /// The model's size on screen (its visible parts' diagonal, points) from which edges have their
    /// full width; smaller, they thin out with it, down to a pixel (0: always full width).
    public var fullWidthModelSize = DisplayOptions.defaultFullWidthModelSize
    /// Whether edges hide while the camera moves, back `MeshRenderer.edgesDelay` after it stops.
    public var meshEdgesWhileMoving = EdgeHiding.automatic
    public var featureEdgesWhileMoving = EdgeHiding.automatic
    /// Axis, grid, bounding box, origin, axis indicator (none unless the window asks).
    public var helpers: SceneHelperSet = []
    /// Mesh edges fade, then go, where triangles get too small on screen to show more than a dark
    /// blob (Quick Look thumbnails; the interactive previews always draw them).
    public var fadesMeshEdgesWithDensity = false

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
    /// Default width of a model's lines (DXF lines, 2D mesh boundaries), points.
    public static let defaultLineWidth = 1.5
    /// Default diameter of node markers, points.
    public static let defaultNodeMarkerSize = 6.0
    /// Rigid elements and MPCs (`ModelLines.thin`) are drawn this much thinner than other lines.
    static let thinLineScale = 0.4
    /// What the line width sliders offer, points.
    public static let lineWidths = [0.1, 0.2, 0.3, 0.4, 0.5, 0.75, 1, 1.5, 2]
    /// The offered width nearest `width`.
    public static func nearestLineWidth(to width: Double) -> Double {
        lineWidths.min { abs($0 - width) < abs($1 - width) } ?? defaultLineWidth
    }

    /// Pixels of the picture per triangle facing the camera from which mesh edges are drawn fully,
    /// and below which they're left out (between: fading). Quick Look thumbnails only; 2.5× lower
    /// than first chosen (30 and 12, 3.0b1): more cells show, the picture a little darker.
    public static let meshEdgeFullPixels = 12.0
    public static let meshEdgeNonePixels = 5.0

    /// How strongly mesh edges show (0…1) for `triangles` drawn on a model whose bounds' diagonal
    /// spans `modelSizePixels`: about half the triangles face the camera (all of them in 2D), and the
    /// model covers about a quarter of its diagonal squared.
    public static func meshEdgeStrength(triangles: Int, modelSizePixels: Double, allFacing: Bool) -> Float {
        guard triangles > 0 else { return 1 }
        let facing = Double(allFacing ? triangles : max(triangles / 2, 1))
        let pixelsPerTriangle = modelSizePixels * modelSizePixels / 4 / facing
        let t = (pixelsPerTriangle - meshEdgeNonePixels) / (meshEdgeFullPixels - meshEdgeNonePixels)
        return Float(min(max(t, 0), 1))
    }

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
