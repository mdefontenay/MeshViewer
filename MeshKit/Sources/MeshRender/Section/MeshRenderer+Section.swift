import MeshCore
import MeshShaderTypes
import Metal
import simd

extension MeshRenderer {
    /// Shows the Section tool's enabled planes (none: off), each in its own slot. Moving a plane
    /// cuts again (GPU, once, that plane only) and redraws at once; nothing else is rebuilt.
    public func setSections(_ new: [SectionState]) {
        let new = Array(new.prefix(SectionState.limit))
        guard new != sections else { return }
        let old = Dictionary(sections.map { ($0.slot, $0.plane) }, uniquingKeysWith: { a, _ in a })
        let moved = new.filter { old[$0.slot] != $0.plane }.map(\.slot)
        let planesChanged = !moved.isEmpty || new.count != sections.count
        sections = new
        if sectionCutter != nil { sectionsNeedingCut.formUnion(moved) }
        sectionsNeedingCut.formIntersection(new.map(\.slot))
        if planesChanged { refreshVolumeCellHighlights() }
        drawNowIfPossible()
    }

    /// The volume cells on the GPU, once read (the first time a section is turned on).
    public func setSectionCutter(_ cutter: SectionCutter?) {
        guard cutter !== sectionCutter else { return }
        sectionCutter = cutter
        sectionsNeedingCut = cutter != nil ? Set(sections.map(\.slot)) : []
        if cutter != nil { onSectionCells?() } // a moving mesh's cells follow (§5.13)
        drawNowIfPossible()
    }

    /// The square under the pointer (its slot) is drawn filled: it can be dragged.
    public func setSectionHandleHovered(_ slot: Int?) {
        guard slot != hoveredSectionHandle else { return }
        hoveredSectionHandle = slot
        if sections.contains(where: \.showsPlane) { requestFrame() }
    }

    /// The plane actually cut: moved a millionth of the model's size off the nodes (Lessons §7).
    func cutPlane(_ section: SectionState) -> SectionPlane? {
        guard let mesh else { return nil }
        return section.plane.nudged(by: 1e-6 * max(2 * mesh.model.bounds.radius, 1e-30))
    }

    /// The frame's clip planes: each section's in its slot, (0, 0, 0, 1) (nothing clipped) in the others.
    func clipPlanes(_ sections: [SectionState]? = nil) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        var planes = [SIMD4<Float>](repeating: SIMD4(0, 0, 0, 1), count: SectionState.limit)
        for section in sections ?? self.sections {
            planes[section.slot] = SIMD4(SIMD3<Float>(section.plane.normal), Float(section.plane.offset))
        }
        return (planes[0], planes[1], planes[2])
    }

    /// The frame for counting the fill's parity when the scene's own can't (DESIGN.md §8.6): with
    /// several planes, one seen from its kept side lets the eye's ray leave the shown part
    /// through it, so the surfaces clipped by every plane don't count the layers beyond. Clipped
    /// by the planes seen from their hidden side only, every layer behind the cut counts. Nil
    /// when the scene's surfaces count right (one plane, or all seen from the same side).
    func parityFrame(_ frame: MVFrameUniforms) -> MVFrameUniforms? {
        guard sections.count > 1 else { return nil }
        let facing = sections.filter { isSeenFromHiddenSide($0.plane) }
        guard !facing.isEmpty, facing.count < sections.count else { return nil }
        var parity = frame
        parity.clipPlanes = clipPlanes(facing)
        return parity
    }

    /// The eye is on the hidden side: the cut faces it.
    func isSeenFromHiddenSide(_ plane: SectionPlane) -> Bool {
        switch camera.projection {
        case .parallel: simd_dot(plane.normal, camera.direction) > 0
        case .perspective: plane.distance(camera.eye(scene: sceneBounds)) > 0
        }
    }

    /// Cuts again the planes that moved since their last cut (compute, before the render pass).
    func encodeSectionCut(_ commands: any MTLCommandBuffer, sampleCount: Int) {
        guard !sectionsNeedingCut.isEmpty, let cutter = sectionCutter,
              let pipelines = try? context.section(sampleCount: sampleCount) else { return }
        for section in sections where sectionsNeedingCut.contains(section.slot) {
            guard let plane = cutPlane(section), let output = cutter.output(section.slot) else { continue }
            // In the cells' own coordinates: the Edit tool's whole-model edits move them.
            cutter.encode(commands, plane: edits.volumePlane(plane), into: output, pipelines: pipelines)
            // A cut bigger than the output: room is made and it runs again (rare; never per frame).
            let slot = section.slot
            commands.addCompletedHandler { [weak self] _ in
                let count = output.lastTriangleCount
                guard count > output.capacity else { return }
                Task { @MainActor in
                    guard let self, cutter === self.sectionCutter, cutter.grow(output, to: count) else { return }
                    self.sectionsNeedingCut.insert(slot)
                    self.requestFrame()
                }
            }
        }
        sectionsNeedingCut = []
    }

    func sectionUniforms(_ section: SectionState, pixelsPerPoint: Double) -> MVSectionUniforms {
        var u = MVSectionUniforms()
        if let plane = cutPlane(section) {
            u.plane = SIMD4(SIMD3<Float>(plane.normal), Float(plane.offset))
        }
        u.color = SIMD4(Background.linear(0.86, 0.84, 0.80), 0.82)
        u.style = SIMD4(Float(max(display.meshEdgeWidth * 0.5 * pixelsPerPoint, 0.5)), DisplayOptions.meshEdgeDarkness,
                        hoveredSectionHandle == section.slot ? 0.16 : 0.07, Float(0.75 * pixelsPerPoint))
        if mesh != nil {
            let square = section.plane.square(in: modelBounds)
            u.square = (SIMD4(SIMD3<Float>(square.center), 0), SIMD4(SIMD3<Float>(square.u), 0), SIMD4(SIMD3<Float>(square.v), 0))
        }
        u.options.w = UInt32(section.slot)
        return u
    }

    /// Each plane's cut (cells), drawn from its last cut's output and clipped by the other planes,
    /// then the planes' squares over everything, each in its color.
    func encodeSection(_ encoder: any MTLRenderCommandEncoder, frame: MVFrameUniforms, sampleCount: Int, pixelsPerPoint: Double) {
        guard !sections.isEmpty, let pipelines = try? context.section(sampleCount: sampleCount) else { return }
        var frame = frame
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        if let cutter = sectionCutter {
            var volume = volumeTransform
            encoder.setVertexBytes(&volume, length: MemoryLayout<simd_float4x4>.stride, index: Int(MVBufferVolumeTransform))
            encoder.setRenderPipelineState(pipelines.cut)
            encoder.setDepthStencilState(context.depthTest)
            bindQualityCut(encoder, standIn: cutter.positions, pixelsPerPoint: pixelsPerPoint)
            for section in sections where section.fillsCut {
                guard let output = cutter.lastOutput(section.slot) else { continue }
                var uniforms = sectionUniforms(section, pixelsPerPoint: pixelsPerPoint)
                encoder.setVertexBuffer(output.triangles, offset: 0, index: Int(MVBufferSectionTriangles))
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
                encoder.drawPrimitives(type: .triangle, indirectBuffer: output.control,
                                       indirectBufferOffset: Int(MVSectionControlDraw) * 4)
            }
        }
        // The squares, at a fixed depth inside the depth range (their corners reach beyond the
        // model's sphere, so at their own depth they were cut by the near and far planes): first
        // the tints, only where nothing is drawn (they never veil the model or the cut), then the
        // borders over everything.
        let shown = sections.filter(\.showsPlane)
        guard !shown.isEmpty else { return }
        encoder.setRenderPipelineState(pipelines.square)
        for tint in [true, false] {
            encoder.setDepthStencilState(tint ? context.backgroundOnly : context.noDepth)
            for section in shown {
                var uniforms = sectionUniforms(section, pixelsPerPoint: pixelsPerPoint)
                let color = SIMD3<Float>(section.color)
                uniforms.color = SIMD4(Background.linear(color.x, color.y, color.z), 1)
                if tint {
                    uniforms.style.w = 0
                    uniforms.square.0.w = 1e-7
                } else {
                    uniforms.style.z = 0
                    uniforms.square.0.w = 0.5
                }
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
    }

    /// Highlights of volume cells follow the cuts: made again when a plane moves.
    func refreshVolumeCellHighlights() {
        let (selected, hovered) = highlightedElements
        func hasCells(_ elements: [MeshElement]) -> Bool {
            elements.contains { if case .volumeCell = $0 { true } else { false } }
        }
        guard let aids = highlightAids, hasCells(selected) || hasCells(hovered.map { [$0] } ?? []) else { return }
        selectedHighlight = makeHighlight(selected, aids: aids)
        hoveredHighlight = hovered.flatMap { makeHighlight([$0], aids: aids) }
    }

    /// The cut polygons of a volume cell, one per plane whose cut is shown, each without what the
    /// other planes hide, as triangles (3 corners each), for its highlight.
    func cutTriangles(ofCell cell: Int) -> [SIMD3<Float>] {
        guard let cells = sectionCutter?.cells ?? mesh?.model.volumeCells?.loaded, cell < cells.cellCount else { return [] }
        var triangles: [SIMD3<Float>] = []
        for section in sections where section.fillsCut {
            guard let plane = cutPlane(section) else { continue }
            // Cut in the cells' coordinates, then shown where the edits put them.
            var polygon = SectionCut.polygon(of: cell, in: cells, plane: edits.volumePlane(plane))
                .map { edits.apply($0, part: -1) }
            for other in sections where other.slot != section.slot {
                polygon = other.plane.clip(polygon)
            }
            guard polygon.count >= 3 else { continue }
            let corners = polygon.map { SIMD3<Float>($0) }
            triangles += (1..<(corners.count - 1)).flatMap { [corners[0], corners[$0], corners[$0 + 1]] }
        }
        // Cell Quality's bad cells are drawn whole: one no cut shows is highlighted by its faces.
        return triangles.isEmpty ? qualityCellTriangles(cell) : triangles
    }
}
