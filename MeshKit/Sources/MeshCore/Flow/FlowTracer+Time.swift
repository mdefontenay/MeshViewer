import Foundation
import simd

/// A case's time steps for pathlines and streaklines (DESIGN.md §8.15): each step's time (from the
/// start step's, in the file's time unit) and how to make its velocity, read one step after another
/// (two at a time) while particles cross the interval between them, the field blended linearly.
public struct FlowTimeline: Sendable {
    public let times: [Float]
    public let field: @Sendable (Int) throws -> FlowField

    public init(times: [Float], field: @escaping @Sendable (Int) throws -> FlowField) {
        self.times = times
        self.field = field
    }

    public var count: Int { times.count }
}

/// A particle carried by the flow over time.
struct FlowParticle: Sendable {
    var p: SIMD3<Float>
    var t: Float
    var hint: Int32
    /// The last time step taken (adaptive), in time.
    var h: Float = 0
    var length: Float = 0
    var speed: Float = 0
    var location: FlowLocation
    var alive = true
    /// Streaklines: its seed and when it left it.
    var seed = 0
    var released: Float = 0
}

extension FlowTracer {
    /// Carries a particle from its time to `end` through the field between `a` (at `ta`) and `b` (at
    /// `tb`), backward when `end` is before it. `record` gets each point reached. It dies leaving the
    /// domain, past the longest line, or (Stop at Stagnation) where the flow stops.
    /// `plane`: a unit normal whose part of the velocity is left out (arrows along a surface).
    func advect(_ particle: inout FlowParticle, to end: Float, a: FlowField, ta: Float, b: FlowField, tb: Float,
                plane: SIMD3<Float> = .zero, record: ((FlowParticle) -> Void)? = nil) {
        guard particle.alive else { return }
        let sign: Float = end >= particle.t ? 1 : -1
        var sampler = FlowSampler(domain: domain, a: a, b: b, ta: ta, tb: tb, sign: sign, normalized: false,
                                  stagnation: stagnation(a), hint: particle.hint, plane: plane)
        var guardSteps = 0
        while sign * (end - particle.t) > abs(end) * 1e-6 + 1e-12, guardSteps < Self.maxPoints {
            guardSteps += 1
            let u = sampler.velocity(particle.location, at: particle.t)
            let speed = simd_length(u)
            guard speed.isFinite else { particle.alive = false; return }
            particle.speed = speed
            if settings.stopsAtStagnation, speed < sampler.stagnation { particle.alive = false; return }
            let size = max(domain.size(Int(particle.location.element)), 1e-30)
            let tolerance = settings.accuracy.tolerance * size
            let hMax = settings.accuracy.maxStep * size / max(speed, 1e-30)
            let remaining = sign * (end - particle.t)
            var h = min(particle.h > 0 ? particle.h : hMax * 0.5, hMax, remaining)
            let hMin = min(hMax * 1e-3, remaining)
            let k1 = sign * u
            var accepted: (y: SIMD3<Float>, error: Float, location: FlowLocation)?
            while accepted == nil {
                guard let step = sampler.step(particle.p, particle.t, h, k1) else {
                    if h > hMin * 1.01 { h = max(h * 0.5, hMin); continue }
                    let direction = speed > 0 ? k1 / speed : .zero
                    guard !settings.stopsAtBoundary, direction != .zero,
                          let (q, location) = bridge(particle.p, direction, size, &sampler) else { particle.alive = false; return }
                    accepted = (q, 0, location)
                    break
                }
                if step.error > tolerance, h > hMin * 1.01 {
                    h = max(h * max(0.2, 0.9 * pow(tolerance / step.error, 0.2)), hMin)
                    continue
                }
                var q = step.y
                guard let location = domain.locate(&q, hint: sampler.hint) else {
                    if h > hMin * 1.01 { h = max(h * 0.5, hMin); continue }
                    particle.alive = false
                    return
                }
                accepted = (q, step.error, location)
            }
            guard let (q, error, location) = accepted else { return }
            particle.length += simd_distance(particle.p, q)
            particle.p = q
            particle.t += sign * h
            particle.location = location
            particle.hint = location.element
            sampler.hint = location.element
            particle.h = h * min(5, max(0.2, 0.9 * pow(tolerance / max(error, tolerance * 1e-4), 0.2)))
            record?(particle)
            if particle.length > maxLength { particle.alive = false; return }
        }
        particle.speed = simd_length(sampler.velocity(particle.location, at: particle.t))
    }

    /// A new particle at `p` at time `t`; nil outside the domain.
    func particle(at p: SIMD3<Float>, time t: Float) -> FlowParticle? {
        var q = p
        guard let location = domain.locate(&q) else { return nil }
        return FlowParticle(p: q, t: t, hint: location.element, location: location)
    }

    // MARK: - Pathlines

    /// Particles released from the seeds at step `start`, carried through every later step (or
    /// earlier ones, backward): a line each, its times from the start step's.
    public func pathlines(from seeds: [SIMD3<Float>], timeline: FlowTimeline, start: Int, progress: FlowProgress? = nil) throws -> FlowLines {
        let forward = settings.direction != .backward, backward = settings.direction != .forward
        let steps = (forward ? timeline.count - 1 - start : 0) + (backward ? start : 0)
        progress?.start(max(steps, 1))
        func run(_ order: [Int]) throws -> [FlowLines] {
            var tracks = seeds.map { seed -> (FlowParticle?, FlowLines) in
                var lines = FlowLines()
                let p = particle(at: seed, time: timeline.times[start])
                if let p { lines.append(p.p, time: p.t, speed: 0, location: p.location) }
                return (p, lines)
            }
            guard order.count > 1 else { return tracks.map(\.1) }
            var a = try timeline.field(order[0])
            for (k, next) in order.enumerated().dropFirst() {
                guard progress?.isCancelled != true else { break }
                let b = try timeline.field(next)
                let ta = timeline.times[order[k - 1]], tb = timeline.times[next]
                if k == 1 { for i in tracks.indices { tracks[i].1.speeds[0] = tracks[i].0.map { simd_length(a.vector(at: $0.location)) } ?? 0 } }
                tracks.withUnsafeMutableBufferPointer { buffer in
                    let shared = SharedPointer(buffer.baseAddress!)
                    Parallel.forEach(buffer.count) { i in
                        guard var p = shared[i].0, p.alive else { return }
                        var lines = shared[i].1
                        advect(&p, to: tb, a: a, ta: ta, b: b, tb: tb) { lines.append($0.p, time: $0.t, speed: $0.speed, location: $0.location) }
                        shared[i] = (p, lines)
                    }
                }
                a = b
                progress?.advance()
            }
            return tracks.map(\.1)
        }
        let ahead = forward ? try run(Array(start..<timeline.count)) : []
        let behind = backward ? try run(Array((0...start).reversed())) : []
        var out = FlowLines()
        for i in seeds.indices {
            var line = FlowLines()
            if backward, behind[i].pointCount > 0 { line = behind[i].reversed() }
            if forward, ahead[i].pointCount > 0 {
                if line.isEmpty { line = ahead[i] } else {
                    for j in 1..<ahead[i].pointCount {
                        line.append(ahead[i].point(j), time: ahead[i].times[j], speed: ahead[i].speeds[j], location: ahead[i].locations[j])
                    }
                }
            }
            line.endLine()
            out.append(line)
        }
        return out
    }

    // MARK: - Streaklines

    /// Particles released from each seed `releases` times per step from step `start` on; at each
    /// step, every seed's particles joined in release order (the newest at the seed), times their
    /// ages. One set per step (empty before `start`). A seed keeps at most `maxParticles`.
    public func streaklines(from seeds: [SIMD3<Float>], timeline: FlowTimeline, start: Int, releases: Int = 8,
                            maxParticles: Int = 1000, progress: FlowProgress? = nil) throws -> [FlowLines] {
        var out = [FlowLines](repeating: FlowLines(), count: timeline.count)
        let starts = seeds.compactMap { particle(at: $0, time: 0) }
        guard !starts.isEmpty, start + 1 < timeline.count else { return out }
        progress?.start(timeline.count - 1 - start)
        var particles: [FlowParticle] = []
        var a = try timeline.field(start)
        for k in start..<(timeline.count - 1) {
            guard progress?.isCancelled != true else { break }
            let b = try timeline.field(k + 1)
            let ta = timeline.times[k], tb = timeline.times[k + 1]
            for r in 0..<max(releases, 1) {
                let t = ta + (tb - ta) * Float(r) / Float(max(releases, 1))
                for (s, seed) in starts.enumerated() {
                    var p = seed
                    p.t = t
                    p.seed = s
                    p.released = t
                    particles.append(p)
                }
            }
            particles.withUnsafeMutableBufferPointer { buffer in
                let shared = SharedPointer(buffer.baseAddress!)
                let ranges = Parallel.ranges(buffer.count, minimum: 64)
                Parallel.forEach(ranges.count) { r in
                    for i in ranges[r] {
                        var p = shared[i]
                        advect(&p, to: tb, a: a, ta: ta, b: b, tb: tb)
                        shared[i] = p
                    }
                }
            }
            particles.removeAll { !$0.alive }
            // The oldest go past the cap (particles are in release order).
            var kept = [Int](repeating: 0, count: starts.count)
            var trimmed: [FlowParticle] = []
            trimmed.reserveCapacity(particles.count)
            for p in particles.reversed() {
                kept[p.seed] += 1
                if kept[p.seed] <= maxParticles { trimmed.append(p) }
            }
            particles = trimmed.reversed()
            out[k + 1] = Self.streaks(starts, particles, at: tb, field: b)
            a = b
            progress?.advance()
        }
        return out
    }

    /// Each seed's line at time `t`: the seed, then its particles from the newest to the oldest.
    static func streaks(_ seeds: [FlowParticle], _ particles: [FlowParticle], at t: Float, field: FlowField) -> FlowLines {
        var bySeed = [[Int]](repeating: [], count: seeds.count)
        for (i, p) in particles.enumerated() { bySeed[p.seed].append(i) }
        var out = FlowLines()
        for (s, seed) in seeds.enumerated() {
            out.append(seed.p, time: 0, speed: simd_length(field.vector(at: seed.location)), location: seed.location)
            for i in bySeed[s].reversed() {
                let p = particles[i]
                out.append(p.p, time: t - p.released, speed: p.speed, location: p.location)
            }
            out.endLine()
        }
        return out
    }
}
