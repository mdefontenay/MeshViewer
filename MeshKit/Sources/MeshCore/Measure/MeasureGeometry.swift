import simd

/// What the Measure tool draws besides its points and lines (DESIGN.md §8.7), in file coordinates.
public enum MeasureGeometry {
    /// A distance's X, Y and Z components as the legs of the box between `a` and `b`: X from `a`,
    /// then Y, then Z, ending at `b`. Legs shorter than `minimum` are left out.
    public static func legs(from a: SIMD3<Double>, to b: SIMD3<Double>,
                            minimum: Double = 0) -> [(axis: Int, start: SIMD3<Double>, end: SIMD3<Double>)] {
        var legs: [(axis: Int, start: SIMD3<Double>, end: SIMD3<Double>)] = []
        var p = a
        for axis in 0..<3 {
            var q = p
            q[axis] = b[axis]
            if abs(q[axis] - p[axis]) > minimum { legs.append((axis, p, q)) }
            p = q
        }
        return legs
    }

    /// The arc of an angle at `vertex`, from the arm toward `a` to the arm toward `c`, of radius
    /// `radius`: `segments + 1` points. Empty when an arm has no length.
    public static func arc(vertex: SIMD3<Double>, _ a: SIMD3<Double>, _ c: SIMD3<Double>,
                           radius: Double, segments: Int = 32) -> [SIMD3<Double>] {
        let u = a - vertex, v = c - vertex
        guard simd_length(u) > 0, simd_length(v) > 0, segments > 0 else { return [] }
        let x = simd_normalize(u)
        // The arc's second axis: v's part across u (any perpendicular when they're parallel).
        var across = v - simd_dot(v, x) * x
        if simd_length(across) < 1e-12 * simd_length(v) {
            across = simd_cross(x, abs(x.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))
        }
        let y = simd_normalize(across)
        let angle = atan2(simd_dot(v, y), simd_dot(v, x))
        return (0...segments).map { i in
            let t = angle * Double(i) / Double(segments)
            return vertex + radius * (cos(t) * x + sin(t) * y)
        }
    }

    /// The point a polygon's label goes: its corners' mean.
    public static func center(_ points: [SIMD3<Double>]) -> SIMD3<Double> {
        points.isEmpty ? .zero : points.reduce(.zero, +) / Double(points.count)
    }
}
