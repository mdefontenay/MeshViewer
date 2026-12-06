import MeshCore
import MeshShaderTypes
import Metal
import simd

/// The visible parts that can be cut, grouped by stencil bit, for the fill's color (`MVFillPart`).
struct FillParts {
    let buffer: any MTLBuffer
    /// Each bit's parts in `buffer`; empty when the bit has none, or too many to search (the fill
    /// then takes the part right behind the cut).
    let ranges: [Range<Int>]
    /// The bits with visible parts: one fill draw each.
    let bits: [Int]
}

extension MeshRenderer {
    /// A bit with more parts than this isn't searched per pixel.
    static let fillPartLimit = 128

    /// Surface models (no volume cells) with Fill Cut on a plane: the stencil parity fill. Volume
    /// meshes show their cut cells instead.
    var fillsSurfaces: Bool {
        guard sections.contains(where: \.fillsCut), display.faces, let mesh else { return false }
        return mesh.model.volumeCells == nil
    }

    /// Each plane with Fill Cut, where the parity left by the surfaces is odd (inside material), at
    /// its own depth (clamped to the depth range rather than clipped: it reaches beyond the model's
    /// sphere), clipped by the other planes. Once per stencil bit, colored by the part of that bit
    /// that's cut (DESIGN.md §8.6). The parity holds for every plane at once: on each pixel, it's
    /// the one point where the eye's ray enters the part shown.
    func encodeFill(_ encoder: any MTLRenderCommandEncoder, pipelines: SectionPipelines, pixelsPerPoint: Double) {
        guard let mesh else { return }
        if fillParts == nil { fillParts = makeFillParts() }
        guard let fillParts else { return }
        encoder.setRenderPipelineState(pipelines.fill)
        encoder.setStencilReferenceValue(0)
        encoder.setDepthClipMode(.clamp)
        encoder.setFragmentBuffer(mesh.parts, offset: 0, index: Int(MVBufferParts))
        encoder.setFragmentBuffer(fillParts.buffer, offset: 0, index: Int(MVBufferFillParts))
        for section in sections where section.fillsCut {
            var uniforms = sectionUniforms(section, pixelsPerPoint: pixelsPerPoint)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
            func draw() {
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if mesh.model.volumeInfo != nil {
                // A CFD mesh file's parts are the fluid's boundaries: its fill is the fluid, one color.
                uniforms.options.x = 1
                encoder.setDepthStencilState(context.sectionFill)
                draw()
            } else {
                for bit in fillParts.bits {
                    let range = fillParts.ranges[bit]
                    uniforms.options.y = UInt32(range.lowerBound)
                    uniforms.options.z = UInt32(range.count)
                    encoder.setDepthStencilState(context.sectionFillBit[bit])
                    draw()
                }
            }
        }
        encoder.setDepthClipMode(.clip)
    }

    /// Each part's stencil bit for the fill (`FillGroups`): set when the parts' closedness is
    /// known (after the feature edges, or the CAD volumes). Until then every part shares bit 0.
    public func setFillGroups(_ bits: [UInt8]) {
        guard bits != fillGroups else { return }
        fillGroups = bits
        updateFillSpans()
        fillParts = nil // made again by the next fill
        if !sections.isEmpty { requestFrame() }
    }

    /// Meshes: the visible triangles by stencil bit, neighbours merged (8 lists at most).
    func updateFillSpans() {
        guard let mesh, mesh.model.cad == nil else {
            fillSpans = []
            return
        }
        var spans = [[TriangleRun]](repeating: [], count: 8)
        for run in mesh.model.triangleRuns where !hiddenParts.contains(run.part) {
            let bit = run.part < fillGroups.count ? Int(fillGroups[run.part]) : 0
            if let last = spans[bit].last, last.first + last.count == run.first, sameTransform(last.part, run.part) {
                spans[bit][spans[bit].count - 1].count += run.count
            } else {
                spans[bit].append(run)
            }
        }
        fillSpans = spans
    }

    /// The visible parts' boxes by stencil bit, for the fill's color: made by the first fill after
    /// parts are shown or hidden or the bits change (48 bytes per part), never while Section is off.
    private func makeFillParts() -> FillParts? {
        guard let mesh else { return nil }
        var byBit = [[MVFillPart]](repeating: [], count: 8)
        for part in mesh.model.parts where !hiddenParts.contains(part.id) && !part.bounds.isEmpty {
            let bit = part.id < fillGroups.count ? Int(fillGroups[part.id]) : 0
            let box = edits.box(part.bounds, part: part.id) // where the Edit tool put it
            let size = box.size
            let margin = size * 1e-4 + 1e-6 // Float rounding of the box and the plane point
            byBit[bit].append(MVFillPart(low: SIMD4(SIMD3<Float>(box.min - margin), Float(size.x * size.y * size.z)),
                                         high: SIMD4(SIMD3<Float>(box.max + margin), 0), part: UInt32(part.id),
                                         reserved: (0, 0, 0)))
        }
        let bits = byBit.indices.filter { !byBit[$0].isEmpty }
        var all: [MVFillPart] = []
        var ranges: [Range<Int>] = []
        for parts in byBit {
            let searched = parts.count <= Self.fillPartLimit ? parts : []
            ranges.append(all.count..<(all.count + searched.count))
            all += searched
        }
        if all.isEmpty { all.append(MVFillPart()) } // a buffer is always bound
        guard let buffer = context.device.makeBuffer(bytes: all, length: all.count * MemoryLayout<MVFillPart>.stride,
                                                     options: .storageModeShared) else { return nil }
        buffer.label = "Section fill parts"
        return FillParts(buffer: buffer, ranges: ranges, bits: bits)
    }

    /// The fill's outline, where the plane meets each part, in the part's feature edge color and
    /// width, from the pick image (one full-screen draw, scissored to the model).
    func encodeFillOutline(_ encoder: any MTLRenderCommandEncoder, mesh: GPUMesh, frame: MVFrameUniforms,
                           scissor: MTLScissorRect?) {
        var outline = MVCutOutlineUniforms(halfWidth: frame.lines.x, darkness: frame.edges.z, reserved: (0, 0))
        encoder.setRenderPipelineState(context.sectionOutlinePipeline)
        if let scissor { encoder.setScissorRect(scissor) }
        encoder.setFragmentTexture(partIDs.resolved, index: 0)
        encoder.setFragmentBuffer(mesh.parts, offset: 0, index: Int(MVBufferParts))
        encoder.setFragmentBytes(&outline, length: MemoryLayout<MVCutOutlineUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
