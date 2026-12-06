import MeshCore
import MeshShaderTypes
import simd

/// What picking needs besides the model, built in the background the first time a mode needs it
/// (DESIGN.md §8.5): feature faces, chains and nodes of a mesh; a CAD model's borders by face.
public struct PickAids: Sendable {
    public var topology: FeatureTopology?
    public var cadBorders: CADBorderIndex?

    public init(topology: FeatureTopology? = nil, cadBorders: CADBorderIndex? = nil) {
        self.topology = topology
        self.cadBorders = cadBorders
    }
}

/// Turns the pick image's pixels around the pointer into the element a mode selects (DESIGN.md
/// §3, §8.5). Faces: the triangle or CAD face under the pointer. Edges and nodes: the nearest one
/// on screen within the mode's tolerance, among those of the triangles, faces and segments seen
/// in the patch. Only those few are projected: the cost doesn't grow with the model.
struct ElementPicker {
    let model: MeshModel
    let aids: PickAids
    /// Model → clip space of the last frame, and the drawable's size in pixels.
    let matrix: simd_float4x4
    let width: Double, height: Double
    let pixelsPerPoint: Double
    /// Edges and nodes: how far (points) to look, instead of the mode's own tolerance.
    var reach: Double?
    /// Drawings, Drawing Nodes: also where two lines cross (the Measure tool snaps to ends only).
    var findsCrossings = false
    /// Most lines in the patch tested against each other for crossings (dense hatching).
    static let crossingLimit = 400
    /// Per part, where it's shown (CAD placement, then the Edit tool's moves); nil: as stored
    /// (meshes) or the CAD placements.
    var partTransforms: [simd_float4x4]?

    func pick(_ mode: SelectionMode, in region: PickRegion) -> MeshElement? {
        let center = region.center
        switch mode {
        case .part:
            return center.x == 0 ? nil : .part(Int(center.x) - 1)
        case .cell, .meshFace, .featureFace:
            // The Section tool's cut: Cell mode picks the volume cell (part id 0, MVPickSectionBit).
            if let cell = nearestCutCell(region) { return mode == .cell ? .volumeCell(cell) : nil }
            guard center.x != 0, let (part, item) = nearestSurface(region) else { return nil }
            if model.cad != nil {
                return mode == .featureFace ? .featureFace(part: part, face: item) : nil
            }
            switch mode {
            case .cell: return .cell(part: part, triangles: model.cellTriangles(containing: item))
            case .meshFace: return .meshFace(part: part, triangle: item)
            default:
                guard let topology = aids.topology else { return nil }
                return .featureFace(part: part, face: Int(topology.triangleFaces[item]))
            }
        case .meshEdge, .meshNode, .featureEdge, .featureNode:
            return nearest(mode, in: region)
        }
    }

    // MARK: - Faces

    /// The volume cell whose cut is nearest the pointer within 2 pt, if that's nearer than any surface.
    private func nearestCutCell(_ region: PickRegion) -> Int? {
        let reach = 2 * pixelsPerPoint
        for (value, distance) in region.pixelsByDistance() {
            guard distance <= reach else { break }
            guard value.y != 0, value.y & (MVPickEdgeBit | MVPickLineBit) == 0 else { continue }
            // The section bit alone is a fill with no cell (a CFD domain's): nothing to select.
            let cell = Int(value.y & MVPickIndexMask) - 1
            return value.y & MVPickSectionBit != 0 && cell >= 0 ? cell : nil
        }
        return nil
    }

    /// The triangle (meshes) or CAD face under the pointer: the nearest surface pixel within 2 pt
    /// (the pointer may be on an edge drawn over the faces).
    private func nearestSurface(_ region: PickRegion) -> (part: Int, item: Int)? {
        let reach = 2 * pixelsPerPoint
        for (value, distance) in region.pixelsByDistance() {
            guard distance <= reach else { break }
            let item = value.y
            if item != 0, item & (MVPickEdgeBit | MVPickLineBit | MVPickSectionBit) == 0 {
                return (Int(value.x) - 1, Int(item & MVPickIndexMask) - 1)
            }
        }
        return nil
    }

    // MARK: - Edges and nodes

    /// What the patch shows: surfaces (part, triangle or CAD face) and segments (part, segment).
    private struct Seen {
        var surfaces: [(part: Int, item: Int)] = []
        var edgeSegments: [(part: Int, segment: Int)] = []
        var lineSegments: [(part: Int, segment: Int)] = []
    }

    private func seen(_ region: PickRegion, within reach: Double) -> Seen {
        var seen = Seen()
        // (part, item) as one integer: hashing a SIMD2 key costs ~5× more (Lessons §6).
        var known = Set<UInt64>(minimumCapacity: region.values.count)
        let reach2 = reach * reach
        for row in 0..<region.height {
            let dy = Double(region.y + row - region.centerY)
            for column in 0..<region.width {
                let value = region.values[row * region.width + column]
                let dx = Double(region.x + column - region.centerX)
                guard value.y != 0, value.y & MVPickSectionBit == 0, dx * dx + dy * dy <= reach2,
                      known.insert(UInt64(value.x) << 32 | UInt64(value.y)).inserted else { continue }
                let part = Int(value.x) - 1, index = Int(value.y & MVPickIndexMask) - 1
                if value.y & MVPickEdgeBit != 0 {
                    seen.edgeSegments.append((part, index))
                } else if value.y & MVPickLineBit != 0 {
                    seen.lineSegments.append((part, index))
                } else {
                    seen.surfaces.append((part, index))
                }
            }
        }
        return seen
    }

    private func nearest(_ mode: SelectionMode, in region: PickRegion) -> MeshElement? {
        let reach = (self.reach ?? mode.tolerance) * pixelsPerPoint
        let seen = seen(region, within: reach)
        let pointer = SIMD2(Double(region.centerX) + 0.5, Double(region.centerY) + 0.5)
        var best: (element: MeshElement, distance: Double)?
        func consider(_ element: @autoclosure () -> MeshElement, _ distance: Double?) {
            guard let distance, distance <= reach, distance < best?.distance ?? .infinity else { return }
            best = (element(), distance)
        }
        let projector = Projector(model: model, matrix: matrix, width: width, height: height, partTransforms: partTransforms)
        // Nodes are shared by several triangles seen: each is projected once.
        var projected: [UInt64: SIMD2<Double>?] = [:]
        projected.reserveCapacity(3 * (seen.surfaces.count + seen.edgeSegments.count + seen.lineSegments.count))
        func screen(_ node: UInt32, _ part: Int) -> SIMD2<Double>? {
            let key = UInt64(UInt32(truncatingIfNeeded: part)) << 32 | UInt64(node)
            if let known = projected[key] { return known }
            let p = projector.screen(node, part: part)
            projected[key] = p
            return p
        }
        func segmentDistance(_ a: UInt32, _ b: UInt32, part: Int) -> Double? {
            guard let pa = screen(a, part), let pb = screen(b, part) else { return nil }
            return Self.distance(from: pointer, toSegment: pa, pb)
        }
        func nodeDistance(_ node: UInt32, part: Int) -> Double? {
            screen(node, part).map { simd_distance($0, pointer) }
        }

        if let cad = model.cad {
            // Borders seen, and those of the faces seen.
            var segments = seen.edgeSegments
            if let borders = aids.cadBorders {
                for (part, face) in seen.surfaces { segments += borders.segments(ofFace: face).map { (part, Int($0)) } }
            }
            let nodes = cad.borderNodes
            var runs: [Int: Range<Int>] = [:] // by segment, for the vertices
            for (part, s) in segments {
                if mode == .featureEdge {
                    consider(.cadEdge(part: part, segments: cad.edgeSegments(containing: s, ofPart: part)),
                             segmentDistance(nodes[2 * s], nodes[2 * s + 1], part: part))
                } else if runs[s] == nil {
                    let run = cad.edgeSegments(containing: s, ofPart: part)
                    for k in run { runs[k] = run }
                    for node in [nodes[2 * run.lowerBound], nodes[2 * run.upperBound - 1]] {
                        consider(.featureNode(part: part, node: node), nodeDistance(node, part: part))
                    }
                }
            }
            return best?.element
        }

        if model.isDrawing || model.isLinesOnly {
            guard let lines = model.lines else { return nil }
            var known = Set<Int>()
            var seenLines: [(part: Int, run: Range<Int>)] = []
            for (part, s) in seen.lineSegments {
                // A drawing's straight line is its collinear segments in a row; a file of elements (Nastran)
                // has one line per segment, between its two nodes.
                let run = model.isLinesOnly ? s..<(s + 1) : lines.lineSegments(containing: s, positions: model.positions)
                if mode == .featureEdge {
                    consider(.line(part: part, segments: run), segmentDistance(lines.nodes[2 * s], lines.nodes[2 * s + 1], part: part))
                } else if known.insert(run.lowerBound).inserted {
                    seenLines.append((part, run))
                    for node in [lines.nodes[2 * run.lowerBound], lines.nodes[2 * run.upperBound - 1]] {
                        consider(.featureNode(part: part, node: node), nodeDistance(node, part: part))
                    }
                }
            }
            if mode == .featureNode, findsCrossings {
                // Straight lines are one segment from end to end: each pair is tested once.
                let straight = seenLines.prefix(Self.crossingLimit).map { line in
                    (part: line.part, a: lines.nodes[2 * line.run.lowerBound], b: lines.nodes[2 * line.run.upperBound - 1])
                }
                for i in straight.indices {
                    for j in straight.indices where j > i {
                        guard let pa = screen(straight[i].a, straight[i].part), let pb = screen(straight[i].b, straight[i].part),
                              let qa = screen(straight[j].a, straight[j].part), let qb = screen(straight[j].b, straight[j].part),
                              let t = Self.crossing(pa, pb, qa, qb) else { continue }
                        consider(.lineCrossing(part: straight[i].part, at: model.point(straight[i].a, straight[i].b, at: t)),
                                 simd_distance(pa + (pb - pa) * t, pointer))
                    }
                }
            }
            return best?.element
        }

        // Meshes: the edges and corners of the triangles seen, and the feature segments seen.
        let topology = aids.topology
        if mode.needsFeatureTopology && topology == nil { return nil }
        var featureSegments = Set<Int>()
        if topology != nil { for (_, s) in seen.edgeSegments { featureSegments.insert(s) } }
        for (part, t) in seen.surfaces where t < model.triangleCount {
            let (a, b, c) = model.nodes(ofTriangle: t)
            for k in 0..<3 {
                let n0 = k == 0 ? a : k == 1 ? b : c, n1 = k == 0 ? b : k == 1 ? c : a
                switch mode {
                case .meshEdge where !model.isCut(triangle: t, corner: k):
                    consider(.meshEdge(part: part, a: min(n0, n1), b: max(n0, n1)), segmentDistance(n0, n1, part: part))
                case .meshNode:
                    consider(.meshNode(part: part, node: n0), nodeDistance(n0, part: part))
                case .featureEdge, .featureNode:
                    if let s = topology?.segment(n0, n1, part: part) { featureSegments.insert(s) }
                    if mode == .featureNode, topology?.isFeatureNode(n0) == true {
                        consider(.featureNode(part: part, node: n0), nodeDistance(n0, part: part))
                    }
                default: break
                }
            }
        }
        if let topology {
            let nodes = topology.edges.nodes
            for s in featureSegments {
                let part = Int(topology.edges.parts[s]), a = nodes[2 * s], b = nodes[2 * s + 1]
                if mode == .featureEdge {
                    consider(.featureEdge(part: part, chain: Int(topology.segmentChains[s])), segmentDistance(a, b, part: part))
                } else if mode == .featureNode {
                    for node in [a, b] where topology.isFeatureNode(node) {
                        consider(.featureNode(part: part, node: node), nodeDistance(node, part: part))
                    }
                }
            }
        }
        return best?.element
    }

    static func distance(from p: SIMD2<Double>, toSegment a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let ab = b - a, length2 = simd_length_squared(ab)
        let t = length2 > 0 ? min(max(simd_dot(p - a, ab) / length2, 0), 1) : 0
        return simd_distance(p, a + t * ab)
    }
}

/// Model nodes to drawable pixels (y down), through a part's transform when there is one (CAD
/// placement, Edit tool).
struct Projector {
    let model: MeshModel
    let matrix: simd_float4x4
    let width: Double, height: Double
    var partTransforms: [simd_float4x4]?

    func screen(_ node: UInt32, part: Int) -> SIMD2<Double>? {
        let q = model.positions.pointer + Int(node) * 3
        var p = SIMD4<Float>(q[0], q[1], q[2], 1)
        if let partTransforms, partTransforms.indices.contains(part) {
            p = partTransforms[part] * p
        } else if let cad = model.cad {
            p = cad.floatTransform(ofPart: part) * p
        }
        let clip = matrix * p
        guard clip.w > 0 else { return nil }
        return SIMD2((Double(clip.x / clip.w) + 1) / 2 * width, (1 - Double(clip.y / clip.w)) / 2 * height)
    }
}

extension ElementPicker {
    /// Where two lines cross on screen: how far along the first (0…1), if both are crossed
    /// away from their ends (a pixel in; an end is a node already).
    static func crossing(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>) -> Double? {
        func cross(_ u: SIMD2<Double>, _ v: SIMD2<Double>) -> Double { u.x * v.y - u.y * v.x }
        let r = b - a, s = d - c
        let lengths = simd_length(r) * simd_length(s)
        let denominator = cross(r, s)
        guard lengths > 0, abs(denominator) > 1e-6 * lengths else { return nil } // parallel
        let t = cross(c - a, s) / denominator, u = cross(c - a, r) / denominator
        let margin = 1.0
        guard t * simd_length(r) > margin, (1 - t) * simd_length(r) > margin,
              u * simd_length(s) > margin, (1 - u) * simd_length(s) > margin else { return nil }
        return t
    }
}

extension MeshModel {
    /// The point `t` of the way from node `a` to node `b`, in the model's coordinates.
    func point(_ a: UInt32, _ b: UInt32, at t: Double) -> SIMD3<Double> {
        let p = positions.pointer
        let pa = SIMD3(Double(p[3 * Int(a)]), Double(p[3 * Int(a) + 1]), Double(p[3 * Int(a) + 2]))
        let pb = SIMD3(Double(p[3 * Int(b)]), Double(p[3 * Int(b) + 1]), Double(p[3 * Int(b) + 2]))
        return pa + (pb - pa) * t
    }
}
