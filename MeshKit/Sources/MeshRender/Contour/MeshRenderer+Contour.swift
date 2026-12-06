import MeshCore
import MeshShaderTypes
import Metal

/// What the Contour tool shows (DESIGN.md §8.12): a field's values (or its gradient's) on the
/// surface, placed on a scale in the unit shown, in a color map, smooth or in bands.
public struct ContourDisplay: Equatable {
    public var field: FieldData
    /// The scale's ends and kind, in the unit shown.
    public var scale: ContourScale
    /// `shown = a × value + b`: from the file's unit to the one shown.
    public var a: Double
    public var b: Double
    public var palette: ContourPalette
    /// 0: smooth; else bands of one color.
    public var bands: Int

    public init(field: FieldData, scale: ContourScale, a: Double = 1, b: Double = 0, palette: ContourPalette, bands: Int) {
        self.field = field
        self.scale = scale
        self.a = a
        self.b = b
        self.palette = palette
        self.bands = bands
    }

    public static func == (x: ContourDisplay, y: ContourDisplay) -> Bool {
        x.field === y.field && x.scale == y.scale && x.a == y.a && x.b == y.b && x.palette == y.palette && x.bands == y.bands
    }

    /// Values a zone doesn't have: a neutral gray (linear light).
    static let missing = SIMD4<Float>(0.32, 0.32, 0.33, 1)

    var uniforms: MVContourUniforms {
        var u = Self.uniforms(scale: scale, a: a, b: b, bands: bands)
        switch field.location {
        case .nodes: u.valueSource = 0
        case .triangles: u.valueSource = 1
        case .parts: u.valueSource = 2
        case .coordinate(let axis, let origin):
            u.valueSource = UInt32(3 + axis)
            u.coordinateOffset = Float(origin)
        }
        return u
    }

    /// The scale, the conversion to the unit shown and the bands (contours and flows, §8.15).
    static func uniforms(scale: ContourScale, a: Double, b: Double, bands: Int) -> MVContourUniforms {
        var u = MVContourUniforms()
        u.a = Float(a)
        u.b = Float(b)
        if scale.isLog {
            u.low = Float(log10(max(scale.low, .leastNormalMagnitude)))
            u.high = Float(log10(max(scale.high, .leastNormalMagnitude)))
        } else {
            u.low = Float(scale.low)
            u.high = Float(scale.high)
        }
        u.logScale = scale.isLog ? 1 : 0
        u.bands = UInt32(max(bands, 0))
        u.missing = missing
        return u
    }
}

extension MeshRenderer {
    /// Colors the surface by a field (nil: the plain model). Nothing is rebuilt: a new field wraps
    /// its values (no copy); range, scale, map and bands are uniforms of the next frame.
    public func setContour(_ new: ContourDisplay?) {
        guard new != contour else { return }
        if let field = new?.field, contourBuffer?.field !== field {
            contourBuffer = context.buffer(wrapping: field.values, label: "Contour values").map { (field, $0) }
        } else if new == nil {
            contourBuffer = nil
        }
        contour = contourBuffer == nil ? nil : new
        drawNowIfPossible()
    }

    /// The surface pipeline that colors faces by the contour's field, its buffers bound; nil when
    /// no contour is shown.
    func contourSurfacePipeline(_ encoder: any MTLRenderCommandEncoder, sampleCount: Int) -> (any MTLRenderPipelineState)? {
        guard let contour, let values = contourBuffer?.buffer, let map = context.contourPalette(contour.palette),
              let pipelines = try? context.contour(sampleCount: sampleCount) else { return nil }
        let pipeline = mesh?.model.cad != nil ? pipelines.placedSurface : pipelines.surface
        var u = contour.uniforms
        u.a *= contourValueScale
        u.b *= contourValueScale
        if let mesh {
            u.triangleCount = UInt32(mesh.model.triangleCount)
            encoder.setFragmentBuffer(mesh.positions, offset: 0, index: Int(MVBufferPositions))
            encoder.setFragmentBuffer(mesh.vertexNodes, offset: 0, index: Int(MVBufferVertexNodes))
            encoder.setFragmentBuffer(mesh.indices, offset: 0, index: Int(MVBufferIndices))
        }
        encoder.setVertexBytes(&u, length: MemoryLayout<MVContourUniforms>.stride, index: Int(MVBufferContour))
        encoder.setFragmentBytes(&u, length: MemoryLayout<MVContourUniforms>.stride, index: Int(MVBufferContour))
        encoder.setVertexBuffer(values, offset: 0, index: Int(MVBufferContourValues))
        encoder.setFragmentBuffer(values, offset: 0, index: Int(MVBufferContourValues))
        encoder.setFragmentTexture(map, index: 0)
        return pipeline
    }
}
