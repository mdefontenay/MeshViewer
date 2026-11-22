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
