import MeshCore
import MeshShaderTypes
import Metal
import simd

/// What the Cell Quality view shows (DESIGN.md §8.10): the cells colored by a measure (volume
/// meshes: on the section's cut), or only the bad ones (volume meshes: their faces, the boundary
/// hidden; others: the bad faces). The colors read the engine's buffer of that measure.
public struct QualityDisplay: Equatable {
    public var engine: QualityEngine
    public var metric: QualityMetric
    public var threshold: Double
    public var scale: QualityScale
    public var colors: Bool
    public var badOnly: Bool
    /// Changed each time the bad cells' faces are made again (the frame draws the new ones).
    public var facesVersion: Int

    public init(engine: QualityEngine, metric: QualityMetric, threshold: Double, scale: QualityScale,
                colors: Bool, badOnly: Bool, facesVersion: Int = 0) {
        self.engine = engine
        self.metric = metric
        self.threshold = threshold
        self.scale = scale
        self.colors = colors
        self.badOnly = badOnly
        self.facesVersion = facesVersion
    }

    public static func == (a: QualityDisplay, b: QualityDisplay) -> Bool {
        a.engine === b.engine && a.metric == b.metric && a.threshold == b.threshold && a.scale == b.scale
            && a.colors == b.colors && a.badOnly == b.badOnly && a.facesVersion == b.facesVersion
    }

    var mode: UInt32 {
        (colors ? UInt32(MVQualityShowColors) : 0) | (badOnly ? UInt32(MVQualityShowBadOnly) : 0)
    }
}

extension MeshRenderer {
    /// Shows Cell Quality's colors or bad cells (nil: off). Nothing is rebuilt: the next frame reads
    /// the measure's buffer with the new threshold and scale.
    public func setQuality(_ new: QualityDisplay?) {
        let shown = new.flatMap { $0.mode != 0 && $0.engine.values($0.metric) != nil ? $0 : nil }
        guard shown != quality else { return }
        quality = shown
        if selectedHighlight != nil || hoveredHighlight != nil { refreshVolumeCellHighlights() }
        drawNowIfPossible()
    }

    /// Volume meshes showing only their bad cells: the boundary isn't drawn.
    var qualityHidesSurfaces: Bool {
        guard let quality else { return false }
        return quality.badOnly && quality.engine.isVolume
    }

    func qualityUniforms(_ quality: QualityDisplay, pixelsPerPoint: Double) -> MVQualityUniforms {
        var u = quality.engine.uniforms(quality.metric, threshold: quality.threshold)
        u.mode = quality.mode
        u.low = Float(quality.scale.low)
        u.high = Float(quality.scale.high)
        u.logScale = quality.scale.isLog ? 1 : 0
        u.badHigh = quality.metric.badIsHigh ? 1 : 0
        u.edgeHalfWidth = Float(max(display.meshEdgeWidth * 0.5 * pixelsPerPoint, 0.5))
        return u
    }

    /// Meshes without volume cells: the surface pipeline that colors faces by their cell, its
    /// buffers bound; nil when the view doesn't need it.
    func qualitySurfacePipeline(_ encoder: any MTLRenderCommandEncoder, sampleCount: Int,
                                pixelsPerPoint: Double) -> (any MTLRenderPipelineState)? {
        guard let quality, !quality.engine.isVolume, let values = quality.engine.values(quality.metric),
              let cells = quality.engine.triangleCells, let pipelines = try? context.quality(sampleCount: sampleCount) else { return nil }
        var u = qualityUniforms(quality, pixelsPerPoint: pixelsPerPoint)
        encoder.setFragmentBytes(&u, length: MemoryLayout<MVQualityUniforms>.stride, index: Int(MVBufferQuality))
        encoder.setFragmentBuffer(values, offset: 0, index: Int(MVBufferQualityValues))
        encoder.setFragmentBuffer(cells, offset: 0, index: Int(MVBufferQualityCells))
        return pipelines.surface
    }

    /// The section's cut reads the measure (volume meshes); off: mode 0 and a stand-in buffer.
    func bindQualityCut(_ encoder: any MTLRenderCommandEncoder, standIn: any MTLBuffer, pixelsPerPoint: Double) {
        if let quality, quality.engine.isVolume, let values = quality.engine.values(quality.metric) {
            var u = qualityUniforms(quality, pixelsPerPoint: pixelsPerPoint)
            encoder.setFragmentBytes(&u, length: MemoryLayout<MVQualityUniforms>.stride, index: Int(MVBufferQuality))
            encoder.setFragmentBuffer(values, offset: 0, index: Int(MVBufferQualityValues))
        } else {
            var u = MVQualityUniforms()
            encoder.setFragmentBytes(&u, length: MemoryLayout<MVQualityUniforms>.stride, index: Int(MVBufferQuality))
            encoder.setFragmentBuffer(standIn, offset: 0, index: Int(MVBufferQualityValues))
        }
    }

    /// Show Bad Cells on a volume mesh: their faces, from the last count's output (indirect draw),
    /// clipped by the sections, where the Edit tool shows the volume.
    func encodeQualityCells(_ encoder: any MTLRenderCommandEncoder, frame: MVFrameUniforms, sampleCount: Int,
                            pixelsPerPoint: Double) {
        guard let quality, qualityHidesSurfaces, let values = quality.engine.values(quality.metric),
              let triangles = quality.engine.badTriangles, let pipelines = try? context.quality(sampleCount: sampleCount) else { return }
        var frame = frame
        var volume = volumeTransform
        var u = qualityUniforms(quality, pixelsPerPoint: pixelsPerPoint)
        encoder.setRenderPipelineState(pipelines.cells)
        encoder.setDepthStencilState(context.depthTest)
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setVertexBytes(&volume, length: MemoryLayout<simd_float4x4>.stride, index: Int(MVBufferVolumeTransform))
        encoder.setVertexBuffer(triangles, offset: 0, index: Int(MVBufferSectionTriangles))
        encoder.setVertexBuffer(quality.engine.positions, offset: 0, index: Int(MVBufferPositions))
        encoder.setFragmentBytes(&u, length: MemoryLayout<MVQualityUniforms>.stride, index: Int(MVBufferQuality))
        encoder.setFragmentBuffer(values, offset: 0, index: Int(MVBufferQualityValues))
        encoder.drawPrimitives(type: .triangle, indirectBuffer: quality.engine.countStats,
                               indirectBufferOffset: QualityEngine.offset(\.draw))
    }

    /// A bad cell's faces as triangles (3 corners each, where they're shown), for its highlight
    /// when no cut shows it.
    func qualityCellTriangles(_ cell: Int) -> [SIMD3<Float>] {
        guard qualityHidesSurfaces, case .volume(let cells) = quality?.engine.cells, cell < cells.cellCount else { return [] }
        let type = cells.type(of: cell)
        guard type != .polyhedron else { return [] }
        let corners = cells.entries(of: cell).map { SIMD3<Float>(edits.apply(SIMD3<Double>(cells.position(ofNode: Int($0))), part: -1)) }
        return CellQuality.faces[Int(type.rawValue)].flatMap { face in
            (1..<(face.count - 1)).flatMap { [corners[face[0]], corners[face[$0]], corners[face[$0 + 1]]] }
        }
    }
}
