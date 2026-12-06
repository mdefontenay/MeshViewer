import MeshCore
import MeshShaderTypes
import Metal
import simd

/// The Edit tool (DESIGN.md §8.9): parts drawn moved, rotated or mirrored through one `float4x4`
/// each, never by rewriting vertex data. Meshes draw runs of parts sharing a transform; CAD parts
/// already draw one by one through their placement, which the edit multiplies.
extension MeshRenderer {
    /// Shows the parts where the Edit tool's edits put them. Writes one small buffer (64 bytes per
    /// part), the bounds and the lists of runs to draw; draws at once.
    public func setEdits(_ new: EditTransforms) {
        guard new != edits else { return }
        let volumeMoved = new.volume != edits.volume
        edits = new
        updateEditBuffer()
        // Draw runs split where the transform changes; fill boxes, helpers and the cut follow.
        updatePartTable()
        sceneHelpers = nil
        axisPlacement = nil
        if volumeMoved, sectionCutter != nil { sectionsNeedingCut.formUnion(sections.map(\.slot)) }
        if let aids = highlightAids {
            let (selected, hovered) = highlightedElements
            selectedHighlight = makeHighlight(selected, aids: aids)
            hoveredHighlight = hovered.flatMap { makeHighlight([$0], aids: aids) }
        }
        drawNowIfPossible()
    }

    /// The parts are drawn through their own transforms (meshes; CAD parts always are).
    var movesParts: Bool { edits.movesParts && mesh?.model.cad == nil }

    /// What the GPU places parts with: the edited transforms, or the CAD placements (nil: a mesh
    /// nothing moved).
    var partTransformBuffer: (any MTLBuffer)? { editTransformBuffer ?? mesh?.partTransforms }

    /// The whole model's box where it's shown (relative to the origin).
    public var modelBounds: BoundingBox {
        guard let model = mesh?.model else { return BoundingBox(min: SIMD3(repeating: -1), max: SIMD3(repeating: 1)) }
        let box = shownBounds ?? model.bounds
        // A moving mesh: grown by the most a point can move over the run (§5.13), so helpers stay still.
        guard motionReach > 0, !box.isEmpty else { return box }
        return BoundingBox(min: box.min - SIMD3(repeating: motionReach), max: box.max + SIMD3(repeating: motionReach))
    }

    /// Some parts' box where they're shown.
    public func bounds(ofParts ids: some Sequence<Int>) -> BoundingBox {
        mesh?.model.bounds(ofParts: ids, edits: edits) ?? .empty
    }

    /// The per-part transforms (CAD placement, then the edits) as the GPU and the pickers use them,
    /// and the model's box. Made when the edits or the mesh change: O(parts).
    func updateEditBuffer() {
        guard let mesh, !edits.isIdentity, edits.parts.count == mesh.model.parts.count else {
            editTransformBuffer = nil
            shownTransforms = nil
            shownBounds = nil
            return
        }
        let model = mesh.model
        let transforms = model.parts.indices.map { part -> simd_float4x4 in
            var m = edits.transform(ofPart: part)
            if let cad = model.cad { m = m * cad.partTransforms[part] }
            return simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                                           SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
        }
        shownTransforms = transforms
        editTransformBuffer = transforms.withUnsafeBytes { bytes in
            context.device.makeBuffer(bytes: bytes.baseAddress!, length: max(bytes.count, 64), options: .storageModeShared)
        }
        editTransformBuffer?.label = "Edited part transforms"
        shownBounds = model.bounds(edits: edits)
    }

    /// Meshes: two runs can be drawn as one when they touch and share a transform.
    func sameTransform(_ a: Int, _ b: Int) -> Bool {
        let groups = edits.groups
        guard movesParts, groups.indices.contains(a), groups.indices.contains(b) else { return true }
        return groups[a] == groups[b]
    }

    /// The volume cells' transform for the cut's vertex shader.
    var volumeTransform: simd_float4x4 {
        let m = edits.volume
        return simd_float4x4(columns: (SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
                                       SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3)))
    }
}

extension MeshRenderer {
    /// Draws the moved parts' feature edges (CAD: face borders) where the file has them, faint,
    /// over everything: a reference for the edits. Nothing new on the GPU: the scene's edge
    /// buffers with the stored transforms.
    public func setShowsOriginalEdges(_ shows: Bool) {
        guard shows != showsOriginalEdges else { return }
        showsOriginalEdges = shows
        if edits.movesParts { drawNowIfPossible() }
    }

    func encodeOriginalEdges(_ encoder: any MTLRenderCommandEncoder, pipelines: ScenePipelines,
                             frame: MVFrameUniforms, pixelsPerPoint: Double) {
        guard showsOriginalEdges, edits.movesParts, let mesh else { return }
        let identity = matrix_identity_double4x4
        func moved(_ part: Int) -> Bool { edits.transform(ofPart: part) != identity && !hiddenParts.contains(part) }
        var frame = frame
        frame.reserved.y = 0 // meshes: as stored
        frame.lines.x = Float(max(display.featureEdgeWidth, 1) * 0.5 * pixelsPerPoint)
        var uniforms = MVHighlightUniforms(color: SIMD4(helperInk(background), 0.4), first: 0, part: 0, placed: 0, size: 0)
        encoder.setRenderPipelineState(pipelines.referenceEdge)
        encoder.setDepthStencilState(context.noDepth)
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVHighlightUniforms>.stride, index: Int(MVBufferHighlight))
        encoder.setVertexBuffer(mesh.positions, offset: 0, index: Int(MVBufferPositions))
        func draw(_ span: Range<Int>) {
            guard !span.isEmpty else { return }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: span.count, baseInstance: span.lowerBound)
        }
        if mesh.model.cad != nil, let borders = mesh.borderNodes, let placements = mesh.partTransforms {
            encoder.setVertexBuffer(placements, offset: 0, index: Int(MVBufferPartTransforms)) // CAD placements only
            encoder.setVertexBuffer(borders, offset: 0, index: Int(MVBufferEdgeNodes))
            for placed in placedDraws where moved(Int(placed.part)) {
                var part = placed.part
                encoder.setVertexBytes(&part, length: 4, index: Int(MVBufferDrawPart))
                placed.borders.forEach(draw)
            }
        } else if let featureEdges {
            encoder.setVertexBuffer(context.identityTransform, offset: 0, index: Int(MVBufferPartTransforms)) // not read
            encoder.setVertexBuffer(featureEdges.nodes, offset: 0, index: Int(MVBufferEdgeNodes))
            encoder.setVertexBuffer(featureEdges.parts, offset: 0, index: Int(MVBufferEdgeParts))
            for (part, range) in featureEdges.edges.partRanges.enumerated() where !range.isEmpty && moved(part) {
                draw(range)
            }
        }
    }
}
