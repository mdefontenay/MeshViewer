import Foundation
import Metal
import MeshCore
import MeshShaderTypes
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// Axis, grid, bounding box, origin and axis indicator (DESIGN.md §8.3), through the real render path.
@MainActor
struct SceneHelperTests {
    static func setUp(_ model: MeshModel) throws -> (MeshRenderer, Offscreen) {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        return (renderer, try Offscreen(context: context, width: 320, height: 240))
    }

    static func changed(_ a: [SIMD4<UInt8>], _ b: [SIMD4<UInt8>]) -> [Int] {
        a.indices.filter { a[$0] != b[$0] }
    }

    @Test func ticksAreRoundValues() {
        let ten = SceneHelperBuffers.Ticks(low: 0, high: 10)
        #expect(ten == SceneHelperBuffers.Ticks(step: 2, first: 0, count: 6))
        #expect((0..<ten.count).map { ten.label($0) } == ["0", "2", "4", "6", "8", "10"])
        let small = SceneHelperBuffers.Ticks(low: -0.3, high: 0.7)
        #expect(abs(small.step - 0.2) < 1e-12)
        #expect(small.label(0) == "\u{2212}0.2")
        #expect(small.label(1) == "0")
        #expect(SceneHelperBuffers.Ticks(low: 1, high: 1).count == 0)
    }

    /// Tick labels never show more decimals than the limit: finer steps go scientific, the
    /// mantissa within the limit too; no limit keeps up to six decimals.
    @Test func tickLabelsKeepTheDecimalLimit() {
        let fine = SceneHelperBuffers.Ticks(low: 0, high: 0.005) // steps of 0.001
        for limit in [0, 1, 2, 3] {
            for i in 1..<fine.count {
                let label = fine.label(i, limit: limit)
                let mantissa = label.split(separator: "E").first.map(String.init) ?? label
                let decimals = mantissa.split(separator: ".").dropFirst().first?.count ?? 0
                #expect(decimals <= limit, "\(label) with limit \(limit)")
            }
        }
        #expect(fine.label(1, limit: 3) == "0.001")
        #expect(fine.label(1, limit: nil) == "0.001")
        #expect(fine.label(2, limit: 2) != fine.label(3, limit: 2)) // still tell ticks apart
    }

    /// Every helper draws, none reaches the pick image, and fitting ignores them.
    @Test func helpersDrawButAreNeverPickedOrFitted() throws {
        let (renderer, offscreen) = try Self.setUp(try TestModels.cubes(2))
        try offscreen.render(renderer)
        renderer.fit()
        let fitted = renderer.camera
        try offscreen.render(renderer)
        let plain = offscreen.pixels()
        let plainIDs = try offscreen.partIDs(renderer)

        renderer.helpers = .all
        try offscreen.render(renderer)
        let helped = offscreen.pixels()
        #expect(Self.changed(plain, helped).count > 500)
        #expect(try offscreen.partIDs(renderer) == plainIDs)
        renderer.fit()
        #expect(renderer.camera == fitted)
    }

    /// A label shows only while its anchor is in the window (under the translucent panels too);
    /// two boxes that meet are an overlap.
    @Test func labelsHideOutsideTheVisibleArea() {
        // Pixels from the drawable's center: a 1000 × 400 window, a sidebar over x < -300.
        let visible = SIMD4<Float>(-500, -200, 500, 200)
        #expect(MVHelperAnchorVisible(SIMD2(0, 0), visible))
        #expect(MVHelperAnchorVisible(SIMD2(-350, 0), visible)) // under the sidebar: still shown
        #expect(MVHelperAnchorVisible(SIMD2(-500, 200), visible))
        #expect(!MVHelperAnchorVisible(SIMD2(-501, 0), visible)) // past the window's edge
        #expect(!MVHelperAnchorVisible(SIMD2(0, -201), visible)) // below the bottom
        #expect(!MVHelperAnchorVisible(SIMD2(501, 0), visible))
        let size = SIMD2<Float>(40, 14)
        #expect(MVHelperLabelsOverlap(SIMD2(0, 0), size, SIMD2(30, 5), size, 0))
        #expect(!MVHelperLabelsOverlap(SIMD2(0, 0), size, SIMD2(50, 0), size, 0))
        #expect(!MVHelperLabelsOverlap(SIMD2(0, 0), size, SIMD2(0, 20), size, 0))
    }

    /// The axis indicator stays in the lower-left corner, the rest of the image untouched.
    @Test func axisIndicatorIsInTheCorner() throws {
        let (renderer, offscreen) = try Self.setUp(try TestModels.cubes(2))
        try offscreen.render(renderer)
        let plain = offscreen.pixels()
        renderer.helpers = .axisIndicator
        try offscreen.render(renderer)
        let changed = Self.changed(plain, offscreen.pixels())
        #expect(changed.count > 50)
        for i in changed {
            let (x, y) = (i % offscreen.width, i / offscreen.width)
            #expect(x < 100 && y > offscreen.height - 100)
        }
    }

    /// A flat model: grid lines on its plane only, no axis along the plane's normal.
    @Test func flatModelHasItsPlaneOnly() throws {
        let model = try TestModels.read("square.obj", "v 0 0 0\nv 4 0 0\nv 4 3 0\nv 0 3 0\nf 1 2 3 4\n")
        let (renderer, offscreen) = try Self.setUp(model)
        renderer.setViewPlane(SIMD3(0, 0, 1))
        renderer.helpers = .all
        try offscreen.render(renderer)
        let buffers = try #require(renderer.sceneHelpers)
        #expect(buffers.flatAxis == 2)
        #expect(buffers.uniforms.axes.x == 0b011)
        #expect(buffers.boxEdges.count == 4)
        let segments = try #require(buffers.segments).contents().bindMemory(to: MVHelperSegment.self,
                                                                             capacity: buffers.boxEdges.upperBound)
        #expect(buffers.gridLines.allSatisfy { segments[$0].a.w == 4 })
        #expect(buffers.indicatorLetters.count == 2)
    }
}

/// Helpers cost nothing beyond their draws, even on the biggest meshes.
@MainActor @Suite(.serialized, .speed)
struct SceneHelperPerformanceTests {
    @Test func helpersOnTenMillionTriangles() throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestMeshes.torusSTL(triangles: 10_000_000))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let offscreen = try Offscreen(context: context, width: FramePerformanceTests.width,
                                      height: FramePerformanceTests.height, readable: false)
        func measure(_ helpers: SceneHelperSet) throws -> (gpu: Double, cpu: Double) {
            renderer.helpers = helpers
            var gpu: [Double] = [], cpu: [Double] = []
            for frame in 0..<30 {
                var camera = renderer.camera
                camera.orbit(dx: 6, dy: 1)
                renderer.setCamera(camera)
                let (commands, encode) = try offscreen.render(renderer)
                if frame >= 5 {
                    gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
                    cpu.append(encode)
                }
            }
            return (FramePerformanceTests.median(gpu), FramePerformanceTests.median(cpu))
        }
        let off = try measure([]), on = try measure(.all)
        print("Frame, 10 M triangles: helpers off GPU \(FramePerformanceTests.format(off.gpu)) ms, CPU \(FramePerformanceTests.format(off.cpu)) ms; all on GPU \(FramePerformanceTests.format(on.gpu)) ms, CPU \(FramePerformanceTests.format(on.cpu)) ms")
        #expect(on.gpu < off.gpu * 1.05 + 0.3)
        #expect(on.cpu < off.cpu + 0.2)
    }
}
