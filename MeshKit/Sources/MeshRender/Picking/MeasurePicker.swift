import MeshCore
import MeshShaderTypes
import simd

/// Where a Measure click lands (DESIGN.md §8.7), from the pick image's pixels around the pointer:
/// what they show is what's visible (hidden parts aren't drawn, clipped sides aren't drawn, a
/// filled cut covers what's behind it), so only that element is looked at, never the model.
/// Surfaces: the pointer's ray meets the triangle (meshes) or the CAD face's triangles; a section's
/// cut or fill: the ray meets the plane where it enters the part kept by every plane; lines and CAD
/// borders: the segment's point nearest the ray. Snapping: the nearest node on screen, as the
/// selection tool's Mesh Node (meshes) or Feature Node (CAD vertices, drawing line ends).
struct MeasurePicker {
    let model: MeshModel
    let aids: PickAids
    /// Model → clip space of the last frame, and the drawable's size in pixels.
    let matrix: simd_float4x4
    let width: Double, height: Double
    let pixelsPerPoint: Double
    /// The Section tool's planes that are on (model-relative).
    let planes: [SectionPlane]
    /// The Edit tool's moves: points are where the parts are shown.
    var edits = EditTransforms.none
    var partTransforms: [simd_float4x4]?
    /// A volume cell's faces where they're shown (Cell Quality's bad cells, drawn whole), for a
    /// pick on a cell no plane cuts.
    var cellTriangles: ((Int) -> [SIMD3<Float>])?

    /// How far a snap reaches (the same for every kind), and how far the surface under the pointer is looked for (points).
    static let snapReach = MeasureOverlay.Point.reach
    static let surfaceReach = 2.0

    /// A model-relative point, whether it snapped to a node and the part it's on (−1: a volume
    /// mesh's cut), or nil when there's nothing under the pointer.
    func pick(in region: PickRegion, snap: Bool) -> (point: SIMD3<Double>, snapped: Bool, part: Int, anchor: MeasureAnchor?)? {
        if snap, let (p, part, node) = snapped(region) {
            return (p, true, part, part >= 0 ? MeasureAnchor(part: part, nodes: SIMD3(repeating: node), weights: SIMD3(1, 0, 0)) : nil)
        }
        return surfacePoint(region).map { ($0.point, false, $0.part, $0.anchor) }
    }

    // MARK: - Snapping

    private func snapped(_ region: PickRegion) -> (SIMD3<Double>, Int, UInt32)? {
        let mode: SelectionMode = model.cad != nil || model.isDrawing || model.isLinesOnly ? .featureNode : .meshNode
        let picker = ElementPicker(model: model, aids: aids, matrix: matrix, width: width, height: height,
                                   pixelsPerPoint: pixelsPerPoint, reach: Self.snapReach, partTransforms: partTransforms)
        switch picker.pick(mode, in: region) {
        case .meshNode(let part, let node), .featureNode(let part, let node):
            // A corner of a triangle seen can lie on a plane's hidden side.
            let p = position(node, part)
            return isKept(p) ? (p, part, node) : nil
        default:
            return nil
        }
    }

    // MARK: - Under the pointer

    struct Ray {
        let origin: SIMD3<Double>
        let direction: SIMD3<Double>

        func at(_ t: Double) -> SIMD3<Double> { origin + t * direction }
    }

    /// The ray through a pixel position (y down), from the near plane toward the far one.
    func ray(x: Double, y: Double) -> Ray? {
        let m = matrix
        let inverse = simd_inverse(simd_double4x4(columns: (SIMD4<Double>(m.columns.0), SIMD4<Double>(m.columns.1),
                                                            SIMD4<Double>(m.columns.2), SIMD4<Double>(m.columns.3))))
        let ndc = SIMD2(x / width * 2 - 1, 1 - y / height * 2)
        // Reverse-Z: depth 1 is the near plane, 0 the far one.
        let near = inverse * SIMD4(ndc.x, ndc.y, 1, 1), far = inverse * SIMD4(ndc.x, ndc.y, 0, 1)
        guard near.w != 0, far.w != 0 else { return nil }
        let a = SIMD3(near.x, near.y, near.z) / near.w, b = SIMD3(far.x, far.y, far.z) / far.w
        guard simd_length(b - a) > 0 else { return nil }
        return Ray(origin: a, direction: simd_normalize(b - a))
    }

    private func surfacePoint(_ region: PickRegion) -> (point: SIMD3<Double>, part: Int, anchor: MeasureAnchor?)? {
        guard let ray = ray(x: Double(region.centerX) + 0.5, y: Double(region.centerY) + 0.5) else { return nil }
        let reach = Self.surfaceReach * pixelsPerPoint
        for (value, distance) in region.pixelsByDistance() {
            guard distance <= reach else { break }
            let part = Int(value.x) - 1, item = value.y, index = Int(item & MVPickIndexMask) - 1
            if item & MVPickSectionBit != 0 || (part >= 0 && item == 0) {
                // A volume mesh's cut (or a CFD fill), or a part's fill: on a plane.
                if let p = onSection(ray) { return (p, item & MVPickSectionBit != 0 ? -1 : part, nil) }
                if item & MVPickSectionBit != 0, index >= 0, let p = onCell(ray, index) { return (p, -1, nil) }
            } else if item & MVPickLineBit != 0, let lines = model.lines {
                return (onSegment(ray, lines.nodes[2 * index], lines.nodes[2 * index + 1], part: part), part, nil)
            } else if item & MVPickEdgeBit != 0 {
                // A CAD border is a segment of its own; a mesh's feature edge lies on the faces next to it.
                if let cad = model.cad {
                    return (onSegment(ray, cad.borderNodes[2 * index], cad.borderNodes[2 * index + 1], part: part), part, nil)
                }
            } else if item != 0, part >= 0 {
                let triangles = model.cad.map { $0.triangles(ofFace: index) } ?? index..<(index + 1)
                if let (p, anchor) = onTriangles(ray, triangles, part: part) { return (p, part, anchor) }
            }
        }
        return nil
    }

    /// Where the ray meets the triangles: the nearest hit on the kept side of the planes; when the
    /// pixel is next to the pointer rather than under it, the plane of the triangle it misses least.
    /// The point comes with its place on the triangle, so a moving mesh carries it.
    private func onTriangles(_ ray: Ray, _ triangles: Range<Int>, part: Int) -> (SIMD3<Double>, MeasureAnchor)? {
        var best: (miss: Double, t: Double, triangle: Int)?
        for t in triangles where t < model.triangleCount {
            let (i, j, k) = model.nodes(ofTriangle: t)
            let a = position(i, part), b = position(j, part), c = position(k, part)
            let n = simd_cross(b - a, c - a)
            let facing = simd_dot(n, ray.direction)
            guard abs(facing) > 1e-300 else { continue }
            let distance = simd_dot(n, a - ray.origin) / facing
            let p = ray.at(distance)
            // Barycentric coordinates: how far outside the triangle the hit is (0: inside).
            let area = simd_length_squared(n)
            let u = simd_dot(simd_cross(c - b, p - b), n) / area
            let v = simd_dot(simd_cross(a - c, p - c), n) / area
            let miss = max(0, -min(u, v, 1 - u - v))
            guard miss == 0 ? isKept(p) : true else { continue }
            if best.map({ miss < $0.miss || (miss == $0.miss && distance < $0.t) }) ?? true { best = (miss, distance, t) }
        }
        guard let best else { return nil }
        let p = ray.at(best.t)
        let (i, j, k) = model.nodes(ofTriangle: best.triangle)
        let a = position(i, part), b = position(j, part), c = position(k, part)
        let n = simd_cross(b - a, c - a), area = simd_length_squared(n)
        guard area > 0 else { return (p, MeasureAnchor(part: part, nodes: SIMD3(i, i, i), weights: SIMD3(1, 0, 0))) }
        let u = simd_dot(simd_cross(c - b, p - b), n) / area, v = simd_dot(simd_cross(a - c, p - c), n) / area
        return (p, MeasureAnchor(part: part, nodes: SIMD3(i, j, k), weights: SIMD3(u, v, 1 - u - v)))
    }

    /// Where the ray meets a whole cell's faces (nearest hit), or nil.
    private func onCell(_ ray: Ray, _ cell: Int) -> SIMD3<Double>? {
        guard let corners = cellTriangles?(cell), corners.count >= 3 else { return nil }
        var nearest: Double?
        for k in stride(from: 0, to: corners.count - 2, by: 3) {
            let a = SIMD3<Double>(corners[k]), b = SIMD3<Double>(corners[k + 1]), c = SIMD3<Double>(corners[k + 2])
            let n = simd_cross(b - a, c - a)
            let facing = simd_dot(n, ray.direction)
            guard abs(facing) > 1e-300 else { continue }
            let t = simd_dot(n, a - ray.origin) / facing
            let p = ray.at(t)
            let area = simd_length_squared(n)
            let u = simd_dot(simd_cross(c - b, p - b), n) / area, v = simd_dot(simd_cross(a - c, p - c), n) / area
            guard u >= -1e-6, v >= -1e-6, 1 - u - v >= -1e-6, t > 0 else { continue }
            if nearest.map({ t < $0 }) ?? true { nearest = t }
        }
        return nearest.map(ray.at)
    }

    /// The point of a segment nearest the ray.
    private func onSegment(_ ray: Ray, _ i: UInt32, _ j: UInt32, part: Int) -> SIMD3<Double> {
        let a = position(i, part), b = position(j, part)
        let u = b - a, w = a - ray.origin
        let uu = simd_dot(u, u), ud = simd_dot(u, ray.direction)
        let denominator = uu - ud * ud // the direction is unit
        guard uu > 0 else { return a }
        let s = denominator > 1e-12 * uu ? (ud * simd_dot(w, ray.direction) - simd_dot(w, u)) / denominator : 0
        return a + min(max(s, 0), 1) * u
    }

    /// Where the ray enters the part every plane keeps (the cut seen there); with no plane facing
    /// the camera, the nearest plane point that every other plane keeps.
    private func onSection(_ ray: Ray) -> SIMD3<Double>? {
        var entry: Double?, exit = Double.infinity
        var hits: [Double] = []
        for plane in planes {
            let facing = simd_dot(plane.normal, ray.direction)
            guard abs(facing) > 1e-12 else { continue }
            let t = -plane.distance(ray.origin) / facing
            hits.append(t)
            if facing < 0 { entry = max(entry ?? -.infinity, t) } else { exit = min(exit, t) }
        }
        if let entry, entry <= exit { return ray.at(entry) }
        return hits.sorted().lazy.map(ray.at).first(where: isKept)
    }

    // MARK: - Helpers

    private func position(_ node: UInt32, _ part: Int) -> SIMD3<Double> {
        model.filePosition(ofNode: Int(node), inPart: max(part, 0), edits: edits) - model.origin
    }

    /// On the kept side of every plane (with a little room for rounding).
    private func isKept(_ p: SIMD3<Double>) -> Bool {
        let room = 1e-6 * max(simd_length(model.bounds.size), 1e-30)
        return planes.allSatisfy { $0.distance(p) <= room }
    }
}
