import Foundation
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// Flow lines and arrows on the GPU (DESIGN.md §8.15): off-screen renders of a line across a flat
/// grid, colored on the scale, hidden outside its time window, its highlights and particles with
/// the line off, and arrows.
@MainActor @Suite(.serialized)
struct FlowRenderingTests {
    private func setUp() throws -> (MeshModel, FlowTracer, FlowField) {
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 4))
        let domain = FlowDomain.surface(model)
        let field = FlowField(domain: domain, components: 3) { _ in SIMD3(1, 0, 0) }
        return (model, FlowTracer(domain: domain, settings: FlowTraceSettings()), field)
    }

    private func render(_ model: MeshModel, _ geometry: FlowGeometry?, _ look: FlowLook) throws -> (MeshRenderer, Offscreen) {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.setViewPlane(SIMD3(0, 0, 1))
        renderer.show(try GPUMesh(model: model, context: context))
        renderer.setFlow(geometry, look: look)
        let offscreen = try Offscreen(context: context, width: 240, height: 120)
        try offscreen.render(renderer)
        return (renderer, offscreen)
    }

    /// sRGB red, green, blue at a model-relative point.
    private func color(_ offscreen: Offscreen, _ renderer: MeshRenderer, _ p: SIMD3<Double>) -> SIMD3<Int> {
        let at = offscreen.pixel(of: p, renderer: renderer)
        let pixel = offscreen.pixels()[at.y * offscreen.width + at.x]
        return SIMD3(Int(pixel.z), Int(pixel.y), Int(pixel.x))
    }

    @Test func linesAreColoredAndFollowTheirTimes() throws {
        let (model, tracer, field) = try setUp()
        let mid = SIMD3<Float>(Float(model.bounds.min.x) + 0.01, 0, 0)
        let lines = tracer.streamlines(from: [mid], field: field)
        #expect(lines.lineCount == 1)
        let geometry = FlowGeometry(lines: lines, lineValues: lines.speeds, arrows: nil, arrowValues: [])
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false)) // speed 1: the top of the scale
        look.palette = .rainbow
        look.width = 6
        let probe = SIMD3<Double>(model.bounds.center.x, 0, 0)
        let (plainRenderer, plain) = try render(model, nil, look)
        let base = color(plain, plainRenderer, probe)
        let (renderer, offscreen) = try render(model, geometry, look)
        let drawn = color(offscreen, renderer, probe)
        #expect(drawn.x > drawn.z + 80 && drawn != base, "line \(drawn), surface \(base)") // red, the rainbow's top
        // A time window before the line reaches the middle: the surface shows there again.
        look.times = 0...0.05
        renderer.setFlow(geometry, look: look)
        try offscreen.render(renderer)
        #expect(color(offscreen, renderer, probe) == base)
        #expect(renderer.flow?.geometry === geometry) // a uniform change, the buffers kept
    }

    /// A segment jumping over more cells than the limit isn't drawn; under it, it is.
    @Test func longJumpsAreHidden() throws {
        let (model, tracer, field) = try setUp()
        let lines = tracer.streamlines(from: [SIMD3<Float>(Float(model.bounds.min.x) + 0.01, 0, 0)], field: field)
        let probe = SIMD3<Double>(model.bounds.center.x, 0, 0)
        var jumps = [Float](repeating: 0.2, count: lines.pointCount)
        for i in 0..<lines.pointCount where abs(Double(lines.point(i).x) - probe.x) < 1 { jumps[i] = 8 } // around the middle
        let geometry = FlowGeometry(lines: lines, lineValues: lines.speeds, arrows: nil, arrowValues: [], jumps: jumps)
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.width = 6
        let (plainRenderer, plain) = try render(model, nil, look)
        let base = color(plain, plainRenderer, probe)
        look.maximumJump = 5
        let (renderer, offscreen) = try render(model, geometry, look)
        #expect(color(offscreen, renderer, probe) == base)
        look.maximumJump = 10
        renderer.setFlow(geometry, look: look)
        try offscreen.render(renderer)
        #expect(color(offscreen, renderer, probe) != base)
    }

    /// A line along x at unit speed; a probe at a third of the way from its start to the middle
    /// apart: the time between releases `spacing` puts the third release at the middle.
    private func animated(_ model: MeshModel, _ tracer: FlowTracer, _ field: FlowField)
        -> (geometry: FlowGeometry, lines: FlowLines, spacing: Float, at: (Float) -> SIMD3<Double>, middle: Float) {
        let lines = tracer.streamlines(from: [SIMD3<Float>(Float(model.bounds.min.x) + 0.01, 0, 0)], field: field)
        let start = lines.point(0), t0 = lines.times[0]
        let middle = Float(model.bounds.center.x) - start.x + t0
        let at = { (t: Float) in SIMD3<Double>(Double(start.x + t - t0), 0, 0) }
        return (FlowGeometry(lines: lines, lineValues: lines.speeds, arrows: nil, arrowValues: []), lines, (middle - t0) / 3, at, middle)
    }

    /// Lines off, highlights on: the bright heads only, the surface between them.
    @Test func highlightsShowWithoutTheLines() throws {
        let (model, tracer, field) = try setUp()
        let line = animated(model, tracer, field)
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.width = 6
        look.linesShown = false
        let between = line.at(line.middle + line.spacing / 2)
        let (plainRenderer, plain) = try render(model, nil, look)
        let (renderer, offscreen) = try render(model, line.geometry, look)
        #expect(!renderer.drawsFlow) // no lines, no animation: nothing
        #expect(color(offscreen, renderer, line.at(line.middle)) == color(plain, plainRenderer, line.at(line.middle)))
        look.animation = .highlights
        look.spacing = line.spacing
        renderer.setFlow(line.geometry, look: look)
        renderer.setFlowPhase(0.08) // the middle 0.92 of the way between releases: a head
        try offscreen.render(renderer)
        #expect(renderer.drawsFlow)
        #expect(color(offscreen, renderer, line.at(line.middle)) != color(plain, plainRenderer, line.at(line.middle)))
        #expect(color(offscreen, renderer, between) == color(plain, plainRenderer, between))
    }

    /// Particles: one per release along the line (⌈duration ÷ spacing⌉), drawn with the lines off,
    /// moving with the phase.
    @Test func particlesRunAlongTheLines() throws {
        let (model, tracer, field) = try setUp()
        let line = animated(model, tracer, field)
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.linesShown = false
        look.animation = .particles
        look.spacing = line.spacing
        look.particleSize = 10
        let (plainRenderer, plain) = try render(model, nil, look)
        let (renderer, offscreen) = try render(model, line.geometry, look)
        let duration = line.lines.times[line.lines.pointCount - 1] - line.lines.times[0]
        #expect(renderer.flowParticleCount == Int((duration / line.spacing).rounded(.up)))
        let middle = line.at(line.middle), between = line.at(line.middle + line.spacing / 2)
        #expect(color(offscreen, renderer, middle) != color(plain, plainRenderer, middle)) // the third release
        #expect(color(offscreen, renderer, between) == color(plain, plainRenderer, between))
        // Half a release later, each has moved half the spacing.
        renderer.setFlowPhase(0.5)
        try offscreen.render(renderer)
        #expect(color(offscreen, renderer, between) != color(plain, plainRenderer, between))
        #expect(color(offscreen, renderer, middle) == color(plain, plainRenderer, middle))
        // Twice the spacing: half the particles; nothing traced again.
        look.spacing = line.spacing * 2
        renderer.setFlow(line.geometry, look: look)
        #expect(renderer.flowParticleCount == Int((duration / (line.spacing * 2)).rounded(.up)))
        #expect(renderer.flow?.geometry === line.geometry)
    }

    /// 5000 lines at 4K: the GPU frame with the lines plain, with highlights, with particles (and
    /// without the lines), and the main thread's cost of a new spacing (the particles' lines made again).
    @Test(.speed) func animationCost() throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(try TestContourFiles.writeGrid(n: 100))
        let domain = FlowDomain.surface(model)
        let field = FlowField(domain: domain, components: 3) { p in SIMD3(1, 0.3 * sin(p.x * 3), 0) }
        let tracer = FlowTracer(domain: domain, settings: FlowTraceSettings())
        let b = model.bounds
        let seeds = (0..<5000).map { i in
            SIMD3<Float>(Float(b.min.x) + 0.01, Float(b.min.y + (b.max.y - b.min.y) * (Double(i) + 0.5) / 5000), 0)
        }
        let lines = tracer.streamlines(from: seeds, field: field)
        let geometry = FlowGeometry(lines: lines, lineValues: lines.speeds, arrows: nil, arrowValues: [])
        let renderer = MeshRenderer(context: context)
        renderer.setViewPlane(SIMD3(0, 0, 1))
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664, scale: 2)
        func gpu(_ look: FlowLook) throws -> Double {
            renderer.setFlow(geometry, look: look)
            var times: [Double] = []
            for i in 0..<7 {
                renderer.setFlowPhase(Double(i) * 0.1)
                let c = try offscreen.render(renderer).commands
                times.append((c.gpuEndTime - c.gpuStartTime) * 1000)
            }
            return times.sorted()[3]
        }
        let duration = lines.times.max() ?? 1
        var look = FlowLook(scale: ContourScale(low: 0, high: 1.1, isLog: false))
        let plain = try gpu(look)
        look.animation = .highlights
        look.spacing = duration / 20
        let highlights = try gpu(look)
        look.animation = .particles
        let particles = try gpu(look)
        let count = renderer.flowParticleCount
        look.linesShown = false
        let alone = try gpu(look)
        let start = ContinuousClock.now
        look.spacing = duration / 21
        renderer.setFlow(geometry, look: look)
        let rebuild = (ContinuousClock.now - start) / .milliseconds(1)
        print("FLOW animation, \(lines.lineCount) lines, \(lines.pointCount) points, 4K: GPU lines \(String(format: "%.2f", plain)) ms, highlights \(String(format: "%.2f", highlights)) ms, lines + \(count) particles \(String(format: "%.2f", particles)) ms, particles alone \(String(format: "%.2f", alone)) ms; new spacing \(String(format: "%.2f", rebuild)) ms on the main thread")
        #expect(count > 0)
    }

    /// Arrows along x at `points` (model-relative), lying on the grid (z up), `samples` points each over `duration`.
    private func arrows(_ paths: [[SIMD3<Float>]], speeds: [Float], duration: Float = 0) -> FlowGeometry {
        var made = FlowArrows()
        made.samples = paths.first?.count ?? 1
        for (path, speed) in zip(paths, speeds) {
            for p in path {
                made.positions += [p.x, p.y, p.z]
                made.directions += [1, 0, 0]
                made.speeds.append(speed)
            }
            made.durations.append(duration)
            made.facings += [0, 0, 1]
        }
        return FlowGeometry(lines: nil, lineValues: [], arrows: made, arrowValues: made.speeds)
    }

    /// Flat and 3D arrows are drawn where they are; the switch hides them.
    @Test func arrowsInBothStyles() throws {
        let (model, _, _) = try setUp()
        let geometry = arrows([[SIMD3(0, 0, 0)]], speeds: [1])
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.arrowLength = 1.5
        let ahead = SIMD3<Double>(0.5, 0, 0), aside = SIMD3<Double>(0, 0.6, 0)
        let (plainRenderer, plain) = try render(model, nil, look)
        for flat in [false, true] {
            look.arrowFlat = flat
            let (renderer, offscreen) = try render(model, geometry, look)
            #expect(renderer.drawsFlow)
            #expect(color(offscreen, renderer, ahead) != color(plain, plainRenderer, ahead), "flat \(flat)") // the head
            #expect(color(offscreen, renderer, aside) == color(plain, plainRenderer, aside), "flat \(flat)")
            look.linesShown = false
            renderer.setFlow(geometry, look: look)
            try offscreen.render(renderer)
            #expect(!renderer.drawsFlow && color(offscreen, renderer, ahead) == color(plain, plainRenderer, ahead))
            look.linesShown = true
        }
    }

    /// Scale by Magnitude: a slow arrow is shorter than the longest; off, all one length.
    @Test func arrowsScaleByMagnitude() throws {
        let (model, _, _) = try setUp()
        let geometry = arrows([[SIMD3(0, 0, 0)]], speeds: [0.2])
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.arrowLength = 2
        let tip = SIMD3<Double>(0.8, 0, 0)
        let (plainRenderer, plain) = try render(model, nil, look)
        let (renderer, offscreen) = try render(model, geometry, look)
        #expect(color(offscreen, renderer, tip) != color(plain, plainRenderer, tip))
        look.arrowMaxSpeed = 1 // 0.2 of the length: 0.4 long
        renderer.setFlow(geometry, look: look)
        try offscreen.render(renderer)
        #expect(color(offscreen, renderer, tip) == color(plain, plainRenderer, tip))
        #expect(color(offscreen, renderer, SIMD3(0.1, 0, 0)) != color(plain, plainRenderer, SIMD3(0.1, 0, 0)))
    }

    /// Scale by Surrounding Cells: an arrow in a small cell (a fifth of the typical) is shorter.
    @Test func arrowsScaleByTheirCells() throws {
        let (model, _, _) = try setUp()
        var made = try #require(arrows([[SIMD3(0, 0, 0)]], speeds: [1]).arrows)
        made.cellScales = [0.2]
        let geometry = FlowGeometry(lines: nil, lineValues: [], arrows: made, arrowValues: made.speeds)
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.arrowLength = 2
        let tip = SIMD3<Double>(0.8, 0, 0)
        let (plainRenderer, plain) = try render(model, nil, look)
        let (renderer, offscreen) = try render(model, geometry, look)
        #expect(color(offscreen, renderer, tip) != color(plain, plainRenderer, tip))
        look.arrowCellScaled = true
        renderer.setFlow(geometry, look: look)
        try offscreen.render(renderer)
        #expect(color(offscreen, renderer, tip) == color(plain, plainRenderer, tip))
        #expect(renderer.flow?.geometry === geometry) // a uniform: nothing rebuilt
    }

    /// Length stretches the arrow alone: 1.8 × reaches past the tip of 1 ×, in both styles.
    @Test func arrowsStretchToTheirLength() throws {
        let (model, _, _) = try setUp()
        let geometry = arrows([[SIMD3(0, 0, 0)]], speeds: [1])
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.arrowLength = 1
        let beyond = SIMD3<Double>(0.75, 0, 0) // past 0.5, short of 0.9
        let (plainRenderer, plain) = try render(model, nil, look)
        for flat in [false, true] {
            look.arrowFlat = flat
            look.arrowStretch = 1
            let (renderer, offscreen) = try render(model, geometry, look)
            #expect(color(offscreen, renderer, beyond) == color(plain, plainRenderer, beyond), "flat \(flat)")
            look.arrowStretch = 1.8
            renderer.setFlow(geometry, look: look)
            try offscreen.render(renderer)
            #expect(color(offscreen, renderer, beyond) != color(plain, plainRenderer, beyond), "flat \(flat)")
        }
    }

    /// Thickness widens the arrow alone: twice as thick reaches beside the head, never past its tip.
    @Test func arrowsThickenAlone() throws {
        let (model, _, _) = try setUp()
        let geometry = arrows([[SIMD3(0, 0, 0)]], speeds: [1])
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.arrowLength = 1
        look.arrowFlat = true
        let beside = SIMD3<Double>(0.15, 0.3, 0), beyond = SIMD3<Double>(0.75, 0, 0)
        let (plainRenderer, plain) = try render(model, nil, look)
        let (renderer, offscreen) = try render(model, geometry, look)
        #expect(color(offscreen, renderer, beside) == color(plain, plainRenderer, beside))
        look.arrowThickness = 2
        renderer.setFlow(geometry, look: look)
        try offscreen.render(renderer)
        #expect(color(offscreen, renderer, beside) != color(plain, plainRenderer, beside))
        #expect(color(offscreen, renderer, beyond) == color(plain, plainRenderer, beyond))
    }

    /// At Point: the arrow's tail, middle or tip on its point, in both styles.
    @Test func arrowsSitOnTheirPointByTailCenterOrTip() throws {
        let (model, _, _) = try setUp()
        let geometry = arrows([[SIMD3(0, 0, 0)]], speeds: [1])
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.arrowLength = 1
        let ahead = SIMD3<Double>(0.75, 0, 0), behind = SIMD3<Double>(-0.75, 0, 0)
        let (plainRenderer, plain) = try render(model, nil, look)
        for flat in [false, true] {
            look.arrowFlat = flat
            for (anchor, front, back) in [(Float(0), true, false), (0.5, false, false), (1, false, true)] {
                look.arrowAnchor = anchor
                let (renderer, offscreen) = try render(model, geometry, look)
                #expect((color(offscreen, renderer, ahead) != color(plain, plainRenderer, ahead)) == front, "flat \(flat), \(anchor)")
                #expect((color(offscreen, renderer, behind) != color(plain, plainRenderer, behind)) == back, "flat \(flat), \(anchor)")
            }
        }
    }

    /// A moving arrow is where its path is at the flow's time (evenly in time between its points).
    @Test func arrowsMoveAlongTheirPaths() throws {
        let (model, _, _) = try setUp()
        let path = (0..<5).map { SIMD3<Float>(-2 + Float($0), 0, 0) } // x −2…2 over one unit of time
        let geometry = arrows([path], speeds: [4], duration: 1)
        var look = FlowLook(scale: ContourScale(low: 0, high: 1, isLog: false))
        look.arrowLength = 0.8
        let (plainRenderer, plain) = try render(model, nil, look)
        let (renderer, offscreen) = try render(model, geometry, look)
        renderer.setFlowPhase(0.5) // halfway: at x = 0
        try offscreen.render(renderer)
        let middle = SIMD3<Double>(0, 0, 0), start = SIMD3<Double>(-1.5, 0, 0)
        #expect(color(offscreen, renderer, middle) != color(plain, plainRenderer, middle))
        #expect(color(offscreen, renderer, start) == color(plain, plainRenderer, start))
        renderer.setFlowPhase(0.125) // at x = −1.5
        try offscreen.render(renderer)
        #expect(color(offscreen, renderer, start) != color(plain, plainRenderer, start))
        #expect(color(offscreen, renderer, middle) == color(plain, plainRenderer, middle))
    }
}
