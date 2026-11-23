import Foundation
import MeshCore
import MeshShaderTypes
import Metal

/// The volume cells on the GPU for the Section tool, and the cut's output (DESIGN.md §8.6). The
/// cells' arrays are wrapped, not copied; the output holds the cut triangles and a small control
/// buffer the kernels fill with the indirect dispatch and draw arguments. A cut is encoded only
/// when the plane moves; the draw reads what the last cut left.
public final class SectionCutter: @unchecked Sendable {
    public let cells: VolumeCells
    public let clusters: CellClusters
    let positions: any MTLBuffer
    let types: any MTLBuffer
    let offsets: any MTLBuffer
    let nodes: any MTLBuffer
    let faceOffsets: any MTLBuffer
    let faceNodes: any MTLBuffer
    let order: any MTLBuffer
    let boxes: any MTLBuffer
    let list: any MTLBuffer
    let control: any MTLBuffer
    private let device: any MTLDevice
    /// Cut triangles; replaced by a bigger one when a cut doesn't fit (rare, never per frame).
    private(set) var triangles: any MTLBuffer
    private(set) var capacity: Int

    public enum SetupError: Error { case allocationFailed }

    public init(cells: VolumeCells, clusters: CellClusters, context: RenderContext) throws {
        self.cells = cells
        self.clusters = clusters
        device = context.device
        func wrap<T>(_ array: SharedArray<T>, _ label: String) throws -> any MTLBuffer {
            guard let buffer = context.buffer(wrapping: array, label: label) else { throw SetupError.allocationFailed }
            return buffer
        }
        func make(_ length: Int, _ label: String, _ options: MTLResourceOptions = .storageModePrivate) throws -> any MTLBuffer {
            guard let buffer = context.device.makeBuffer(length: max(length, 16), options: options) else { throw SetupError.allocationFailed }
            buffer.label = label
            return buffer
        }
        positions = try wrap(cells.positions, "Cell nodes")
        types = try wrap(cells.types, "Cell types")
        offsets = try wrap(cells.offsets, "Cell offsets")
        nodes = try wrap(cells.nodes, "Cell entries")
        if let faces = cells.polyhedronFaces {
            faceOffsets = try wrap(faces.offsets, "Polyhedron face offsets")
            faceNodes = try wrap(faces.nodes, "Polyhedron face nodes")
        } else {
            faceOffsets = try make(16, "No polyhedron faces")
            faceNodes = faceOffsets
        }
        order = try wrap(clusters.order, "Cluster order")
        boxes = try wrap(clusters.boxes, "Cluster boxes")
        list = try make(clusters.count * 4, "Clusters cut")
        control = try make(Int(MVSectionControlSize) * 4, "Section control", .storageModeShared)
        // A plane through n cells meets about n^(2/3) of them, each up to 4 triangles: room for
        // twice that, so a tilted plane fits too.
        capacity = min(max(65_536, Int(8 * pow(Double(cells.cellCount), 2.0 / 3.0))), cells.cellCount * 14 + 16)
        triangles = try make(capacity * MemoryLayout<MVSectionTriangle>.stride, "Section triangles")
    }

    /// Cut triangles the last finished cut made (including those that didn't fit).
    public var lastTriangleCount: Int {
        Int(control.contents().load(fromByteOffset: Int(MVSectionControlTriangles) * 4, as: UInt32.self))
    }

    /// Makes room for `count` triangles (after a cut that didn't fit). False if it can't.
    func grow(to count: Int) -> Bool {
        let wanted = max(count + count / 4, capacity * 2)
        guard let buffer = device.makeBuffer(length: wanted * MemoryLayout<MVSectionTriangle>.stride, options: .storageModePrivate) else {
            return false
        }
        buffer.label = "Section triangles"
        triangles = buffer
        capacity = wanted
        return true
    }

    func uniforms(plane: SectionPlane) -> MVSectionUniforms {
        var u = MVSectionUniforms()
        u.plane = SIMD4(SIMD3<Float>(plane.normal), Float(plane.offset))
        u.cellCount = UInt32(cells.cellCount)
        u.clusterCount = UInt32(clusters.count)
        u.capacity = UInt32(capacity)
        u.clusterSize = UInt32(CellClusters.size)
        return u
    }

    /// Encodes a cut by `plane` (already nudged off the nodes).
    func encode(_ commands: any MTLCommandBuffer, plane: SectionPlane, pipelines: SectionPipelines) {
        guard let encoder = commands.makeComputeCommandEncoder() else { return }
        encoder.label = "Section cut"
        var u = uniforms(plane: plane)
        encoder.setBytes(&u, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVSectionBufferUniforms))
        encoder.setBuffer(control, offset: 0, index: Int(MVSectionBufferControl))
        encoder.setComputePipelineState(pipelines.reset)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))

        encoder.setComputePipelineState(pipelines.clusters)
        encoder.setBuffer(boxes, offset: 0, index: Int(MVSectionBufferBoxes))
        encoder.setBuffer(list, offset: 0, index: Int(MVSectionBufferList))
        let width = pipelines.clusters.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: max(clusters.count, 1), height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))

        encoder.setComputePipelineState(pipelines.cells)
        encoder.setBuffer(order, offset: 0, index: Int(MVSectionBufferOrder))
        encoder.setBuffer(positions, offset: 0, index: Int(MVSectionBufferPositions))
        encoder.setBuffer(types, offset: 0, index: Int(MVSectionBufferTypes))
        encoder.setBuffer(offsets, offset: 0, index: Int(MVSectionBufferOffsets))
        encoder.setBuffer(nodes, offset: 0, index: Int(MVSectionBufferNodes))
        encoder.setBuffer(faceOffsets, offset: 0, index: Int(MVSectionBufferFaceOffsets))
        encoder.setBuffer(faceNodes, offset: 0, index: Int(MVSectionBufferFaceNodes))
        encoder.setBuffer(triangles, offset: 0, index: Int(MVSectionBufferTriangles))
        // One threadgroup per cluster the plane crosses, as many as the previous kernel counted.
        encoder.dispatchThreadgroups(indirectBuffer: control, indirectBufferOffset: Int(MVSectionControlDispatch) * 4,
                                     threadsPerThreadgroup: MTLSize(width: CellClusters.size, height: 1, depth: 1))

        encoder.setComputePipelineState(pipelines.finish)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
    }

    /// Cuts and waits, then reads the triangles back: for tests only (never on the main thread in the app).
    public func cutAndRead(_ plane: SectionPlane, context: RenderContext) throws -> [MVSectionTriangle] {
        let pipelines = try context.section(sampleCount: RenderContext.sampleCount)
        while true {
            guard let commands = context.queue.makeCommandBuffer() else { return [] }
            encode(commands, plane: plane, pipelines: pipelines)
            commands.commit()
            commands.waitUntilCompleted()
            let count = lastTriangleCount
            if count > capacity {
                guard grow(to: count) else { return [] }
                continue
            }
            guard count > 0, let shared = device.makeBuffer(length: count * MemoryLayout<MVSectionTriangle>.stride, options: .storageModeShared),
                  let copy = context.queue.makeCommandBuffer(), let blit = copy.makeBlitCommandEncoder() else { return [] }
            blit.copy(from: triangles, sourceOffset: 0, to: shared, destinationOffset: 0, size: shared.length)
            blit.endEncoding()
            copy.commit()
            copy.waitUntilCompleted()
            let pointer = shared.contents().bindMemory(to: MVSectionTriangle.self, capacity: count)
            return Array(UnsafeBufferPointer(start: pointer, count: count))
        }
    }
}
