import MeshCore
import MeshShaderTypes
import Metal

/// Deformations (DESIGN.md §5.17): the positions are written in place like a moving mesh's
/// (`updateGeometry`); here, the contour's colors following the shape's phase, and the mesh at
/// open drawn faintly under it.
extension MeshRenderer {
    /// The contour's values shown times `scale` (a mode's cos 2πf: the colors pulse with the shape,
    /// on a range fixed to the full amplitude). A uniform: nothing is rebuilt.
    public func setContourValueScale(_ scale: Double) {
        let scale = Float(scale.isFinite ? scale : 1)
        guard scale != contourValueScale else { return }
        contourValueScale = scale
        if contour != nil { drawNowIfPossible() }
    }

    /// The positions at open (3 Floats per node, the model's numbering), whose feature edges and
    /// lines are drawn faintly; nil: not drawn. Wrapped, not copied.
    public func setUndeformed(_ positions: SharedArray<Float>?) {
        guard positions !== undeformed?.positions else { return }
        undeformed = positions.flatMap { array in
            context.buffer(wrapping: array, label: "Undeformed positions").map { (array, $0) }
        }
        drawNowIfPossible()
    }

    public var showsUndeformed: Bool { undeformed != nil }

    /// The undeformed mesh's feature edges and lines in the helpers' ink, faint, over the model.
    func encodeUndeformed(_ encoder: any MTLRenderCommandEncoder, pipelines: ScenePipelines,
                          frame: MVFrameUniforms, pixelsPerPoint: Double) {
        guard let undeformed, let mesh, mesh.model.cad == nil else { return }
        var frame = frame
        frame.reserved.y = 0 // as stored
        frame.lines.x = Float(max(display.featureEdgeWidth, 1) * 0.5 * pixelsPerPoint)
        var uniforms = MVHighlightUniforms(color: SIMD4(helperInk(background), 0.35), first: 0, part: 0, placed: 0, size: 0)
        encoder.setRenderPipelineState(pipelines.referenceEdge)
        encoder.setDepthStencilState(context.noDepth)
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVHighlightUniforms>.stride, index: Int(MVBufferHighlight))
        encoder.setVertexBuffer(undeformed.buffer, offset: 0, index: Int(MVBufferPositions))
        encoder.setVertexBuffer(context.identityTransform, offset: 0, index: Int(MVBufferPartTransforms)) // not read
        func draw(_ spans: [Range<Int>]) {
            for span in spans where !span.isEmpty {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: span.count, baseInstance: span.lowerBound)
            }
        }
        if let featureEdges {
            encoder.setVertexBuffer(featureEdges.nodes, offset: 0, index: Int(MVBufferEdgeNodes))
            encoder.setVertexBuffer(featureEdges.parts, offset: 0, index: Int(MVBufferEdgeParts))
            draw(featureEdgeSpans)
        }
        if let lineNodes = mesh.lineNodes {
            encoder.setVertexBuffer(lineNodes, offset: 0, index: Int(MVBufferEdgeNodes))
            encoder.setVertexBuffer(mesh.lineParts, offset: 0, index: Int(MVBufferEdgeParts))
            draw(lineSpans)
        }
        // The scene's own positions back for what follows.
        encoder.setVertexBuffer(mesh.positions, offset: 0, index: Int(MVBufferPositions))
    }
}
