import Foundation
import MeshCore
import MeshShaderTypes
import Metal

/// What measuring every cell found (DESIGN.md §8.10): read back from the GPU's sums, a few hundred
/// bytes; the values themselves stay on the GPU.
public struct QualityMeasure: Sendable, Equatable {
    public var metric: QualityMetric
    public var minimum: Double
    public var maximum: Double
    public var mean: Double
    public var checked: Int
    /// Volume (or area, 2D meshes) ≤ 0.
    public var inverted: Int
    /// `MVQualityBinCount` bins over `scale`.
    public var bins: [Int]
    public var scale: QualityScale
}

/// The bad cells for a threshold.
public struct QualityCount: Sendable, Equatable {
    public var bad: Int
    /// Show Bad Cells (volume meshes): the faces made, and whether some didn't fit.
    public var triangles = 0
    public var truncated = false
}

/// Cell Quality on the GPU (DESIGN.md §8.10): the cells (volume, or the surface cells of meshes
/// without them) wrapped without a copy, one shared float buffer per measure (made the first time
/// that measure is asked for, then kept: switching back costs nothing), the sums, the bad cells'
/// count, box and faces. All on the main actor: it only encodes (microseconds) and awaits the GPU.
@MainActor
public final class QualityEngine {
    public enum Cells: Sendable {
        case volume(VolumeCells)
        case surface(SurfaceCells, positions: SharedArray<Float>)
    }

    public let cells: Cells
    public let cellCount: Int
    let context: RenderContext
    let positions: any MTLBuffer
    /// Volume: types, offsets, corners. Surface: corners (4 per cell) and each triangle's cell.
    let types: (any MTLBuffer)?
    let offsets: (any MTLBuffer)?
    let nodes: any MTLBuffer
    let triangleCells: (any MTLBuffer)?
    private var values: [QualityMetric: any MTLBuffer] = [:]
    private var measures: [QualityMetric: QualityMeasure] = [:]
    /// The measure pass's sums, and the count pass's (bad cells, their box, the faces' draw).
    private let measureStats: any MTLBuffer
    let countStats: any MTLBuffer
    /// The bad cells' faces (uint4 each) and how many it holds.
    private(set) var badTriangles: (any MTLBuffer)?
    private(set) var badTriangleCapacity = 0
    /// The bad cells' faces the last count made (Show Bad Cells), for the camera trace.
    public private(set) var shownTriangles = 0
    /// Bad cells' faces shown at most (16 B each: 256 MB).
    public static let triangleLimit = 16_000_000

    /// The last operation: each waits for the one before, since they share the sums' buffers.
    private var tail: Task<Void, Never>?

    public enum SetupError: Error { case allocationFailed }

    public init(cells: Cells, context: RenderContext) throws {
        self.cells = cells
        self.context = context
        func wrap<T>(_ array: SharedArray<T>, _ label: String) throws -> any MTLBuffer {
            guard let buffer = context.buffer(wrapping: array, label: label) else { throw SetupError.allocationFailed }
            return buffer
        }
        switch cells {
        case .volume(let volume):
            cellCount = volume.cellCount
            positions = try wrap(volume.positions, "Quality nodes")
            types = try wrap(volume.types, "Quality cell types")
            offsets = try wrap(volume.offsets, "Quality cell offsets")
            nodes = try wrap(volume.nodes, "Quality cell corners")
            triangleCells = nil
        case .surface(let surface, let points):
            cellCount = surface.count
            positions = try wrap(points, "Quality nodes")
            types = nil
            offsets = nil
            nodes = try wrap(surface.corners, "Quality cell corners")
            triangleCells = try wrap(surface.triangleCells, "Quality triangle cells")
        }
        func stats(_ label: String) throws -> any MTLBuffer {
            guard let buffer = context.device.makeBuffer(length: MemoryLayout<MVQualityStats>.stride, options: .storageModeShared) else {
                throw SetupError.allocationFailed
            }
            buffer.label = label
            return buffer
        }
        measureStats = try stats("Quality sums")
        countStats = try stats("Quality count")
    }

    public var isVolume: Bool { if case .volume = cells { true } else { false } }

    /// The surface cells' reference normal (2D meshes), for signed areas.
    var reference: SIMD4<Float> {
        guard case .surface(let surface, _) = cells, let n = surface.reference else { return .zero }
        return SIMD4(SIMD3<Float>(n), 1)
    }

    /// A measure's values on the GPU, once computed.
    func values(_ metric: QualityMetric) -> (any MTLBuffer)? { values[metric] }

    public func cachedMeasure(_ metric: QualityMetric) -> QualityMeasure? { measures[metric] }

    /// The cells' nodes moved (a moving mesh, DESIGN.md §5.13): every measure is computed again
    /// when next asked for (the values' buffers are reused).
    public func forgetMeasures() { measures = [:] }

    var groups: Int { min(max((cellCount + Int(MVQualityGroupSize) - 1) / Int(MVQualityGroupSize), 1), 2048) }

    func uniforms(_ metric: QualityMetric, threshold: Double = 0) -> MVQualityUniforms {
        var u = MVQualityUniforms()
        u.cellCount = UInt32(cellCount)
        u.metric = metric.rawValue
        u.compare = metric.comparison.rawValue
        u.threshold = Float(threshold)
        u.capacity = UInt32(badTriangleCapacity)
        u.groups = UInt32(groups)
        u.reference = reference
        return u
    }

    // MARK: - Measuring

    /// Every cell's measure, its sums and histogram: computed on the GPU the first time, then kept.
    public func measure(_ metric: QualityMetric) async throws -> QualityMeasure {
        if let measure = measures[metric] { return measure }
        return try await serialized { try await self.measureNow(metric) }
    }

    private func measureNow(_ metric: QualityMetric) async throws -> QualityMeasure {
        if let measure = measures[metric] { return measure }
        let pipelines = try await context.qualityKernels()
        let buffer: any MTLBuffer
        if let existing = values[metric] {
            buffer = existing
        } else {
            guard let made = context.device.makeBuffer(length: max(cellCount, 1) * 4, options: .storageModeShared) else {
                throw SetupError.allocationFailed
            }
            made.label = "Quality values"
            buffer = made
        }
        guard let commands = context.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw SetupError.allocationFailed
        }
        commands.label = "Cell quality"
        var u = uniforms(metric)
        encoder.setBytes(&u, length: MemoryLayout<MVQualityUniforms>.stride, index: Int(MVQualityBufferUniforms))
        encoder.setBuffer(measureStats, offset: 0, index: Int(MVQualityBufferStats))
        encoder.setBuffer(buffer, offset: 0, index: Int(MVQualityBufferValues))
        bindCells(encoder)
        single(encoder, pipelines.reset)
        grid(encoder, isVolume ? pipelines.volume : pipelines.surface)
        grid(encoder, pipelines.histogram)
        encoder.endEncoding()
        await run(commands)
        let measure = Self.read(measureStats, metric: metric)
        values[metric] = buffer
        measures[metric] = measure
        return measure
    }

    /// The bad cells for a threshold (a few hundred microseconds on 10 M cells). With `faces`
    /// (Show Bad Cells on a volume mesh), their faces too, for the view.
    public func count(_ metric: QualityMetric, threshold: Double, faces: Bool) async throws -> QualityCount {
        try await serialized { try await self.countNow(metric, threshold: threshold, faces: faces) }
    }

    private func countNow(_ metric: QualityMetric, threshold: Double, faces: Bool) async throws -> QualityCount {
        guard let buffer = values[metric] else { return QualityCount(bad: 0) }
        let pipelines = try await context.qualityKernels()
        try await encodeCount(metric, threshold: threshold, values: buffer, pipelines: pipelines, faces: false)
        let bad = Int(countStats.contents().load(fromByteOffset: Self.offset(\.bad), as: UInt32.self))
        var result = QualityCount(bad: bad)
        guard faces, isVolume else { return result }
        // Room for the faces: up to 12 per bad cell (hexahedra), within the limit.
        let wanted = min(bad * 12, Self.triangleLimit)
        if wanted > badTriangleCapacity || badTriangles == nil {
            let capacity = max(wanted, 1024)
            guard let made = context.device.makeBuffer(length: capacity * 16, options: .storageModePrivate) else {
                throw SetupError.allocationFailed
            }
            made.label = "Bad cell faces"
            badTriangles = made
            badTriangleCapacity = capacity
        }
        try await encodeCount(metric, threshold: threshold, values: buffer, pipelines: pipelines, faces: true)
        let made = Int(countStats.contents().load(fromByteOffset: Self.offset(\.triangles), as: UInt32.self))
        result.triangles = min(made, badTriangleCapacity)
        shownTriangles = result.triangles
        result.truncated = made > badTriangleCapacity
        return result
    }

    private func encodeCount(_ metric: QualityMetric, threshold: Double, values: any MTLBuffer,
                             pipelines: QualityKernels, faces: Bool) async throws {
        guard let commands = context.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw SetupError.allocationFailed
        }
        commands.label = "Bad cells"
        var u = uniforms(metric, threshold: threshold)
        encoder.setBytes(&u, length: MemoryLayout<MVQualityUniforms>.stride, index: Int(MVQualityBufferUniforms))
        encoder.setBuffer(countStats, offset: 0, index: Int(MVQualityBufferStats))
        encoder.setBuffer(values, offset: 0, index: Int(MVQualityBufferValues))
        single(encoder, pipelines.resetCount)
        grid(encoder, pipelines.count)
        if faces, let badTriangles {
            bindCells(encoder)
            encoder.setBuffer(badTriangles, offset: 0, index: Int(MVQualityBufferTriangles))
            grid(encoder, pipelines.triangles)
            single(encoder, pipelines.finish)
        }
        encoder.endEncoding()
        await run(commands)
    }

    /// The bad cells' box, model-relative (the cells' own coordinates), or nil if there are none.
    public func badBox(_ metric: QualityMetric, threshold: Double) async throws -> BoundingBox? {
        try await serialized { try await self.badBoxNow(metric, threshold: threshold) }
    }

    private func badBoxNow(_ metric: QualityMetric, threshold: Double) async throws -> BoundingBox? {
        guard let buffer = values[metric] else { return nil }
        let pipelines = try await context.qualityKernels()
        guard let commands = context.queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else {
            throw SetupError.allocationFailed
        }
        commands.label = "Bad cells' box"
        var u = uniforms(metric, threshold: threshold)
        encoder.setBytes(&u, length: MemoryLayout<MVQualityUniforms>.stride, index: Int(MVQualityBufferUniforms))
        encoder.setBuffer(countStats, offset: 0, index: Int(MVQualityBufferStats))
        encoder.setBuffer(buffer, offset: 0, index: Int(MVQualityBufferValues))
        bindCells(encoder)
        single(encoder, pipelines.resetCount)
        grid(encoder, isVolume ? pipelines.volumeBox : pipelines.surfaceBox)
        encoder.endEncoding()
        await run(commands)
        let box = countStats.contents().advanced(by: Self.offset(\.box)).bindMemory(to: UInt32.self, capacity: 6)
        let low = SIMD3((0..<3).map { Double(Self.unordered(box[$0])) })
        let high = SIMD3((0..<3).map { Double(Self.unordered(box[$0 + 3])) })
        guard all(low .<= high) else { return nil }
        return BoundingBox(min: low, max: high)
    }

    /// A measure's values, read back: for tests only.
    public func readValues(_ metric: QualityMetric) -> [Float]? {
        guard let buffer = values[metric] else { return nil }
        return Array(UnsafeBufferPointer(start: buffer.contents().bindMemory(to: Float.self, capacity: cellCount), count: cellCount))
    }

    // MARK: - Encoding

    private func serialized<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            return try await body()
        }
        tail = Task { _ = try? await task.value }
        return try await task.value
    }

    private func bindCells(_ encoder: any MTLComputeCommandEncoder) {
        encoder.setBuffer(positions, offset: 0, index: Int(MVQualityBufferPositions))
        encoder.setBuffer(nodes, offset: 0, index: Int(MVQualityBufferNodes))
        if let types, let offsets {
            encoder.setBuffer(types, offset: 0, index: Int(MVQualityBufferTypes))
            encoder.setBuffer(offsets, offset: 0, index: Int(MVQualityBufferOffsets))
        }
    }

    private func single(_ encoder: any MTLComputeCommandEncoder, _ pipeline: any MTLComputePipelineState) {
        encoder.setComputePipelineState(pipeline)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
    }

    private func grid(_ encoder: any MTLComputeCommandEncoder, _ pipeline: any MTLComputePipelineState) {
        encoder.setComputePipelineState(pipeline)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: Int(MVQualityGroupSize), height: 1, depth: 1))
    }

    /// Commits and waits for the GPU without blocking the thread.
    private func run(_ commands: any MTLCommandBuffer) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            commands.addCompletedHandler { _ in continuation.resume() }
            commands.commit()
        }
    }

    // MARK: - Reading the sums

    static func offset(_ field: PartialKeyPath<MVQualityStats>) -> Int {
        MemoryLayout<MVQualityStats>.offset(of: field) ?? 0
    }

    static func unordered(_ u: UInt32) -> Float {
        Float(bitPattern: u & 0x8000_0000 != 0 ? u & 0x7FFF_FFFF : ~u)
    }

    static func read(_ buffer: any MTLBuffer, metric: QualityMetric) -> QualityMeasure {
        let stats = buffer.contents().load(as: MVQualityStats.self)
        let checked = Int(stats.checked)
        let low = checked > 0 ? Double(unordered(stats.low)) : .nan
        let high = checked > 0 ? Double(unordered(stats.high)) : .nan
        let bins = withUnsafeBytes(of: stats.bins) { Array($0.bindMemory(to: UInt32.self)).map(Int.init) }
        return QualityMeasure(metric: metric, minimum: low, maximum: high,
                              mean: checked > 0 ? Double(stats.sum) / Double(checked) : .nan,
                              checked: checked, inverted: Int(stats.inverted), bins: bins,
                              scale: QualityScale.make(metric, minimum: low, maximum: high))
    }
}

/// The Cell Quality kernels (built once per app, in the background).
struct QualityKernels: Sendable {
    let reset, volume, surface, histogram, resetCount, count, volumeBox, surfaceBox, triangles, finish: any MTLComputePipelineState

    init(device: any MTLDevice, library: any MTLLibrary) throws {
        func kernel(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw RenderContext.SetupError.missingFunction(name) }
            return try device.makeComputePipelineState(function: function)
        }
        reset = try kernel("quality_reset")
        volume = try kernel("quality_volume")
        surface = try kernel("quality_surface")
        histogram = try kernel("quality_histogram")
        resetCount = try kernel("quality_reset_count")
        count = try kernel("quality_count")
        volumeBox = try kernel("quality_volume_box")
        surfaceBox = try kernel("quality_surface_box")
        triangles = try kernel("quality_volume_triangles")
        finish = try kernel("quality_finish")
    }
}

/// The Cell Quality view's pipelines for a pass with this many samples: the bad cells' faces,
/// and meshes' surfaces colored by their cells.
struct QualityPipelines: Sendable {
    let cells: any MTLRenderPipelineState
    let surface: any MTLRenderPipelineState

    init(device: any MTLDevice, library: any MTLLibrary, sampleCount: Int) throws {
        let constants = MTLFunctionConstantValues()
        var placed = false
        constants.setConstantValue(&placed, type: .bool, index: Int(MVFunctionConstantPlaced))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.colorAttachments[0].pixelFormat = RenderContext.colorFormat
        descriptor.colorAttachments[1].pixelFormat = RenderContext.partIDFormat
        descriptor.depthAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.stencilAttachmentPixelFormat = RenderContext.depthFormat
        descriptor.rasterSampleCount = sampleCount

        descriptor.label = "Bad cells"
        descriptor.vertexFunction = library.makeFunction(name: "quality_cells_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "quality_cells_fragment")
        cells = try device.makeRenderPipelineState(descriptor: descriptor)

        descriptor.label = "Surface (cell quality)"
        descriptor.vertexFunction = try library.makeFunction(name: "surface_vertex", constantValues: constants)
        descriptor.fragmentFunction = try library.makeFunction(name: "surface_quality_fragment", constantValues: constants)
        surface = try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
