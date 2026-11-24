import simd

/// The Section tool's plane (DESIGN.md §8.6), in model-relative coordinates: points `p` with
/// `dot(normal, p) == offset`. The normal points to the side that is hidden when the tool hides one.
public struct SectionPlane: Equatable, Sendable {
    /// Unit length.
    public var normal: SIMD3<Double>
    public var offset: Double

    public init(normal: SIMD3<Double>, offset: Double) {
        let length = simd_length(normal)
        self.normal = length > 0 ? normal / length : SIMD3(1, 0, 0)
        self.offset = length > 0 ? offset / length : offset
    }

    /// An axis plane (0 X, 1 Y, 2 Z) through a point.
    public static func axis(_ axis: Int, through point: SIMD3<Double>) -> SectionPlane {
        var normal = SIMD3<Double>.zero
        normal[axis] = 1
        return SectionPlane(normal: normal, offset: point[axis])
    }

    /// The axis whose plane this is (either way), or nil for a tilted plane.
    public var axis: Int? {
        (0..<3).first { abs(abs(normal[$0]) - 1) < 1e-9 }
    }

    public func distance(_ p: SIMD3<Double>) -> Double { simd_dot(normal, p) - offset }

    /// The same plane, the other side hidden.
    public var flipped: SectionPlane { SectionPlane(normal: -normal, offset: -offset) }

    /// The offsets at which the plane touches a box: its slider's range.
    public func range(in box: BoundingBox) -> ClosedRange<Double> {
        guard !box.isEmpty else { return offset...offset }
        let center = simd_dot(normal, box.center)
        let reach = simd_dot(simd_abs(normal), box.size / 2)
        return (center - reach)...(center + reach)
    }

    /// Moved along its normal so it passes `by` away from points exactly on it: a cut through a
    /// node would give repeated corners (Lessons §7). Used for the cut only, not shown.
    public func nudged(by distance: Double) -> SectionPlane {
        SectionPlane(normal: normal, offset: offset + distance)
    }

    /// Two unit vectors along the plane (for axis planes, the other two axes in order).
    public var basis: (u: SIMD3<Double>, v: SIMD3<Double>) {
        if let axis {
            var u = SIMD3<Double>.zero, v = SIMD3<Double>.zero
            u[(axis + 1) % 3] = 1
            v[(axis + 2) % 3] = 1
            return (u, v)
        }
        let helper: SIMD3<Double> = abs(normal.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)
        let u = simd_normalize(simd_cross(helper, normal))
        return (u, simd_cross(normal, u))
    }

    /// The part of a convex polygon on the kept side (where `distance` ≤ 0), in order.
    public func clip(_ polygon: [SIMD3<Double>]) -> [SIMD3<Double>] {
        guard !polygon.isEmpty else { return [] }
        var kept: [SIMD3<Double>] = []
        for (i, a) in polygon.enumerated() {
            let b = polygon[(i + 1) % polygon.count]
            let da = distance(a), db = distance(b)
            if da <= 0 { kept.append(a) }
            if (da < 0 && db > 0) || (da > 0 && db < 0) { kept.append(a + (b - a) * (da / (da - db))) }
        }
        return kept
    }

    /// The point of the plane nearest `point`.
    public func project(_ point: SIMD3<Double>) -> SIMD3<Double> { point - normal * distance(point) }

    /// Turned by `angle` (radians) about `axis` (a unit vector along the plane) through `pivot` on it.
    public func rotated(by angle: Double, around axis: SIMD3<Double>, through pivot: SIMD3<Double>) -> SectionPlane {
        let turned = simd_quatd(angle: angle, axis: simd_normalize(axis)).act(normal)
        return SectionPlane(normal: turned, offset: simd_dot(simd_normalize(turned), pivot))
    }

    /// The square drawn to show the plane: centered on the box's center seen on the plane,
    /// as wide as the box's diagonal.
    public func square(in box: BoundingBox) -> (center: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>) {
        let (u, v) = basis
        let half = max(box.radius, 1e-9)
        return (project(box.center), u * half, v * half)
    }
}
