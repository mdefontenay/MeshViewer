import MeshCore
import MeshShaderTypes
import Metal
import Synchronization

/// The one Metal device, command queue, shader library and pipelines shared by every window
/// (and by a Quick Look extension's process). Created once, lazily, off the main thread:
/// the first file read touches `shared` in the background.
public final class RenderContext: Sendable {
    public let device: any MTLDevice
    public let queue: any MTLCommandQueue
    public let library: any MTLLibrary
    /// The pipelines that draw into the multisampled pass (the default, 4×).
    let multisampled: SamplePipelines
    /// The same without anti-aliasing: built the first time it's used (Settings), never otherwise.
    private let singleSampled = Mutex<SamplePipelines?>(nil)
    /// The Section tool's pipelines, by sample count: built the first time it's used.
    private let sectionPipelines = Mutex<[Int: SectionPipelines]>([:])
    /// Cell Quality's kernels, and its pipelines by sample count: built the first time they're used.
    private let qualityKernelCache = Mutex<QualityKernels?>(nil)
    private let qualityPipelineCache = Mutex<[Int: QualityPipelines]>([:])
    /// The Contour tool's pipelines by sample count, its gradient kernels and color maps
    /// (RenderContext+Contour.swift): made the first time they're used.
    let contourPipelineCache = Mutex<[Int: ContourPipelines]>([:])
    let contourKernelCache = Mutex<ContourKernels?>(nil)
    let contourPaletteCache = Mutex<[ContourPalette: any MTLTexture]>([:])
    /// One identity matrix, bound where a shader declares part transforms that a draw doesn't
    /// read (Metal's validation wants a buffer as long as one element).
    nonisolated(unsafe) let identityTransform: any MTLBuffer // written once, here; only read after
    /// Draws the selection outline over the finished image.
    let outlinePipeline: any MTLRenderPipelineState
    let depthTest: any MTLDepthStencilState
    let noDepth: any MTLDepthStencilState
    /// Highlights: drawn where nothing is nearer, without writing depth.
    let depthTestNoWrite: any MTLDepthStencilState
    /// Only where nothing has been drawn (the depth still cleared): the section plane's tint.
    let backgroundOnly: any MTLDepthStencilState
    /// The surface pass with the Section fill: depth tested as usual, and every layer, in front or
    /// hidden, flips its part's stencil bit (`FillGroups`), by bit 0–7.
    let depthTestParity: [any MTLDepthStencilState]
    /// The parity alone (several sections, one seen from its kept side): every layer flips its
    /// bit and none is drawn (the depth test never passes), by bit 0–7.
    let parityOnly: [any MTLDepthStencilState]
    /// Section fill: the plane drawn where any parity bit is odd (inside material), depth tested and written.
    let sectionFill: any MTLDepthStencilState
    /// The same where one bit is odd (the parts of that bit, then colored by the part cut), by bit 0–7.
    let sectionFillBit: [any MTLDepthStencilState]
    /// Draws the outline of the Section fill over the finished image.
    let sectionOutlinePipeline: any MTLRenderPipelineState

    /// Drawable formats every viewport uses.
    public static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb
    /// Depth, and a stencil for the Section tool's fill (one parity bit per sample, DESIGN.md §8.6).
    public static let depthFormat = MTLPixelFormat.depth32Float_stencil8
    /// Part id + 1 and CAD face + 1 per pixel.
    public static let partIDFormat = MTLPixelFormat.rg32Uint
    /// The default sample count (4× MSAA); 1 is the other one offered (Anti-aliasing off).
    public static let sampleCount = 4

    public enum SetupError: Error {
        case noMetalDevice
        case noCommandQueue
        case noBuffer
        case noDepthState
        case missingFunction(String)
    }

    /// The shared context, or nil when the Mac has no usable GPU.
    public static let shared: RenderContext? = {
        do { return try RenderContext() } catch {
            Diagnostics.log.error("Metal setup failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }()

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw SetupError.noMetalDevice }
        guard let queue = device.makeCommandQueue() else { throw SetupError.noCommandQueue }
        self.device = device
        self.queue = queue
        // Shaders are precompiled into the package's default.metallib, never compiled at run time.
        let library = try device.makeDefaultLibrary(bundle: .module)
        self.library = library
        var identity = matrix_identity_float4x4
        guard let identityTransform = device.makeBuffer(bytes: &identity, length: MemoryLayout<simd_float4x4>.stride)
        else { throw SetupError.noBuffer }
        identityTransform.label = "Identity transform"
        self.identityTransform = identityTransform

        multisampled = try SamplePipelines(device: device, library: library, sampleCount: Self.sampleCount)

        let outline = MTLRenderPipelineDescriptor()
        outline.label = "Selection outline"
        outline.vertexFunction = library.makeFunction(name: "background_vertex")
        outline.fragmentFunction = library.makeFunction(name: "outline_fragment")
        outline.colorAttachments[0].pixelFormat = Self.colorFormat
        outline.colorAttachments[0].isBlendingEnabled = true
        outline.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        outline.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        outlinePipeline = try device.makeRenderPipelineState(descriptor: outline)
        outline.label = "Section fill outline"
        outline.fragmentFunction = library.makeFunction(name: "section_outline_fragment")
        sectionOutlinePipeline = try device.makeRenderPipelineState(descriptor: outline)

        // Reverse-Z (DESIGN.md §3): depth 1 at the near plane, cleared to 0, nearer wins.
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .greater
        test.isDepthWriteEnabled = true
        let none = MTLDepthStencilDescriptor()
        none.depthCompareFunction = .always
        none.isDepthWriteEnabled = false
        let readOnly = MTLDepthStencilDescriptor()
        readOnly.depthCompareFunction = .greaterEqual
        readOnly.isDepthWriteEnabled = false
        let background = MTLDepthStencilDescriptor()
        background.depthCompareFunction = .greater
        background.isDepthWriteEnabled = false
        guard let backgroundOnly = device.makeDepthStencilState(descriptor: background) else { throw SetupError.noDepthState }
        self.backgroundOnly = backgroundOnly
        func parityState(_ bit: Int, drawn: Bool) throws -> any MTLDepthStencilState {
            let parity = MTLDepthStencilDescriptor()
            parity.depthCompareFunction = drawn ? .greater : .never
            parity.isDepthWriteEnabled = drawn
            let flip = MTLStencilDescriptor()
            flip.stencilCompareFunction = .always
            flip.depthStencilPassOperation = .invert
            flip.depthFailureOperation = .invert // hidden layers count too
            flip.writeMask = 1 << UInt32(bit)
            parity.frontFaceStencil = flip
            parity.backFaceStencil = flip
            guard let state = device.makeDepthStencilState(descriptor: parity) else { throw SetupError.noDepthState }
            return state
        }
        let parityStates = try (0..<8).map { try parityState($0, drawn: true) }
        parityOnly = try (0..<8).map { try parityState($0, drawn: false) }
        let fill = MTLDepthStencilDescriptor()
        fill.depthCompareFunction = .greaterEqual
        fill.isDepthWriteEnabled = true
        func odd(_ mask: UInt32) throws -> any MTLDepthStencilState {
            let odd = MTLStencilDescriptor()
            odd.stencilCompareFunction = .notEqual // the masked bits odd (reference 0)
            odd.readMask = mask
            odd.writeMask = 0
            fill.frontFaceStencil = odd
            fill.backFaceStencil = odd
            guard let state = device.makeDepthStencilState(descriptor: fill) else { throw SetupError.noDepthState }
            return state
        }
        let sectionFill = try odd(0xFF)
        sectionFillBit = try (0..<8).map { try odd(1 << UInt32($0)) }
        self.depthTestParity = parityStates
        self.sectionFill = sectionFill
        guard let depthTest = device.makeDepthStencilState(descriptor: test),
              let noDepth = device.makeDepthStencilState(descriptor: none),
              let depthTestNoWrite = device.makeDepthStencilState(descriptor: readOnly)
        else { throw SetupError.noDepthState }
        self.depthTest = depthTest
        self.noDepth = noDepth
        self.depthTestNoWrite = depthTestNoWrite
    }

    /// The Section tool's kernels and pipelines for a pass with this many samples (DESIGN.md §8.6).
    func section(sampleCount: Int) throws -> SectionPipelines {
        try sectionPipelines.withLock { cache in
            if let cached = cache[sampleCount] { return cached }
            let made = try SectionPipelines(device: device, library: library, sampleCount: sampleCount)
            cache[sampleCount] = made
            return made
        }
    }

    /// Builds the Section tool's pipelines ahead (in the background, the first time it's used).
    public func prepareSection() throws {
        _ = try section(sampleCount: Self.sampleCount)
    }

    /// Cell Quality's kernels (DESIGN.md §8.10), built off the main thread the first time.
    @concurrent func qualityKernels() async throws -> QualityKernels {
        try qualityKernelCache.withLock { cache in
            if let cache { return cache }
            let made = try QualityKernels(device: device, library: library)
            cache = made
            return made
        }
    }

    /// Cell Quality's pipelines for a pass with this many samples.
    func quality(sampleCount: Int) throws -> QualityPipelines {
        try qualityPipelineCache.withLock { cache in
            if let cached = cache[sampleCount] { return cached }
            let made = try QualityPipelines(device: device, library: library, sampleCount: sampleCount)
            cache[sampleCount] = made
            return made
        }
    }

    /// Builds Cell Quality's kernels and pipelines ahead (in the background, the first time it's used).
    @concurrent public func prepareQuality() async throws {
        _ = try await qualityKernels()
        _ = try quality(sampleCount: Self.sampleCount)
    }

    /// The pipelines for a pass with this many samples (4 or 1).
    func pipelines(sampleCount: Int) -> SamplePipelines {
        guard sampleCount != Self.sampleCount else { return multisampled }
        return singleSampled.withLock { cached in
            if let cached { return cached }
            do {
                let made = try SamplePipelines(device: device, library: library, sampleCount: 1)
                cached = made
                return made
            } catch {
                Diagnostics.log.error("Single-sample pipelines failed: \(error.localizedDescription, privacy: .public)")
                return multisampled
            }
        }
    }
}

/// The pipelines that depend on the pass's sample count.
struct SamplePipelines: Sendable {
    /// For meshes, and for CAD models (`placed`: one part per draw, through its transform).
    let mesh: ScenePipelines
    let placed: ScenePipelines
    let background: any MTLRenderPipelineState
    /// Copies the part id attachment out of tile memory (see `part_id_resolve`).
    let partIDResolve: any MTLRenderPipelineState
    /// Hovered and selected elements (Highlight.metal).
    let highlight: HighlightPipelines
    /// Axis, grid, box, origin and axis indicator (SceneHelpers.metal).
    let helpers: HelperPipelines
    /// The Measure tool's points, lines and label (Measure.metal).
    let measure: MeasurePipelines

    init(device: any MTLDevice, library: any MTLLibrary, sampleCount: Int) throws {
        mesh = try ScenePipelines(device: device, library: library, placed: false, sampleCount: sampleCount)
        placed = try ScenePipelines(device: device, library: library, placed: true, sampleCount: sampleCount)
        highlight = try HighlightPipelines(device: device, library: library, sampleCount: sampleCount)
        helpers = try HelperPipelines(device: device, library: library, sampleCount: sampleCount)
        measure = try MeasurePipelines(device: device, library: library, sampleCount: sampleCount)

        let background = MTLRenderPipelineDescriptor()
        background.label = "Background"
        background.vertexFunction = library.makeFunction(name: "background_vertex")
        background.fragmentFunction = library.makeFunction(name: "background_fragment")
        background.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        background.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        background.colorAttachments[1].writeMask = [] // stays 0: no part
        background.depthAttachmentPixelFormat = RenderContext.depthFormat
        background.stencilAttachmentPixelFormat = RenderContext.depthFormat
        background.rasterSampleCount = sampleCount
        self.background = try device.makeRenderPipelineState(descriptor: background)

        let resolve = MTLTileRenderPipelineDescriptor()
        resolve.label = "Part id resolve"
        guard let tile = library.makeFunction(name: "part_id_resolve") else {
            throw RenderContext.SetupError.missingFunction("part_id_resolve")
        }
        resolve.tileFunction = tile
        resolve.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        resolve.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        resolve.rasterSampleCount = sampleCount
        resolve.threadgroupSizeMatchesTileSize = true
        partIDResolve = try device.makeRenderPipelineState(tileDescriptor: resolve, options: [], reflection: nil)
    }
}

/// The pipelines that draw a model: shaded faces, faces as a wireframe, feature edges. Built
/// twice from the same shaders: for meshes and for CAD models (`MVFunctionConstantPlaced`).
struct ScenePipelines: Sendable {
    let surface: any MTLRenderPipelineState
    /// Faces hidden, mesh edges shown: only the triangles' edge pixels.
    let surfaceWire: any MTLRenderPipelineState
    /// The faces of see-through parts (CAD models only): blended by the part's opacity over what's
    /// drawn, the pick image still written (a glass part can be picked).
    let surfaceBlended: (any MTLRenderPipelineState)?
    /// Feature edges as screen-space quads.
    let featureEdge: any MTLRenderPipelineState
    /// The Edit tool's original edges: the same quads, one faint color, blended, never picked.
    let referenceEdge: any MTLRenderPipelineState
    /// Round markers at line nodes (Nastran CONM2, 1D models' nodes); meshes only.
    let nodeMarker: (any MTLRenderPipelineState)?

    init(device: any MTLDevice, library: any MTLLibrary, placed: Bool, sampleCount: Int) throws {
        let constants = MTLFunctionConstantValues()
        var value = placed
        constants.setConstantValue(&value, type: .bool, index: Int(MVFunctionConstantPlaced))
        func function(_ name: String) throws -> any MTLFunction {
            try library.makeFunction(name: name, constantValues: constants)
        }
        let suffix = placed ? " (placed)" : ""
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount

        descriptor.label = "Surface" + suffix
        descriptor.vertexFunction = try function("surface_vertex")
        descriptor.fragmentFunction = try function("surface_fragment")
        surface = try device.makeRenderPipelineState(descriptor: descriptor)

        if placed {
            descriptor.label = "Surface blended"
            descriptor.colorAttachments[0].isBlendingEnabled = true
            descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
            descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
            descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            surfaceBlended = try device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.colorAttachments[0].isBlendingEnabled = false
        } else {
            surfaceBlended = nil
        }

        descriptor.label = "Surface wireframe" + suffix
        descriptor.fragmentFunction = try function("surface_wire_fragment")
        surfaceWire = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Feature edges" + suffix
        descriptor.vertexFunction = try function("feature_edge_vertex")
        descriptor.fragmentFunction = try function("feature_edge_fragment")
        featureEdge = try device.makeRenderPipelineState(descriptor: descriptor)

        if placed {
            nodeMarker = nil
        } else {
            descriptor.label = "Node markers"
            descriptor.vertexFunction = try function("node_marker_vertex")
            descriptor.fragmentFunction = try function("node_marker_fragment")
            nodeMarker = try device.makeRenderPipelineState(descriptor: descriptor)
            descriptor.vertexFunction = try function("feature_edge_vertex")
        }

        descriptor.label = "Original edges" + suffix
        descriptor.fragmentFunction = try function("reference_edge_fragment")
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[1].writeMask = []
        referenceEdge = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// Highlights of hovered and selected elements: blended over the scene, depth read but not
/// written, the pick image left alone (they mustn't be picked themselves).
struct HighlightPipelines: Sendable {
    let triangles: any MTLRenderPipelineState
    let edges: any MTLRenderPipelineState
    let nodes: any MTLRenderPipelineState
    /// Nodes given by their position: where drawing lines cross.
    let crossings: any MTLRenderPipelineState
    /// Polygons given by their corners: a volume cell's cut (Section tool).
    let points: any MTLRenderPipelineState

    init(device: any MTLDevice, library: any MTLLibrary, sampleCount: Int) throws {
        func function(_ name: String) throws -> any MTLFunction {
            guard let function = library.makeFunction(name: name) else {
                throw RenderContext.SetupError.missingFunction(name)
            }
            return function
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.colorAttachments[1].writeMask = []
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount

        descriptor.label = "Highlight triangles"
        descriptor.vertexFunction = try function("highlight_triangle_vertex")
        descriptor.fragmentFunction = try function("highlight_fragment")
        triangles = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Highlight polygons"
        descriptor.vertexFunction = try function("highlight_points_vertex")
        points = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Highlight edges"
        descriptor.vertexFunction = try function("highlight_edge_vertex")
        edges = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Highlight nodes"
        descriptor.vertexFunction = try function("highlight_node_vertex")
        descriptor.fragmentFunction = try function("highlight_node_fragment")
        nodes = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Highlight crossings"
        descriptor.vertexFunction = try function("highlight_crossing_vertex")
        crossings = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// The Section tool (DESIGN.md §8.6): the cut's kernels, its drawing, the fill of surface models
/// and the plane's square.
struct SectionPipelines: Sendable {
    let reset: any MTLComputePipelineState
    let clusters: any MTLComputePipelineState
    let cells: any MTLComputePipelineState
    let finish: any MTLComputePipelineState
    let cut: any MTLRenderPipelineState
    let square: any MTLRenderPipelineState
    /// The fill: the plane where the surfaces left an odd stencil bit.
    let fill: any MTLRenderPipelineState

    init(device: any MTLDevice, library: any MTLLibrary, sampleCount: Int) throws {
        func function(_ name: String) throws -> any MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw RenderContext.SetupError.missingFunction(name) }
            return function
        }
        func kernel(_ name: String) throws -> any MTLComputePipelineState {
            try device.makeComputePipelineState(function: try function(name))
        }
        reset = try kernel("section_reset")
        clusters = try kernel("section_clusters")
        cells = try kernel("section_cells")
        finish = try kernel("section_finish")

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount

        descriptor.label = "Section cut"
        descriptor.vertexFunction = try function("section_cut_vertex")
        descriptor.fragmentFunction = try function("section_cut_fragment")
        cut = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Section fill"
        descriptor.vertexFunction = try function("section_fill_vertex")
        descriptor.fragmentFunction = try function("section_fill_fragment")
        fill = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Section plane"
        descriptor.vertexFunction = try function("section_square_vertex")
        descriptor.fragmentFunction = try function("section_square_fragment")
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .zero // the image stays opaque
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .one
        descriptor.colorAttachments[1].writeMask = []
        square = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
