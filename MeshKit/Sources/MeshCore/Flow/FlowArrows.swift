import Foundation
import simd

/// Arrows showing a field on a surface (DESIGN.md §8.15), ready to draw: per arrow `samples`
/// points (one when still; more along its path when it moves, evenly in time over `durations`),
/// each with the field's direction there (along the surface when projected), the speed and where it is
/// (to color by another field afterward), and the surface it stands on (`facings`).
public struct FlowArrows: Sendable {
    /// Points per arrow.
    public var samples = 1
    /// `samples` × xyz per arrow.
    public var positions: [Float] = []
    /// `samples` × xyz per arrow: a unit vector (zero where the flow stops).
    public var directions: [Float] = []
    /// `samples` per arrow: the speed (the part along the surface when projected).
    public var speeds: [Float] = []
    /// Per arrow: the time its path lasts (0: it stays at its place).
    public var durations: [Float] = []
    /// xyz per arrow: the surface it lies on (`FlowArrowSeeds.facings`).
    public var facings: [Float] = []
    /// Per arrow: its cell's size ÷ the typical one's (`FlowArrowSeeds.cellScales`).
    public var cellScales: [Float] = []
    var locations: [FlowLocation] = []
    /// The typical distance between arrows (their length at Size 1).
    public var spacing: Float = 0

    public init() {}

    public var count: Int { durations.count }

    public func position(_ arrow: Int, sample k: Int = 0) -> SIMD3<Float> {
        let i = (arrow * samples + k) * 3
        return SIMD3(positions[i], positions[i + 1], positions[i + 2])
    }

    public func direction(_ arrow: Int, sample k: Int = 0) -> SIMD3<Float> {
        let i = (arrow * samples + k) * 3
        return SIMD3(directions[i], directions[i + 1], directions[i + 2])
    }

    public func speed(_ arrow: Int, sample k: Int = 0) -> Float { speeds[arrow * samples + k] }

    /// The largest speed (Scale by Magnitude: the longest arrow).
    public var maxSpeed: Float { speeds.reduce(0) { $1.isFinite ? max($0, $1) : $0 } }

    /// A field's value at each sample (color by another field than the speed).
    public func sample(_ field: FlowField) -> [Float] { locations.map(field.scalar(at:)) }

    mutating func append(_ p: SIMD3<Float>, _ u: SIMD3<Float>, _ location: FlowLocation) {
        let speed = simd_length(u)
        positions += [p.x, p.y, p.z]
        let d = speed > 0 && speed.isFinite ? u / speed : .zero
        directions += [d.x, d.y, d.z]
        speeds.append(speed.isFinite ? speed : 0)
        locations.append(location)
    }
}

extension FlowTracer {
    /// The velocity at a location, along the surface (`plane` a unit normal; zero: as it is).
    func velocity(_ field: FlowField, at l: FlowLocation, plane: SIMD3<Float>) -> SIMD3<Float> {
        FlowSampler(domain: domain, a: field, b: nil, ta: 0, tb: 0, sign: 1, normalized: false, stagnation: 0,
                    hint: l.element, plane: plane).velocity(l)
    }

    /// Arrows standing at their places, along the field there.
    public func arrows(_ seeds: FlowArrowSeeds, field: FlowField, project: Bool) -> FlowArrows {
        var out = FlowArrows()
        out.spacing = seeds.spacing
        for i in 0..<seeds.count {
            out.append(seeds.points[i], velocity(field, at: seeds.locations[i], plane: project ? seeds.normals[i] : .zero), seeds.locations[i])
            out.durations.append(0)
            out.facings += [seeds.facings[i].x, seeds.facings[i].y, seeds.facings[i].z]
            out.cellScales.append(seeds.cellScale(i))
        }
        return out
    }

    /// Arrows moving along the streamline through their places (a steady field): each one's path
    /// forward up to the longest line (or where it leaves the domain, stops, or jumps over more than
    /// `maximumJump` cells), `samples` points evenly in time along it.
    public func movingArrows(_ seeds: FlowArrowSeeds, field: FlowField, project: Bool, samples: Int, maximumJump: Float,
                             progress: FlowProgress? = nil) -> FlowArrows {
        var forward = settings
        forward.direction = .forward
        let tracer = FlowTracer(domain: domain, settings: forward)
        let n = max(samples, 2)
        progress?.start(seeds.count)
        let made = Parallel.map(seeds.count) { i -> FlowArrows in
            defer { progress?.advance() }
            let plane = project ? seeds.normals[i] : .zero
            var line = progress?.isCancelled == true ? FlowLines()
                : tracer.streamline(from: seeds.points[i], field: field, plane: plane)
            // Cut at the first segment over the jump allowed (a gap bridged).
            if line.pointCount > 1 {
                for k in 0..<(line.pointCount - 1) {
                    let size = max(domain.size(Int(line.locations[k].element)), 1e-30)
                    if simd_distance(line.point(k), line.point(k + 1)) / size > maximumJump {
                        line = line.prefix(k + 1)
                        break
                    }
                }
            }
            var out = FlowArrows()
            out.samples = n
            let duration = line.pointCount > 1 ? line.times[line.pointCount - 1] : 0
            guard duration > 0, duration.isFinite else {
                let u = velocity(field, at: seeds.locations[i], plane: plane)
                for _ in 0..<n { out.append(seeds.points[i], u, seeds.locations[i]) }
                out.durations.append(0)
                return out
            }
            var k = 0
            for j in 0..<n {
                let t = duration * Float(j) / Float(n - 1)
                while k + 2 < line.pointCount, line.times[k + 1] < t { k += 1 }
                let ta = line.times[k], tb = line.times[k + 1]
                let f = tb > ta ? min(max((t - ta) / (tb - ta), 0), 1) : 0
                // The field where it is (found from the nearer point's element).
                var p = line.point(k) + (line.point(k + 1) - line.point(k)) * f
                let near = line.locations[f < 0.5 ? k : k + 1]
                let location = domain.locate(&p, hint: near.element) ?? near
                out.append(p, velocity(field, at: location, plane: plane), location)
            }
            out.durations.append(duration)
            return out
        }
        var out = FlowArrows()
        out.samples = n
        out.spacing = seeds.spacing
        for (i, arrow) in made.enumerated() {
            out.positions += arrow.positions
            out.directions += arrow.directions
            out.speeds += arrow.speeds
            out.locations += arrow.locations
            out.durations += arrow.durations
            out.facings += [seeds.facings[i].x, seeds.facings[i].y, seeds.facings[i].z]
            out.cellScales.append(seeds.cellScale(i))
        }
        return out
    }

    /// Arrows carried by a changing field (a transient case): one set per step, each arrow where its
    /// particle is at that step's time, along that step's field. Every particle leaves its place at the
    /// first step, its length already part-way (staggered, so they don't all go back together); one
    /// that reaches the longest line, leaves the domain, stops (Stop at Stagnation) or jumps over more
    /// than `maximumJump` cells in a step starts again at its place.
    public func arrowSteps(_ seeds: FlowArrowSeeds, timeline: FlowTimeline, project: Bool, maximumJump: Float,
                           progress: FlowProgress? = nil) throws -> [FlowArrows] {
        guard timeline.count > 0 else { return [] }
        let starts = (0..<seeds.count).map { i in
            FlowParticle(p: seeds.points[i], t: timeline.times[0], hint: seeds.locations[i].element, location: seeds.locations[i])
        }
        var particles = starts
        for i in particles.indices { particles[i].length = Self.stagger(i) * maxLength }
        func set(_ field: FlowField) -> FlowArrows {
            var out = FlowArrows()
            out.spacing = seeds.spacing
            for (i, p) in particles.enumerated() {
                out.append(p.p, velocity(field, at: p.location, plane: project ? seeds.normals[i] : .zero), p.location)
                out.durations.append(0)
                out.facings += [seeds.facings[i].x, seeds.facings[i].y, seeds.facings[i].z]
                out.cellScales.append(seeds.cellScale(i))
            }
            return out
        }
        progress?.start(max(timeline.count - 1, 1))
        var a = try timeline.field(0)
        var out = [set(a)]
        for k in 0..<(timeline.count - 1) {
            guard progress?.isCancelled != true else { throw CancellationError() }
            let b = try timeline.field(k + 1)
            let ta = timeline.times[k], tb = timeline.times[k + 1]
            particles.withUnsafeMutableBufferPointer { buffer in
                let shared = SharedPointer(buffer.baseAddress!)
                let ranges = Parallel.ranges(buffer.count, minimum: 64)
                Parallel.forEach(ranges.count) { r in
                    for i in ranges[r] {
                        var p = shared[i]
                        // A step across a gap (bridged) longer than the jump allowed ends the path, as for lines.
                        var last = p.p, jumped = false
                        advect(&p, to: tb, a: a, ta: ta, b: b, tb: tb, plane: project ? seeds.normals[i] : .zero) { q in
                            if simd_distance(last, q.p) / max(domain.size(Int(q.location.element)), 1e-30) > maximumJump { jumped = true }
                            last = q.p
                        }
                        if !p.alive || jumped { p = starts[i] } // back at its place
                        p.t = tb
                        shared[i] = p
                    }
                }
            }
            out.append(set(b))
            a = b
            progress?.advance()
        }
        return out
    }

    /// A fixed part 0–1 per arrow, spread evenly (the golden ratio): when it starts its path.
    static func stagger(_ i: Int) -> Float { Float((Double(i) * 0.618_033_988_75).truncatingRemainder(dividingBy: 1)) }
}

extension FlowLines {
    /// Its first `n` points (one line).
    func prefix(_ n: Int) -> FlowLines {
        var out = FlowLines()
        for i in 0..<min(n, pointCount) { out.append(point(i), time: times[i], speed: speeds[i], location: locations[i]) }
        out.endLine()
        return out
    }
}

extension FlowArrowSeeds {
    /// 1 when unknown (seeds made by hand).
    func cellScale(_ i: Int) -> Float { cellScales.indices.contains(i) ? cellScales[i] : 1 }
}
