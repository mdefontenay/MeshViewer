import MeshCore
import MeshShaderTypes
import Metal

/// A model's arrays as Metal buffers. The buffers wrap the `SharedArray` memory itself
/// (`bytesNoCopy`, DESIGN.md §2.1), so creating them costs microseconds, not a copy.
/// The model is retained as long as the buffers exist.
public final class GPUMesh: @unchecked Sendable {
    public let model: MeshModel
    let positions: any MTLBuffer
    let vertexNodes: any MTLBuffer
    let normals: any MTLBuffer
    let indices: any MTLBuffer
    let triangleParts: any MTLBuffer
    /// The part table: one `MVPart` per part, written in place to recolor or hide a part.
    let parts: any MTLBuffer
    /// CAD models (DESIGN.md §5.3): each triangle's face, each part's transform (float4x4), and
    /// the face borders (2 nodes per segment), drawn as feature edges. Meshes bind
    /// `triangleParts` in their place.
    let triangleFaces: any MTLBuffer
    let partTransforms: (any MTLBuffer)?
    let borderNodes: (any MTLBuffer)?
    /// Lines (DXF lines, 2D mesh boundaries): 2 nodes and a part per segment; nil without lines.
    let lineNodes: (any MTLBuffer)?
    let lineParts: (any MTLBuffer)?

    /// Some part is see-through (a STEP color with opacity): those are drawn after the others, blended.
    let hasTransparentParts: Bool

    public enum BufferError: Error { case allocationFailed }

    public init(model: MeshModel, context: RenderContext) throws {
        self.model = model
        let device = context.device
        func wrap<T>(_ array: SharedArray<T>, _ label: String) throws -> any MTLBuffer {
            guard let buffer = context.buffer(wrapping: array, label: label) else { throw BufferError.allocationFailed }
            return buffer
        }
        positions = try wrap(model.positions, "Positions")
        vertexNodes = try wrap(model.vertexNodes, "Vertex nodes")
        normals = try wrap(model.normals, "Normals")
        indices = try wrap(model.indices, "Indices")
        triangleParts = try wrap(model.triangleParts, "Triangle parts")
        if let cad = model.cad {
            triangleFaces = try wrap(cad.triangleFaces, "Triangle faces")
            borderNodes = try wrap(cad.borderNodes, "Border nodes")
            let transforms = model.parts.indices.map { cad.floatTransform(ofPart: $0) }
            guard let buffer = transforms.withUnsafeBytes({ bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: max(bytes.count, 64), options: .storageModeShared)
            }) else { throw BufferError.allocationFailed }
            buffer.label = "Part transforms"
            partTransforms = buffer
        } else {
            triangleFaces = triangleParts
            borderNodes = nil
            partTransforms = nil
        }

        if let lines = model.lines {
            lineNodes = try wrap(lines.nodes, "Line nodes")
            lineParts = try wrap(lines.parts, "Line parts")
        } else {
            lineNodes = nil
            lineParts = nil
        }

        hasTransparentParts = model.cad != nil && model.parts.contains { $0.opacity < 1 }
        let rows = model.parts.map { part in
            let c = part.linearColor
            return MVPart(color: SIMD4(c, part.opacity), flags: UInt32(MVPartFlagVisible), reserved: (0, 0, 0))
        }
        guard let parts = rows.withUnsafeBytes({ bytes in
            device.makeBuffer(bytes: bytes.baseAddress!, length: max(bytes.count, MemoryLayout<MVPart>.stride),
                              options: .storageModeShared)
        }) else { throw BufferError.allocationFailed }
        parts.label = "Parts"
        self.parts = parts
    }
}
