import MeshCore
import MeshShaderTypes
import MetalKit

/// Encoding one frame (DESIGN.md §3): the scene's passes in order, then the selection outline.
/// The same path draws the viewport and off-screen images (Lessons §4).
extension MeshRenderer {
    /// Encodes a whole frame into `pass` (color + depth, multisampled, resolving into `target`):
    /// background, visible parts, the part-id copy, and the selection outline over `target`.
    /// Shared by the viewport and off-screen images (one render path, Lessons §4).
    public func encodeFrame(_ commands: any MTLCommandBuffer, pass: MTLRenderPassDescriptor,
                            target: any MTLTexture, geometry: ViewportGeometry) {
        let samples = pass.colorAttachments[0].texture?.sampleCount ?? RenderContext.sampleCount
        let pipelines = context.pipelines(sampleCount: samples)
        partIDs.prepare(width: target.width, height: target.height, sampleCount: samples)
        pass.colorAttachments[1].texture = partIDs.multisample
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[1].storeAction = .dontCare
        // The Section tool's cut, when the plane moved: compute, before the pass that draws it.
        encodeSectionCut(commands, sampleCount: samples)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let pixelsPerPoint = Double(target.width) / max(Double(geometry.size.width), 1)
        lastFrameGeometry = geometry
        let frame = encodeScene(encoder, pipelines: pipelines, sampleCount: samples, geometry: geometry, pixelsPerPoint: pixelsPerPoint,
                                drawableSize: SIMD2(Float(target.width), Float(target.height)))
        if let frame {
            if !sections.isEmpty {
                encodeSection(encoder, frame: frame, sampleCount: samples, pixelsPerPoint: pixelsPerPoint)
            }
            encodeQualityCells(encoder, frame: frame, sampleCount: samples, pixelsPerPoint: pixelsPerPoint)
            encodeOriginalEdges(encoder, pipelines: mesh?.model.cad != nil ? pipelines.placed : pipelines.mesh,
                                frame: frame, pixelsPerPoint: pixelsPerPoint)
            encodeUndeformed(encoder, pipelines: pipelines.mesh, frame: frame, pixelsPerPoint: pixelsPerPoint)
            encodeHighlights(encoder, pipelines: pipelines.highlight, frame: frame, pixelsPerPoint: pixelsPerPoint)
            encodeFlow(encoder, frame: frame, sampleCount: samples, pixelsPerPoint: pixelsPerPoint)
        }
        if let mesh, var helperFrame = helperFrameUniforms {
            encodeHelpersInFront(encoder, pipelines: pipelines.helpers, mesh: mesh, frame: &helperFrame,
                                 pixelsPerPoint: pixelsPerPoint)
        }
        // The Measure tool's points and result, over everything.
        if let frame { encodeMeasure(encoder, pipelines: pipelines, frame: frame, pixelsPerPoint: pixelsPerPoint) }
        // Copy the part ids out of tile memory.
        encoder.setRenderPipelineState(pipelines.partIDResolve)
        encoder.setTileTexture(partIDs.resolved, index: 0)
        if let mesh { encoder.setTileBuffer(mesh.parts, offset: 0, index: 0) }
        encoder.dispatchThreadsPerTile(MTLSize(width: encoder.tileWidth, height: encoder.tileHeight, depth: 1))
        encoder.endEncoding()

        if let mesh, let frame {
            encodeOutlines(commands, mesh: mesh, frame: frame, target: target, geometry: geometry, pixelsPerPoint: pixelsPerPoint)
        }
    }

    /// Up to 100 000 of the model's nodes, evenly spread, model-relative; CAD models: each part's
    /// shape nodes through its placement (shapes are stored once, parts are placed copies).
    func fitPoints(_ model: MeshModel) -> [SIMD3<Double>]? {
        let p = model.positions.pointer
        func node(_ i: Int) -> SIMD3<Double> { SIMD3(Double(p[i * 3]), Double(p[i * 3 + 1]), Double(p[i * 3 + 2])) }
        if let cad = model.cad {
            let total = cad.partShapes.reduce(0) { $0 + cad.shapes[$1].nodes.count }
            guard total > 0 else { return nil }
            let step = max(1, total / 100_000)
            return cad.partShapes.indices.filter { !hiddenParts.contains($0) }.flatMap { part -> [SIMD3<Double>] in
                let m = cad.partTransforms[part]
                return stride(from: cad.shapes[cad.partShapes[part]].nodes.lowerBound, to: cad.shapes[cad.partShapes[part]].nodes.upperBound,
                              by: step).map { i in
                    let q = m * SIMD4(node(i), 1)
                    return SIMD3(q.x, q.y, q.z)
                }
            }
        }
        guard edits == .none else { return nil } // moved parts: their boxes (the usual fit)
        let count = model.nodeCount
        guard count > 0 else { return nil }
        let step = max(1, count / 100_000)
        return stride(from: 0, to: count, by: step).map(node)
    }

    /// Draws the background and the model; returns the frame's uniforms (nil without a model).
    func encodeScene(_ encoder: any MTLRenderCommandEncoder, pipelines samplePipelines: SamplePipelines,
                             sampleCount: Int, geometry: ViewportGeometry, pixelsPerPoint: Double, drawableSize: SIMD2<Float>) -> MVFrameUniforms? {
        // A CAD drawing (DXF) is always on black, whatever the appearance.
        let background = mesh?.model.isDrawing == true ? Background.black : self.background
        var colors = MVBackgroundUniforms(top: SIMD4(background.top, 1), bottom: SIMD4(background.bottom, 1))
        encoder.setDepthStencilState(context.noDepth)
        // A transparent image (or a view that doesn't draw its background) keeps the pass's clear.
        if snapshotStyle?.transparent != true && (drawsBackground || mesh?.model.isDrawing == true) {
            encoder.setRenderPipelineState(samplePipelines.background)
            encoder.setFragmentBytes(&colors, length: MemoryLayout<MVBackgroundUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        helperFrameUniforms = nil
        guard let mesh else { return nil }
        if needsFit {
            needsFit = false
            cameraWriter = "fit(first frame)"
            if var restored = restoredCamera {
                restored.projection = camera.projection // Perspective is the window's
                camera = restored
                restoredCamera = nil
            } else {
                camera = Camera(yaw: Camera.isometricYaw, pitch: Camera.isometricPitch, projection: camera.projection)
                if let viewPlane { camera.face(viewPlane) }
                if fitsToNodes, let points = fitPoints(mesh.model) {
                    camera.fit(points: points, bounds: visibleBounds, aspect: geometry.aspect, margin: fitMargin)
                } else {
                    camera.fit(visibleBounds, aspect: geometry.aspect, margin: fitMargin)
                }
            }
        }
        let bounds = modelBounds
        let placed = mesh.model.cad != nil
        let pipelines = placed ? samplePipelines.placed : samplePipelines.mesh
        let lights = camera.lights()
        // Edges thin out as the model gets small on screen (Lessons §4).
        let modelSize = modelSizeOnScreen(geometry)
        let shown = edgesShown(moving: isMoving)
        let meshEdgeStrength = display.fadesMeshEdgesWithDensity
            ? DisplayOptions.meshEdgeStrength(triangles: drawnTriangles, modelSizePixels: modelSize * pixelsPerPoint,
                                              allFacing: viewPlane != nil) : 1
        let meshEdgeHalfWidth = shown.mesh && meshEdgeStrength > 0
            ? display.edgeHalfWidth(display.meshEdgeWidth, modelSize: modelSize, pixelsPerPoint: pixelsPerPoint) : 0
        let featureEdgeHalfWidth = shown.feature
            ? display.edgeHalfWidth(display.featureEdgeWidth, modelSize: modelSize, pixelsPerPoint: pixelsPerPoint) : 0
        let lineHalfWidth = Float(display.lineWidth * 0.5 * pixelsPerPoint)
        let hasLines = mesh.lineNodes != nil && !lineSpans.isEmpty
        var frame = MVFrameUniforms(
            viewProjection: geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: bounds),
            keyLight: SIMD4(lights.key, 0), fillLight: SIMD4(lights.fill, 0),
            viewDirection: SIMD4(lights.view, 0), ambient: SIMD4(0.2, 0.2, 0.22, 0),
            edges: SIMD4(meshEdgeHalfWidth, DisplayOptions.meshEdgeDarkness * meshEdgeStrength, DisplayOptions.featureEdgeDarkness, 0),
            lines: SIMD4(featureEdgeHalfWidth, display.faces ? 1 : 0, drawableSize.x, drawableSize.y),
            reserved: SIMD4(0, movesParts ? 1 : 0, 0, 0), clipPlanes: clipPlanes())
        if !display.helpers.isEmpty {
            var helperFrame = helperFrame(geometry, viewProjection: frame.viewProjection, pixelsPerPoint: pixelsPerPoint,
                                          drawableSize: drawableSize, ink: helperInk(background))
            encodeHelpersBehind(encoder, pipelines: samplePipelines.helpers, mesh: mesh, frame: &helperFrame,
                                pixelsPerPoint: pixelsPerPoint)
            helperFrameUniforms = helperFrame
        }

        encoder.setDepthStencilState(context.depthTest)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(mesh.positions, offset: 0, index: Int(MVBufferPositions))
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setFragmentBuffer(mesh.parts, offset: 0, index: Int(MVBufferParts))
        encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        // Always bound (meshes nothing moved: never read).
        encoder.setVertexBuffer(partTransformBuffer ?? context.identityTransform, offset: 0, index: Int(MVBufferPartTransforms))
        /// CAD models: each part is drawn on its own, through its transform. Moved meshes: the
        /// part whose transform a run of triangles uses.
        func setDrawPart(_ part: UInt32) {
            var part = part
            encoder.setVertexBytes(&part, length: 4, index: Int(MVBufferDrawPart))
        }
        setDrawPart(0)
        let moves = movesParts

        // Faces (with mesh edges drawn on them), or without faces, the mesh edges alone.
        if (display.faces || meshEdgeHalfWidth > 0) && !qualityHidesSurfaces {
            let quality = display.faces && !placed
                ? qualitySurfacePipeline(encoder, sampleCount: sampleCount, pixelsPerPoint: pixelsPerPoint) : nil
            let contour = display.faces && quality == nil
                ? contourSurfacePipeline(encoder, sampleCount: sampleCount) : nil
            encoder.setRenderPipelineState(quality ?? contour ?? (display.faces ? pipelines.surface : pipelines.surfaceWire))
            // Faces move back by their own depth change across a line's half width and a bit:
            // lines win against the faces they lie on (even steep ones) yet lose to a face just
            // in front of them; the thinner the lines, the less they move (Lessons §4). Free: fixed-function.
            let lineReach = max(featureEdgeHalfWidth, hasLines ? lineHalfWidth : 0)
            encoder.setDepthBias(-16, slopeScale: -(1.5 * lineReach + 1), clamp: 0)
            encoder.setVertexBuffer(mesh.vertexNodes, offset: 0, index: Int(MVBufferVertexNodes))
            encoder.setVertexBuffer(mesh.normals, offset: 0, index: Int(MVBufferNormals))
            encoder.setFragmentBuffer(mesh.triangleParts, offset: 0, index: Int(MVBufferTriangleParts))
            encoder.setFragmentBuffer(mesh.triangleFaces, offset: 0, index: Int(MVBufferTriangleFaces))
            func draw(_ run: TriangleRun) {
                if moves { setDrawPart(UInt32(run.part)) }
                draw(run.first..<(run.first + run.count))
            }
            func draw(_ triangles: Range<Int>) {
                var first = UInt32(triangles.lowerBound)
                encoder.setFragmentBytes(&first, length: 4, index: Int(MVBufferFirstTriangle))
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: triangles.count * 3, indexType: .uint32,
                                              indexBuffer: mesh.indices, indexBufferOffset: triangles.lowerBound * 12)
            }
            // Section tool, surface models: each layer drawn flips its part's stencil bit, hidden
            // or not (the depth test's pass and fail both do), so the surfaces count the parity
            // as they're drawn; the planes are then drawn where it's odd (MeshRenderer+SectionFill, §8.6).
            // With several planes, one seen from its kept side, a second pass counts it instead.
            let fills = fillsSurfaces
            func bit(_ part: Int) -> Int { part < fillGroups.count ? Int(fillGroups[part]) : 0 }
            // See-through CAD parts wait for their own blended pass (not with the Section fill or
            // a colored contour: those draw everything as solid).
            let glass = placed && !fills && quality == nil && contour == nil && display.faces && mesh.hasTransparentParts
            func isGlass(_ part: UInt32) -> Bool { glass && usesFileColors && mesh.model.parts[Int(part)].opacity < 1 }
            func drawSurfaces(parity: [any MTLDepthStencilState]?) {
                if placed {
                    // Hidden faces are skipped like hidden parts: nothing is rebuilt.
                    for part in placedDraws where !isGlass(part.part) {
                        if let parity { encoder.setDepthStencilState(parity[bit(Int(part.part))]) }
                        setDrawPart(part.part)
                        for triangles in part.triangles { draw(triangles) }
                    }
                } else if let parity {
                    // By stencil bit, so overlapping parts don't cancel (`FillGroups`).
                    for (b, spans) in fillSpans.enumerated() where !spans.isEmpty {
                        encoder.setDepthStencilState(parity[b])
                        for span in spans { draw(span) }
                    }
                } else {
                    // One draw per run of visible triangles: hidden parts are skipped, nothing is rebuilt.
                    for span in drawSpans { draw(span) }
                }
            }
            if fills, var parityFrame = parityFrame(frame) {
                drawSurfaces(parity: nil)
                encoder.setVertexBytes(&parityFrame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
                drawSurfaces(parity: context.parityOnly)
                encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
            } else {
                drawSurfaces(parity: fills ? context.depthTestParity : nil)
            }
            if glass, let blended = pipelines.surfaceBlended {
                // Farthest first (by the part's center), depth tested but not written.
                let glassParts = placedDraws.filter { isGlass($0.part) }.map { draw -> (draw: PlacedDraw, depth: Float) in
                    let c = mesh.model.parts[Int(draw.part)].bounds.center
                    let clip = frame.viewProjection * SIMD4(Float(c.x), Float(c.y), Float(c.z), 1)
                    return (draw, clip.z / max(abs(clip.w), 1e-9))
                }.sorted { $0.depth < $1.depth }
                encoder.setRenderPipelineState(blended)
                encoder.setDepthStencilState(context.depthTestNoWrite)
                for item in glassParts {
                    setDrawPart(item.draw.part)
                    for triangles in item.draw.triangles { draw(triangles) }
                }
                encoder.setDepthStencilState(context.depthTest)
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
            if fills, let section = try? context.section(sampleCount: sampleCount) {
                encodeFill(encoder, pipelines: section, pixelsPerPoint: pixelsPerPoint)
                encoder.setDepthStencilState(context.depthTest)
            }
        }

        // The model's lines, in their part's color whether faces are shown or not: thin ones
        // (rigid elements) narrower, points (CONM2) and 1D models' nodes as round markers.
        if hasLines, let lineNodes = mesh.lineNodes, let lines = mesh.model.lines {
            var lineFrame = frame
            lineFrame.lines.y = 0
            lineFrame.reserved.x = 1 // the pick image says "line"
            encoder.setRenderPipelineState(samplePipelines.mesh.featureEdge)
            encoder.setVertexBuffer(lineNodes, offset: 0, index: Int(MVBufferEdgeNodes))
            encoder.setVertexBuffer(mesh.lineParts, offset: 0, index: Int(MVBufferEdgeParts))
            func draw(_ spans: [Range<Int>], halfWidth: Float, perSegment: Int = 1) {
                guard spans.contains(where: { !$0.isEmpty }) else { return }
                lineFrame.lines.x = halfWidth
                encoder.setVertexBytes(&lineFrame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
                encoder.setFragmentBytes(&lineFrame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
                for span in spans where !span.isEmpty {
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                           instanceCount: span.count * perSegment, baseInstance: span.lowerBound * perSegment)
                }
            }
            func clipped(_ range: Range<Int>) -> [Range<Int>] { lineSpans.map { $0.clamped(to: range) } }
            let thin = lines.thin, points = lines.points
            // The other segments: each span without the thin and point ranges.
            let plain = lineSpans.flatMap { span -> [Range<Int>] in
                var pieces = [span]
                for cut in [thin, points] where !cut.isEmpty {
                    pieces = pieces.flatMap { [$0.clamped(to: $0.lowerBound..<max(cut.lowerBound, $0.lowerBound)),
                                               $0.clamped(to: min(cut.upperBound, $0.upperBound)..<$0.upperBound)] }
                }
                return pieces
            }
            // Hidden lines (1D models' Lines toggle) leave the markers.
            if display.showsLines {
                draw(plain, halfWidth: lineHalfWidth)
                draw(clipped(thin), halfWidth: max(lineHalfWidth * Float(DisplayOptions.thinLineScale), 0.5))
            }
            if let markers = samplePipelines.mesh.nodeMarker, display.nodeMarkerSize > 0 {
                let radius = Float(display.nodeMarkerSize * 0.5 * pixelsPerPoint)
                encoder.setRenderPipelineState(markers)
                lineFrame.reserved.z = 1
                draw(clipped(points), halfWidth: radius)
                if display.nodeMarkers {
                    lineFrame.reserved.z = 2
                    draw(lineSpans, halfWidth: radius, perSegment: 2)
                }
            }
            encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
            encoder.setFragmentBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        }

        // Feature edges: one instanced batch per run of visible parts (one batch when all are
        // visible); for CAD models, the face borders of each part.
        guard featureEdgeHalfWidth > 0 else { return frame }
        if placed, let borders = mesh.borderNodes {
            encoder.setRenderPipelineState(pipelines.featureEdge)
            encoder.setVertexBuffer(borders, offset: 0, index: Int(MVBufferEdgeNodes))
            for part in placedDraws where !part.borders.isEmpty {
                setDrawPart(part.part)
                for span in part.borders where !span.isEmpty { // a part may have a face without borders
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                           instanceCount: span.count, baseInstance: span.lowerBound)
                }
            }
        } else if let featureEdges {
            encoder.setRenderPipelineState(pipelines.featureEdge)
            encoder.setVertexBuffer(featureEdges.nodes, offset: 0, index: Int(MVBufferEdgeNodes))
            encoder.setVertexBuffer(featureEdges.parts, offset: 0, index: Int(MVBufferEdgeParts))
            for span in featureEdgeSpans where !span.isEmpty {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: span.count, baseInstance: span.lowerBound)
            }
        }
        return frame
    }

    /// Over the finished image, from the pick image: the Section fill's outline (feature edges
    /// shown), then the selection outline. One pass, only when there's one to draw.
    func encodeOutlines(_ commands: any MTLCommandBuffer, mesh: GPUMesh, frame: MVFrameUniforms,
                                target: any MTLTexture, geometry: ViewportGeometry, pixelsPerPoint: Double) {
        let fillOutline = fillsSurfaces && frame.lines.x > 0 && mesh.model.volumeInfo == nil
        guard fillOutline || !selectedParts.isEmpty else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if fillOutline {
            let margin = Int(frame.lines.x) + 2
            encodeFillOutline(encoder, mesh: mesh, frame: frame,
                              scissor: screenRect(of: modelBounds, geometry: geometry, width: target.width,
                                                  height: target.height, margin: margin))
            if selectedParts.isEmpty {
                encoder.endEncoding()
                return
            }
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: target.width, height: target.height))
        }
        var outline = MVOutlineUniforms(color: SIMD4(outlineColor, 1), radius: Float(1.5 * pixelsPerPoint),
                                        reserved: (0, 0, 0))
        encoder.setRenderPipelineState(context.outlinePipeline)
        // Only where the selection can be: its bounds on screen, plus the outline.
        if let rect = screenRect(of: bounds(ofParts: selectedParts), geometry: geometry,
                                 width: target.width, height: target.height, margin: Int(outline.radius) + 2) {
            encoder.setScissorRect(rect)
        }
        encoder.setFragmentTexture(partIDs.resolved, index: 0)
        encoder.setFragmentBytes(&outline, length: MemoryLayout<MVOutlineUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// The pixels a box covers on screen, or nil if it can't be bounded (partly behind the eye).
    func screenRect(of box: BoundingBox, geometry: ViewportGeometry, width: Int, height: Int,
                            margin: Int) -> MTLScissorRect? {
        guard !box.isEmpty else { return nil }
        let matrix = geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: sceneBounds)
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for i in 0..<8 {
            let corner = SIMD3(i & 1 == 0 ? box.min.x : box.max.x, i & 2 == 0 ? box.min.y : box.max.y,
                               i & 4 == 0 ? box.min.z : box.max.z)
            let clip = matrix * SIMD4<Float>(SIMD3<Float>(corner), 1)
            guard clip.w > 0 else { return nil }
            let x = (Double(clip.x / clip.w) + 1) / 2 * Double(width)
            let y = (1 - Double(clip.y / clip.w)) / 2 * Double(height)
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
        let x0 = max(Int(minX) - margin, 0), y0 = max(Int(minY) - margin, 0)
        let x1 = min(Int(maxX.rounded(.up)) + margin, width), y1 = min(Int(maxY.rounded(.up)) + margin, height)
        guard x1 > x0, y1 > y0 else { return MTLScissorRect(x: 0, y: 0, width: 1, height: 1) }
        return MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
