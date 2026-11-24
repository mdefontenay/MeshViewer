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
/// Metal view and nothing else. Camera moves: `MeshRenderer+Camera.swift`; parts:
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
    /// Feature edges, once computed, and the ranges of them to draw (visible parts, merged).
    var featureEdges: FeatureEdgeBuffers?
    var featureEdgeSpans: [Range<Int>] = []
    /// The model's lines to draw: visible parts' segments, merged.
    var lineSpans: [Range<Int>] = []
    /// What the visible parts draw, for Auto edge hiding, and their bounds' diagonal, for edge widths.
    var drawnTriangles = 0
    var drawnFeatureEdges = 0
    var visibleDiagonal = 1.0
    let partIDs: PartIDBuffer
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
    // Edit tool (see MeshRenderer+Edit.swift).
    /// Where the parts are shown: the applied edits, per part.
    public internal(set) var edits = EditTransforms.none
    var editTransformBuffer: (any MTLBuffer)?
    var shownTransforms: [simd_float4x4]?
    var shownBounds: BoundingBox?
    /// The moved parts' edges where the file has them, faint.
    public internal(set) var showsOriginalEdges = false
    // Scene helpers (see MeshRenderer+Helpers.swift): built once per model, and this frame's camera.
    var sceneHelpers: SceneHelperBuffers?
    /// The window's unit, for the axis labels and ticks: a change rebuilds the helpers' small
    /// buffers (labels and grid lines) once; the model's data never change.
    public var lengthDisplay = LengthDisplay() {
        didSet { if lengthDisplay != oldValue { requestFrame() } }
    }
    /// The last frame's grid walls and axis edges (none: a new model).
    var axisPlacement: AxisPlacement?
    var helperFrameUniforms: MVHelperFrame?
    /// An action waiting for its frame, to log the time until that frame is on screen.
    var pendingInteraction: (name: String, start: ContinuousClock.Instant)?

    // Camera history (see MeshRenderer+Camera.swift).
    /// Called before each camera change with the camera before it, for Undo.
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
        hoveredPart = nil
        topologyTriangles = nil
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

    // MARK: - Encoding

    /// Encodes a whole frame into `pass` (color + depth, multisampled, resolving into `target`):
    /// background, visible parts, the part-id copy, and the selection outline over `target`.
    /// Shared by the viewport and off-screen images (one render path, Lessons §4).
    public func encodeFrame(_ commands: any MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                            target: any MTLTexture, geometry: ViewportGeometry) {
        let samples = pass.colorAttachments[0].texture?.sampleCount ?? RenderContext.sampleCount
        let pipelines = context.pipelines(sampleCount: samples)
        partIDs.prepare(width: target.width, height: target.height, sampleCount: samples)
        pass.colorAttachments[1].texture = partIDs.multisample
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[1].storeAction = .dontCare
        // The Section tool's cut, when the plane moved: compute, before the pass that draws it.
        encodeSectionCut(commands, sampleCount: samples)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let pixelsPerPoint = Double(target.width) / max(Double(geometry.size.width), 1)
        lastFrameGeometry = geometry
        let frame = encodeScene(encoder, pipelines: pipelines, sampleCount: samples, geometry: geometry, pixelsPerPoint: pixelsPerPoint,
                                drawableSize: SIMD2(Float(target.width), Float(target.height)))
        if let frame {
            if !sections.isEmpty {
                encodeSection(encoder, frame: frame, sampleCount: samples, pixelsPerPoint: pixelsPerPoint)
            }
            encodeQualityCells(encoder, frame: frame, sampleCount: samples, pixelsPerPoint: pixelsPerPoint)
            encodeOriginalEdges(encoder, pipelines: mesh?.model.cad != nil ? pipelines.placed : pipelines.mesh,
                                frame: frame, pixelsPerPoint: pixelsPerPoint)
            encodeHighlights(encoder, pipelines: pipelines.highlight, frame: frame, pixelsPerPoint: pixelsPerPoint)
        }
        if let mesh, var helperFrame = helperFrameUniforms {
            encodeHelpersInFront(encoder, pipelines: pipelines.helpers, mesh: mesh, frame: &helperFrame,
                                 pixelsPerPoint: pixelsPerPoint)
        }
        // The Measure tool's points and result, over everything.
        if let frame { encodeMeasure(encoder, pipelines: pipelines, frame: frame, pixelsPerPoint: pixelsPerPoint) }
        // Copy the part ids out of tile memory.
        encoder.setRenderPipelineState(pipelines.partIDResolve)
        encoder.setTileTexture(partIDs.resolved, index: 0)
        if let mesh { encoder.setTileBuffer(mesh.parts, offset: 0, index: 0) }
        encoder.dispatchThreadsPerTile(MTLSize(width: encoder.tileWidth, height: encoder.tileHeight, depth: 1))
        encoder.endEncoding()

        if let mesh, let frame {
            encodeOutlines(commands, mesh: mesh, frame: frame, target: target, geometry: geometry, pixelsPerPoint: pixelsPerPoint)
        }
    }

    /// Draws the background and the model; returns the frame's uniforms (nil without a model).
    private func encodeScene(_ encoder: any MTLRenderCommandEncoder, pipelines samplePipelines: SamplePipelines,
                             sampleCount: Int, geometry: ViewportGeometry, pixelsPerPoint: Double, drawableSize: SIMD2<Float>) -> MVFrameUniforms? {
        // A CAD drawing (DXF) is always on black, whatever the appearance.
        let background = mesh?.model.isDrawing == true ? Background.black : self.background
        var colors = MVBackgroundUniforms(top: SIMD4(background.top, 1), bottom: SIMD4(background.bottom, 1))
        encoder.setRenderPipelineState(samplePipelines.background)
        encoder.setDepthStencilState(context.noDepth)
        encoder.setFragmentBytes(&colors, length: MemoryLayout<MVBackgroundUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        helperFrameUniforms = nil
        guard let mesh else { return nil }
        if needsFit {
            needsFit = false
            cameraWriter = "fit(first frame)"
            camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: camera.projection)
            if let viewPlane { camera.face(viewPlane) }
            camera.fit(visibleBounds, aspect: geometry.aspect)
        }
        let bounds = modelBounds
        let placed = mesh.model.cad != nil
        let pipelines = placed ? samplePipelines.placed : samplePipelines.mesh
        let lights = camera.lights()
        // Edges thin out as the model gets small on screen (Lessons §4).
        let modelSize = modelSizeOnScreen(geometry)
        let shown = edgesShown(moving: isMoving)
        let meshEdgeHalfWidth = shown.mesh
            ? display.edgeHalfWidth(display.meshEdgeWidth, modelSize: modelSize, pixelsPerPoint: pixelsPerPoint) : 0
        let featureEdgeHalfWidth = shown.feature
            ? display.edgeHalfWidth(display.featureEdgeWidth, modelSize: modelSize, pixelsPerPoint: pixelsPerPoint) : 0
        let lineHalfWidth = Float(DisplayOptions.lineWidth * 0.5 * pixelsPerPoint)
        let hasLines = mesh.lineNodes != nil && !lineSpans.isEmpty
        var frame = MVFrameUniforms(
            viewProjection: geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: bounds),
            keyLight: SIMD4(lights.key, 0), fillLight: SIMD4(lights.fill, 0),
            viewDirection: SIMD4(lights.view, 0), ambient: SIMD4(0.2, 0.2, 0.22, 0),
            edges: SIMD4(meshEdgeHalfWidth, DisplayOptions.meshEdgeDarkness, DisplayOptions.featureEdgeDarkness, 0),
            lines: SIMD4(featureEdgeHalfWidth, display.faces ? 1 : 0, drawableSize.x, drawableSize.y),
            reserved: SIMD4(0, movesParts ? 1 : 0, 0, 0), clipPlanes: clipPlanes())
        if !display.helpers.isEmpty {
            var helperFrame = helperFrame(geometry, viewProjection: frame.viewProjection, pixelsPerPoint: pixelsPerPoint,
                                          drawableSize: drawableSize, ink: helperInk(background))
            encodeHelpersBehind(encoder, pipelines: samplePipelines.helpers, mesh: mesh, frame: &helperFrame,
                                pixelsPerPoint: pixelsPerPoint)
            helperFrameUniforms = helperFrame
        }

        encoder.setDepthStencilState(context.depthTest)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(mesh.positions, offset: 0, index: Int(MVBufferPositions))
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBuffer(mesh.parts, offset: 0, index: Int(MVBufferParts))
        encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        // Always bound (meshes nothing moved: never read).
        encoder.setVertexBuffer(partTransformBuffer ?? mesh.parts, offset: 0, index: Int(MVBufferPartTransforms))
        /// CAD models: each part is drawn on its own, through its transform. Moved meshes: the
        /// part whose transform a run of triangles uses.
        func setDrawPart(_ part: UInt32) {
            var part = part
            encoder.setVertexBytes(&part, length: 4, index: Int(MVBufferDrawPart))
        }
        setDrawPart(0)
        let moves = movesParts

        // Faces (with mesh edges drawn on them), or without faces, the mesh edges alone.
        if (display.faces || meshEdgeHalfWidth > 0) && !qualityHidesSurfaces {
            let quality = display.faces && !placed
                ? qualitySurfacePipeline(encoder, sampleCount: sampleCount, pixelsPerPoint: pixelsPerPoint) : nil
            encoder.setRenderPipelineState(quality ?? (display.faces ? pipelines.surface : pipelines.surfaceWire))
            // Faces move back by their own depth change across a line's half width and a bit:
            // lines win against the faces they lie on (even steep ones) yet lose to a face just
            // in front of them; the thinner the lines, the less they move (Lessons §4). Free: fixed-function.
            let lineReach = max(featureEdgeHalfWidth, hasLines ? lineHalfWidth : 0)
            encoder.setDepthBias(-16, slopeScale: -(1.5 * lineReach + 1), clamp: 0)
            encoder.setVertexBuffer(mesh.vertexNodes, offset: 0, index: Int(MVBufferVertexNodes))
            encoder.setVertexBuffer(mesh.normals, offset: 0, index: Int(MVBufferNormals))
            encoder.setFragmentBuffer(mesh.triangleParts, offset: 0, index: Int(MVBufferTriangleParts))
            encoder.setFragmentBuffer(mesh.triangleFaces, offset: 0, index: Int(MVBufferTriangleFaces))
            func draw(_ run: TriangleRun) {
                if moves { setDrawPart(UInt32(run.part)) }
                draw(run.first..<(run.first + run.count))
            }
            func draw(_ triangles: Range<Int>) {
                var first = UInt32(triangles.lowerBound)
                encoder.setFragmentBytes(&first, length: 4, index: Int(MVBufferFirstTriangle))
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: triangles.count * 3, indexType: .uint32,
                                              indexBuffer: mesh.indices, indexBufferOffset: triangles.lowerBound * 12)
            }
            // Section tool, surface models: each layer drawn flips its part's stencil bit, hidden
            // or not (the depth test's pass and fail both do), so the surfaces count the parity
            // as they're drawn; the planes are then drawn where it's odd (MeshRenderer+SectionFill, §8.6).
            // With several planes, one seen from its kept side, a second pass counts it instead.
            let fills = fillsSurfaces
            func bit(_ part: Int) -> Int { part < fillGroups.count ? Int(fillGroups[part]) : 0 }
            func drawSurfaces(parity: [any MTLDepthStencilState]?) {
                if placed {
                    // Hidden faces are skipped like hidden parts: nothing is rebuilt.
                    for part in placedDraws {
                        if let parity { encoder.setDepthStencilState(parity[bit(Int(part.part))]) }
                        setDrawPart(part.part)
                        for triangles in part.triangles { draw(triangles) }
                    }
                } else if let parity {
                    // By stencil bit, so overlapping parts don't cancel (`FillGroups`).
                    for (b, spans) in fillSpans.enumerated() where !spans.isEmpty {
                        encoder.setDepthStencilState(parity[b])
                        for span in spans { draw(span) }
                    }
                } else {
                    // One draw per run of visible triangles: hidden parts are skipped, nothing is rebuilt.
                    for span in drawSpans { draw(span) }
                }
            }
            if fills, var parityFrame = parityFrame(frame) {
                drawSurfaces(parity: nil)
                encoder.setVertexBytes(&parityFrame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
                drawSurfaces(parity: context.parityOnly)
                encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
            } else {
                drawSurfaces(parity: fills ? context.depthTestParity : nil)
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            if fills, let section = try? context.section(sampleCount: sampleCount) {
                encodeFill(encoder, pipelines: section, pixelsPerPoint: pixelsPerPoint)
                encoder.setDepthStencilState(context.depthTest)
            }
        }

        // The model's lines, in their part's color whether faces are shown or not.
        if hasLines, let lineNodes = mesh.lineNodes {
            var lineFrame = frame
            lineFrame.lines.x = lineHalfWidth
            lineFrame.lines.y = 0
            lineFrame.reserved.x = 1 // the pick image says "line"
            encoder.setRenderPipelineState(samplePipelines.mesh.featureEdge)
            encoder.setVertexBytes(&lineFrame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
            encoder.setFragmentBytes(&lineFrame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
            encoder.setVertexBuffer(lineNodes, offset: 0, index: Int(MVBufferEdgeNodes))
            encoder.setVertexBuffer(mesh.lineParts, offset: 0, index: Int(MVBufferEdgeParts))
            for span in lineSpans {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: span.count, baseInstance: span.lowerBound)
            }
            encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
            encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        }

        // Feature edges: one instanced batch per run of visible parts (one batch when all are
        // visible); for CAD models, the face borders of each part.
        guard featureEdgeHalfWidth > 0 else { return frame }
        if placed, let borders = mesh.borderNodes {
            encoder.setRenderPipelineState(pipelines.featureEdge)
            encoder.setVertexBuffer(borders, offset: 0, index: Int(MVBufferEdgeNodes))
            for part in placedDraws where !part.borders.isEmpty {
                setDrawPart(part.part)
                for span in part.borders {
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                           instanceCount: span.count, baseInstance: span.lowerBound)
                }
            }
        } else if let featureEdges {
            encoder.setRenderPipelineState(pipelines.featureEdge)
            encoder.setVertexBuffer(featureEdges.nodes, offset: 0, index: Int(MVBufferEdgeNodes))
            encoder.setVertexBuffer(featureEdges.parts, offset: 0, index: Int(MVBufferEdgeParts))
            for span in featureEdgeSpans {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: span.count, baseInstance: span.lowerBound)
            }
        }
        return frame
    }

    /// Over the finished image, from the pick image: the Section fill's outline (feature edges
    /// shown), then the selection outline. One pass, only when there's one to draw.
    private func encodeOutlines(_ commands: any MTLCommandBuffer, mesh: GPUMesh, frame: MVFrameUniforms,
                                target: any MTLTexture, geometry: ViewportGeometry, pixelsPerPoint: Double) {
        let fillOutline = fillsSurfaces && frame.lines.x > 0 && mesh.model.volumeInfo == nil
        guard fillOutline || !selectedParts.isEmpty else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if fillOutline {
            let margin = Int(frame.lines.x) + 2
            encodeFillOutline(encoder, mesh: mesh, frame: frame,
                              scissor: screenRect(of: modelBounds, geometry: geometry, width: target.width,
                                                  height: target.height, margin: margin))
            if selectedParts.isEmpty {
                encoder.endEncoding()
                return
            }
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: target.width, height: target.height))
        }
        var outline = MVOutlineUniforms(color: SIMD4(outlineColor, 1), radius: Float(1.5 * pixelsPerPoint),
                                        reserved: (0, 0, 0))
        encoder.setRenderPipelineState(context.outlinePipeline)
        // Only where the selection can be: its bounds on screen, plus the outline.
        if let rect = screenRect(of: bounds(ofParts: selectedParts), geometry: geometry,
                                 width: target.width, height: target.height, margin: Int(outline.radius) + 2) {
            encoder.setScissorRect(rect)
        }
        encoder.setFragmentTexture(partIDs.resolved, index: 0)
        encoder.setFragmentBytes(&outline, length: MemoryLayout<MVOutlineUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// The pixels a box covers on screen, or nil if it can't be bounded (partly behind the eye).
    private func screenRect(of box: BoundingBox, geometry: ViewportGeometry, width: Int, height: Int,
                            margin: Int) -> MTLScissorRect? {
        guard !box.isEmpty else { return nil }
        let matrix = geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: sceneBounds)
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for i in 0..<8 {
            let corner = SIMD3(i & 1 == 0 ? box.min.x : box.max.x, i & 2 == 0 ? box.min.y : box.max.y,
                               i & 4 == 0 ? box.min.z : box.max.z)
            let clip = matrix * SIMD4<Float>(SIMD3<Float>(corner), 1)
            guard clip.w > 0 else { return nil }
            let x = (Double(clip.x / clip.w) + 1) / 2 * Double(width)
            let y = (1 - Double(clip.y / clip.w)) / 2 * Double(height)
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
        let x0 = max(Int(minX) - margin, 0), y0 = max(Int(minY) - margin, 0)
        let x1 = min(Int(maxX.rounded(.up)) + margin, width), y1 = min(Int(maxY.rounded(.up)) + margin, height)
        guard x1 > x0, y1 > y0 else { return MTLScissorRect(x: 0, y: 0, width: 1, height: 1) }
        return MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// Time for hiding edges while the camera moves (Lessons §4): the system's, or a test's.
@MainActor
public protocol MotionClock: AnyObject {
    /// Time since some fixed start.
    var now: Duration { get }
    /// Waits (cancellable).
    func sleep(for duration: Duration) async
}

@MainActor
final class SystemMotionClock: MotionClock {
    private let start = ContinuousClock.now
    var now: Duration { ContinuousClock.now - start }
    func sleep(for duration: Duration) async { try? await Task.sleep(for: duration) }
}
