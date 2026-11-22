import Foundation
import simd

/// A DXF curve kept exact until it's placed (DESIGN.md §5.7): circles, arcs and ellipses are one
/// ellipse `center + u cos t + v sin t`, splines are NURBS. An INSERT's transform (non-uniform scale
/// included) is applied to the exact shape, then it's cut into segments with a tolerance taken from
/// the drawing's size.
struct DXFCurve {
    enum Shape {
        case ellipse(center: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>, start: Double, end: Double)
        case spline(DXFSpline)
    }
    var layer: Int32
    var shape: Shape

    /// The curve through an affine transform (a rational B-spline and an ellipse stay what they are).
    func transformed(_ m: simd_double4x4) -> DXFCurve {
        func point(_ p: SIMD3<Double>) -> SIMD3<Double> { DXFReader.apply(m, p) }
        func vector(_ p: SIMD3<Double>) -> SIMD3<Double> { DXFReader.apply(m, p) - DXFReader.apply(m, .zero) }
        switch shape {
        case let .ellipse(c, u, v, t0, t1):
            return DXFCurve(layer: layer, shape: .ellipse(center: point(c), u: vector(u), v: vector(v), start: t0, end: t1))
        case var .spline(spline):
            spline.points = spline.points.map(point)
            return DXFCurve(layer: layer, shape: .spline(spline))
        }
    }

    /// A box around the curve (the whole ellipse, the control points).
    func bounds() -> BoundingBox {
        var box = BoundingBox.empty
        switch shape {
        case let .ellipse(c, u, v, _, _):
            let r = (u * u + v * v).squareRoot()
            box.formUnion(c - r)
            box.formUnion(c + r)
        case let .spline(spline):
            for p in spline.points { box.formUnion(p) }
        }
        return box
    }

    /// Calls `emit` for each segment; no segment is further than `tolerance` from the curve (an estimate for splines).
    func tessellate(tolerance: Double, _ emit: (SIMD3<Double>, SIMD3<Double>) -> Void) {
        switch shape {
        case let .ellipse(c, u, v, t0, t1):
            let radius = max(simd_length(u), simd_length(v))
            guard radius > 0, t1 > t0 else { return }
            // A chord of angle d is off the circle by r (1 - cos(d / 2)).
            let step = tolerance >= radius ? Double.pi / 2 : min(2 * acos(1 - tolerance / radius), Double.pi / 2)
            let steps = min(max(Int(((t1 - t0) / step).rounded(.up)), 2), 4096)
            var previous = c + u * cos(t0) + v * sin(t0)
            for i in 1...steps {
                let t = i == steps ? t1 : t0 + (t1 - t0) * Double(i) / Double(steps)
                let next = c + u * cos(t) + v * sin(t)
                emit(previous, next)
                previous = next
            }
        case let .spline(spline):
            spline.tessellate(tolerance: tolerance, emit)
        }
    }
}

/// A NURBS curve of degree 1–5, from a SPLINE's control points, or through its fit points.
struct DXFSpline {
    var degree: Int
    var knots: [Double]
    var points: [SIMD3<Double>]
    var weights: [Double]?
    /// Fit points only (no control points in the file): a Catmull-Rom curve through them.
    var throughPoints = false

    func tessellate(tolerance: Double, _ emit: (SIMD3<Double>, SIMD3<Double>) -> Void) {
        guard points.count >= 2 else { return }
        if throughPoints { return catmullRom(tolerance, emit) }
        let n = points.count
        let degree = min(max(degree, 1), n - 1)
        var knots = knots
        if knots.count != n + degree + 1 || zip(knots, knots.dropFirst()).contains(where: { $0 > $1 }) {
            // Missing or broken knots: clamped and uniform.
            knots = Array(repeating: 0, count: degree + 1)
                + (1..<max(n - degree, 1)).map(Double.init)
                + Array(repeating: Double(max(n - degree, 1)), count: degree + 1)
        }
        let homogeneous = points.indices.map { i -> SIMD4<Double> in
            let w = weights.map { $0.count == n && $0[i] > 0 ? $0[i] : 1 } ?? 1
            return SIMD4(points[i] * w, w)
        }
        var previous: SIMD3<Double>?
        for k in degree..<n where knots[k + 1] > knots[k] {
            // Steps from the control polygon's bend over the span: a degree-d piece over a unit
            // parameter has a second derivative below d (d - 1) times the largest second difference.
            var bend = 0.0
            if degree > 1 {
                for j in (k - degree + 1)..<k { bend = max(bend, simd_length(points[j - 1] - 2 * points[j] + points[j + 1])) }
            }
            let steps = degree == 1 ? 1
                : min(max(Int((Double(degree * (degree - 1)) * bend / (8 * tolerance)).squareRoot().rounded(.up)), degree), 512)
            for i in 0...steps {
                if i == 0, previous != nil { continue }
                let u = i == steps ? knots[k + 1] : knots[k] + (knots[k + 1] - knots[k]) * Double(i) / Double(steps)
                let p = evaluate(u, span: k, degree: degree, knots, homogeneous)
                if let previous { emit(previous, p) }
                previous = p
            }
        }
    }

    /// De Boor's algorithm in homogeneous coordinates.
    private func evaluate(_ u: Double, span k: Int, degree: Int, _ knots: [Double], _ h: [SIMD4<Double>]) -> SIMD3<Double> {
        var d = (0...degree).map { h[k - degree + $0] }
        for r in 1...degree {
            for j in stride(from: degree, through: r, by: -1) {
                let i = k - degree + j
                let span = knots[i + degree - r + 1] - knots[i]
                let alpha = span > 0 ? (u - knots[i]) / span : 0
                d[j] = (1 - alpha) * d[j - 1] + alpha * d[j]
            }
        }
        let p = d[degree]
        return SIMD3(p.x, p.y, p.z) / p.w
    }

    private func catmullRom(_ tolerance: Double, _ emit: (SIMD3<Double>, SIMD3<Double>) -> Void) {
        let n = points.count
        func at(_ i: Int) -> SIMD3<Double> { points[min(max(i, 0), n - 1)] }
        for i in 0..<(n - 1) {
            let p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2)
            let steps = min(max(Int((simd_length(p2 - p1) / tolerance * 0.25).squareRoot().rounded(.up)), 2), 64)
            var previous = p1
            for s in 1...steps {
                let t = Double(s) / Double(steps), t2 = t * t, t3 = t2 * t
                let p = 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (3 * p1 - p0 - 3 * p2 + p3) * t3)
                emit(previous, p)
                previous = p
            }
        }
    }
}
