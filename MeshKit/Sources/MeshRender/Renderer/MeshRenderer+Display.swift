import MeshCore
import Metal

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

    /// Which edges are drawn: while moving, those the options hide are left out, unless that
    /// would leave nothing on screen (faces off), then feature edges stay (or mesh edges).
    func edgesShown(moving: Bool) -> (mesh: Bool, feature: Bool) {
        let mesh = display.meshEdges, feature = display.featureEdges && hasFeatureEdges
        guard moving else { return (mesh, feature) }
        let meshStays = mesh && !display.meshEdgesWhileMoving.hides(
            count: drawnTriangles, threshold: DisplayOptions.autoHideMeshEdgeTriangles)
        let featureStays = feature && !display.featureEdgesWhileMoving.hides(
            count: drawnFeatureEdges, threshold: DisplayOptions.autoHideFeatureEdges)
        if !display.faces && !meshStays && !featureStays { return (mesh && !feature, feature) }
        return (meshStays, featureStays)
    }

    var meshEdgesVisible: Bool { edgesShown(moving: isMoving).mesh }

    /// The visible parts' diagonal on screen, in points (at the target's depth in perspective).
    func modelSizeOnScreen(_ geometry: ViewportGeometry) -> Double {
        visibleDiagonal / (2 * camera.halfHeight) * geometry.visibleHeight
    }
}
