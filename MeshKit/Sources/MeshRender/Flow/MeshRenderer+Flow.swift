import MeshCore
import MeshShaderTypes
import Metal
import Synchronization

/// What a flow tab draws (DESIGN.md §8.15): lines (streamlines, pathlines, a step's streaklines) or
/// arrows, with the value each point is colored by. Made once per trace; the look and the time are
/// `FlowLook`, uniforms of the next frame.
public final class FlowGeometry: Sendable {
    public let lines: FlowLines?
    /// Per point of `lines`.
    public let lineValues: [Float]
    public let arrows: FlowArrows?
    /// Per sample of `arrows`.
    public let arrowValues: [Float]
    /// Per point of `lines`: the cells its segment to the next point jumps over (`FlowLines.jumps`);
    /// segments past `FlowLook.maximumJump` aren't drawn.
    public let jumps: [Float]
    /// The segments to draw (`FlowLines.segments`), listed where the geometry is made (in the background).
    let segments: [UInt32]

    public init(lines: FlowLines?, lineValues: [Float], arrows: FlowArrows?, arrowValues: [Float], jumps: [Float] = []) {
        self.lines = lines
        self.lineValues = lineValues
        self.arrows = arrows
        self.arrowValues = arrowValues
        self.jumps = jumps.count == lines?.pointCount ? jumps : [Float](repeating: 0, count: lines?.pointCount ?? 0)
        segments = lines?.segments ?? []
    }
}

/// How a flow is drawn: its colors (as a contour's), lines or tubes and their width, the arrows'
/// length, the times shown and the animation.
public struct FlowLook: Equatable, Sendable {
    /// What runs along the lines while animating.
    public enum Animation: Sendable { case none, highlights, particles }

    public var scale: ContourScale
    public var a = 1.0
    public var b = 0.0
    public var palette = ContourPalette.rainbow
    public var bands = 0
    public var tube = false
    /// Lines: points; tubes: the radius in the model's length.
    public var width = 2.0
    /// In the model's length (the longest, with Scale by Magnitude).
    public var arrowLength = 1.0
    /// The arrows' length alone, times `arrowLength` (their thickness stays).
    public var arrowStretch: Float = 1
    /// The arrows' thickness alone, times what `arrowLength` gives (their length stays).
    public var arrowThickness: Float = 1
    /// How far along the arrow its point is: 0 its tail, ½ its middle, 1 its tip.
    public var arrowAnchor: Float = 0.5
    /// Flat arrows (in their surface, else facing the viewer); else a shaft and a cone.
    public var arrowFlat = false
    /// Scale by Magnitude: the speed of the longest arrow; 0: all one length.
    public var arrowMaxSpeed: Float = 0
    /// Scale by Surrounding Cells: each arrow times its cell's size ÷ the typical one's.
    public var arrowCellScaled = false
    /// Points with times outside are hidden (pathlines: from the start step to the step shown).
    public var times: ClosedRange<Float> = -.infinity ... .infinity
    /// The time between highlights or particles running along the lines (a release); 0: still.
    public var spacing: Float = 0
    public var animation = Animation.none
    /// Off: only the animation is drawn (the lines are still traced).
    public var linesShown = true
    /// Particles: their size in points.
    public var particleSize = 6.0
    /// One color for everything (sRGB); nil: colored by the values.
    public var solid: SIMD3<Float>?
    /// Segments jumping over more cells than this aren't drawn (a uniform: nothing rebuilt).
    public var maximumJump: Float = .infinity

    public init(scale: ContourScale) { self.scale = scale }
}

/// The flow's buffers and look.
struct FlowBuffers {
    let geometry: FlowGeometry
    var look: FlowLook
    /// The releases so far (`setFlowPhase`).
    var phase = 0.0
    let positions: (any MTLBuffer)?
    let times: (any MTLBuffer)?
    let values: (any MTLBuffer)?
    let segments: (any MTLBuffer)?
    let segmentCount: Int
    let jumps: (any MTLBuffer)?
    let arrowPositions: (any MTLBuffer)?
    let arrowDirections: (any MTLBuffer)?
    let arrowValues: (any MTLBuffer)?
    let arrowSpeeds: (any MTLBuffer)?
    let arrowFacings: (any MTLBuffer)?
    let arrowDurations: (any MTLBuffer)?
    /// Particles: each line's points and particles (`MVFlowParticleLine`), for `particleSpacing`.
    var particleLines: (any MTLBuffer)?
    var particleCount = 0
    var particleSpacing: Float = 0
}

/// The particles along each line (DESIGN.md §8.15): one released every `spacing` of time, so a line
/// lasting `d` holds ⌈d ÷ spacing⌉ (the release rate × their lifetime), at most `limit` in all.
enum FlowParticles {
    static let limit = 1_000_000

    static func lines(_ lines: FlowLines, spacing: Float) -> (lines: [MVFlowParticleLine], count: Int) {
        guard spacing > 0, spacing.isFinite else { return ([], 0) }
        var counts = (0..<lines.lineCount).map { k -> Int in
            let r = lines.line(k)
            guard r.count > 1 else { return 0 }
            let duration = abs(lines.times[r.upperBound - 1] - lines.times[r.lowerBound])
            return duration > 0 ? Int(min((duration / spacing).rounded(.up), Float(limit))) : 0
        }
        let total = counts.reduce(0, +)
        if total > limit {
            let shrink = Double(limit) / Double(total)
            counts = counts.map { $0 == 0 ? 0 : max(1, Int(Double($0) * shrink)) }
        }
        var out: [MVFlowParticleLine] = []
        out.reserveCapacity(counts.count)
        var first: UInt32 = 0
        for (k, n) in counts.enumerated() {
            let r = lines.line(k)
            out.append(MVFlowParticleLine(first: UInt32(r.lowerBound), last: UInt32(max(r.upperBound - 1, r.lowerBound)),
                                          firstParticle: first, count: UInt32(n)))
            first += UInt32(n)
        }
        return (out, Int(first))
    }
}

/// The flow's two pipelines (`Flow.metal`), per sample count: depth tested and written, the pick
/// image left alone (flows aren't picked).
struct FlowPipelines: Sendable {
    let lines: any MTLRenderPipelineState
    let arrows: any MTLRenderPipelineState
    let particles: any MTLRenderPipelineState

    init(device: any MTLDevice, library: any MTLLibrary, sampleCount: Int) throws {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.colorAttachments[1].writeMask = []
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount
        descriptor.label = "Flow lines"
        descriptor.vertexFunction = library.makeFunction(name: "flow_line_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "flow_line_fragment")
        lines = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.label = "Flow arrows"
        descriptor.vertexFunction = library.makeFunction(name: "flow_arrow_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "flow_arrow_fragment")
        arrows = try device.makeRenderPipelineState(descriptor: descriptor)
        descriptor.label = "Flow particles"
        descriptor.vertexFunction = library.makeFunction(name: "flow_particle_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "flow_particle_fragment")
        particles = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

extension RenderContext {
    private static let flowPipelineCache = Mutex<[Int: FlowPipelines]>([:])

    func flowPipelines(sampleCount: Int) throws -> FlowPipelines {
        try Self.flowPipelineCache.withLock { cache in
            if let cached = cache[sampleCount] { return cached }
            let made = try FlowPipelines(device: device, library: library, sampleCount: sampleCount)
            cache[sampleCount] = made
            return made
        }
    }
}

extension MeshRenderer {
    /// The flow drawn over the model (nil: none). New geometry makes its buffers (a copy of the
    /// points, once); the same geometry with another look only changes uniforms.
    public func setFlow(_ geometry: FlowGeometry?, look: FlowLook) {
        guard let geometry else {
            guard flow != nil else { return }
            flow = nil
            return drawNowIfPossible()
        }
        if let current = flow, current.geometry === geometry {
            guard current.look != look else { return }
            flow?.look = look
            updateParticles()
            return drawNowIfPossible()
        }
        let device = context.device
        func buffer<T>(_ items: [T], _ label: String) -> (any MTLBuffer)? {
            guard !items.isEmpty else { return nil }
            let made = items.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            made?.label = label
            return made
        }
        let segments = geometry.segments
        flow = FlowBuffers(geometry: geometry, look: look, phase: flow?.phase ?? 0,
                           positions: buffer(geometry.lines?.positions ?? [], "Flow points"),
                           times: buffer(geometry.lines?.times ?? [], "Flow times"),
                           values: buffer(geometry.lineValues, "Flow values"),
                           segments: buffer(segments, "Flow segments"), segmentCount: segments.count,
                           jumps: buffer(geometry.jumps, "Flow jumps"),
                           arrowPositions: buffer(geometry.arrows?.positions ?? [], "Flow arrow positions"),
                           arrowDirections: buffer(geometry.arrows?.directions ?? [], "Flow arrow directions"),
                           arrowValues: buffer(geometry.arrowValues, "Flow arrow values"),
                           arrowSpeeds: buffer(geometry.arrows?.speeds ?? [], "Flow arrow speeds"),
                           arrowFacings: buffer(geometry.arrows?.facings ?? [], "Flow arrow facings"),
                           arrowDurations: buffer(Self.arrowTimesAndCells(geometry.arrows), "Flow arrow durations and cells"))
        updateParticles()
        drawNowIfPossible()
    }

    /// Per arrow its path's time and its cell's scale, side by side (one buffer slot).
    static func arrowTimesAndCells(_ arrows: FlowArrows?) -> [SIMD2<Float>] {
        guard let arrows else { return [] }
        return arrows.durations.indices.map {
            SIMD2(arrows.durations[$0], arrows.cellScales.indices.contains($0) ? arrows.cellScales[$0] : 1)
        }
    }

    /// The particles' lines for the look's spacing: made again only when the spacing changes (a
    /// few bytes per line), nothing per frame.
    private func updateParticles() {
        guard let current = flow else { return }
        let spacing = current.look.animation == .particles ? current.look.spacing : 0
        guard spacing != current.particleSpacing else { return }
        flow?.particleSpacing = spacing
        guard spacing > 0, let lines = current.geometry.lines else {
            flow?.particleLines = nil
            flow?.particleCount = 0
            return
        }
        let made = FlowParticles.lines(lines, spacing: spacing)
        let buffer = made.lines.isEmpty ? nil : made.lines.withUnsafeBytes {
            context.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        buffer?.label = "Flow particle lines"
        flow?.particleLines = buffer
        flow?.particleCount = buffer == nil ? 0 : made.count
    }

    /// The animation's phase: the releases so far (lines: highlights or particles), or the flow's
    /// time (arrows moving along their paths). Draws a frame.
    public func setFlowPhase(_ phase: Double) {
        guard flow != nil, flow?.phase != phase else { return }
        flow?.phase = phase
        drawNowIfPossible()
    }

    /// The particles drawn: a line lasting `d` holds ⌈d ÷ spacing⌉ (tests).
    public var flowParticleCount: Int { flow?.particleCount ?? 0 }

    /// The lines drawn (tests).
    public var flowLines: FlowLines? { flow?.geometry.lines }

    /// The arrows drawn (tests).
    public var flowArrows: FlowArrows? { flow?.geometry.arrows }

    /// The flow's look now (nil: none drawn).
    public var flowLook: FlowLook? { flow?.look }

    /// Whether flow lines, their highlights, particles or arrows are drawn (tests).
    public var drawsFlow: Bool {
        flow.map {
            ($0.segmentCount > 0 && Self.drawsLines($0.look)) || $0.particleCount > 0
                || (($0.geometry.arrows?.count ?? 0) > 0 && $0.look.linesShown)
        } ?? false
    }

    /// The lines' pipeline runs for the lines, or for their highlights alone.
    static func drawsLines(_ look: FlowLook) -> Bool {
        look.linesShown || (look.animation == .highlights && look.spacing > 0)
    }

    func encodeFlow(_ encoder: any MTLRenderCommandEncoder, frame: MVFrameUniforms, sampleCount: Int, pixelsPerPoint: Double) {
        guard let flow, let map = context.contourPalette(flow.look.palette),
              let pipelines = try? context.flowPipelines(sampleCount: sampleCount) else { return }
        var frame = frame
        let look = flow.look
        var u = MVFlowUniforms()
        u.colors = ContourDisplay.uniforms(scale: look.scale, a: look.a, b: look.b, bands: look.bands)
        u.tube = look.tube ? 1 : 0
        u.width = Float(look.tube ? look.width : look.width * 0.5 * pixelsPerPoint)
        u.timeLow = look.times.lowerBound
        u.timeHigh = look.times.upperBound
        // The whole releases wrap (a slot is taken modulo its line's count); the fraction stays exact.
        let whole = flow.phase.rounded(.down)
        u.phase = Float(flow.phase - whole)
        u.cycle = UInt32(truncatingIfNeeded: Int64(whole))
        if let arrows = flow.geometry.arrows {
            u.phase = Float(flow.phase) // the flow's time along the arrows' paths
            u.arrowSamples = UInt32(arrows.samples)
        }
        u.spacing = look.animation == .highlights ? look.spacing : 0 // the lines' highlights
        u.linesHidden = look.linesShown ? 0 : 1
        u.particleSize = Float(look.particleSize * 0.5 * pixelsPerPoint)
        u.lineCount = UInt32(flow.geometry.lines?.lineCount ?? 0)
        u.arrowLength = Float(look.arrowLength)
        u.arrowFlat = look.arrowFlat ? 1 : 0
        u.arrowStretch = look.arrowStretch
        u.arrowAnchor = look.arrowAnchor
        u.arrowThickness = look.arrowThickness
        u.arrowMaxSpeed = look.arrowMaxSpeed
        u.arrowCellScaled = look.arrowCellScaled ? 1 : 0
        u.maximumJump = look.maximumJump
        if let solid = look.solid {
            u.solid = 1
            u.solidColor = SIMD4(PartPalette.linear(solid), 1)
        }
        encoder.setDepthStencilState(context.depthTest)
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        encoder.setCullMode(.none)
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setVertexBytes(&u, length: MemoryLayout<MVFlowUniforms>.stride, index: Int(MVBufferFlow))
        encoder.setFragmentBytes(&u, length: MemoryLayout<MVFlowUniforms>.stride, index: Int(MVBufferFlow))
        encoder.setFragmentTexture(map, index: 0)
        if flow.segmentCount > 0, Self.drawsLines(look), let positions = flow.positions, let times = flow.times,
           let values = flow.values, let segments = flow.segments, let jumps = flow.jumps {
            encoder.setRenderPipelineState(pipelines.lines)
            encoder.setVertexBuffer(positions, offset: 0, index: Int(MVBufferFlowPositions))
            encoder.setVertexBuffer(times, offset: 0, index: Int(MVBufferFlowTimes))
            encoder.setVertexBuffer(values, offset: 0, index: Int(MVBufferFlowValues))
            encoder.setVertexBuffer(segments, offset: 0, index: Int(MVBufferFlowSegments))
            encoder.setVertexBuffer(jumps, offset: 0, index: Int(MVBufferFlowJumps))
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: flow.segmentCount)
        }
        if flow.particleCount > 0, look.animation == .particles, let lines = flow.particleLines, let positions = flow.positions,
           let times = flow.times, let values = flow.values, let jumps = flow.jumps {
            // The lines (if shown) plain, the dots over them.
            var dots = u
            dots.spacing = look.spacing
            encoder.setVertexBytes(&dots, length: MemoryLayout<MVFlowUniforms>.stride, index: Int(MVBufferFlow))
            encoder.setFragmentBytes(&dots, length: MemoryLayout<MVFlowUniforms>.stride, index: Int(MVBufferFlow))
            encoder.setRenderPipelineState(pipelines.particles)
            encoder.setVertexBuffer(positions, offset: 0, index: Int(MVBufferFlowPositions))
            encoder.setVertexBuffer(times, offset: 0, index: Int(MVBufferFlowTimes))
            encoder.setVertexBuffer(values, offset: 0, index: Int(MVBufferFlowValues))
            encoder.setVertexBuffer(jumps, offset: 0, index: Int(MVBufferFlowJumps))
            encoder.setVertexBuffer(lines, offset: 0, index: Int(MVBufferFlowParticleLines))
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: flow.particleCount)
        }
        if let count = flow.geometry.arrows?.count, count > 0, look.linesShown, let positions = flow.arrowPositions,
           let directions = flow.arrowDirections, let values = flow.arrowValues, let speeds = flow.arrowSpeeds,
           let facings = flow.arrowFacings, let durations = flow.arrowDurations {
            // An instance per arrow: 9 vertices flat, a shaft and a cone of 12 per side in 3D.
            encoder.setRenderPipelineState(pipelines.arrows)
            encoder.setVertexBuffer(positions, offset: 0, index: Int(MVBufferFlowArrowPositions))
            encoder.setVertexBuffer(directions, offset: 0, index: Int(MVBufferFlowArrowDirections))
            encoder.setVertexBuffer(values, offset: 0, index: Int(MVBufferFlowArrowValues))
            encoder.setVertexBuffer(speeds, offset: 0, index: Int(MVBufferFlowArrowSpeeds))
            encoder.setVertexBuffer(facings, offset: 0, index: Int(MVBufferFlowArrowFacings))
            encoder.setVertexBuffer(durations, offset: 0, index: Int(MVBufferFlowArrowDurations))
            encoder.drawPrimitives(type: .triangle, vertexStart: 0,
                                   vertexCount: look.arrowFlat ? Int(MVFlowArrowFlatVertices) : 12 * Int(MVFlowArrowSides),
                                   instanceCount: count)
        }
    }
}
