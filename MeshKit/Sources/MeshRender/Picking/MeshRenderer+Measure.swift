import AppKit
import CoreText
import MeshCore
import MeshShaderTypes
import Metal
import simd

/// What the Measure tool shows in the 3D view (DESIGN.md §8.7), in file coordinates: lines,
/// points, labels, a tinted polygon and highlighted faces. The tool builds it; the renderer only draws it.
public struct MeasureOverlay: Equatable, Sendable {
    /// The accent color, or an axis's color (as the axis indicator's).
    public enum Ink: Int, Equatable, Sendable { case accent, x, y, z }

    public struct Line: Equatable, Sendable {
        public var a, b: SIMD3<Double>
        public var ink: Ink
        /// Points.
        public var width: Double
        public var dashed: Bool
        /// A light halo under it: visible on any color.
        public var halo: Bool

        public init(_ a: SIMD3<Double>, _ b: SIMD3<Double>, ink: Ink = .accent, width: Double = 2,
                    dashed: Bool = false, halo: Bool = true) {
            (self.a, self.b, self.ink, self.width, self.dashed, self.halo) = (a, b, ink, width, dashed, halo)
        }
    }

    public struct Point: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A point of the measurement.
            case picked
            /// Under the pointer: where a click would put a point.
            case target
            /// Under the pointer, snapped to a node, vertex or line end.
            case snapTarget
        }

        /// One marker for every point: picked, hovered or snapped (accent outside, white inside, same size).
        static let radius: Float = 4.5
        /// One tolerance (points) for snapping to any target, and for closing a polygon.
        public static let reach = SelectionMode.nodeReach
        public var position: SIMD3<Double>
        public var kind: Kind

        public init(_ position: SIMD3<Double>, _ kind: Kind = .picked) {
            self.position = position
            self.kind = kind
        }
    }

    public struct Label: Equatable, Sendable {
        public var text: String
        public var anchor: SIMD3<Double>
        /// Accent: the result (dark); an axis: a component (in its color, smaller).
        public var ink: Ink
        /// From the anchor's image, points, y up.
        public var offset: SIMD2<Double>

        public init(_ text: String, at anchor: SIMD3<Double>, ink: Ink = .accent, offset: SIMD2<Double> = .zero) {
            (self.text, self.anchor, self.ink, self.offset) = (text, anchor, ink, offset)
        }
    }

    public var lines: [Line] = []
    public var points: [Point] = []
    public var labels: [Label] = []
    /// An Area polygon, tinted.
    public var polygon: [SIMD3<Double>] = []
    /// Faces measured, and the one under the pointer (lighter).
    public var faces: [MeshElement] = []
    public var hoveredFace: MeshElement?

    public init() {}

    public var isEmpty: Bool {
        lines.isEmpty && points.isEmpty && labels.isEmpty && polygon.isEmpty && faces.isEmpty && hoveredFace == nil
    }
}

/// A Measure pick: a point in file coordinates, and whether it snapped to a node.
public struct MeasurePick: Equatable, Sendable {
    public var point: SIMD3<Double>
    public var snapped: Bool
    /// The part it's on (−1: a volume mesh's cut; nil: unknown), so it moves with it (Edit tool).
    public var part: Int?
    /// Where it sits on the mesh (nil: a cut, a line or a CAD border), so a moving mesh carries it.
    public var anchor: MeasureAnchor?

    public init(point: SIMD3<Double>, snapped: Bool, part: Int? = nil, anchor: MeasureAnchor? = nil) {
        self.point = point
        self.snapped = snapped
        self.part = part
        self.anchor = anchor
    }
}

/// A point on a triangle of a part, by its corners and weights: it follows the mesh when the
/// nodes move (§5.13).
public struct MeasureAnchor: Equatable, Sendable {
    public var part: Int
    public var nodes: SIMD3<UInt32>
    public var weights: SIMD3<Double>

    public init(part: Int, nodes: SIMD3<UInt32>, weights: SIMD3<Double>) {
        self.part = part
        self.nodes = nodes
        self.weights = weights
    }

    /// The point in file coordinates, where the nodes are now (and the Edit tool shows the part).
    public func position(in model: MeshModel, edits: EditTransforms) -> SIMD3<Double> {
        func node(_ n: UInt32) -> SIMD3<Double> { model.filePosition(ofNode: Int(n), inPart: part, edits: edits) }
        return weights.x * node(nodes.x) + weights.y * node(nodes.y) + weights.z * node(nodes.z)
    }
}

/// The overlay's GPU side: small buffers made when it changes, the labels' text as textures.
struct MeasureDraws {
    var lines: (buffer: any MTLBuffer, count: Int)?
    var points: (buffer: any MTLBuffer, count: Int)?
    /// Three model-relative positions per triangle.
    var polygon: (buffer: any MTLBuffer, count: Int)?
    var labels: [(label: MeasureLabel, anchor: SIMD3<Float>, ink: MeasureOverlay.Ink, offset: SIMD2<Float>)] = []
    var faces: HighlightDraws?
    var hoveredFace: HighlightDraws?
}

/// A label's text, white coverage on black, at the display's pixels per point.
struct MeasureLabel {
    let text: String
    let small: Bool
    let texture: any MTLTexture
    /// Pixels.
    let size: SIMD2<Float>
    let pixelsPerPoint: Double

    static let cornerRadius = 6.0

    init?(_ text: String, small: Bool, pixelsPerPoint scale: Double, device: any MTLDevice) {
        let fontSize = small ? 10.0 : 12.0, height = small ? 17.0 : 22.0, padding = small ? 5.0 : 8.0
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white]))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let textWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let width = Int(((ceil(textWidth) + 2 * padding) * scale).rounded(.up))
        let pixelHeight = Int((height * scale).rounded(.up))
        guard let bitmap = CGContext(data: nil, width: width, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: width,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.textPosition = CGPoint(x: padding, y: (height - ascent - descent) / 2 + descent)
        CTLineDraw(line, bitmap)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: pixelHeight, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor), let data = bitmap.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, pixelHeight), mipmapLevel: 0, withBytes: data, bytesPerRow: width)
        texture.label = "Measure label"
        self.text = text
        self.small = small
        self.texture = texture
        self.size = SIMD2(Float(width), Float(pixelHeight))
        self.pixelsPerPoint = scale
    }
}

extension MeshRenderer {
    // MARK: - Picking a point

    /// The visible point under a point of the view (points, y up) in the last frame, in file
    /// coordinates, or nil. `snap`: the nearest node, CAD vertex or line end within `MeasureOverlay.Point.reach`, if any.
    public func pickPoint(atViewPoint point: CGPoint, snap: Bool, aids: PickAids,
                          completion: @escaping @MainActor (MeasurePick?) -> Void) {
        guard let (x, y) = pixel(ofViewPoint: point) else {
            completion(nil)
            return
        }
        pickPoint(pixelX: x, y: y, snap: snap, aids: aids, completion: completion)
    }

    /// The same at a pixel (texture coordinates, y down), for tests. The GPU copies the few pixels
    /// around it; the CPU looks only at the element they show (no scan of the model).
    public func pickPoint(pixelX x: Int, y: Int, snap: Bool, aids: PickAids,
                          completion: @escaping @MainActor (MeasurePick?) -> Void) {
        guard let mesh, let target = partIDs.resolved else {
            completion(nil)
            return
        }
        let start = ContinuousClock.now
        let geometry = lastFrameGeometry ?? self.geometry
        let pixelsPerPoint = Double(target.width) / max(Double(geometry.size.width), 1)
        let model = mesh.model
        let picker = MeasurePicker(
            model: model, aids: aids,
            matrix: geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: sceneBounds),
            width: Double(target.width), height: Double(target.height), pixelsPerPoint: pixelsPerPoint,
            planes: sections.map(\.plane), edits: edits, partTransforms: shownTransforms,
            cellTriangles: qualityHidesSurfaces ? { [weak self] cell in
                MainActor.assumeIsolated { self?.qualityCellTriangles(cell) ?? [] }
            } : nil)
        let reach = snap ? MeasurePicker.snapReach : MeasurePicker.surfaceReach
        partIDs.pick(x: x, y: y, radius: Int((reach * pixelsPerPoint).rounded(.up))) { region in
            let found = region.flatMap { picker.pick(in: $0, snap: snap) }
            Diagnostics.log.debug("Measure pick: \(Self.milliseconds(since: start), format: .fixed(precision: 2)) ms")
            completion(found.map { MeasurePick(point: $0.point + model.origin, snapped: $0.snapped, part: $0.part, anchor: $0.anchor) })
        }
    }

    /// Where a point in file coordinates is in the view (points, y up) in the last frame, or nil
    /// (behind the eye). For dragging the Measure tool's points.
    public func viewPoint(ofFilePoint p: SIMD3<Double>) -> CGPoint? {
        guard let model = mesh?.model else { return nil }
        let geometry = lastFrameGeometry ?? self.geometry
        let clip = geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: sceneBounds)
            * SIMD4<Float>(SIMD3<Float>(p - model.origin), 1)
        guard clip.w > 0 else { return nil }
        return CGPoint(x: (Double(clip.x / clip.w) + 1) / 2 * Double(geometry.size.width),
                       y: (Double(clip.y / clip.w) + 1) / 2 * Double(geometry.size.height))
    }

    // MARK: - Drawing

    /// Shows the Measure tool's drawing over the model (nil: nothing). Builds a few tiny buffers
    /// (a label's texture only when its text changes); the model isn't touched. `aids` give
    /// mesh feature faces their triangles.
    public func setMeasureOverlay(_ overlay: MeasureOverlay?, aids: PickAids = PickAids()) {
        let overlay = overlay?.isEmpty == true ? nil : overlay
        guard overlay != measureOverlay || aids.topology !== measureAids?.topology else { return }
        let facesChanged = overlay?.faces != measureOverlay?.faces || aids.topology !== measureAids?.topology
        let hoverChanged = overlay?.hoveredFace != measureOverlay?.hoveredFace || aids.topology !== measureAids?.topology
        measureOverlay = overlay
        measureAids = aids
        measureDraws = makeMeasureDraws(rebuildFaces: facesChanged, rebuildHover: hoverChanged)
        // Hovering waits for the next display pass; a click shows at once.
        if hoverChanged && !facesChanged { requestFrame() } else { drawNowIfPossible() }
    }

    /// Shows the Contour tool's probes (nil: none): points and labels only, over the model.
    public func setProbeOverlay(_ overlay: MeasureOverlay?) {
        let overlay = overlay?.isEmpty == true ? nil : overlay
        guard overlay != probeOverlay else { return }
        let hoverOnly = overlay?.points.dropLast() == probeOverlay?.points.dropLast()
        probeOverlay = overlay
        probeDraws = makeOverlayDraws(overlay, old: probeDraws)
        // Hovering waits for the next display pass; a click shows at once.
        if hoverOnly { requestFrame() } else { drawNowIfPossible() }
    }

    func makeMeasureDraws(rebuildFaces: Bool = true, rebuildHover: Bool = true) -> MeasureDraws? {
        makeOverlayDraws(measureOverlay, old: measureDraws, rebuildFaces: rebuildFaces, rebuildHover: rebuildHover)
    }

    func makeOverlayDraws(_ overlay: MeasureOverlay?, old: MeasureDraws?, rebuildFaces: Bool = true, rebuildHover: Bool = true) -> MeasureDraws? {
        guard let overlay, let model = mesh?.model else { return nil }
        var draws = MeasureDraws()
        func relative(_ p: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(p - model.origin) }
        func buffer<T>(_ items: [T], _ label: String) -> (any MTLBuffer, Int)? {
            guard !items.isEmpty else { return nil }
            let buffer = items.withUnsafeBytes { context.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            buffer?.label = label
            return buffer.map { ($0, items.count) }
        }
        // Halos first, under every line.
        var lines: [MVMeasureLine] = []
        for line in overlay.lines where line.halo {
            lines.append(MVMeasureLine(a: SIMD4(relative(line.a), Float(line.width / 2 + 1.25)),
                                       b: SIMD4(relative(line.b), line.dashed ? 4 : 0), color: SIMD4(1, 1, 1, 0.75)))
        }
        for line in overlay.lines {
            lines.append(MVMeasureLine(a: SIMD4(relative(line.a), Float(line.width / 2)),
                                       b: SIMD4(relative(line.b), line.dashed ? 4 : 0), color: color(line.ink)))
        }
        draws.lines = buffer(lines, "Measure lines")
        let accent = color(.accent)
        let points = overlay.points.map { point -> MVMeasurePoint in
            let p = relative(point.position)
            return MVMeasurePoint(position: SIMD4(p, MeasureOverlay.Point.radius), color: SIMD4(1, 1, 1, 1), ring: SIMD4(accent.x, accent.y, accent.z, 0.62))
        }
        draws.points = buffer(points, "Measure points")
        if overlay.polygon.count > 2 {
            var fan: [Float] = []
            let first = relative(overlay.polygon[0])
            for i in 1..<(overlay.polygon.count - 1) {
                for p in [first, relative(overlay.polygon[i]), relative(overlay.polygon[i + 1])] { fan += [p.x, p.y, p.z] }
            }
            draws.polygon = buffer(fan, "Measure polygon").map { ($0.0, fan.count / 9) }
        }
        let scale = Double(view?.window?.backingScaleFactor ?? 2)
        for label in overlay.labels {
            let small = label.ink != .accent
            let reused = old?.labels.first { $0.label.text == label.text && $0.label.small == small && $0.label.pixelsPerPoint == scale }?.label
            guard let made = reused ?? MeasureLabel(label.text, small: small, pixelsPerPoint: scale, device: context.device) else { continue }
            draws.labels.append((made, relative(label.anchor), label.ink, SIMD2<Float>(label.offset)))
        }
        let aids = measureAids ?? PickAids()
        draws.faces = rebuildFaces ? makeHighlight(overlay.faces, aids: aids) : old?.faces
        draws.hoveredFace = rebuildHover ? overlay.hoveredFace.flatMap { makeHighlight([$0], aids: aids) } : old?.hoveredFace
        return draws
    }

    /// Linear RGB: the accent color, or the axis indicator's colors (SceneHelpers.metal).
    private func color(_ ink: MeasureOverlay.Ink) -> SIMD4<Float> {
        switch ink {
        case .accent: SIMD4(outlineColor, 1)
        case .x: SIMD4(0.80, 0.06, 0.05, 1)
        case .y: SIMD4(0.10, 0.55, 0.08, 1)
        case .z: SIMD4(0.06, 0.20, 0.90, 1)
        }
    }

    /// Faces (on the surface, depth tested), then over everything: the polygon's tint, lines,
    /// points and labels. Same pass, the pick image untouched.
    func encodeMeasure(_ encoder: any MTLRenderCommandEncoder, pipelines: SamplePipelines,
                       frame: MVFrameUniforms, pixelsPerPoint: Double) {
        if var draws = probeDraws {
            encodeOverlay(&draws, encoder, pipelines: pipelines, frame: frame, pixelsPerPoint: pixelsPerPoint)
            probeDraws = draws
        }
        if var draws = measureDraws {
            encodeOverlay(&draws, encoder, pipelines: pipelines, frame: frame, pixelsPerPoint: pixelsPerPoint)
            measureDraws = draws
        }
    }

    /// One overlay (the Measure tool's or the probes'). Labels made again at a new display scale.
    private func encodeOverlay(_ draws: inout MeasureDraws, _ encoder: any MTLRenderCommandEncoder, pipelines: SamplePipelines,
                               frame: MVFrameUniforms, pixelsPerPoint: Double) {
        guard let mesh else { return }
        if draws.faces != nil || draws.hoveredFace != nil {
            prepareHighlights(encoder, mesh: mesh, frame: frame)
            if let hovered = draws.hoveredFace {
                encodeHighlight(hovered, hovered: true, encoder: encoder, pipelines: pipelines.highlight, mesh: mesh, pixelsPerPoint: pixelsPerPoint)
            }
            if let faces = draws.faces {
                encodeHighlight(faces, hovered: false, encoder: encoder, pipelines: pipelines.highlight, mesh: mesh, pixelsPerPoint: pixelsPerPoint)
            }
        }
        // The window moved to a display with another scale: the labels again, sharp.
        if draws.labels.contains(where: { $0.label.pixelsPerPoint != pixelsPerPoint }) {
            draws.labels = draws.labels.compactMap { item in
                MeasureLabel(item.label.text, small: item.label.small, pixelsPerPoint: pixelsPerPoint, device: context.device)
                    .map { ($0, item.anchor, item.ink, item.offset) }
            }
        }
        var frame = frame
        encoder.setDepthStencilState(context.noDepth)
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        func set(_ uniforms: MVMeasureUniforms) {
            var uniforms = uniforms
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<MVMeasureUniforms>.stride, index: Int(MVBufferHighlight))
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVMeasureUniforms>.stride, index: Int(MVBufferHighlight))
        }
        if let (buffer, count) = draws.polygon {
            var tint = MVHighlightUniforms(color: SIMD4(outlineColor, 0.18), first: 0, part: 0, placed: 0, size: 0)
            encoder.setRenderPipelineState(pipelines.highlight.points)
            encoder.setVertexBuffer(buffer, offset: 0, index: Int(MVBufferHighlightList))
            encoder.setVertexBytes(&tint, length: MemoryLayout<MVHighlightUniforms>.stride, index: Int(MVBufferHighlight))
            encoder.setFragmentBytes(&tint, length: MemoryLayout<MVHighlightUniforms>.stride, index: Int(MVBufferHighlight))
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count * 3)
        }
        let scale = MVMeasureUniforms(color: .zero, anchor: .zero, label: .zero, size: Float(pixelsPerPoint), reserved: (0, 0, 0))
        if let (buffer, count) = draws.lines, count > 0 {
            encoder.setRenderPipelineState(pipelines.measure.lines)
            encoder.setVertexBuffer(buffer, offset: 0, index: Int(MVBufferHighlightList))
            set(scale)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        if let (buffer, count) = draws.points, count > 0 {
            encoder.setRenderPipelineState(pipelines.measure.points)
            encoder.setVertexBuffer(buffer, offset: 0, index: Int(MVBufferHighlightList))
            set(scale)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        guard !draws.labels.isEmpty else { return }
        encoder.setRenderPipelineState(pipelines.measure.label)
        let ppp = Float(pixelsPerPoint)
        for item in draws.labels {
            var background = color(item.ink)
            background.w = 0.92
            if item.ink == .accent { background = SIMD4(0.02, 0.02, 0.025, 0.82) }
            encoder.setFragmentTexture(item.label.texture, index: 0)
            set(MVMeasureUniforms(color: background, anchor: SIMD4(item.anchor, 1),
                                  label: SIMD4(item.label.size.x, item.label.size.y, item.offset.x * ppp, item.offset.y * ppp),
                                  size: Float(MeasureLabel.cornerRadius * pixelsPerPoint), reserved: (0, 0, 0)))
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }
}

/// The Measure tool's pipelines: over everything, the pick image untouched.
struct MeasurePipelines: Sendable {
    let lines: any MTLRenderPipelineState
    let points: any MTLRenderPipelineState
    let label: any MTLRenderPipelineState

    init(device: any MTLDevice, library: any MTLLibrary, sampleCount: Int) throws {
        func function(_ name: String) throws -> any MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw RenderContext.SetupError.missingFunction(name) }
            return function
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .zero // the image stays opaque
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .one
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.colorAttachments[1].writeMask = []
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount

        descriptor.label = "Measure lines"
        descriptor.vertexFunction = try function("measure_line_vertex")
        descriptor.fragmentFunction = try function("measure_line_fragment")
        lines = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Measure points"
        descriptor.vertexFunction = try function("measure_point_vertex")
        descriptor.fragmentFunction = try function("measure_point_fragment")
        points = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Measure label"
        descriptor.vertexFunction = try function("measure_label_vertex")
        descriptor.fragmentFunction = try function("measure_label_fragment")
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one // premultiplied
        label = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
