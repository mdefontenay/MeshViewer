import AppKit
import MeshCore
import MeshShaderTypes
import MetalKit
import QuartzCore

/// Draws one viewport on demand (DESIGN.md §3): the view is a paused `MTKView`, and a frame is
/// drawn only when something changes (new mesh, camera move, part state, resize, appearance).
/// Idle costs nothing.
///
/// The camera lives here, outside SwiftUI observation (DESIGN.md §8): moving it redraws the
/// Metal view and nothing else. Encoding a frame: `MeshRenderer+Encoding.swift`; camera moves: `MeshRenderer+Camera.swift`; parts:
/// `MeshRenderer+Parts.swift`; picking and the selection tool's highlights: `MeshRenderer+Selection.swift`.
@MainActor
public final class MeshRenderer: NSObject, MTKViewDelegate {
    public let context: RenderContext
    public private(set) var mesh: GPUMesh?
    public internal(set) var camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch) {
        didSet { CameraTrace.shared?.camera(camera, writer: cameraWriter, scene: sceneBounds) }
    }
    /// Which code changes the camera next, for the camera trace (CameraTrace.swift).
    var cameraWriter = "other"
    /// At most one frame on the GPU (FrameGate.swift).
    var frameGate = FrameGate()
    /// Free by default; a turntable (around Z) can be offered later in Settings.
    public var orbitStyle = Camera.OrbitStyle.free
    /// 2D models: the normal of the plane the camera looks straight at (set by `setViewPlane`).
    public internal(set) var viewPlane: SIMD3<Double>?
    /// The first frame fits the model's own nodes (a sample) instead of its box's corners
    /// (Quick Look: the model fills the picture; CAD models: each part's box corners).
    public var fitsToNodes = false
    /// The first frame's room around the model (`Camera.defaultMargin`; Quick Look: ~1/5 more).
    public var fitMargin = Camera.defaultMargin
    /// False: the view's frames keep the pass's clear color where nothing is drawn (Quick Look's
    /// transparent previews; a drawing keeps its black).
    public var drawsBackground = true {
        didSet { if drawsBackground != oldValue { requestFrame() } }
    }
    /// Background colors in linear RGB; set from the view's light or dark appearance.
    public var background = Background.light {
        didSet { if background != oldValue { requestFrame() } }
    }
    /// Faces, mesh edges, feature edges and their options (MeshRenderer+Display.swift).
    public var display = DisplayOptions() {
        didSet { if display != oldValue { drawNowIfPossible() } }
    }
    /// Selection outline color, linear RGB (the system accent color).
    public var outlineColor = SIMD3<Float>(0.0, 0.25, 0.9) {
        didSet {
            if outlineColor != oldValue, !selectedParts.isEmpty || selectedHighlight != nil || hoveredHighlight != nil {
                requestFrame()
            }
        }
    }
    /// What covers the view (sidebar, inspector, toolbar), in points: the camera frames the rest.
    public var visibleInsets = ViewportGeometry.Insets() {
        didSet { if visibleInsets != oldValue { requestFrame() } }
    }
    /// Samples per pixel: 4 (anti-aliased, the default) or 1. Changing it rebuilds no geometry;
    /// the view makes new attachments.
    public var sampleCount = RenderContext.sampleCount {
        didSet {
            guard sampleCount != oldValue else { return }
            view?.sampleCount = sampleCount
            requestFrame()
        }
    }
    /// How long hidden edges stay hidden after the camera stops (Lessons §4).
    public static let edgesDelay = Duration.milliseconds(300)

    weak var view: MTKView?
    /// When the open started, to log the time to the first image once.
    var openStart: ContinuousClock.Instant?
    /// The camera is fitted at the first frame that knows the view's shape.
    var needsFit = true
    /// The camera a file had when it was closed: used instead of the fit at the first frame.
    var restoredCamera: Camera?
    /// The camera moved less than `edgesDelay` ago, or a drag or pinch is in progress.
    var isMoving = false
    /// The same, for the selection tool (no hover highlight while moving).
    public var isCameraMoving: Bool { isMoving }
    /// When the camera will count as stopped, and the one task waiting for it.
    var motionEnd = Duration.zero
    var motionTask: Task<Void, Never>?
    /// The time edge hiding waits on: real time, or a test's own (`MotionClock`).
    public var motionClock: any MotionClock = SystemMotionClock()

    // Parts (see MeshRenderer+Parts.swift).
    public internal(set) var hiddenParts: Set<Int> = []
    public internal(set) var selectedParts: Set<Int> = []
    /// CAD models: hidden faces, by part (each part shows its own copy of its shape's faces).
    public internal(set) var hiddenFaces: [Int: Set<Int>] = [:]
    /// Meshes: ranges of triangles to draw: visible runs, merged (while they share a transform).
    var drawSpans: [TriangleRun] = []
    /// CAD models: one entry per visible part, with its triangles and border segments to draw.
    var placedDraws: [PlacedDraw] = []
    /// The file's colors and opacity (STEP), or the palette's colors, opaque (`setPartColors`).
    public internal(set) var usesFileColors = true
    /// Feature edges, once computed, and the ranges of them to draw (visible parts, merged).
    var featureEdges: FeatureEdgeBuffers?
    var featureEdgeSpans: [Range<Int>] = []
    /// The model's lines to draw: visible parts' segments, merged.
    var lineSpans: [Range<Int>] = []
    /// What the visible parts draw, for Auto edge hiding, and their bounds' diagonal, for edge widths.
    var drawnTriangles = 0
    var drawnFeatureEdges = 0
    var visibleDiagonal = 1.0
    /// Swapped for an off-screen image's own while it's encoded (MeshRenderer+Snapshot.swift).
    var partIDs: PartIDBuffer
    /// Set only while an off-screen image is encoded: its background and helpers.
    var snapshotStyle: SnapshotStyle?
    /// The geometry of the last frame, which picks read.
    var lastFrameGeometry: ViewportGeometry?

    // Selection tool (see MeshRenderer+Selection.swift).
    var highlightedElements: (selected: [MeshElement], hovered: MeshElement?) = ([], nil)
    var highlightAids: PickAids?
    var selectedHighlight: HighlightDraws?
    var hoveredHighlight: HighlightDraws?
    /// Part mode: the part under the pointer, drawn a little lighter.
    var hoveredPart: Int?
    var topologyTriangles: (topology: FeatureTopology, buffer: any MTLBuffer)?
    // Measure tool (see MeshRenderer+Measure.swift).
    public internal(set) var measureOverlay: MeasureOverlay?
    var measureDraws: MeasureDraws?
    var measureAids: PickAids?
    /// The Contour tool's probes: dots and values, drawn like the Measure tool's.
    public internal(set) var probeOverlay: MeasureOverlay?
    var probeDraws: MeasureDraws?
    // Section tool (see MeshRenderer+Section.swift).
    /// The enabled planes (at most `SectionState.limit`, each in its own slot); empty: off.
    public internal(set) var sections: [SectionState] = []
    public internal(set) var sectionCutter: SectionCutter?
    /// The slots whose plane moved since their last cut: the next frame cuts them first.
    var sectionsNeedingCut: Set<Int> = []
    /// The slot whose square's border is under the pointer.
    var hoveredSectionHandle: Int?
    /// The Section fill's stencil bit per part (`FillGroups`), and meshes' visible triangles by bit.
    public internal(set) var fillGroups: [UInt8] = []
    var fillSpans: [[TriangleRun]] = []
    /// The visible parts' boxes for the fill's color; nil: made again by the next fill.
    var fillParts: FillParts?
    /// Cell Quality's colors or bad cells (see MeshRenderer+Quality.swift); nil: off.
    public internal(set) var quality: QualityDisplay?
    /// The Contour tool's colors (see MeshRenderer+Contour.swift); nil: the plain model.
    public internal(set) var contour: ContourDisplay?
    /// The shown field's values wrapped for the GPU (no copy), with what they wrap.
    var contourBuffer: (field: FieldData, buffer: any MTLBuffer)?
    /// Flow lines or arrows over the model (see MeshRenderer+Flow.swift); nil: none.
    var flow: FlowBuffers?
    // Edit tool (see MeshRenderer+Edit.swift).
    /// Where the parts are shown: the applied edits, per part.
    public internal(set) var edits = EditTransforms.none
    var editTransformBuffer: (any MTLBuffer)?
    var shownTransforms: [simd_float4x4]?
    var shownBounds: BoundingBox?
    // Moving meshes (see MeshRenderer+Motion.swift).
    /// The most a shown point moves from where it was at open, over the run: the box grows by it.
    public internal(set) var motionReach = 0.0
    /// A geometry change asked for while a frame was on the GPU: made when it's done.
    var pendingGeometry: (@MainActor () -> Bool)?
    /// Holds on the view's frames (`holdFrames`), and a frame asked for meanwhile.
    var frameHolds: Set<Int> = []
    var nextFrameHold = 0
    var heldFrameOwed = false
    /// Off-screen images waiting for the frame slot, and a view frame owed once they're done.
    var snapshotWaiters: [CheckedContinuation<Void, Never>] = []
    var viewFrameOwed = false
    /// The volume cells reached the GPU for the sections (a moving mesh moves their points).
    public var onSectionCells: (@MainActor () -> Void)?
    /// The moved parts' edges where the file has them, faint.
    public internal(set) var showsOriginalEdges = false
    // Deformations (see MeshRenderer+Deformation.swift).
    /// The contour's values times this (a deformation's phase: colors pulse with the shape).
    public internal(set) var contourValueScale: Float = 1
    /// The mesh at open, its edges drawn faintly under a deformation (Show Undeformed); nil: not drawn.
    var undeformed: (positions: SharedArray<Float>, buffer: any MTLBuffer)?
    // Scene helpers (see MeshRenderer+Helpers.swift): built once per model, and this frame's camera.
    var sceneHelpers: SceneHelperBuffers?
    /// The window's unit, for the axis labels and ticks: a change rebuilds the helpers' small
    /// buffers (labels and grid lines) once; the model's data never change.
    public var lengthDisplay = LengthDisplay() {
        didSet { if lengthDisplay != oldValue { requestFrame() } }
    }
    /// The most decimals the axis labels show (Settings, `DecimalLimit`); nil: no limit. A change
    /// rebuilds the helpers' labels once.
    public var decimalLimit: Int? = DecimalLimit.defaultDigits {
        didSet { if decimalLimit != oldValue { requestFrame() } }
    }
    /// The last frame's grid walls and axis edges (none: a new model).
    var axisPlacement: AxisPlacement?
    /// The axis indicator raised above the view's bottom inset (points): room for the contour player.
    var indicatorLift = 0.0
    /// Where the user dragged the axis indicator to, in points (right, up) from its corner.
    var indicatorShift = SIMD2<Double>(0, 0)
    var indicatorLiftTask: Task<Void, Never>?
    var helperFrameUniforms: MVHelperFrame?
    /// An action waiting for its frame, to log the time until that frame is on screen.
    var pendingInteraction: (name: String, start: ContinuousClock.Instant)?

    // Camera history (see MeshRenderer+Camera.swift).
    /// Called before each camera change with the camera before it, for Undo.
    /// The camera came to rest (a gesture ended, or a view button was used): to remember it.
    public var onCameraSettled: ((Camera) -> Void)?
    public var onCameraChange: ((CameraChange, Camera) -> Void)?
    public internal(set) var isInGesture = false
    /// The zoom pivot of the current zoom gesture (ZoomFocus.swift).
    var zoomFocus = ZoomFocus()

    public struct Background: Equatable, Sendable {
        public var top: SIMD3<Float>
        public var bottom: SIMD3<Float>
        // sRGB values, converted to linear light for the sRGB drawable.
        public static let light = Background(top: linear(0.94, 0.95, 0.97), bottom: linear(0.78, 0.80, 0.84))
        public static let black = Background(top: .zero, bottom: .zero)
        public static let dark = Background(top: linear(0.26, 0.27, 0.30), bottom: linear(0.10, 0.10, 0.12))
        /// Mid gray, between light and dark: previews shown on a light or dark Finder (DESIGN.md §6).
        public static let neutral = Background(top: linear(0.62, 0.63, 0.65), bottom: linear(0.44, 0.45, 0.47))

        /// sRGB components to linear light.
        public static func linear(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> {
            func f(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4) }
            return SIMD3(f(r), f(g), f(b))
        }
    }

    public init(context: RenderContext) {
        self.context = context
        partIDs = PartIDBuffer(context: context)
        super.init()
    }

    /// Sets up a view for this renderer: paused, redrawn only on request.
    public func configure(_ view: MTKView) {
        view.device = context.device
        view.colorPixelFormat = RenderContext.colorFormat
        view.depthStencilPixelFormat = RenderContext.depthFormat
        view.sampleCount = sampleCount
        view.clearDepth = 0 // reverse-Z
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.presentsWithTransaction = false
        view.delegate = self
        self.view = view
    }

    /// Shows a mesh. `openStart` is when reading began, to measure the time to the first image.
    /// The same file meshed again (same parts and faces) keeps what's hidden and selected.
    public func show(_ mesh: GPUMesh?, openStart: ContinuousClock.Instant? = nil, keepingPartStates: Bool = false) {
        guard mesh !== self.mesh else { return }
        if self.mesh == nil { needsFit = true } // a reloaded file keeps the camera
        self.mesh = mesh
        self.openStart = openStart
        featureEdges = nil
        zoomFocus.reset()
        motionReach = 0
        pendingGeometry = nil
        frameHolds = []
        heldFrameOwed = false
        sceneHelpers = nil
        axisPlacement = nil
        // The cut belongs to the old file's cells (a file meshed again has none: STEP).
        if let cutter = sectionCutter, cutter.cells !== mesh?.model.volumeCells?.loaded { sectionCutter = nil }
        // Elements are the old mesh's numbers: the selection tool sets them again.
        highlightedElements = ([], nil)
        highlightAids = nil
        selectedHighlight = nil
        hoveredHighlight = nil
        // Positions are relative to the new model's origin; another file's faces aren't this one's.
        if !keepingPartStates { measureOverlay?.faces = []; measureOverlay?.hoveredFace = nil }
        measureDraws = makeMeasureDraws()
        probeDraws = makeOverlayDraws(probeOverlay, old: nil)
        hoveredPart = nil
        topologyTriangles = nil
        // A field belongs to its model's surface (the window sets the new one's).
        let count = contour?.field.values.count
        let fits: Bool
        switch contour?.field.location {
        case .parts: fits = count == mesh?.model.parts.count
        case .coordinate: fits = true
        default: fits = count == mesh?.model.nodeCount || count == mesh?.model.triangleCount
        }
        if !fits {
            contour = nil
            contourBuffer = nil
        }
        if !keepingPartStates {
            hiddenParts = Set(mesh?.model.parts.filter(\.startsHidden).map(\.id) ?? [])
            selectedParts = []
            hiddenFaces = [:]
            fillGroups = []
        }
        // A file meshed again keeps its edits (same parts); another one starts with none (the window sets them).
        if edits.parts.count != (mesh?.model.parts.count ?? 0) { edits = .none }
        updateEditBuffer()
        updatePartTable()
        // Random Colors (the parts list's choice): the new part table gets the palette's, opaque.
        if !usesFileColors, let mesh, mesh.model.parts.contains(where: { $0.fileColor != nil || $0.opacity < 1 }) {
            let rows = mesh.parts.contents().bindMemory(to: MVPart.self, capacity: mesh.model.parts.count)
            for part in mesh.model.parts where !mesh.model.isDrawing {
                rows[part.id].color = SIMD4(PartPalette.linearColor(part.colorIndex), 1)
            }
        }
        // A new mesh is drawn right away when the view can show it, rather than at AppKit's next
        // display pass (~100 ms later in a new window): the first image is what the user waits for.
        drawNowIfPossible()
    }

    /// The view's size and what covers it.
    public var geometry: ViewportGeometry {
        ViewportGeometry(size: view?.bounds.size ?? CGSize(width: 1, height: 1), insets: visibleInsets)
    }

    /// Draws immediately if the view is in a window and has a size; otherwise at the next display pass.
    public func drawNowIfPossible() {
        if let view, view.window != nil, view.drawableSize.width > 0, view.drawableSize.height > 0 {
            view.draw()
        } else {
            requestFrame()
        }
    }

    public func requestFrame() {
        view?.needsDisplay = true
    }
}
