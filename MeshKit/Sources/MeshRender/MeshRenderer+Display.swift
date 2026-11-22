import MeshCore
import Metal

/// What the viewport draws. Changing any of it only changes uniforms or which passes run:
/// the next frame shows it, nothing is rebuilt.
public struct DisplayOptions: Sendable, Equatable {
    public var faces = true
    public var meshEdges = false
    public var featureEdges = false
    /// Mesh edge width, points.
    public var meshEdgeWidth = 1.0
    /// Hide mesh edges while the camera moves, back 0.3 s after it stops (Lessons §4).
    public var hidesMeshEdgesWhileMoving = true

    public init(faces: Bool = true, meshEdges: Bool = false, featureEdges: Bool = false,
                meshEdgeWidth: Double = 1, hidesMeshEdgesWhileMoving: Bool = true) {
        self.faces = faces
        self.meshEdges = meshEdges
        self.featureEdges = featureEdges
        self.meshEdgeWidth = meshEdgeWidth
        self.hidesMeshEdgesWhileMoving = hidesMeshEdgesWhileMoving
    }

    /// Feature edge width, points.
    public static let featureEdgeWidth = 1.5
    /// Width of a model's lines (DXF lines, 2D mesh boundaries), points.
    public static let lineWidth = 1.5
}

/// A model's feature edges as Metal buffers (wrapping the arrays, no copy).
final class FeatureEdgeBuffers {
    let edges: FeatureEdges
    let nodes: any MTLBuffer
    let parts: any MTLBuffer

    init?(_ edges: FeatureEdges, context: RenderContext) {
        guard let nodes = context.buffer(wrapping: edges.nodes, label: "Feature edge nodes"),
              let parts = context.buffer(wrapping: edges.parts, label: "Feature edge parts")
        else { return nil }
        self.edges = edges
        self.nodes = nodes
        self.parts = parts
    }
}

extension RenderContext {
    /// An `MTLBuffer` on a `SharedArray`'s own memory (DESIGN.md §2.1): no copy.
    func buffer<T>(wrapping array: SharedArray<T>, label: String) -> (any MTLBuffer)? {
        let buffer = device.makeBuffer(bytesNoCopy: array.rawPointer, length: array.byteCapacity,
                                       options: .storageModeShared, deallocator: nil)
        buffer?.label = label
        return buffer
    }
}

extension MeshRenderer {
    /// Feature edges computed (in the background) for the current mesh's model.
    public func setFeatureEdges(_ edges: FeatureEdges, for model: MeshModel) {
        guard mesh?.model === model, let buffers = FeatureEdgeBuffers(edges, context: context) else { return }
        featureEdges = buffers
        updatePartTable()
        if display.featureEdges { drawNowIfPossible() }
    }

    /// Whether the feature edges are ready to draw (a CAD model's face borders always are).
    public var hasFeatureEdges: Bool { featureEdges != nil || mesh?.model.cad != nil }

    /// Mesh edges right now: hidden while moving if the option says so, unless nothing else
    /// would show the model.
    var meshEdgesVisible: Bool {
        guard display.meshEdges else { return false }
        guard isMoving && display.hidesMeshEdgesWhileMoving else { return true }
        return !display.faces && !(display.featureEdges && hasFeatureEdges)
    }
}
