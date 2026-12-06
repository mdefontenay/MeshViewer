import Foundation
import MeshCore
import MeshShaderTypes
import Metal
import simd

/// What one set of highlighted elements draws (DESIGN.md §8.5): triangle lists (each with the
/// part that places it), segments and nodes, in small buffers made when the selection changes.
struct HighlightDraws {
    struct Triangles {
        let buffer: any MTLBuffer
        let first: Int
        let count: Int
        let part: Int
    }
    var triangles: [Triangles] = []
    var segments: (buffer: any MTLBuffer, count: Int)?
    var nodes: (buffer: any MTLBuffer, count: Int)?
    /// Drawings: where lines cross, as dots at model-relative positions (3 floats each).
    var crossings: (buffer: any MTLBuffer, count: Int)?
    /// Volume cells' cuts: 3 positions per triangle (Section tool).
    var polygons: (buffer: any MTLBuffer, count: Int)?
}

extension MeshRenderer {
    // MARK: - Picking

    /// The visible part (and CAD face) under a point of the view (points, y up) in the last
    /// frame, or nil. Hidden parts and faces are never drawn, so they're never picked.
    public func pick(atViewPoint point: CGPoint, completion: @escaping @MainActor (Pick?) -> Void) {
        guard let (x, y) = pixel(ofViewPoint: point) else {
            completion(nil)
            return
        }
        pick(pixelX: x, y: y, completion: completion)
    }

    /// Reads the part at a pixel of the last frame (texture coordinates, y down).
    public func pick(pixelX x: Int, y: Int, completion: @escaping @MainActor (Pick?) -> Void) {
        let start = ContinuousClock.now
        partIDs.pick(x: x, y: y) { [weak self] region in
            Diagnostics.log.info("Pick: \(Self.milliseconds(since: start), format: .fixed(precision: 2)) ms")
            guard let value = region?.center, value.x != 0 else { return completion(nil) }
            let item = value.y
            let isFace = self?.mesh?.model.cad != nil && item != 0 && item & (MVPickEdgeBit | MVPickLineBit) == 0
            completion(Pick(part: Int(value.x) - 1, face: isFace ? Int(item) - 1 : nil))
        }
    }

    /// The element a selection mode picks at a point of the view (points, y up), or nil: the GPU
    /// copies the pixels within the mode's tolerance, the CPU looks only at what they show.
    public func pickElement(_ mode: SelectionMode, atViewPoint point: CGPoint, aids: PickAids,
                            completion: @escaping @MainActor (MeshElement?) -> Void) {
        guard let (x, y) = pixel(ofViewPoint: point) else {
            completion(nil)
            return
        }
        pickElement(mode, pixelX: x, y: y, aids: aids, completion: completion)
    }

    /// The same at a pixel (texture coordinates, y down), for tests.
    public func pickElement(_ mode: SelectionMode, pixelX x: Int, y: Int, aids: PickAids,
                            completion: @escaping @MainActor (MeshElement?) -> Void) {
        guard let mesh, let target = partIDs.resolved else {
            completion(nil)
            return
        }
        let start = ContinuousClock.now
        let geometry = lastFrameGeometry ?? self.geometry
        let pixelsPerPoint = Double(target.width) / max(Double(geometry.size.width), 1)
        let picker = ElementPicker(
            model: mesh.model, aids: aids,
            matrix: geometry.clipTransform * camera.viewProjection(aspect: geometry.aspect, scene: sceneBounds),
            width: Double(target.width), height: Double(target.height), pixelsPerPoint: pixelsPerPoint,
            findsCrossings: true, partTransforms: shownTransforms)
        let radius = Int((max(mode.tolerance, 2) * pixelsPerPoint).rounded(.up))
        partIDs.pick(x: x, y: y, radius: radius) { region in
            let element = region.flatMap { picker.pick(mode, in: $0) }
            Diagnostics.log.debug("Pick \(mode.rawValue, privacy: .public): \(Self.milliseconds(since: start), format: .fixed(precision: 2)) ms")
            completion(element)
        }
    }

    /// The pick image's pixel under a point of the view (points, y up). Without a view (off-screen
    /// frames, tests), the last frame's size.
    func pixel(ofViewPoint point: CGPoint) -> (Int, Int)? {
        let bounds: CGSize, drawable: CGSize
        if let view {
            (bounds, drawable) = (view.bounds.size, view.drawableSize)
        } else if let geometry = lastFrameGeometry, let target = partIDs.resolved {
            (bounds, drawable) = (geometry.size, CGSize(width: target.width, height: target.height))
        } else {
            return nil
        }
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scaleX = Double(drawable.width) / Double(bounds.width)
        let scaleY = Double(drawable.height) / Double(bounds.height)
        return (Int(Double(point.x) * scaleX), Int((Double(bounds.height) - Double(point.y)) * scaleY))
    }

    // MARK: - Highlights

    /// Shows the selection tool's hovered and selected elements. Parts are shown through the part
    /// table (selected parts come from `setPartStates`; a hovered one is drawn lighter); the others
    /// as highlights drawn over the scene. Builds a few small buffers, never touches the model.
    public func setHighlights(selected: [MeshElement], hovered: MeshElement?, aids: PickAids) {
        let part: Int? = if case .part(let p) = hovered { p } else { nil }
        let selectedChanged = selected != highlightedElements.selected
        guard selectedChanged || hovered != highlightedElements.hovered || aids.topology !== highlightAids?.topology
        else { return }
        highlightAids = aids
        highlightedElements = (selected, hovered)
        if selectedChanged { selectedHighlight = makeHighlight(selected, aids: aids) }
        hoveredHighlight = hovered.flatMap { makeHighlight([$0], aids: aids) }
        if part != hoveredPart {
            hoveredPart = part
            updatePartTable(visibilityChanged: false)
        }
        // A click shows at once; hovering waits for the next display pass.
        if selectedChanged { drawNowIfPossible() } else { requestFrame() }
    }

    func makeHighlight(_ elements: [MeshElement], aids: PickAids) -> HighlightDraws? {
        guard let mesh, !elements.isEmpty else { return nil }
        let model = mesh.model
        var list: [UInt32] = []
        var ranges: [(first: Int, count: Int, part: Int)] = []
        var draws = HighlightDraws()
        var segments: [SIMD4<UInt32>] = [], nodes: [SIMD2<UInt32>] = []
        var polygons: [Float] = [], crossings: [Float] = []
        func addTriangles(_ triangles: some Sequence<Int>, part: Int) {
            let first = list.count
            list.append(contentsOf: triangles.lazy.map { UInt32($0) })
            ranges.append((first, list.count - first, part))
        }
        func addSegment(_ a: UInt32, _ b: UInt32, part: Int) { segments.append(SIMD4(a, b, UInt32(part), 0)) }

        for element in elements {
            switch element {
            case .part: break
            case .cell(let part, let triangles): addTriangles(triangles, part: part)
            case .meshFace(let part, let t): addTriangles(model.cellTriangles(containing: t), part: part)
            case .featureFace(let part, let face):
                if let cad = model.cad {
                    addTriangles(cad.triangles(ofFace: face), part: part)
                } else if let topology = aids.topology, let buffer = topologyBuffer(topology) {
                    // Straight from the topology's list: a big face is drawn without copying it.
                    let triangles = topology.triangles(ofFace: face)
                    draws.triangles.append(.init(buffer: buffer, first: triangles.lowerBound, count: triangles.count, part: part))
                }
            case .meshEdge(let part, let a, let b): addSegment(a, b, part: part)
            case .featureEdge(let part, let chain):
                guard let topology = aids.topology else { break }
                let nodes = topology.edges.nodes
                for k in topology.segments(ofChain: chain) {
                    let s = Int(topology.chainSegments[k])
                    addSegment(nodes[2 * s], nodes[2 * s + 1], part: part)
                }
            case .cadEdge(let part, let range):
                guard let cad = model.cad else { break }
                for s in range { addSegment(cad.borderNodes[2 * s], cad.borderNodes[2 * s + 1], part: part) }
            case .line(let part, let range):
                guard let lines = model.lines else { break }
                for s in range { addSegment(lines.nodes[2 * s], lines.nodes[2 * s + 1], part: part) }
            case .lineCrossing(_, let at):
                crossings += [Float(at.x), Float(at.y), Float(at.z)]
            case .meshNode(let part, let node), .featureNode(let part, let node):
                nodes.append(SIMD2(node, UInt32(part)))
            case .volumeCell(let cell):
                for p in cutTriangles(ofCell: cell) { polygons += [p.x, p.y, p.z] }
            }
        }
        func buffer<T>(_ items: [T], _ label: String) -> (any MTLBuffer)? {
            guard !items.isEmpty else { return nil }
            let buffer = items.withUnsafeBytes { context.device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            buffer?.label = label
            return buffer
        }
        if let triangles = buffer(list, "Highlighted triangles") {
            draws.triangles += ranges.map { .init(buffer: triangles, first: $0.first, count: $0.count, part: $0.part) }
        }
        draws.segments = buffer(segments, "Highlighted segments").map { ($0, segments.count) }
        draws.nodes = buffer(nodes, "Highlighted nodes").map { ($0, nodes.count) }
        draws.crossings = buffer(crossings, "Highlighted crossings").map { ($0, crossings.count / 3) }
        draws.polygons = buffer(polygons, "Highlighted cuts").map { ($0, polygons.count / 9) }
        return draws
    }

    /// The topology's triangle list as a Metal buffer (no copy), made once per topology.
    private func topologyBuffer(_ topology: FeatureTopology) -> (any MTLBuffer)? {
        if let cached = topologyTriangles, cached.topology === topology { return cached.buffer }
        guard let buffer = context.buffer(wrapping: topology.faceTriangles, label: "Feature face triangles") else { return nil }
        topologyTriangles = (topology, buffer)
        return buffer
    }

    /// Draws the hovered, then the selected elements over the scene (same pass, before the part
    /// ids are copied out; the pipelines leave the pick image alone).
    func encodeHighlights(_ encoder: any MTLRenderCommandEncoder, pipelines: HighlightPipelines,
                          frame: MVFrameUniforms, pixelsPerPoint: Double) {
        guard let mesh, hoveredHighlight != nil || selectedHighlight != nil else { return }
        prepareHighlights(encoder, mesh: mesh, frame: frame)
        for (draws, hovered) in [(hoveredHighlight, true), (selectedHighlight, false)] {
            guard let draws else { continue }
            encodeHighlight(draws, hovered: hovered, encoder: encoder, pipelines: pipelines, mesh: mesh,
                            pixelsPerPoint: pixelsPerPoint)
        }
    }

    /// The buffers and depth state every highlight draw reads.
    func prepareHighlights(_ encoder: any MTLRenderCommandEncoder, mesh: GPUMesh, frame: MVFrameUniforms) {
        var frame = frame
        encoder.setDepthStencilState(context.depthTestNoWrite)
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        encoder.setVertexBytes(&frame, length: MemoryLayout<MVFrameUniforms>.stride, index: Int(MVBufferFrame))
        encoder.setVertexBuffer(mesh.positions, offset: 0, index: Int(MVBufferPositions))
        encoder.setVertexBuffer(mesh.vertexNodes, offset: 0, index: Int(MVBufferVertexNodes))
        encoder.setVertexBuffer(mesh.indices, offset: 0, index: Int(MVBufferIndices))
        encoder.setVertexBuffer(partTransformBuffer ?? context.identityTransform, offset: 0, index: Int(MVBufferPartTransforms))
    }

    /// One set of highlighted elements: hovered ones lighter (also the Measure tool's faces).
    func encodeHighlight(_ draws: HighlightDraws, hovered: Bool, encoder: any MTLRenderCommandEncoder,
                         pipelines: HighlightPipelines, mesh: GPUMesh, pixelsPerPoint: Double) {
        let placed: UInt32 = mesh.model.cad != nil || movesParts ? 1 : 0
        let points = Float(pixelsPerPoint)
        func set(_ uniforms: MVHighlightUniforms) {
            var uniforms = uniforms
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<MVHighlightUniforms>.stride, index: Int(MVBufferHighlight))
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MVHighlightUniforms>.stride, index: Int(MVBufferHighlight))
        }
        var color = SIMD4(outlineColor, 1)
        if !draws.triangles.isEmpty {
            color.w = hovered ? 0.25 : 0.45
            encoder.setRenderPipelineState(pipelines.triangles)
            for draw in draws.triangles {
                encoder.setVertexBuffer(draw.buffer, offset: 0, index: Int(MVBufferHighlightList))
                set(MVHighlightUniforms(color: color, first: UInt32(draw.first), part: UInt32(draw.part), placed: placed, size: 0))
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: draw.count * 3)
            }
        }
        if let (buffer, count) = draws.polygons {
            color.w = hovered ? 0.35 : 0.55
            encoder.setRenderPipelineState(pipelines.points)
            encoder.setVertexBuffer(buffer, offset: 0, index: Int(MVBufferHighlightList))
            set(MVHighlightUniforms(color: color, first: 0, part: 0, placed: 0, size: 0))
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count * 3)
        }
        color.w = hovered ? 0.6 : 1
        // Chains and nodes come toward the camera a little, so they win against the scene's
        // own edges at the same place (feature edges, mesh edges, other lines) and sit on top;
        // a face in front still hides them.
        encoder.setDepthBias(64, slopeScale: 4, clamp: 0)
        if let (buffer, count) = draws.segments, count > 0 {
            encoder.setRenderPipelineState(pipelines.edges)
            encoder.setVertexBuffer(buffer, offset: 0, index: Int(MVBufferHighlightList))
            set(MVHighlightUniforms(color: color, first: 0, part: 0, placed: placed, size: (hovered ? 1.25 : 1.5) * points))
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        if let (buffer, count) = draws.crossings, count > 0 {
            encoder.setRenderPipelineState(pipelines.crossings)
            encoder.setVertexBuffer(buffer, offset: 0, index: Int(MVBufferHighlightList))
            set(MVHighlightUniforms(color: color, first: 0, part: 0, placed: placed, size: (hovered ? 4 : 4.5) * points))
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        if let (buffer, count) = draws.nodes, count > 0 {
            encoder.setRenderPipelineState(pipelines.nodes)
            encoder.setVertexBuffer(buffer, offset: 0, index: Int(MVBufferHighlightList))
            set(MVHighlightUniforms(color: color, first: 0, part: 0, placed: placed, size: (hovered ? 4 : 4.5) * points))
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
    }
}
