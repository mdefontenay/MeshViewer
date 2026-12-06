import MeshCore
import MeshShaderTypes
import Metal

/// The Contour tool's surface pipelines (DESIGN.md §8.12): for meshes, and for CAD models (each part drawn
/// through its placement).
struct ContourPipelines: Sendable {
    let surface: any MTLRenderPipelineState
    let placedSurface: any MTLRenderPipelineState

    init(device: any MTLDevice, library: any MTLLibrary, sampleCount: Int) throws {
        surface = try Self.make(device, library, sampleCount, placed: false)
        placedSurface = try Self.make(device, library, sampleCount, placed: true)
    }

    private static func make(_ device: any MTLDevice, _ library: any MTLLibrary, _ sampleCount: Int,
                             placed: Bool) throws -> any MTLRenderPipelineState {
        let constants = MTLFunctionConstantValues()
        var placed = placed
        constants.setConstantValue(&placed, type: .bool, index: Int(MVFunctionConstantPlaced))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount
        descriptor.label = placed ? "Surface (contour, placed)" : "Surface (contour)"
        descriptor.vertexFunction = try library.makeFunction(name: "surface_contour_vertex", constantValues: constants)
        descriptor.fragmentFunction = try library.makeFunction(name: "surface_contour_fragment", constantValues: constants)
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// The gradient's kernels (`Contour.metal`).
struct ContourKernels: Sendable {
    let cellsToNodes: any MTLComputePipelineState
    let nodeAverage: any MTLComputePipelineState
    let gradientTriangles: any MTLComputePipelineState
    let gradientNodes: any MTLComputePipelineState
    let gradientComponent: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary) throws {
        func kernel(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw RenderContext.SetupError.missingFunction(name) }
            return try device.makeComputePipelineState(function: function)
        }
        cellsToNodes = try kernel("contour_cells_to_nodes")
        nodeAverage = try kernel("contour_node_average")
        gradientTriangles = try kernel("contour_gradient_triangles")
        gradientNodes = try kernel("contour_gradient_nodes")
        gradientComponent = try kernel("contour_gradient_component")
    }
}

extension RenderContext {
    func contour(sampleCount: Int) throws -> ContourPipelines {
        try contourPipelineCache.withLock { cache in
            if let cached = cache[sampleCount] { return cached }
            let made = try ContourPipelines(device: device, library: library, sampleCount: sampleCount)
            cache[sampleCount] = made
            return made
        }
    }

    /// Builds the Contour tool's pipelines ahead (in the background, when a file with fields loads).
    public func prepareContour() throws {
        _ = try contour(sampleCount: Self.sampleCount)
    }

    func contourKernels() throws -> ContourKernels {
        try contourKernelCache.withLock { cache in
            if let cache { return cache }
            let made = try ContourKernels(device: device, library: library)
            cache = made
            return made
        }
    }

    /// A color map as a 256 × 1 sRGB texture (sampled as linear light), made once per app.
    func contourPalette(_ palette: ContourPalette) -> (any MTLTexture)? {
        contourPaletteCache.withLock { cache in
            if let cached = cache[palette] { return cached }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: 256, height: 1,
                                                                      mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
            texture.label = "Contour colors (\(palette.rawValue))"
            let texels = palette.texels(256)
            texels.withUnsafeBytes { bytes in
                texture.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0,
                                withBytes: bytes.baseAddress!, bytesPerRow: 256 * 4)
            }
            cache[palette] = texture
            return texture
        }
    }
}

/// A field's gradient along the surface (DESIGN.md §8.12), on the GPU: per triangle from its
/// corners (exact for a field linear across it; a quad as one cell, whichever way it was cut), averaged at the nodes by area; the magnitude
/// per node. Cell values are averaged at the nodes first (`nodeAveragesOnly`: just that, for fields
/// per cell drawn smooth). The result is shared memory, so the
/// CPU reads it too (its range, the selection's value).
public enum ContourGradient {
    public enum Failure: Error { case allocationFailed }

    /// ω's magnitude of a flat 2D mesh (in x, y) per node, from its velocity's u and v (both per node,
    /// or both per triangle): |∂v/∂x − ∂u/∂y|, from the surface gradient of each.
    @concurrent
    public static func vorticity(u: FieldData, v: FieldData, model: MeshModel, context: RenderContext) async throws -> FieldData {
        let dudy = try await compute(u, model: model, context: context, component: 1)
        let dvdx = try await compute(v, model: model, context: context, component: 0)
        let count = model.nodeCount
        let out = SharedArray<Float>(count: max(count, 1))
        for i in 0..<count { out[i] = abs(dvdx.values[i] - dudy.values[i]) } // NaN in: NaN out
        return FieldData(location: .nodes, values: out)
    }

    /// `component`: the gradient's x (0), y (1) or z (2) per node, not its magnitude.
    @concurrent
    public static func compute(_ field: FieldData, model: MeshModel, context: RenderContext,
                               nodeAveragesOnly: Bool = false, component: Int? = nil) async throws -> FieldData {
        let kernels = try context.contourKernels()
        let nodeCount = model.nodeCount, triangleCount = model.triangleCount
        let output = SharedArray<Float>(count: max(nodeCount, 1))
        guard let positions = context.buffer(wrapping: model.positions, label: "Contour positions"),
              let indices = context.buffer(wrapping: model.indices, label: "Contour indices"),
              let vertexNodes = context.buffer(wrapping: model.vertexNodes, label: "Contour vertex nodes"),
              let values = context.buffer(wrapping: field.values, label: "Contour field"),
              let triangleParts = context.buffer(wrapping: model.triangleParts, label: "Contour triangle parts"),
              let out = context.buffer(wrapping: output, label: "Contour gradient"),
              let sums = context.device.makeBuffer(length: max(nodeCount, 1) * 16, options: .storageModePrivate),
              let nodal = field.location == .triangles && !nodeAveragesOnly
                ? context.device.makeBuffer(length: max(nodeCount, 1) * 4, options: .storageModePrivate) : values,
              let commands = context.queue.makeCommandBuffer() else { throw Failure.allocationFailed }
        commands.label = "Contour gradient"
        var u = MVContourKernelUniforms(triangleCount: UInt32(triangleCount), nodeCount: UInt32(nodeCount), reserved: (UInt32(component ?? 0), 0))
        if let blit = commands.makeBlitCommandEncoder() {
            blit.fill(buffer: sums, range: 0..<sums.length, value: 0)
            blit.endEncoding()
        }
        guard let encoder = commands.makeComputeCommandEncoder() else { throw Failure.allocationFailed }
        encoder.setBytes(&u, length: MemoryLayout<MVContourKernelUniforms>.stride, index: Int(MVContourBufferUniforms))
        encoder.setBuffer(positions, offset: 0, index: Int(MVContourBufferPositions))
        encoder.setBuffer(indices, offset: 0, index: Int(MVContourBufferIndices))
        encoder.setBuffer(vertexNodes, offset: 0, index: Int(MVContourBufferVertexNodes))
        encoder.setBuffer(sums, offset: 0, index: Int(MVContourBufferSums))
        encoder.setBuffer(triangleParts, offset: 0, index: Int(MVContourBufferTriangleParts))
        func run(_ pipeline: any MTLComputePipelineState, _ count: Int) {
            encoder.setComputePipelineState(pipeline)
            encoder.dispatchThreads(MTLSize(width: max(count, 1), height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: min(pipeline.maxTotalThreadsPerThreadgroup, 256), height: 1, depth: 1))
        }
        if field.location == .triangles {
            encoder.setBuffer(values, offset: 0, index: Int(MVContourBufferValues))
            run(kernels.cellsToNodes, triangleCount)
            encoder.memoryBarrier(scope: .buffers)
            encoder.setBuffer(nodeAveragesOnly ? out : nodal, offset: 0, index: Int(MVContourBufferOutput))
            run(kernels.nodeAverage, nodeCount)
            encoder.memoryBarrier(scope: .buffers)
        }
        if !nodeAveragesOnly {
            encoder.setBuffer(nodal, offset: 0, index: Int(MVContourBufferValues))
            run(kernels.gradientTriangles, triangleCount)
            encoder.memoryBarrier(scope: .buffers)
            encoder.setBuffer(out, offset: 0, index: Int(MVContourBufferOutput))
            run(component == nil ? kernels.gradientNodes : kernels.gradientComponent, nodeCount)
        }
        encoder.endEncoding()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            commands.addCompletedHandler { _ in continuation.resume() }
            commands.commit()
        }
        if let error = commands.error { throw error }
        // Kept alive until the GPU is done (they wrap memory without owning it).
        withExtendedLifetime((field, model, output)) {}
        return FieldData(location: .nodes, values: output)
    }
}
