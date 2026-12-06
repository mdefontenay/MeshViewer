import simd

/// Finds out whether a model is flat (2D): all its points in one plane, within a tiny tolerance
/// relative to the model's size (DESIGN.md §8.1). STEP models are never 2D.
public enum ViewPlane {
    /// A point is in the plane when it's within this fraction of the model's diagonal.
    static let tolerance = 1e-5

    /// The plane's unit normal, pointing to the side to look from (+X, −Y, +Z for the axis planes,
    /// so X is to the right in the front view); nil for a 3D model.
    /// Instant when the plane is axis-aligned (only the bounds are read); otherwise one pass over
    /// the nodes, so call it off the main thread for a big model.
    public static func detect(_ model: MeshModel) -> SIMD3<Double>? {
        axisAligned(model) ?? (isCandidate(model) ? tilted(model) : nil)
    }

    /// The axis-aligned case alone, from the bounds: O(1).
    public static func axisAligned(_ model: MeshModel) -> SIMD3<Double>? {
        guard isCandidate(model) else { return nil }
        let size = model.bounds.size
        let tolerance = simd_length(size) * Self.tolerance
        let order = [0, 1, 2].sorted { size[$0] < size[$1] }
        // Flat along one axis only: a line or a point has no plane to look at.
        guard size[order[0]] <= tolerance, size[order[1]] > tolerance else { return nil }
        var normal = SIMD3<Double>.zero
        normal[order[0]] = order[0] == 1 ? -1 : 1
        return normal
    }

    // MARK: - 1D

    /// 1D models (DESIGN.md §5.15): the unit direction of the line all the nodes lie on (within
    /// `tolerance` of the diagonal), nil otherwise. From the bounds when the line runs along an
    /// axis; otherwise one pass over the nodes (call it off the main thread for a big model).
    public static func line(_ model: MeshModel) -> SIMD3<Double>? {
        guard let flat = flatAxes(model) else { return nil }
        if flat.count == 2 { return axisAlignedLine(model) }
        guard flat.count < 2 else { return nil }
        let tolerance = simd_length(model.bounds.size) * Self.tolerance
        let points = model.positions.pointer
        func point(_ i: Int) -> SIMD3<Double> {
            SIMD3(Double(points[i * 3]), Double(points[i * 3 + 1]), Double(points[i * 3 + 2]))
        }
        let count = model.nodeCount, step = max(count / 4096, 1)
        let a = point(0)
        guard let b = stride(from: 0, to: count, by: step).map(point).max(by: { simd_distance($0, a) < simd_distance($1, a) }),
              simd_distance(a, b) > tolerance else { return nil }
        let along = simd_normalize(b - a)
        for i in 0..<count {
            let d = point(i) - a
            if simd_length(d - along * simd_dot(d, along)) > tolerance { return nil }
        }
        return along
    }

    /// A line along an axis, from the bounds alone: O(1).
    public static func axisAlignedLine(_ model: MeshModel) -> SIMD3<Double>? {
        guard let flat = flatAxes(model), flat.count == 2, let axis = (0..<3).first(where: { !flat.contains($0) }) else { return nil }
        var d = SIMD3<Double>.zero
        d[axis] = 1
        return d
    }

    /// The axes along which the model has no size; nil if it can't be a line.
    private static func flatAxes(_ model: MeshModel) -> [Int]? {
        guard model.cad == nil, !model.isDrawing, !model.bounds.isEmpty, model.nodeCount >= 2 else { return nil }
        let size = model.bounds.size
        let diagonal = simd_length(size)
        guard diagonal > 0 else { return nil }
        return (0..<3).filter { size[$0] <= diagonal * Self.tolerance }
    }

    /// The side a 1D model is looked at from: square to the line, as near +Z as it can be (a line
    /// along Z: from −Y, so it stands upright as in the front view).
    public static func normal(forLine direction: SIMD3<Double>) -> SIMD3<Double> {
        let preferred: SIMD3<Double> = abs(direction.z) > max(abs(direction.x), abs(direction.y)) ? [0, -1, 0] : [0, 0, 1]
        let n = preferred - direction * simd_dot(preferred, direction)
        return simd_length(n) > 1e-9 ? simd_normalize(n) : SIMD3(0, -1, 0)
    }

    private static func isCandidate(_ model: MeshModel) -> Bool {
        model.cad == nil && !model.bounds.isEmpty && model.nodeCount >= 3 && simd_length(model.bounds.size) > 0
    }

    /// Any plane: three well-spread points from a sample give the plane, one pass checks it.
    private static func tilted(_ model: MeshModel) -> SIMD3<Double>? {
        let count = model.nodeCount
        let points = model.positions.pointer
        func point(_ i: Int) -> SIMD3<Double> {
            SIMD3(Double(points[i * 3]), Double(points[i * 3 + 1]), Double(points[i * 3 + 2]))
        }
        let diagonal = simd_length(model.bounds.size)
        let tolerance = diagonal * Self.tolerance
        let step = max(count / 4096, 1)
        let sample = Array(stride(from: 0, to: count, by: step))

        let a = point(sample[0])
        guard let b = sample.map(point).max(by: { simd_distance($0, a) < simd_distance($1, a) }),
              simd_distance(a, b) > tolerance else { return nil }
        let along = simd_normalize(b - a)
        func offLine(_ p: SIMD3<Double>) -> Double {
            let d = p - a
            return simd_length(d - along * simd_dot(d, along))
        }
        guard let c = sample.map(point).max(by: { offLine($0) < offLine($1) }), offLine(c) > tolerance else { return nil }
        var normal = simd_normalize(simd_cross(b - a, c - a))

        for i in 0..<count where abs(simd_dot(point(i) - a, normal)) > tolerance { return nil }

        // Look from the side where the dominant axis counts as in the axis planes.
        let dominant = (0..<3).max(by: { abs(normal[$0]) < abs(normal[$1]) }) ?? 2
        let wanted: Double = dominant == 1 ? -1 : 1
        if normal[dominant] * wanted < 0 { normal = -normal }
        return normal
    }
}
