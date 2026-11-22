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
/// Metal view and nothing else. Camera moves: `MeshRenderer+Camera.swift`; parts and picking:
/// `MeshRenderer+Parts.swift`.
@MainActor
public final class MeshRenderer: NSObject, MTKViewDelegate {
    public let context: RenderContext
    public private(set) var mesh: GPUMesh?
    public internal(set) var camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch)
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
        didSet { if outlineColor != oldValue, !selectedParts.isEmpty { requestFrame() } }
    }
    /// What covers the view (sidebar, inspector, toolbar), in points: the camera frames the rest.
    public var visibleInsets = ViewportGeometry.Insets() {
        didSet { if visibleInsets != oldValue { requestFrame() } }
    }
    /// How long mesh edges stay hidden after the camera stops (Lessons §4).
    public static let edgesDelay = Duration.milliseconds(300)

    weak var view: MTKView?
    /// When the open started, to log the time to the first image once.
    private var openStart: ContinuousClock.Instant?
    /// The camera is fitted at the first frame that knows the view's shape.
    var needsFit = true
    var isMoving = false
    var motionGeneration = 0

    // Parts (see MeshRenderer+Parts.swift).
    public internal(set) var hiddenParts: Set<Int> = []
    public internal(set) var selectedParts: Set<Int> = []
    /// CAD models: hidden faces, by part (each part shows its own copy of its shape's faces).
    public internal(set) var hiddenFaces: [Int: Set<Int>] = [:]
    /// Meshes: ranges of triangles to draw: visible runs, merged.
    var drawSpans: [TriangleRun] = []
    /// CAD models: one entry per visible part, with its triangles and border segments to draw.
    var placedDraws: [PlacedDraw] = []
    /// Feature edges, once computed, and the ranges of them to draw (visible parts, merged).
    var featureEdges: FeatureEdgeBuffers?
    var featureEdgeSpans: [Range<Int>] = []
    /// The model's lines to draw: visible parts' segments, merged.
    var lineSpans: [Range<Int>] = []
    let partIDs: PartIDBuffer
    /// An action waiting for its frame, to log the time until that frame is on screen.
    var pendingInteraction: (name: String, start: ContinuousClock.Instant)?

    // Camera history (see MeshRenderer+Camera.swift).
    /// Called before each camera change with the camera before it, for Undo.
    public var onCameraChange: ((CameraChange, Camera) -> Void)?
    public internal(set) var isInGesture = false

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
        view.sampleCount = RenderContext.sampleCount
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
        if !keepingPartStates {
            hiddenParts = Set(mesh?.model.parts.filter(\.startsHidden).map(\.id) ?? [])
            selectedParts = []
            hiddenFaces = [:]
        }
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
        partIDs.prepare(width: target.width, height: target.height)
        pass.colorAttachments[1].texture = partIDs.multisample
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[1].storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let pixelsPerPoint = Double(target.width) / max(Double(geometry.size.width), 1)
        encodeScene(encoder, geometry: geometry, pixelsPerPoint: pixelsPerPoint,
                    drawableSize: SIMD2(Float(target.width), Float(target.height)))
        // Copy the part ids out of tile memory.
        encoder.setRenderPipelineState(context.partIDResolvePipeline)
        encoder.setTileTexture(partIDs.resolved, index: 0)
        if let mesh { encoder.setTileBuffer(mesh.parts, offset: 0, index: 0) }
        encoder.dispatchThreadsPerTile(MTLSize(width: encoder.tileWidth, height: encoder.tileHeight, depth: 1))
        encoder.endEncoding()

        if let mesh, !selectedParts.isEmpty {
            encodeOutline(commands, mesh: mesh, target: target, geometry: geometry, pixelsPerPoint: pixelsPerPoint)
        }
    }

    private func encodeScene(_ encoder: any MTLRenderCommandEncoder, geometry: ViewportGeometry,
                             pixelsPerPoint: Double, drawableSize: SIMD2<Float>) {
        // A CAD drawing (DXF) is always on black, whatever the appearance.
        let background = mesh?.model.isDrawing == true ? Background.black : self.background
        var colors = MVBackgroundUniforms(top: SIMD4(background.top, 1), bottom: SIMD4(background.bottom, 1))
        encoder.setRenderPipelineState(context.backgroundPipeline)
        encoder.setDepthStencilState(context.noDepth)
        encoder.setFragmentBytes(&colors, length: MemoryLayout<MVBackgroundUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        guard let mesh else { return }
        if needsFit {
            needsFit = false
            camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: camera.projection)
            if let viewPlane { camera.face(viewPlane) }
            camera.fit(visibleBounds, aspect: geometry.aspect)
        }
        let bounds = mesh.model.bounds
        let placed = mesh.model.cad != nil
        let pipelines = placed ? context.placedPipelines : context.meshPipelines
        let lights = camera.lights()
        let meshEdgeHalfWidth = meshEdgesVisible ? Float(display.meshEdgeWidth * 0.5 * pixelsPerPoint) : 0
        let featureEdgeHalfWidth = DisplayOptions.featureEdgeWidth * 0.5 * pixelsPerPoint
        var frame = MVFrameUniforms(
            viewProjection: geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: bounds),
            keyLight: SIMD4(lights.key, 0), fillLight: SIMD4(lights.fill, 0),
            viewDirection: SIMD4(lights.view, 0), ambient: SIMD4(0.2, 0.2, 0.22, 0),
            edges: SIMD4(meshEdgeHalfWidth, 0.6, 0, 0),
            lines: SIMD4(Float(featureEdgeHalfWidth), display.faces ? 1 : 0, drawableSize.x, drawableSize.y),
            reserved: .zero)

        encoder.setDepthStencilState(context.depthTest)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(mesh.positions, offset: 0, index: Int(MVBufferPositions))
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBuffer(mesh.parts, offset: 0, index: Int(MVBufferParts))
        encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        if let transforms = mesh.partTransforms {
            encoder.setVertexBuffer(transforms, offset: 0, index: Int(MVBufferPartTransforms))
        }
        /// CAD models: each part is drawn on its own, through its transform.
        func setDrawPart(_ part: UInt32) {
            var part = part
            encoder.setVertexBytes(&part, length: 4, index: Int(MVBufferDrawPart))
        }

        // Faces (with mesh edges drawn on them), or without faces, the mesh edges alone.
        if display.faces || meshEdgeHalfWidth > 0 {
            encoder.setRenderPipelineState(display.faces ? pipelines.surface : pipelines.surfaceWire)
            // Faces move back by their own depth change across a line's half width and a bit:
            // lines win against the faces they lie on (even steep ones) yet lose to a face just
            // in front of them, however thin, at any zoom (Lessons §4). Free: fixed-function.
            let lineReach = Float(max(featureEdgeHalfWidth, DisplayOptions.lineWidth * 0.5 * pixelsPerPoint))
            encoder.setDepthBias(-16, slopeScale: -(1.5 * lineReach + 1), clamp: 0)
            encoder.setVertexBuffer(mesh.vertexNodes, offset: 0, index: Int(MVBufferVertexNodes))
            encoder.setVertexBuffer(mesh.normals, offset: 0, index: Int(MVBufferNormals))
            encoder.setFragmentBuffer(mesh.triangleParts, offset: 0, index: Int(MVBufferTriangleParts))
            encoder.setFragmentBuffer(mesh.triangleFaces, offset: 0, index: Int(MVBufferTriangleFaces))
            func draw(_ triangles: Range<Int>) {
                var first = UInt32(triangles.lowerBound)
                encoder.setFragmentBytes(&first, length: 4, index: Int(MVBufferFirstTriangle))
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: triangles.count * 3, indexType: .uint32,
                                              indexBuffer: mesh.indices, indexBufferOffset: triangles.lowerBound * 12)
            }
            if placed {
                // Hidden faces are skipped like hidden parts: nothing is rebuilt.
                for part in placedDraws {
                    setDrawPart(part.part)
                    for triangles in part.triangles { draw(triangles) }
                }
            } else {
                // One draw per run of visible triangles: hidden parts are skipped, nothing is rebuilt.
                for span in drawSpans { draw(span.first..<(span.first + span.count)) }
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        }

        // The model's lines, in their part's color whether faces are shown or not.
        if let lineNodes = mesh.lineNodes, !lineSpans.isEmpty {
            var lineFrame = frame
            lineFrame.lines.x = Float(DisplayOptions.lineWidth * 0.5 * pixelsPerPoint)
            lineFrame.lines.y = 0
            encoder.setRenderPipelineState(context.meshPipelines.featureEdge)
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
        guard display.featureEdges else { return }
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
    }

    private func encodeOutline(_ commands: any MTLCommandBuffer, mesh: GPUMesh, target: any MTLTexture,
                               geometry: ViewportGeometry, pixelsPerPoint: Double) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        var outline = MVOutlineUniforms(color: SIMD4(outlineColor, 1), radius: Float(1.5 * pixelsPerPoint),
                                        reserved: (0, 0, 0))
        encoder.setRenderPipelineState(context.outlinePipeline)
        // Only where the selection can be: its bounds on screen, plus the outline.
        if let rect = screenRect(of: mesh.model.bounds(ofParts: selectedParts), geometry: geometry,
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

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestFrame()
    }

    public func draw(in view: MTKView) {
        let signposter = Diagnostics.render
        let state = signposter.beginInterval("Encode frame")
        defer { signposter.endInterval("Encode frame", state) }

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = context.queue.makeCommandBuffer()
        else { return }
        encodeFrame(commands, pass: pass, target: drawable.texture, geometry: geometry)

        // Keep the arrays alive until the GPU is done with them (DESIGN.md §2.7), and record the
        // frame's GPU time for Instruments.
        let mesh = self.mesh
        commands.addCompletedHandler { buffer in
            withExtendedLifetime(mesh) {}
            let milliseconds = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
            Diagnostics.render.emitEvent("GPU frame", "\(milliseconds, format: .fixed(precision: 2)) ms")
        }
        if let start = openStart, let mesh {
            openStart = nil
            let triangles = mesh.model.triangleCount
            drawable.addPresentedHandler { _ in
                let ms = Self.milliseconds(since: start)
                Diagnostics.log.info("First image of \(triangles) triangles \(ms, format: .fixed(precision: 0)) ms after the open started")
                Diagnostics.interaction.emitEvent("First image")
            }
        }
        if let (name, start) = pendingInteraction {
            // The work (CPU until the frame is sent, then GPU) and when it reached the screen,
            // which also includes waiting for the display's next refresh.
            pendingInteraction = nil
            let cpu = Self.milliseconds(since: start)
            commands.addCompletedHandler { buffer in
                let gpu = (buffer.gpuEndTime - buffer.gpuStartTime) * 1000
                Diagnostics.log.info("\(name, privacy: .public): CPU \(cpu, format: .fixed(precision: 2)) ms + GPU \(gpu, format: .fixed(precision: 2)) ms")
            }
            drawable.addPresentedHandler { _ in
                let ms = Self.milliseconds(since: start)
                Diagnostics.log.info("\(name, privacy: .public): on screen \(ms, format: .fixed(precision: 1)) ms after the action")
            }
        }
        commands.present(drawable)
        commands.commit()
    }

    nonisolated static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    }
}
