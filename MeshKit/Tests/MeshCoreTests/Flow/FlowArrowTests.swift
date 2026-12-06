import Foundation
import simd
import MeshTestSupport
import Testing
@testable import MeshCore

/// Flow arrows (DESIGN.md §8.15): where they stand (Per Node, Per Area whatever the mesh), along
/// the surface when projected, moving along the streamline (steady) or the pathline (transient).
struct FlowArrowTests {
    /// A flat square `size` wide in z = 0, `n × n` quads (two triangles each); graded: x and y as
    /// the square of the index, cells from tiny to a hundred times wider.
    static func plane(_ n: Int, graded: Bool = false, size: Double = 10) throws -> MeshModel {
        func at(_ i: Int) -> Double { graded ? size * pow(Double(i) / Double(n), 2) : size * Double(i) / Double(n) }
        var text = "solid plane\n"
        func facet(_ a: (Double, Double), _ b: (Double, Double), _ c: (Double, Double)) {
            text += "facet normal 0 0 1\nouter loop\n"
            for p in [a, b, c] { text += "vertex \(p.0) \(p.1) 0\n" }
            text += "endloop\nendfacet\n"
        }
        for j in 0..<n {
            for i in 0..<n {
                let p00 = (at(i), at(j)), p10 = (at(i + 1), at(j)), p11 = (at(i + 1), at(j + 1)), p01 = (at(i), at(j + 1))
                facet(p00, p10, p11)
                facet(p00, p11, p01)
            }
        }
        text += "endsolid plane\n"
        let url = FileManager.default.temporaryDirectory.appending(path: "arrow-plane-\(UUID()).stl")
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return try MeshFileReader.read(url)
    }

    static func places(_ model: MeshModel, _ density: FlowArrowPlaces.Density) -> FlowArrowPlaces {
        FlowArrowPlaces.make(.init(triangles: Array(0..<model.triangleCount)), density: density, model: model,
                             domain: FlowDomain.surface(model))
    }

    /// One arrow per spacing², spread evenly: none nearer than 0.8 spacing apart.
    @Test func perAreaMatchesTheSpacing() throws {
        let model = try Self.plane(20)
        let spacing: Float = 0.25
        let made = Self.places(model, .perArea(spacing))
        let expected = 100 / Double(spacing * spacing) // 1600
        #expect(abs(Double(made.count) - expected) < 0.05 * expected, "\(made.count) arrows for \(expected)")
        let seeds = made.located(model: model, domain: FlowDomain.surface(model))
        var nearest = Float.infinity
        for i in 0..<seeds.count { for j in (i + 1)..<seeds.count { nearest = min(nearest, simd_distance(seeds.points[i], seeds.points[j])) } }
        #expect(nearest > 0.75 * spacing) // 0.8, less the nudge into the cells
        #expect(seeds.normals.allSatisfy { abs(abs($0.z) - 1) < 1e-5 }) // the triangles' normal
    }

    /// The same surface, coarse or fine, even or graded: about the same number of arrows.
    @Test func perAreaIsIndependentOfTheMesh() throws {
        let coarse = Self.places(try Self.plane(4), .perArea(0.3)).count
        let fine = Self.places(try Self.plane(120), .perArea(0.3)).count
        let graded = Self.places(try Self.plane(60, graded: true), .perArea(0.3)).count
        #expect(abs(Double(fine - coarse)) < 0.05 * Double(coarse), "coarse \(coarse), fine \(fine)")
        #expect(abs(Double(graded - coarse)) < 0.05 * Double(coarse), "coarse \(coarse), graded \(graded)")
        let torusCoarse = try MeshFileReader.read(try TestMeshes.torusSTL(triangles: 4_000))
        let torusFine = try MeshFileReader.read(try TestMeshes.torusSTL(triangles: 200_000))
        let spacing = Float(torusCoarse.bounds.size.max()) / 30
        let a = Self.places(torusCoarse, .perArea(spacing)).count, b = Self.places(torusFine, .perArea(spacing)).count
        #expect(abs(Double(b - a)) < 0.06 * Double(a), "torus coarse \(a), fine \(b)")
    }

    /// Per Node n: n − 1 rings of cells free around each arrow (no two closer than n cells, diagonals
    /// too), and every node within n − 1 cells of one; on quads, a square lattice. Stable.
    @Test func perNodeLeavesRingsOfCellsFree() throws {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 12)) // unit quads, 25 × 13 nodes
        let nodes = model.positions.count / 3
        #expect(Self.places(model, .perNode(1)).count == nodes)
        for n in [2, 3, 5] {
            let seeds = Self.places(model, .perNode(n)).located(model: model, domain: FlowDomain.surface(model))
            let points = seeds.points
            var nearest = Float.infinity
            for i in points.indices { for j in points.indices where j > i {
                let d = abs(points[i] - points[j])
                nearest = min(nearest, max(d.x, d.y)) // cells apart, diagonals counted as one
            } }
            #expect(nearest > Float(n) - 0.1, "n \(n): nearest \(nearest) cells")
            // Every node near one (within n − 1 cells, a little more for the nudge inside).
            for k in 0..<nodes {
                let p = FlowSeeds.position(model, k)
                let near = points.map { max(abs($0.x - p.x), abs($0.y - p.y)) }.min() ?? .infinity
                #expect(near < Float(n - 1) + 0.1, "n \(n): node \(k) \(near) cells from an arrow")
            }
            #expect(abs(Double(points.count) - Double(nodes) / Double(n * n)) < 0.35 * Double(nodes) / Double(n * n), "n \(n): \(points.count)")
        }
        let a = Self.places(model, .perNode(3)).located(model: model, domain: FlowDomain.surface(model))
        let b = Self.places(model, .perNode(3)).located(model: model, domain: FlowDomain.surface(model))
        #expect(a.points == b.points)
    }

    /// Scale by Surrounding Cells: each arrow's cell (√ of its face's area) against the median one's:
    /// small in the graded plane's tiny corner cells, large in its big ones.
    @Test func cellScalesFollowTheCells() throws {
        let model = try Self.plane(20, graded: true)
        let seeds = Self.places(model, .perArea(0.5)).located(model: model, domain: FlowDomain.surface(model))
        #expect(seeds.cellScales.count == seeds.count)
        let low = SIMD3<Float>(model.bounds.min), high = SIMD3<Float>(model.bounds.max)
        let small = seeds.points.indices.min { simd_distance(seeds.points[$0], low) < simd_distance(seeds.points[$1], low) }!
        let big = seeds.points.indices.min { simd_distance(seeds.points[$0], high) < simd_distance(seeds.points[$1], high) }!
        #expect(seeds.cellScales[small] < 0.2 && seeds.cellScales[big] > 1.5, "\(seeds.cellScales[small]) \(seeds.cellScales[big])")
        let sorted = seeds.cellScales.sorted()
        #expect(abs(sorted[sorted.count / 2] - 1) < 1e-5) // the median is 1
        let arrows = FlowTracer(domain: FlowDomain.surface(model), settings: FlowTraceSettings())
            .arrows(seeds, field: FlowField(domain: FlowDomain.surface(model), components: 3) { _ in SIMD3(1, 0, 0) }, project: false)
        #expect(arrows.cellScales == seeds.cellScales)
    }

    /// Spread At Start: of lines from bunched seeds, those kept start evenly spaced; None: as seeded.
    @Test func evenStreamlinesSpreadTheirStarts() {
        let domain = FlowDomain.volume(FlowTracerTests.box(20, 20, 1))
        let field = FlowField(domain: domain, components: 3) { _ in SIMD3(1, 0, 0) }
        var settings = FlowTraceSettings()
        settings.direction = .both
        let tracer = FlowTracer(domain: domain, settings: settings)
        // 30 seeds bunched in y 2–3, 10 every 2 from y = 0.5.
        let seeds = (0..<30).map { SIMD3<Float>(10, 2 + Float($0) / 30, 0.5) } + (0..<10).map { SIMD3<Float>(7, 0.5 + 2 * Float($0), 0.5) }
        func gaps(_ lines: FlowLines, start: Bool) -> [Float] {
            let ys = (0..<lines.lineCount).map { lines.point(start ? lines.line($0).lowerBound : lines.line($0).upperBound - 1).y }.sorted()
            return zip(ys, ys.dropFirst()).map { $1 - $0 }
        }
        let plain = tracer.streamlines(from: Array(seeds.prefix(8)), field: field)
        #expect((gaps(plain, start: true).min() ?? 0) < 0.1)
        for spacing in [FlowLineSpacing.start, .end] {
            let even = tracer.evenStreamlines(from: seeds, field: field, count: 8, at: spacing)
            #expect(even.lineCount == 8)
            #expect((gaps(even, start: spacing == .start).min() ?? 0) > 1.5, "\(spacing): \(gaps(even, start: spacing == .start))")
        }
        #expect(tracer.evenStreamlines(from: seeds, field: field, count: 8, at: .none).lineCount == seeds.count)
    }

    /// Project onto Surface leaves out the part across the plane: arrows lie in it, as long as the part along it.
    @Test func projectionIsTangent() throws {
        let domain = FlowDomain.volume(FlowTracerTests.box(8, 8, 4))
        let u = SIMD3<Float>(1, 0.5, 2)
        let field = FlowField(domain: domain, components: 3) { _ in u }
        let plane = SectionPlane(normal: simd_normalize(SIMD3<Double>(0, 1, 1)), offset: 4 / 2.0.squareRoot())
        let model = try Self.plane(2) // not used by a plane through a volume
        let seeds = FlowArrowPlaces.make(.init(plane: plane), density: .perArea(1), model: model, domain: domain)
            .located(model: model, domain: domain)
        #expect(seeds.count > 10)
        let tracer = FlowTracer(domain: domain, settings: FlowTraceSettings())
        let projected = tracer.arrows(seeds, field: field, project: true)
        let n = SIMD3<Float>(plane.normal)
        let along = u - simd_dot(u, n) * n
        for i in 0..<projected.count {
            #expect(abs(simd_dot(projected.direction(i), n)) < 1e-5)
            #expect(abs(projected.speed(i) - simd_length(along)) < 1e-4)
        }
        let plain = tracer.arrows(seeds, field: field, project: false)
        #expect(abs(plain.speed(0) - simd_length(u)) < 1e-4)
        #expect(simd_distance(plain.direction(0), simd_normalize(u)) < 1e-5)
    }

    /// An arrow moving along a steady field stays on the streamline through its place, along the field.
    @Test func movingArrowsStayOnTheStreamline() throws {
        let domain = FlowDomain.volume(FlowTracerTests.box(20, 20, 1))
        let velocity = { (p: SIMD3<Float>) in SIMD3<Float>(-(p.y - 10), p.x - 10, 0) + SIMD3(0.3, 0, 0) }
        let field = FlowField(domain: domain, components: 3, value: velocity)
        let model = try Self.plane(2)
        let seeds = FlowArrowPlaces.make(.init(plane: .axis(2, through: SIMD3(10, 10, 0.5))), density: .perArea(4),
                                         model: model, domain: domain).located(model: model, domain: domain)
        #expect(seeds.count > 10)
        var settings = FlowTraceSettings()
        settings.maxLength = 8
        let tracer = FlowTracer(domain: domain, settings: settings)
        let arrows = tracer.movingArrows(seeds, field: field, project: false, samples: 16, maximumJump: 5)
        #expect(arrows.samples == 16 && arrows.count == seeds.count)
        var moving = 0
        for i in 0..<arrows.count where arrows.durations[i] > 0 {
            moving += 1
            let line = tracer.streamline(from: seeds.points[i], field: field)
            for k in 0..<arrows.samples {
                let p = arrows.position(i, sample: k)
                #expect(FlowTracerTests.distance(p, to: line) < 2e-3)
                #expect(simd_distance(arrows.direction(i, sample: k), simd_normalize(velocity(p))) < 1e-3)
            }
        }
        #expect(moving > arrows.count / 2)
    }

    /// Transient: each step's arrows are where particles released at their places are (u = (1, t, 0):
    /// at s + (t, t²/2)); a steady field gives the streamline; past the longest line, back at its place.
    @Test func transientArrowsFollowThePathline() throws {
        let domain = FlowDomain.volume(FlowTracerTests.box(30, 20, 1))
        let times: [Float] = [0, 0.5, 1, 1.5, 2]
        let fields = times.map { t in FlowField(domain: domain, components: 3) { _ in SIMD3(1, t, 0) } }
        let timeline = FlowTimeline(times: times) { fields[$0] }
        let model = try Self.plane(2)
        let seeds = FlowArrowPlaces.make(.init(plane: .axis(2, through: SIMD3(5, 5, 0.5))), density: .perArea(3),
                                         model: model, domain: domain).located(model: model, domain: domain)
            .keeping { $0.x < 20 && $0.y < 12 } // stay inside to t = 2
        #expect(seeds.count > 5)
        var settings = FlowTraceSettings()
        settings.maxLength = 1000
        let steps = try FlowTracer(domain: domain, settings: settings).arrowSteps(seeds, timeline: timeline, project: false, maximumJump: 5)
        #expect(steps.count == times.count)
        for (k, t) in times.enumerated() {
            for i in 0..<seeds.count {
                let exact = seeds.points[i] + SIMD3(t, t * t / 2, 0)
                #expect(simd_distance(steps[k].position(i), exact) < 1e-3)
                #expect(simd_distance(steps[k].direction(i), simd_normalize(SIMD3(1, t, 0))) < 1e-4) // that step's field
            }
        }
        // A short longest line: each one goes back to its place, not all at once (staggered).
        settings.maxLength = 1.2
        let short = try FlowTracer(domain: domain, settings: settings).arrowSteps(seeds, timeline: timeline, project: false, maximumJump: 5)
        let home = (0..<seeds.count).filter { simd_distance(short[2].position($0), seeds.points[$0]) < 1e-4 }.count
        #expect(home > 0 && home < seeds.count)
    }
}

extension FlowArrowSeeds {
    /// Only the seeds whose points pass (tests).
    func keeping(_ test: (SIMD3<Float>) -> Bool) -> FlowArrowSeeds {
        var out = FlowArrowSeeds(spacing: spacing)
        for i in 0..<count where test(points[i]) {
            out.points.append(points[i])
            out.locations.append(locations[i])
            out.normals.append(normals[i])
            out.facings.append(facings[i])
            out.cellScales.append(cellScale(i))
        }
        return out
    }
}
