import Foundation
import simd
import MeshTestSupport
import Testing
@testable import MeshCore

/// Flow lines (DESIGN.md §8.15) on analytic fields, against their exact paths.
struct FlowTracerTests {
    /// A box of `nx × ny × nz` unit hexahedra from the origin (no offset: positions are the file's).
    static func box(_ nx: Int, _ ny: Int, _ nz: Int, size h: Float = 1) -> VolumeCells {
        func node(_ i: Int, _ j: Int, _ k: Int) -> UInt32 { UInt32(i + (nx + 1) * (j + (ny + 1) * k)) }
        var positions: [Float] = []
        for k in 0...nz { for j in 0...ny { for i in 0...nx { positions += [Float(i) * h, Float(j) * h, Float(k) * h] } } }
        var nodes: [UInt32] = [], offsets: [UInt32] = [0], types: [UInt8] = []
        for k in 0..<nz { for j in 0..<ny { for i in 0..<nx {
            nodes += [node(i, j, k), node(i + 1, j, k), node(i + 1, j + 1, k), node(i, j + 1, k),
                      node(i, j, k + 1), node(i + 1, j, k + 1), node(i + 1, j + 1, k + 1), node(i, j + 1, k + 1)]
            offsets.append(UInt32(nodes.count))
            types.append(CellType.hexahedron.rawValue)
        } } }
        return VolumeCells(positions: SharedArray(positions), types: SharedArray(types), offsets: SharedArray(offsets),
                           nodes: SharedArray(nodes), polyhedronFaces: nil, zoneNames: ["box"],
                           runs: [CellRun(first: 0, count: types.count, zone: 0)], typeCounts: [0, 0, 0, types.count, 0])
    }

    /// The distance from `p` to the nearest segment of a line.
    static func distance(_ p: SIMD3<Float>, to lines: FlowLines, line k: Int = 0) -> Float {
        var best = Float.infinity
        let r = lines.line(k)
        for i in r.dropLast() {
            let a = lines.point(i), b = lines.point(i + 1), ab = b - a
            let t = min(max(simd_dot(p - a, ab) / max(simd_dot(ab, ab), 1e-30), 0), 1)
            best = min(best, simd_distance(p, a + t * ab))
        }
        return best
    }

    @Test func uniformFlowIsStraightToTheBoundary() throws {
        let domain = FlowDomain.volume(Self.box(10, 4, 4))
        let field = FlowField(domain: domain, components: 3) { _ in SIMD3(2, 0, 0) }
        let lines = FlowTracer(domain: domain, settings: FlowTraceSettings()).streamlines(from: [SIMD3(0.5, 1.3, 2.7)], field: field)
        #expect(lines.lineCount == 1)
        let last = lines.point(lines.pointCount - 1)
        #expect(abs(last.x - 10) < 0.01) // to the outlet
        for i in 0..<lines.pointCount {
            let p = lines.point(i)
            #expect(abs(p.y - 1.3) < 1e-4 && abs(p.z - 2.7) < 1e-4)
        }
        // Times are the travel time: 9.5 at speed 2.
        #expect(abs((lines.times.last ?? 0) - 4.75) < 0.01)
    }

    /// A streamline's steps stay within a cell (Normal: a quarter of one); a streakline's particles,
    /// released far apart in time in a fast flow, jump over many.
    @Test func jumpsBetweenPoints() throws {
        let domain = FlowDomain.volume(Self.box(30, 4, 1))
        let fast = FlowField(domain: domain, components: 3) { _ in SIMD3(6, 0, 0) }
        let tracer = FlowTracer(domain: domain, settings: FlowTraceSettings())
        let stream = tracer.streamlines(from: [SIMD3(0.5, 2, 0.5)], field: fast)
        #expect(stream.jumps(in: domain).max() ?? 0 <= 0.25 + 1e-4)
        let timeline = FlowTimeline(times: [0, 1, 2]) { _ in fast }
        let streaks = try tracer.streaklines(from: [SIMD3(0.5, 2, 0.5)], timeline: timeline, start: 0, releases: 2)
        let jumps = streaks[1].jumps(in: domain)
        #expect(abs((jumps.max() ?? 0) - 3) < 0.01) // released half a step apart at speed 6: 3 cells
        #expect(jumps.last == 0)
    }

    @Test func solidBodyRotationKeepsItsRadius() throws {
        let domain = FlowDomain.volume(Self.box(20, 20, 1))
        let center = SIMD3<Float>(10, 10, 0)
        let field = FlowField(domain: domain, components: 3) { p in SIMD3(-(p.y - center.y), p.x - center.x, 0) }
        var settings = FlowTraceSettings()
        let radius: Float = 6
        settings.maxLength = Double(2 * Float.pi * radius)
        let seed = SIMD3<Float>(10 + radius, 10, 0.5)
        let lines = FlowTracer(domain: domain, settings: settings).streamlines(from: [seed], field: field)
        #expect(lines.lineCount == 1)
        var worst: Float = 0
        for i in 0..<lines.pointCount {
            let p = lines.point(i)
            worst = max(worst, abs(simd_length(SIMD2(p.x - center.x, p.y - center.y)) - radius))
        }
        #expect(worst < 1e-3 * radius)
        // One turn: back at the seed, after 2π of time (angular speed 1).
        #expect(simd_distance(lines.point(lines.pointCount - 1), seed) < 0.01 * radius)
        #expect(abs((lines.times.last ?? 0) - 2 * Float.pi) < 0.01)
    }

    @Test func backwardAndBothDirections() {
        let domain = FlowDomain.volume(Self.box(10, 2, 2))
        let field = FlowField(domain: domain, components: 3) { _ in SIMD3(1, 0, 0) }
        var settings = FlowTraceSettings()
        settings.direction = .backward
        let back = FlowTracer(domain: domain, settings: settings).streamlines(from: [SIMD3(4, 1, 1)], field: field)
        #expect(abs(back.point(0).x) < 0.01 && abs(back.point(back.pointCount - 1).x - 4) < 1e-5) // drawn to the seed
        #expect((back.times.first ?? 0) < 0)
        settings.direction = .both
        let both = FlowTracer(domain: domain, settings: settings).streamlines(from: [SIMD3(4, 1, 1)], field: field)
        #expect(both.lineCount == 1 && abs(both.length - 10) < 0.02)
        #expect(zip(both.times, both.times.dropFirst()).allSatisfy { $0 < $1 }) // times rise along the line
    }

    @Test func stagnationAndMaximumLength() {
        let domain = FlowDomain.volume(Self.box(10, 2, 2))
        // Slows to a stop at x = 5.
        let field = FlowField(domain: domain, components: 3) { p in SIMD3(max(5 - p.x, 0), 0, 0) }
        let stops = FlowTracer(domain: domain, settings: FlowTraceSettings()).streamlines(from: [SIMD3(1, 1, 1)], field: field)
        #expect(stops.point(stops.pointCount - 1).x < 5.01)
        var short = FlowTraceSettings()
        short.maxLength = 2
        let uniform = FlowField(domain: domain, components: 3) { _ in SIMD3(1, 0, 0) }
        let lines = FlowTracer(domain: domain, settings: short).streamlines(from: [SIMD3(1, 1, 1)], field: uniform)
        #expect(abs(lines.length - 2) < 1e-3)
    }

    @Test func steadyPathlineIsTheStreamline() throws {
        let domain = FlowDomain.volume(Self.box(20, 20, 1))
        let field = FlowField(domain: domain, components: 3) { p in SIMD3(-(p.y - 10), p.x - 10, 0) + SIMD3(0.3, 0, 0) }
        let seed = SIMD3<Float>(14, 10, 0.5)
        var settings = FlowTraceSettings()
        settings.maxLength = 20
        let tracer = FlowTracer(domain: domain, settings: settings)
        let stream = tracer.streamlines(from: [seed], field: field)
        let timeline = FlowTimeline(times: [0, 0.5, 1, 1.5, 2]) { _ in field }
        let path = try tracer.pathlines(from: [seed], timeline: timeline, start: 0)
        #expect(path.lineCount == 1 && path.pointCount > 10)
        for i in 0..<path.pointCount { #expect(Self.distance(path.point(i), to: stream) < 2e-3) }
        #expect(abs((path.times.last ?? 0) - 2) < 1e-4) // carried to the last step
    }

    @Test func streaklineInATimeVaryingField() throws {
        let domain = FlowDomain.volume(Self.box(30, 20, 1))
        // u = (1, t, 0): a particle released at τ from s is at s + (t − τ, (t² − τ²) / 2) at t.
        let times: [Float] = [0, 0.5, 1, 1.5, 2]
        let fields = times.map { t in FlowField(domain: domain, components: 3) { _ in SIMD3(1, t, 0) } }
        let timeline = FlowTimeline(times: times) { fields[$0] }
        let seed = SIMD3<Float>(1, 1, 0.5)
        let tracer = FlowTracer(domain: domain, settings: FlowTraceSettings())
        let steps = try tracer.streaklines(from: [seed], timeline: timeline, start: 0, releases: 4)
        #expect(steps.count == 5 && steps[0].isEmpty)
        let last = steps[4], t: Float = 2
        #expect(last.lineCount == 1 && last.pointCount == 1 + 4 * 4)
        for i in 1..<last.pointCount {
            let tau = t - last.times[i]
            let exact = seed + SIMD3(t - tau, (t * t - tau * tau) / 2, 0)
            #expect(simd_distance(last.point(i), exact) < 1e-3)
        }
        #expect(zip(last.times, last.times.dropFirst()).allSatisfy { $0 < $1 }) // newest at the seed
    }

    @Test func wallSeedsStartInsideTheFluid() {
        let cells = Self.box(6, 4, 4)
        let domain = FlowDomain.volume(cells)
        // Zero at the wall z = 0 (no slip), growing away from it.
        let field = FlowField(domain: domain, components: 3) { p in SIMD3(p.z, 0, 0) }
        let onWall = SIMD3<Float>(1.5, 2, 0)
        let seed = domain.inside(onWall)
        #expect(seed != nil)
        if let seed { #expect(seed.z > 0 && seed.z < 0.05) }
        let lines = FlowTracer(domain: domain, settings: FlowTraceSettings()).streamlines(from: [seed ?? onWall], field: field)
        #expect(lines.lineCount == 1 && lines.length > 1)
        // Far outside: no seed.
        #expect(domain.inside(SIMD3(50, 50, 50)) == nil)
    }

    @Test func vectorsFromComponentNames() {
        func identities(_ names: [String]) -> [Int: FieldIdentity] {
            Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0, FieldCatalog.identify($1)) })
        }
        let foam = VectorField.groups(identities(["p", "U_x", "U_y", "U_z", "|U|", "UMean_x", "UMean_y", "UMean_z"]), threeD: true)
        #expect(foam.count == 2)
        let u = VectorField.velocity(in: foam)
        #expect(u?.components == [1, 2, 3])
        #expect(u?.name == "Velocity (U)")
        let tecplot = VectorField.groups(identities(["x", "y", "z", "rho", "u", "v", "w", "p"]), threeD: true)
        #expect(VectorField.velocity(in: tecplot)?.components == [4, 5, 6])
        #expect(VectorField.velocity(in: tecplot)?.name == "Velocity (u, v, w)")
        let twoD = VectorField.groups(identities(["U_x", "U_y", "U_z"]), threeD: false)
        #expect(twoD.first?.components == [0, 1])
        #expect(VectorField.groups(identities(["p", "k", "cp"]), threeD: true).isEmpty)
    }
}
