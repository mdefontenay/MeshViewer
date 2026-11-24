import MeshCore
import MeshShaderTypes
import Metal
import simd

/// Scene helpers (DESIGN.md §8.3): the grid before the model, the rest over it. A frame fills one
/// small uniform struct and issues a few instanced draws; the geometry is built once per model.
extension MeshRenderer {
    /// The helpers to show (none by default: the window sets them).
    public var helpers: SceneHelperSet {
        get { display.helpers }
        set { display.helpers = newValue }
    }

    /// The current model's helper buffers, built the first time a helper is drawn.
    func helperBuffers(for mesh: GPUMesh) -> SceneHelperBuffers {
        let flatAxis = viewPlane.flatMap { normal in (0..<3).first { abs(normal[$0]) == 1 } }
        let box = modelBounds
        if let buffers = sceneHelpers, buffers.model === mesh.model, buffers.flatAxis == flatAxis,
           buffers.lengthDisplay == lengthDisplay, buffers.bounds == box { return buffers }
        let made = Diagnostics.render.withIntervalSignpost("Scene helpers") {
            SceneHelperBuffers(model: mesh.model, bounds: box, flatAxis: flatAxis, lengthDisplay: lengthDisplay, context: context)
        }
        sceneHelpers = made
        return made
    }

    /// This frame's camera for the helpers, and where the grid and axes go: from the last frame's
    /// choice, so it changes only where the view does (`AxisPlacement`).
    func helperFrame(_ geometry: ViewportGeometry, viewProjection: simd_float4x4, pixelsPerPoint: Double,
                     drawableSize: SIMD2<Float>, ink: SIMD3<Float>) -> MVHelperFrame {
        let perspective = camera.projection == .perspective
        let eye = camera.eye(scene: sceneBounds)
        let placement = AxisPlacement(bounds: modelBounds, eye: eye, toward: camera.direction,
                                      perspective: perspective, previous: axisPlacement)
        axisPlacement = placement
        // The indicator sits in the lower-left corner of what the panels leave visible.
        let inset = 44.0
        let corner = SIMD2(Float((geometry.insets.leading + inset) * pixelsPerPoint),
                           Float((geometry.insets.bottom + inset) * pixelsPerPoint))
        let low = SIMD2(Float(geometry.insets.leading), Float(geometry.insets.bottom)) * Float(pixelsPerPoint)
        let high = drawableSize - SIMD2(Float(geometry.insets.trailing), Float(geometry.insets.top)) * Float(pixelsPerPoint)
        return MVHelperFrame(
            viewProjection: viewProjection,
            eye: SIMD4(SIMD3<Float>(eye), perspective ? 1 : 0),
            toward: SIMD4(SIMD3<Float>(camera.direction), 0),
            right: SIMD4(SIMD3<Float>(camera.right), 0), up: SIMD4(SIMD3<Float>(camera.up), 0),
            visible: SIMD4(lowHalf: low - drawableSize / 2, highHalf: high - drawableSize / 2),
            ink: SIMD4(ink, 1), size: drawableSize, indicator: corner - drawableSize / 2,
            pixelsPerPoint: Float(pixelsPerPoint), placement: placement.packed, reserved: (0, 0))
    }

    /// Dark lines on a light background, light ones on a dark one.
    func helperInk(_ background: Background) -> SIMD3<Float> {
        let luminance = simd_dot(background.top + background.bottom, SIMD3(0.2126, 0.7152, 0.0722)) / 2
        return luminance > 0.2 ? SIMD3(repeating: 0.035) : SIMD3(repeating: 0.65)
    }

    private func setHelperDraw(_ encoder: any MTLRenderCommandEncoder, alpha: Float, halfWidth: Double,
                               pixelsPerPoint: Double, mode: UInt32 = 0, ink: SIMD3<Float>) {
        var draw = MVHelperDraw(color: SIMD4(ink, alpha), mode: mode, halfWidth: Float(halfWidth * pixelsPerPoint),
                                reserved: (0, 0))
        encoder.setVertexBytes(&draw, length: MemoryLayout<MVHelperDraw>.stride, index: Int(MVHelperBufferDraw))
    }

    private func bind(_ encoder: any MTLRenderCommandEncoder, _ buffers: SceneHelperBuffers, frame: inout MVHelperFrame) {
        var model = buffers.uniforms
        encoder.setVertexBytes(&model, length: MemoryLayout<MVHelperModel>.stride, index: Int(MVHelperBufferModel))
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVHelperFrame>.stride, index: Int(MVHelperBufferFrame))
        if let segments = buffers.segments { encoder.setVertexBuffer(segments, offset: 0, index: Int(MVHelperBufferSegments)) }
        if let labels = buffers.labels { encoder.setVertexBuffer(labels, offset: 0, index: Int(MVHelperBufferLabels)) }
        encoder.setDepthClipMode(.clamp) // the origin may be far outside the scene's depth range
    }

    /// The grid, on the walls behind the model: drawn first, so the model covers it.
    func encodeHelpersBehind(_ encoder: any MTLRenderCommandEncoder, pipelines: HelperPipelines, mesh: GPUMesh,
                             frame: inout MVHelperFrame, pixelsPerPoint: Double) {
        guard display.helpers.contains(.grid) else { return }
        let buffers = helperBuffers(for: mesh)
        guard !buffers.gridLines.isEmpty else { return }
        bind(encoder, buffers, frame: &frame)
        encoder.setDepthStencilState(context.noDepth)
        encoder.setRenderPipelineState(pipelines.segments)
        setHelperDraw(encoder, alpha: 0.22, halfWidth: 0.5, pixelsPerPoint: pixelsPerPoint, ink: SIMD3(frame.ink.x, frame.ink.y, frame.ink.z))
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                               instanceCount: buffers.gridLines.count, baseInstance: buffers.gridLines.lowerBound)
        encoder.setDepthClipMode(.clip)
        encoder.setDepthStencilState(context.depthTest)
    }

    /// The box (hidden where the model is in front of it), axes, labels and markers over the model.
    func encodeHelpersInFront(_ encoder: any MTLRenderCommandEncoder, pipelines: HelperPipelines, mesh: GPUMesh,
                              frame: inout MVHelperFrame, pixelsPerPoint: Double) {
        let shown = display.helpers.subtracting(.grid)
        guard !shown.isEmpty else { return }
        let buffers = helperBuffers(for: mesh)
        bind(encoder, buffers, frame: &frame)
        let ink = SIMD3(frame.ink.x, frame.ink.y, frame.ink.z)
        if shown.contains(.boundingBox), !buffers.boxEdges.isEmpty {
            encoder.setDepthStencilState(context.depthTestNoWrite)
            encoder.setRenderPipelineState(pipelines.segments)
            setHelperDraw(encoder, alpha: 0.7, halfWidth: 0.5, pixelsPerPoint: pixelsPerPoint, ink: ink)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: buffers.boxEdges.count, baseInstance: buffers.boxEdges.lowerBound)
        }
        encoder.setDepthStencilState(context.noDepth)
        if shown.contains(.axis) {
            encoder.setRenderPipelineState(pipelines.axes)
            setHelperDraw(encoder, alpha: 0.9, halfWidth: 0.6, pixelsPerPoint: pixelsPerPoint, ink: ink)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 3)
            if !buffers.ticks.isEmpty {
                encoder.setRenderPipelineState(pipelines.ticks)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: buffers.ticks.count, baseInstance: buffers.ticks.lowerBound)
            }
        }
        if shown.contains(.origin) {
            encoder.setRenderPipelineState(pipelines.markers)
            setHelperDraw(encoder, alpha: 1, halfWidth: 1, pixelsPerPoint: pixelsPerPoint, ink: ink)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 3)
        }
        if shown.contains(.axisIndicator) {
            encoder.setRenderPipelineState(pipelines.markers)
            setHelperDraw(encoder, alpha: 1, halfWidth: 1.25, pixelsPerPoint: pixelsPerPoint, mode: 1, ink: ink)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 3)
        }
        let labels = (shown.contains(.axis) ? buffers.ticks.lowerBound..<buffers.names.upperBound : 0..<0)
        let letters = shown.contains(.axisIndicator) ? buffers.indicatorLetters : 0..<0
        if let atlas = buffers.atlas, !labels.isEmpty || !letters.isEmpty {
            encoder.setRenderPipelineState(pipelines.labels)
            encoder.setFragmentTexture(atlas, index: 0)
            setHelperDraw(encoder, alpha: 1, halfWidth: 0, pixelsPerPoint: pixelsPerPoint, ink: ink)
            for range in [labels, letters] where !range.isEmpty {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                       instanceCount: range.count, baseInstance: range.lowerBound)
            }
        }
        encoder.setDepthClipMode(.clip)
        encoder.setDepthStencilState(context.depthTest)
    }
}
