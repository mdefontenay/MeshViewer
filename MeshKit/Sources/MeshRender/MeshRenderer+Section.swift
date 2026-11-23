import AppKit
import MeshCore
import MeshShaderTypes
import Metal
import simd

/// What the Section tool shows (DESIGN.md §8.6).
public struct SectionState: Equatable, Sendable {
    public var plane: SectionPlane
    /// A point of the plane (model-relative) given for exact control; the square stays centered
    /// on the model. Moves with the plane.
    public var origin: SIMD3<Double>
    /// Fill Cut: volume meshes show their cut cells, other models fill the cut wherever there is
    /// material (DESIGN.md §8.6). The model on the normal's side is always hidden.
    public var fillsCut = true
    /// Draw the plane's square (the handle that's dragged).
    public var showsPlane = true

    public init(plane: SectionPlane, origin: SIMD3<Double>? = nil, fillsCut: Bool = true, showsPlane: Bool = true) {
        self.plane = plane
        self.origin = plane.project(origin ?? plane.normal * plane.offset)
        self.fillsCut = fillsCut
        self.showsPlane = showsPlane
    }
}

extension MeshRenderer {
    /// Shows the Section tool, or hides it (nil). Moving the plane cuts again (GPU, once) and
    /// redraws at once; nothing else is rebuilt.
    public func setSection(_ new: SectionState?) {
        guard new != section else { return }
        let planeChanged = new?.plane != section?.plane || (new == nil) != (section == nil)
        section = new
        if planeChanged {
            sectionNeedsCut = sectionCutter != nil && new != nil
            refreshVolumeCellHighlights()
        }
        drawNowIfPossible()
    }

    /// The volume cells on the GPU, once read (the first time Section is turned on).
    public func setSectionCutter(_ cutter: SectionCutter?) {
        guard cutter !== sectionCutter else { return }
        sectionCutter = cutter
        sectionNeedsCut = cutter != nil && section != nil
        drawNowIfPossible()
    }

    /// The plane's square under the pointer is drawn filled (it can be dragged).
    public func setSectionHandleHovered(_ hovered: Bool) {
        guard hovered != sectionHandleHovered else { return }
        sectionHandleHovered = hovered
        if section?.showsPlane == true { requestFrame() }
    }

    /// The plane actually cut: moved a millionth of the model's size off the nodes (Lessons §7).
    var cutPlane: SectionPlane? {
        guard let section, let mesh else { return nil }
        return section.plane.nudged(by: 1e-6 * max(2 * mesh.model.bounds.radius, 1e-30))
    }

    func clipPlane() -> SIMD4<Float> {
        guard let section else { return SIMD4(0, 0, 0, 1) }
        return SIMD4(SIMD3<Float>(section.plane.normal), Float(section.plane.offset))
    }

    /// Cuts again if the plane moved since the last cut (compute, before the render pass).
    func encodeSectionCut(_ commands: any MTLCommandBuffer, sampleCount: Int) {
        guard sectionNeedsCut, let cutter = sectionCutter, let plane = cutPlane,
              let pipelines = try? context.section(sampleCount: sampleCount) else { return }
        sectionNeedsCut = false
        cutter.encode(commands, plane: plane, pipelines: pipelines)
        // A cut bigger than the output: room is made and it runs again (rare; never per frame).
        commands.addCompletedHandler { [weak self] _ in
            let count = cutter.lastTriangleCount
            guard count > cutter.capacity else { return }
            Task { @MainActor in
                guard let self, cutter === self.sectionCutter, cutter.grow(to: count) else { return }
                self.sectionNeedsCut = true
                self.requestFrame()
            }
        }
    }

    func sectionUniforms(pixelsPerPoint: Double) -> MVSectionUniforms {
        var u = MVSectionUniforms()
        if let plane = cutPlane {
            u.plane = SIMD4(SIMD3<Float>(plane.normal), Float(plane.offset))
        }
        u.color = SIMD4(Background.linear(0.86, 0.84, 0.80), 0.82)
        u.style = SIMD4(Float(max(display.meshEdgeWidth * 0.5 * pixelsPerPoint, 0.5)), DisplayOptions.meshEdgeDarkness,
                        sectionHandleHovered ? 0.16 : 0.07, Float(0.75 * pixelsPerPoint))
        if let section, let mesh {
            let square = section.plane.square(in: mesh.model.bounds)
            u.square = (SIMD4(SIMD3<Float>(square.center), 0), SIMD4(SIMD3<Float>(square.u), 0), SIMD4(SIMD3<Float>(square.v), 0))
        }
        return u
    }

    /// The cut (cells), drawn from the last cut's output, then the plane's square over everything.
    func encodeSection(_ encoder: any MTLRenderCommandEncoder, frame: MVFrameUniforms, sampleCount: Int, pixelsPerPoint: Double) {
        guard let section, let pipelines = try? context.section(sampleCount: sampleCount) else { return }
        var frame = frame
        var uniforms = sectionUniforms(pixelsPerPoint: pixelsPerPoint)
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        if let cutter = sectionCutter, section.fillsCut {
            encoder.setRenderPipelineState(pipelines.cut)
            encoder.setDepthStencilState(context.depthTest)
            encoder.setVertexBuffer(cutter.triangles, offset: 0, index: Int(MVBufferSectionTriangles))
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
            encoder.drawPrimitives(type: .triangle, indirectBuffer: cutter.control,
                                   indirectBufferOffset: Int(MVSectionControlDraw) * 4)
        }
        guard section.showsPlane else { return }
        // The square, at a fixed depth inside the depth range (its corners reach beyond the
        // model's sphere, so at its own depth they were cut by the near and far planes): first
        // its tint, only where nothing is drawn (it never veils the model or the cut), then its
        // border over everything.
        uniforms.color = SIMD4(outlineColor, 1)
        encoder.setRenderPipelineState(pipelines.square)
        var fill = uniforms
        fill.style.w = 0
        fill.square.0.w = 1e-7
        encoder.setDepthStencilState(context.backgroundOnly)
        encoder.setVertexBytes(&fill, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
        encoder.setFragmentBytes(&fill, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        var border = uniforms
        border.style.z = 0
        border.square.0.w = 0.5
        encoder.setDepthStencilState(context.noDepth)
        encoder.setVertexBytes(&border, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
        encoder.setFragmentBytes(&border, length: MemoryLayout<MVSectionUniforms>.stride, index: Int(MVBufferSection))
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /// Highlights of volume cells follow the cut: made again when the plane moves.
    func refreshVolumeCellHighlights() {
        let (selected, hovered) = highlightedElements
        func hasCells(_ elements: [MeshElement]) -> Bool {
            elements.contains { if case .volumeCell = $0 { true } else { false } }
        }
        guard let aids = highlightAids, hasCells(selected) || hasCells(hovered.map { [$0] } ?? []) else { return }
        selectedHighlight = makeHighlight(selected, aids: aids)
        hoveredHighlight = hovered.flatMap { makeHighlight([$0], aids: aids) }
    }

    /// The cut polygon of a volume cell as triangles (3 corners each), for its highlight.
    func cutTriangles(ofCell cell: Int) -> [SIMD3<Float>] {
        guard let cells = sectionCutter?.cells ?? mesh?.model.volumeCells?.loaded, let plane = cutPlane,
              cell < cells.cellCount else { return [] }
        let polygon = SectionCut.polygon(of: cell, in: cells, plane: plane).map { SIMD3<Float>($0) }
        guard polygon.count >= 3 else { return [] }
        return (1..<(polygon.count - 1)).flatMap { [polygon[0], polygon[$0], polygon[$0 + 1]] }
    }

    // MARK: - Dragging the plane

    /// Model → view points (y up) of the last frame, or nil behind the eye.
    private func viewPoint(_ p: SIMD3<Double>) -> CGPoint? {
        let geometry = lastFrameGeometry ?? self.geometry
        let matrix = geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: sceneBounds)
        let clip = matrix * SIMD4<Float>(SIMD3<Float>(p), 1)
        guard clip.w > 0 else { return nil }
        return CGPoint(x: (Double(clip.x / clip.w) + 1) / 2 * geometry.size.width,
                       y: (Double(clip.y / clip.w) + 1) / 2 * geometry.size.height)
    }

    /// True if a point of the view (points, y up) is on the plane's square's border, within 8 pt.
    public func isOnSectionHandle(_ point: CGPoint) -> Bool {
        guard let section, section.showsPlane, let mesh else { return false }
        let square = section.plane.square(in: mesh.model.bounds)
        let corners = [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].compactMap { a, b in
            viewPoint(square.center + square.u * a + square.v * b)
        }
        guard corners.count == 4 else { return false }
        for i in 0..<4 {
            let a = corners[i], b = corners[(i + 1) % 4]
            let ab = CGPoint(x: b.x - a.x, y: b.y - a.y), ap = CGPoint(x: point.x - a.x, y: point.y - a.y)
            let length2 = max(ab.x * ab.x + ab.y * ab.y, 1e-9)
            let t = min(max((ap.x * ab.x + ap.y * ab.y) / length2, 0), 1)
            if hypot(ap.x - ab.x * t, ap.y - ab.y * t) <= 8 { return true }
        }
        return false
    }

    /// The plane after a drag of its square from one point of the view to the next: moved along its
    /// normal by the drag's part along the normal's image on screen; `tilting`, turned about the
    /// axis of the plane across the drag (0.008 rad per point, as the camera's orbit).
    public func sectionPlane(draggedFrom start: CGPoint, to end: CGPoint, tilting: Bool) -> SectionPlane? {
        guard let section, let mesh else { return nil }
        let plane = section.plane
        let square = plane.square(in: mesh.model.bounds)
        let size = max(simd_length(square.u), 1e-30)
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        if tilting {
            // The drag as a direction in the model, then the axis along the plane across it.
            let drag = camera.right * dx + camera.up * dy
            let along = drag - plane.normal * simd_dot(drag, plane.normal)
            guard simd_length(along) > 1e-12 else { return plane }
            let axis = simd_normalize(simd_cross(plane.normal, along))
            return plane.rotated(by: -hypot(dx, dy) * 0.008, around: axis, through: square.center)
        }
        guard let a = viewPoint(square.center), let b = viewPoint(square.center + plane.normal * size),
              let c = viewPoint(square.center + square.u) else { return plane }
        let screen = SIMD2(Double(b.x - a.x), Double(b.y - a.y)) // the normal's image, per `size`
        let length2 = simd_length_squared(screen)
        let pointsPerSize = max(hypot(Double(c.x - a.x), Double(c.y - a.y)), 1e-9)
        var move: Double
        if length2 > 0.04 * pointsPerSize * pointsPerSize {
            move = simd_dot(SIMD2(dx, dy), screen) / length2 * size
        } else {
            move = dy / pointsPerSize * size // facing the camera: up moves it toward the viewer's side
            if simd_dot(plane.normal, camera.direction) < 0 { move = -move }
        }
        var moved = plane
        moved.offset += move
        let range = plane.range(in: mesh.model.bounds)
        moved.offset = min(max(moved.offset, range.lowerBound), range.upperBound)
        return moved
    }
}
