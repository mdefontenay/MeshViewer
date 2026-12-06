import Foundation
import simd

/// How flow lines are traced (DESIGN.md §8.15), remembered with each flow.
public struct FlowTraceSettings: Sendable, Hashable, Codable {
    public enum Direction: String, Sendable, Codable, CaseIterable { case forward, backward, both }

    /// The integrator's longest step and its error allowed, both in parts of the local cell's size.
    public enum Accuracy: String, Sendable, Codable, CaseIterable {
        case draft, normal, fine

        var maxStep: Float {
            switch self {
            case .draft: 0.5
            case .normal: 0.25
            case .fine: 0.1
            }
        }

        var tolerance: Float {
            switch self {
            case .draft: 1e-2
            case .normal: 1e-3
            case .fine: 1e-4
            }
        }
    }

    public var direction = Direction.forward
    /// The longest line from its seed (each way), in the model's length; 0: twice the model's size.
    public var maxLength = 0.0
    public var accuracy = Accuracy.normal
    /// A line ends where the speed falls below a thousandth of the field's largest.
    public var stopsAtStagnation = true
    /// Off: a line leaving the cells tries to go on across a gap (zones that don't touch) up to two cells' sizes.
    public var stopsAtBoundary = true

    public init() {}
}

/// Traces flow lines through a domain (DESIGN.md §8.15) with an adaptive Runge–Kutta (Dormand–Prince
/// 4(5)): each step's error is measured and the step made longer or shorter so it stays under the
/// accuracy's share of the cell's size; steps never cross more than a part of a cell. Streamlines
/// follow the direction of a steady field by length (so slow regions don't cost more steps);
/// pathlines and streaklines (`+Time`) follow particles through time. Each seed's line is traced
/// on its own, all of them in parallel.
public struct FlowTracer: Sendable {
    public let domain: FlowDomain
    public let settings: FlowTraceSettings
    /// The longest line, in the model's length.
    let maxLength: Float
    /// Lines stop beyond this many points.
    static let maxPoints = 20_000

    public init(domain: FlowDomain, settings: FlowTraceSettings) {
        self.domain = domain
        self.settings = settings
        let size = Float(domain.bounds.size.max())
        maxLength = settings.maxLength > 0 ? Float(settings.maxLength) : 2 * max(size, 1e-12)
    }

    /// The speed below which a line stops.
    func stagnation(_ field: FlowField) -> Float {
        field.maxMagnitude * (settings.stopsAtStagnation ? 1e-3 : 1e-7)
    }

    // MARK: - Streamlines

    /// A line per seed through a steady field (seeds outside the domain give none).
    public func streamlines(from seeds: [SIMD3<Float>], field: FlowField, progress: FlowProgress? = nil) -> FlowLines {
        progress?.start(seeds.count)
        let lines = Parallel.map(seeds.count) { i -> FlowLines in
            defer { progress?.advance() }
            guard progress?.isCancelled != true else { return FlowLines() }
            return streamline(from: seeds[i], field: field, progress: progress)
        }
        var out = FlowLines()
        for line in lines { out.append(line) }
        return out
    }

    /// One seed's line: backward (reversed, times below 0), then forward, as the direction says.
    /// `plane`: a unit normal whose part of the velocity is left out (arrows along a surface); zero: none.
    public func streamline(from seed: SIMD3<Float>, field: FlowField, progress: FlowProgress? = nil,
                           plane: SIMD3<Float> = .zero) -> FlowLines {
        var out = FlowLines()
        switch settings.direction {
        case .forward:
            out = march(seed, field, sign: 1, progress, plane: plane)
        case .backward:
            out = march(seed, field, sign: -1, progress).reversed()
        case .both:
            out = march(seed, field, sign: -1, progress).reversed()
            let forward = march(seed, field, sign: 1, progress)
            if out.isEmpty { out = forward } else if forward.pointCount > 1 {
                // The seed once: the forward part from its second point.
                for i in 1..<forward.pointCount {
                    out.append(forward.point(i), time: forward.times[i], speed: forward.speeds[i], location: forward.locations[i])
                }
            }
        }
        out.endLine()
        return out
    }

    /// The points from a seed one way, by length (a line not yet ended).
    private func march(_ seed: SIMD3<Float>, _ field: FlowField, sign: Float, _ progress: FlowProgress?,
                       plane: SIMD3<Float> = .zero) -> FlowLines {
        var out = FlowLines()
        var p = seed
        guard let first = domain.locate(&p) else { return out }
        var sampler = FlowSampler(domain: domain, a: field, b: nil, ta: 0, tb: 0, sign: sign, normalized: true,
                                  stagnation: stagnation(field), hint: first.element, plane: plane)
        var u = sampler.velocity(first)
        var speed = simd_length(u)
        out.append(p, time: 0, speed: speed, location: first)
        guard speed.isFinite, speed >= sampler.stagnation else { return out }
        var k1 = sign * u / speed
        var s: Float = 0, time: Float = 0
        var h = settings.accuracy.maxStep * domain.size(Int(first.element)) * 0.5
        var count = 0
        while s < maxLength, out.pointCount < Self.maxPoints {
            count += 1
            if count & 63 == 0, progress?.isCancelled == true { break }
            let size = max(domain.size(Int(sampler.hint)), 1e-30)
            let hMin = 1e-3 * size, tolerance = settings.accuracy.tolerance * size
            h = min(h, settings.accuracy.maxStep * size, maxLength - s)
            guard let step = sampler.step(p, 0, h, k1) else {
                if sampler.stagnant { break }
                if h > hMin * 1.01 { h = max(h * 0.5, hMin); continue }
                // At the domain's edge: across a gap, or the end.
                guard !settings.stopsAtBoundary, let (q, location) = bridge(p, k1, size, &sampler) else { break }
                s += simd_distance(p, q)
                p = q
                u = sampler.velocity(location)
                let jumped = simd_length(u)
                guard jumped >= sampler.stagnation else { break }
                time += simd_distance(out.point(out.pointCount - 1), q) / max(0.5 * (speed + jumped), 1e-30)
                speed = jumped
                out.append(p, time: sign * time, speed: speed, location: location)
                k1 = sign * u / speed
                continue
            }
            if step.error > tolerance, h > hMin * 1.01 {
                h = max(h * max(0.2, 0.9 * pow(tolerance / step.error, 0.2)), hMin)
                continue
            }
            var q = step.y
            guard let location = domain.locate(&q, hint: sampler.hint) else {
                if h > hMin * 1.01 { h = max(h * 0.5, hMin); continue }
                break
            }
            sampler.hint = location.element
            u = sampler.velocity(location)
            let next = simd_length(u)
            guard next.isFinite else { break }
            time += h / max(0.5 * (speed + next), 1e-30)
            s += h
            p = q
            speed = next
            out.append(p, time: sign * time, speed: speed, location: location)
            guard speed >= sampler.stagnation else { break }
            k1 = domain.kind == .surface || plane != .zero ? sign * u / speed : step.k7 // a surface point was moved onto its triangle
            h *= min(5, max(0.2, 0.9 * pow(tolerance / max(step.error, tolerance * 1e-4), 0.2)))
        }
        return out
    }

    /// Past the domain's edge along `direction` (a unit vector): the first point found within two cells.
    func bridge(_ p: SIMD3<Float>, _ direction: SIMD3<Float>, _ size: Float, _ sampler: inout FlowSampler)
        -> (SIMD3<Float>, FlowLocation)? {
        for f: Float in [0.25, 0.5, 1, 1.5, 2] {
            var q = p + direction * (f * size)
            if let location = domain.locate(&q) {
                sampler.hint = location.element
                return (q, location)
            }
        }
        return nil
    }
}

/// Dormand–Prince 4(5)'s coefficients (`e`: fifth minus fourth order's weights).
struct DormandPrince {
    let a21: Float = 1.0 / 5
    let a31: Float = 3.0 / 40, a32: Float = 9.0 / 40
    let a41: Float = 44.0 / 45, a42: Float = -56.0 / 15, a43: Float = 32.0 / 9
    let a51: Float = 19372.0 / 6561, a52: Float = -25360.0 / 2187, a53: Float = 64448.0 / 6561, a54: Float = -212.0 / 729
    let a61: Float = 9017.0 / 3168, a62: Float = -355.0 / 33, a63: Float = 46732.0 / 5247, a64: Float = 49.0 / 176
    let a65: Float = -5103.0 / 18656
    let b1: Float = 35.0 / 384, b3: Float = 500.0 / 1113, b4: Float = 125.0 / 192, b5: Float = -2187.0 / 6784, b6: Float = 11.0 / 84
    let e1: Float = 35.0 / 384 - 5179.0 / 57600, e3: Float = 500.0 / 1113 - 7571.0 / 16695, e4: Float = 125.0 / 192 - 393.0 / 640
    let e5: Float = -2187.0 / 6784 + 92097.0 / 339200, e6: Float = 11.0 / 84 - 187.0 / 2100, e7: Float = -1.0 / 40
}

/// A field's velocity at points, for one particle or line: the last element first, the field
/// between two steps blended linearly in time, normalized for streamlines, along the triangle on a surface.
struct FlowSampler {
    let domain: FlowDomain
    let a: FlowField
    /// The next step's field (pathlines); nil: steady.
    let b: FlowField?
    let ta: Float
    let tb: Float
    /// −1: backward.
    let sign: Float
    let normalized: Bool
    let stagnation: Float
    var hint: Int32
    /// The last evaluation failed because the speed was too low (not because it left the domain).
    var stagnant = false
    /// A unit normal whose part of the velocity is left out (arrows projected onto a surface); zero: none.
    var plane = SIMD3<Float>.zero
    static let coefficients = DormandPrince()

    init(domain: FlowDomain, a: FlowField, b: FlowField?, ta: Float, tb: Float, sign: Float, normalized: Bool,
         stagnation: Float, hint: Int32, plane: SIMD3<Float> = .zero) {
        self.domain = domain
        self.a = a
        self.b = b
        self.ta = ta
        self.tb = tb
        self.sign = sign
        self.normalized = normalized
        self.stagnation = stagnation
        self.hint = hint
        self.plane = plane
    }

    /// The velocity at a location (at `ta` when steady), along the triangle on a surface.
    @inline(__always)
    func velocity(_ l: FlowLocation, at t: Float = 0) -> SIMD3<Float> {
        var u = a.vector(at: l)
        if let b, tb != ta {
            let alpha = min(max((t - ta) / (tb - ta), 0), 1)
            u += alpha * (b.vector(at: l) - u)
        }
        if domain.kind == .surface {
            let n = domain.normal(Int(l.element))
            u -= simd_dot(u, n) * n
        }
        if plane != .zero { u -= simd_dot(u, plane) * plane }
        return u
    }

    /// What's integrated at `p`, time `t`: the (unit, for streamlines) velocity, the way traced. Nil outside or too slow.
    @inline(__always)
    mutating func f(_ p: SIMD3<Float>, _ t: Float) -> SIMD3<Float>? {
        var q = p
        guard let l = domain.locate(&q, hint: hint) else { stagnant = false; return nil }
        hint = l.element
        let u = velocity(l, at: t)
        let speed = simd_length(u)
        guard speed.isFinite else { stagnant = false; return nil }
        guard normalized else { return sign * u }
        guard speed >= stagnation else { stagnant = true; return nil }
        return sign * u / speed
    }

    /// One Dormand–Prince step from `y` at `t` by `h`, `k1` the slope at `y`: the fifth-order point,
    /// its slope (the next step's `k1`) and the error estimate's length. Nil if a stage is outside.
    @inline(__always)
    mutating func step(_ y: SIMD3<Float>, _ t: Float, _ h: Float, _ k1: SIMD3<Float>)
        -> (y: SIMD3<Float>, k7: SIMD3<Float>, error: Float)? {
        let dt = sign * h // time moves backward with the line
        let c = Self.coefficients
        guard let k2 = f(y + h * (c.a21 * k1), t + dt * 0.2) else { return nil }
        let s3: SIMD3<Float> = c.a31 * k1 + c.a32 * k2
        guard let k3 = f(y + h * s3, t + dt * 0.3) else { return nil }
        var s4: SIMD3<Float> = c.a41 * k1 + c.a42 * k2
        s4 += c.a43 * k3
        guard let k4 = f(y + h * s4, t + dt * 0.8) else { return nil }
        var s5: SIMD3<Float> = c.a51 * k1 + c.a52 * k2
        s5 += c.a53 * k3 + c.a54 * k4
        guard let k5 = f(y + h * s5, t + dt * (8 / 9 as Float)) else { return nil }
        var s6: SIMD3<Float> = c.a61 * k1 + c.a62 * k2
        s6 += c.a63 * k3 + c.a64 * k4
        s6 += c.a65 * k5
        guard let k6 = f(y + h * s6, t + dt) else { return nil }
        var s7: SIMD3<Float> = c.b1 * k1 + c.b3 * k3
        s7 += c.b4 * k4 + c.b5 * k5
        s7 += c.b6 * k6
        let y5 = y + h * s7
        guard let k7 = f(y5, t + dt) else { return nil }
        var e: SIMD3<Float> = c.e1 * k1 + c.e3 * k3
        e += c.e4 * k4 + c.e5 * k5
        e += c.e6 * k6 + c.e7 * k7
        e *= h
        return (y5, k7, simd_length(e))
    }
}

extension FlowLines {
    /// The points in the other order (a backward line drawn from its far end to its seed).
    func reversed() -> FlowLines {
        var out = FlowLines()
        for i in stride(from: pointCount - 1, through: 0, by: -1) {
            out.append(point(i), time: times[i], speed: speeds[i], location: locations[i])
        }
        return out
    }
}
