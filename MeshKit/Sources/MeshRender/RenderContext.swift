import MeshCore
import MeshShaderTypes
import Metal

/// The one Metal device, command queue, shader library and pipelines shared by every window
/// (and by a Quick Look extension's process). Created once, lazily, off the main thread:
/// the first file read touches `shared` in the background.
public final class RenderContext: Sendable {
    public let device: any MTLDevice
    public let queue: any MTLCommandQueue
    public let library: any MTLLibrary
    /// Pipelines for meshes, and for CAD models (`placed`: one part per draw, through its transform).
    let meshPipelines: ScenePipelines
    let placedPipelines: ScenePipelines
    let backgroundPipeline: any MTLRenderPipelineState
    /// Copies the part id attachment out of tile memory (see `part_id_resolve`).
    let partIDResolvePipeline: any MTLRenderPipelineState
    /// Draws the selection outline over the finished image.
    let outlinePipeline: any MTLRenderPipelineState
    let depthTest: any MTLDepthStencilState
    let noDepth: any MTLDepthStencilState

    /// Drawable formats every viewport uses.
    public static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb
    public static let depthFormat = MTLPixelFormat.depth32Float
    /// Part id + 1 and CAD face + 1 per pixel.
    public static let partIDFormat = MTLPixelFormat.rg32Uint
    public static let sampleCount = 4

    public enum SetupError: Error {
        case noMetalDevice
        case noCommandQueue
        case noDepthState
        case missingFunction(String)
    }

    private static func function(_ library: any MTLLibrary, _ name: String) throws -> any MTLFunction {
        guard let function = library.makeFunction(name: name) else { throw SetupError.missingFunction(name) }
        return function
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

        meshPipelines = try ScenePipelines(device: device, library: library, placed: false)
        placedPipelines = try ScenePipelines(device: device, library: library, placed: true)

        let background = MTLRenderPipelineDescriptor()
        background.label = "Background"
        background.vertexFunction = library.makeFunction(name: "background_vertex")
        background.fragmentFunction = library.makeFunction(name: "background_fragment")
        background.colorAttachments[0].pixelFormat = Self.colorFormat
        background.colorAttachments[1].pixelFormat = Self.partIDFormat
        background.colorAttachments[1].writeMask = [] // stays 0: no part
        background.depthAttachmentPixelFormat = Self.depthFormat
        background.rasterSampleCount = Self.sampleCount
        backgroundPipeline = try device.makeRenderPipelineState(descriptor: background)

        let resolve = MTLTileRenderPipelineDescriptor()
        resolve.label = "Part id resolve"
        resolve.tileFunction = try Self.function(library, "part_id_resolve")
        resolve.colorAttachments[0].pixelFormat = Self.colorFormat
        resolve.colorAttachments[1].pixelFormat = Self.partIDFormat
        resolve.rasterSampleCount = Self.sampleCount
        resolve.threadgroupSizeMatchesTileSize = true
        partIDResolvePipeline = try device.makeRenderPipelineState(tileDescriptor: resolve, options: [], reflection: nil)

        let outline = MTLRenderPipelineDescriptor()
        outline.label = "Selection outline"
        outline.vertexFunction = library.makeFunction(name: "background_vertex")
        outline.fragmentFunction = library.makeFunction(name: "outline_fragment")
        outline.colorAttachments[0].pixelFormat = Self.colorFormat
        outline.colorAttachments[0].isBlendingEnabled = true
        outline.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        outline.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        outlinePipeline = try device.makeRenderPipelineState(descriptor: outline)

        // Reverse-Z (DESIGN.md §3): depth 1 at the near plane, cleared to 0, nearer wins.
        let test = MTLDepthStencilDescriptor()
        test.depthCompareFunction = .greater
        test.isDepthWriteEnabled = true
        let none = MTLDepthStencilDescriptor()
        none.depthCompareFunction = .always
        none.isDepthWriteEnabled = false
        guard let depthTest = device.makeDepthStencilState(descriptor: test),
              let noDepth = device.makeDepthStencilState(descriptor: none)
        else { throw SetupError.noDepthState }
        self.depthTest = depthTest
        self.noDepth = noDepth
    }
}

/// The pipelines that draw a model: shaded faces, faces as a wireframe, feature edges. Built
/// twice from the same shaders: for meshes and for CAD models (`MVFunctionConstantPlaced`).
struct ScenePipelines: Sendable {
    let surface: any MTLRenderPipelineState
    /// Faces hidden, mesh edges shown: only the triangles' edge pixels.
    let surfaceWire: any MTLRenderPipelineState
    /// Feature edges as screen-space quads.
    let featureEdge: any MTLRenderPipelineState

    init(device: any MTLDevice, library: any MTLLibrary, placed: Bool) throws {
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
        descriptor.rasterSampleCount = RenderContext.sampleCount

        descriptor.label = "Surface" + suffix
        descriptor.vertexFunction = try function("surface_vertex")
        descriptor.fragmentFunction = try function("surface_fragment")
        surface = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Surface wireframe" + suffix
        descriptor.fragmentFunction = try function("surface_wire_fragment")
        surfaceWire = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Feature edges" + suffix
        descriptor.vertexFunction = try function("feature_edge_vertex")
        descriptor.fragmentFunction = try function("feature_edge_fragment")
        featureEdge = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
