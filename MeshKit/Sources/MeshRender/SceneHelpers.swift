import AppKit
import CoreText
import MeshCore
import MeshShaderTypes
import Metal

/// The scene helpers a viewport shows (DESIGN.md §8.3). None is picked, cut by the Section plane
/// or counted when fitting the view.
public struct SceneHelperSet: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Labelled axes along the box's outer edges, with tick values in the window's unit.
    public static let axis = SceneHelperSet(rawValue: 1 << 0)
    /// Grid lines on the walls behind the model (2D: the plane).
    public static let grid = SceneHelperSet(rawValue: 1 << 1)
    public static let boundingBox = SceneHelperSet(rawValue: 1 << 2)
    /// A marker at the file's 0, 0, 0.
    public static let origin = SceneHelperSet(rawValue: 1 << 3)
    /// The small XYZ gizmo in the view's lower-left corner.
    public static let axisIndicator = SceneHelperSet(rawValue: 1 << 4)

    public static let all: SceneHelperSet = [.axis, .grid, .boundingBox, .origin, .axisIndicator]
    /// What files start with, unless Settings says otherwise.
    public static let defaults: SceneHelperSet = [.axis, .grid, .axisIndicator]
    /// What drawings (DXF) start with.
    public static let drawingDefaults: SceneHelperSet = [.axis]
}

/// A model's helper geometry, built once (on the first frame that shows a helper): the box's
/// ticks, the grid lines, the box edges and a small atlas of label text. The shaders do the rest
/// per frame on the GPU (SceneHelpers.metal).
final class SceneHelperBuffers {
    let model: MeshModel
    /// The window's unit: ticks at round values in it, and in the axis titles ("X (mm)").
    let lengthDisplay: LengthDisplay
    /// The box it was built for.
    let bounds: BoundingBox
    /// 2D models seen along an axis: that axis (nothing is drawn along it).
    let flatAxis: Int?
    var uniforms: MVHelperModel
    let segments: (any MTLBuffer)?
    /// Grid lines first, then the box's edges.
    let gridLines: Range<Int>
    let boxEdges: Range<Int>
    let labels: (any MTLBuffer)?
    /// Tick labels, then axis names, then the axis indicator's letters.
    let ticks: Range<Int>
    let names: Range<Int>
    let indicatorLetters: Range<Int>
    let atlas: (any MTLTexture)?

    /// Label text, points, and the atlas's pixels per point (sharp on Retina displays).
    static let fontSize = 10.0
    static let labelHeight = 14.0
    static let atlasScale = 2.0
    static let atlasWidth = 256

    /// Ticks along one axis: about five, at round values (1, 2 or 5 × 10ⁿ), as `index × step`.
    struct Ticks: Equatable {
        var step: Double
        var first: Int
        var count: Int

        init(step: Double, first: Int, count: Int) {
            (self.step, self.first, self.count) = (step, first, count)
        }

        init(low: Double, high: Double) {
            let span = high - low
            guard span > 0, span.isFinite else {
                (step, first, count) = (1, 0, 0)
                return
            }
            let raw = span / 5
            let magnitude = pow(10, floor(log10(raw)))
            let r = raw / magnitude
            step = (r < 1.5 ? 1 : r < 3 ? 2 : r < 7 ? 5 : 10) * magnitude
            first = Int((low / step - 1e-9).rounded(.up))
            let last = Int((high / step + 1e-9).rounded(.down))
            count = max(min(last - first + 1, 40), 0)
        }

        func value(_ i: Int) -> Double { Double(first + i) * step }

        /// A tick value as text, with as many decimals as the step needs.
        func label(_ i: Int) -> String {
            let index = first + i
            guard index != 0 else { return "0" }
            let value = Double(index) * step
            let decimals = max(0, -Int(floor(log10(step) + 1e-9)))
            let text = abs(value) >= 1e7 || decimals > 6
                ? String(format: "%.3g", value) : String(format: "%.\(decimals)f", value)
            return text.replacingOccurrences(of: "-", with: "\u{2212}")
        }
    }

    /// `bounds`: the model's box where it's shown (the Edit tool moves it), model-relative.
    init(model: MeshModel, bounds: BoundingBox? = nil, flatAxis: Int?, lengthDisplay: LengthDisplay = LengthDisplay(),
         context: RenderContext) {
        self.model = model
        self.lengthDisplay = lengthDisplay
        self.flatAxis = flatAxis
        let box = bounds ?? model.bounds
        self.bounds = box
        let low = SIMD3<Float>(box.min), high = SIMD3<Float>(box.max)
        let axes = (0..<3).filter { $0 != flatAxis && box.size[$0] > 0 }
        // Ticks in file coordinates shown in the window's unit (the model is stored relative to
        // `origin`): round values in that unit, placed back in file units.
        let scale = lengthDisplay.scale
        let ticks = (0..<3).map { axis in
            axes.contains(axis)
                ? Ticks(low: (box.min[axis] + model.origin[axis]) * scale, high: (box.max[axis] + model.origin[axis]) * scale)
                : Ticks(low: 0, high: 0)
        }
        func fileValue(_ axis: Int, _ i: Int) -> Double { ticks[axis].value(i) / scale }
        func coordinate(_ axis: Int, _ i: Int) -> Float { Float(fileValue(axis, i) - model.origin[axis]) }

        // Grid: on each wall, lines across it at the other two axes' ticks, and its border.
        var segments: [MVHelperSegment] = []
        let walls = flatAxis.map { [$0 * 2] } ?? Array(0..<6)
        for wall in walls {
            let axis = wall / 2
            for (along, across) in [((axis + 1) % 3, (axis + 2) % 3), ((axis + 2) % 3, (axis + 1) % 3)]
                where axes.contains(across) && axes.contains(along) {
                var positions = (0..<ticks[across].count).map { coordinate(across, $0) }
                positions = [low[across]] + positions.filter { $0 > low[across] && $0 < high[across] } + [high[across]]
                for position in positions {
                    var a = low, b = high
                    a[axis] = wall & 1 == 0 ? low[axis] : high[axis]
                    b[axis] = a[axis]
                    a[across] = position
                    b[across] = position
                    segments.append(MVHelperSegment(a: SIMD4(a, Float(wall)), b: SIMD4(b, 0)))
                }
            }
        }
        gridLines = 0..<segments.count
        // Box edges (2D: the plane's rectangle once).
        for axis in axes {
            let b = (axis + 1) % 3, c = (axis + 2) % 3
            for e in 0..<4 {
                if (b == flatAxis && e & 1 != 0) || (c == flatAxis && e & 2 != 0) { continue }
                var p = low
                p[b] = e & 1 == 0 ? low[b] : high[b]
                p[c] = e & 2 == 0 ? low[c] : high[c]
                var q = p
                p[axis] = low[axis]
                q[axis] = high[axis]
                segments.append(MVHelperSegment(a: SIMD4(p, -1), b: SIMD4(q, 0)))
            }
        }
        boxEdges = gridLines.upperBound..<segments.count

        // Labels: their text in an atlas, one row each (the axis letters shared by names and the indicator).
        var texts: [String] = []
        var labels: [MVHelperLabel] = []
        for axis in axes {
            for i in 0..<ticks[axis].count {
                labels.append(MVHelperLabel(coordinate: coordinate(axis, i), width: 0, axis: UInt32(axis),
                                            kind: UInt32(MVHelperLabelTick), index: Int32(clamping: ticks[axis].first + i),
                                            row: UInt32(texts.count), reserved: (0, 0)))
                texts.append(ticks[axis].label(i))
            }
        }
        self.ticks = 0..<labels.count
        // Axis titles carry the unit ("X (mm)"); the indicator keeps the bare letters.
        let letters = ["X", "Y", "Z"]
        let letterRows = axes.map { axis -> UInt32 in
            texts.append(letters[axis])
            return UInt32(texts.count - 1)
        }
        let nameRows = lengthDisplay.symbol().map { symbol in
            axes.map { axis -> UInt32 in
                texts.append("\(letters[axis]) (\(symbol))")
                return UInt32(texts.count - 1)
            }
        } ?? letterRows
        for (kind, rows) in [(MVHelperLabelName, nameRows), (MVHelperLabelIndicator, letterRows)] {
            for (axis, row) in zip(axes, rows) {
                labels.append(MVHelperLabel(coordinate: 0, width: 0, axis: UInt32(axis), kind: UInt32(kind), index: 0,
                                            row: row, reserved: (0, 0)))
            }
        }
        names = self.ticks.upperBound..<(self.ticks.upperBound + axes.count)
        indicatorLetters = names.upperBound..<labels.count
        let (atlas, widths) = Self.makeAtlas(texts, context: context)
        self.atlas = atlas
        var widest = SIMD3<Float>(repeating: 0)
        for i in labels.indices {
            labels[i].width = widths[Int(labels[i].row)]
            if labels[i].kind == UInt32(MVHelperLabelTick) {
                widest[Int(labels[i].axis)] = max(widest[Int(labels[i].axis)], labels[i].width)
            }
        }

        let device = context.device
        self.segments = segments.isEmpty ? nil
            : device.makeBuffer(bytes: segments, length: segments.count * MemoryLayout<MVHelperSegment>.stride, options: .storageModeShared)
        self.labels = labels.isEmpty ? nil
            : device.makeBuffer(bytes: labels, length: labels.count * MemoryLayout<MVHelperLabel>.stride, options: .storageModeShared)
        // Ticks at the box's ends: their labels can meet another axis's at a shared corner.
        var ends: UInt32 = 0
        for axis in axes where ticks[axis].count > 0 {
            let tolerance = 1e-6 * box.size[axis]
            if abs(fileValue(axis, 0) - model.origin[axis] - box.min[axis]) <= tolerance { ends |= 1 << UInt32(axis * 2) }
            if abs(fileValue(axis, ticks[axis].count - 1) - model.origin[axis] - box.max[axis]) <= tolerance {
                ends |= 1 << UInt32(axis * 2 + 1)
            }
        }
        let rows = max(texts.count, 1)
        uniforms = MVHelperModel(
            low: SIMD4(low, 0), high: SIMD4(high, 0), origin: SIMD4(SIMD3<Float>(-model.origin), 0),
            tickStep: SIMD4(Float(ticks[0].step / scale), Float(ticks[1].step / scale), Float(ticks[2].step / scale), 0),
            labelWidth: SIMD4(widest, Float(Self.labelHeight)),
            atlas: SIMD4(Float(Self.atlasWidth), Float(Double(rows) * Self.labelHeight * Self.atlasScale),
                         Float(Self.atlasScale), Float(Self.labelHeight * Self.atlasScale)),
            axes: SIMD4(axes.reduce(0) { $0 | 1 << UInt32($1) }, flatAxis.map { UInt32($0 + 1) } ?? 0, ends, 0))
    }

    /// White text on black, one row per label (coverage in one channel); and each label's width in points.
    private static func makeAtlas(_ texts: [String], context: RenderContext) -> ((any MTLTexture)?, [Float]) {
        guard !texts.isEmpty else { return (nil, []) }
        let rowHeight = Int(labelHeight * atlasScale)
        let width = atlasWidth, height = rowHeight * texts.count
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return (nil, texts.map { _ in 0 }) }
        bitmap.scaleBy(x: atlasScale, y: atlasScale)
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        var widths: [Float] = []
        for (row, text) in texts.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let textWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let padded = min(ceil(textWidth) + 2, Double(width) / atlasScale)
            widths.append(Float(padded))
            // Row 0 at the top of the image; Core Graphics counts from the bottom.
            let rowBottom = Double(texts.count - 1 - row) * labelHeight
            bitmap.textPosition = CGPoint(x: 1, y: rowBottom + (labelHeight - ascent - descent) / 2 + descent)
            CTLineDraw(line, bitmap)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = context.device.makeTexture(descriptor: descriptor), let data = bitmap.data else {
            return (nil, widths)
        }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: width)
        texture.label = "Helper labels"
        return (texture, widths)
    }
}

/// The helpers' pipelines: blended over the scene, the pick image untouched.
struct HelperPipelines: Sendable {
    let segments: any MTLRenderPipelineState
    let axes: any MTLRenderPipelineState
    let ticks: any MTLRenderPipelineState
    let markers: any MTLRenderPipelineState
    let labels: any MTLRenderPipelineState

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
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .zero
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .one
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.colorAttachments[1].writeMask = [] // never picked
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount
        descriptor.fragmentFunction = try function("helper_line_fragment")
        func make(_ label: String, _ vertex: String) throws -> any MTLRenderPipelineState {
            descriptor.label = label
            descriptor.vertexFunction = try function(vertex)
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        segments = try make("Helper segments", "helper_segment_vertex")
        axes = try make("Helper axes", "helper_axis_vertex")
        ticks = try make("Helper ticks", "helper_tick_vertex")
        markers = try make("Helper markers", "helper_marker_vertex")
        descriptor.fragmentFunction = try function("helper_label_fragment")
        labels = try make("Helper labels", "helper_label_vertex")
    }
}
