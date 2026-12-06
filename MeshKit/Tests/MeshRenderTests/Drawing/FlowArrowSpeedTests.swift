import Foundation
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// Arrows' speed (DESIGN.md §8.15) on the largest surface with a velocity, `onera_m6_tec.dat`, all
/// its triangles: places (Per Node 1, every node: the most; Per Area), the arrows, and the GPU frame at
/// 4K in both styles, still and moving.
@MainActor @Suite(.serialized)
struct FlowArrowSpeedTests {
    @Test(.speed, .testFiles("onera_m6_tec.dat")) func oneraM6() throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestFiles.url("onera_m6_tec.dat"))
        let domain = FlowDomain.surface(model)
        let field = FlowField(domain: domain, components: 3) { p in SIMD3(1, 0.2 * sin(p.x), 0.1) }
        let tracer = FlowTracer(domain: domain, settings: FlowTraceSettings())
        let source = FlowSeeds.Source(triangles: Array(0..<model.triangleCount))
        func ms(_ start: ContinuousClock.Instant) -> Double { (ContinuousClock.now - start) / .milliseconds(1) }

        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: 2560, height: 1664, scale: 2)
        func gpu(_ geometry: FlowGeometry, flat: Bool, length: Double) throws -> Double {
            var look = FlowLook(scale: ContourScale(low: 0, high: 1.2, isLog: false))
            look.arrowFlat = flat
            look.arrowLength = length
            renderer.setFlow(geometry, look: look)
            var times: [Double] = []
            for i in 0..<7 {
                renderer.setFlowPhase(Double(i) * 0.01)
                let c = try offscreen.render(renderer).commands
                times.append((c.gpuEndTime - c.gpuStartTime) * 1000)
            }
            return times.sorted()[3]
        }
        func report(_ name: String, _ density: FlowArrowPlaces.Density) throws {
            var start = ContinuousClock.now
            let places = FlowArrowPlaces.make(source, density: density, model: model, domain: domain)
            let placesMs = ms(start)
            start = ContinuousClock.now
            let seeds = places.located(model: model, domain: domain)
            let still = tracer.arrows(seeds, field: field, project: true)
            let stillMs = ms(start)
            start = ContinuousClock.now
            var moving = FlowTraceSettings()
            moving.maxLength = Double(2 * seeds.spacing)
            let samples = min(max(4_000_000 / max(seeds.count, 1), 2), 16)
            let paths = FlowTracer(domain: domain, settings: moving)
                .movingArrows(seeds, field: field, project: true, samples: samples, maximumJump: 5)
            let movingMs = ms(start)
            let length = Double(seeds.spacing) * 0.75
            let stillGeometry = FlowGeometry(lines: nil, lineValues: [], arrows: still, arrowValues: still.speeds)
            let movingGeometry = FlowGeometry(lines: nil, lineValues: [], arrows: paths, arrowValues: paths.speeds)
            let flat = try gpu(stillGeometry, flat: true, length: length), cone = try gpu(stillGeometry, flat: false, length: length)
            let movingCone = try gpu(movingGeometry, flat: false, length: length)
            print("FLOW arrows \(name), onera_m6_tec.dat (\(model.triangleCount) triangles): \(still.count) arrows; places \(String(format: "%.0f", placesMs)) ms, still \(String(format: "%.0f", stillMs)) ms, moving (\(samples) points) \(String(format: "%.0f", movingMs)) ms; GPU 4K flat \(String(format: "%.2f", flat)) ms, 3D \(String(format: "%.2f", cone)) ms, 3D moving \(String(format: "%.2f", movingCone)) ms (\(String(format: "%.0f", 1000 / max(movingCone, 1e-3))) fps)")
            #expect(still.count > 0)
        }
        try report("Per Node 1", .perNode(1))
        try report("Per Node 5", .perNode(5))
        try report("Per Area", .perArea(Float(model.bounds.size.max()) / 200))
    }
}
