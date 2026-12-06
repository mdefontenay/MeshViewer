import CoreGraphics
import Foundation
import Metal
import MeshCore
import MeshTestSupport
import simd
import Testing
@testable import MeshRender

/// Off-screen images for Screenshots (DESIGN.md §8.14): the visible area between the panels,
/// at any scale, with or without background and axis indicator, leaving the view untouched.
@MainActor
struct SnapshotTests {
    static func renderer(_ model: MeshModel) throws -> MeshRenderer {
        let context = try #require(RenderContext.shared)
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        return renderer
    }

    /// BGRA bytes of an image, rows from the top.
    static func pixels(_ image: CGImage) -> [SIMD4<UInt8>] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        bytes.withUnsafeMutableBytes { raw in
            let context = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return (0..<(image.width * image.height)).map { SIMD4(bytes[4 * $0], bytes[4 * $0 + 1], bytes[4 * $0 + 2], bytes[4 * $0 + 3]) }
    }

    /// The image is the view's visible rectangle: the model covers the same pixels as in the view
    /// drawn with panels over it (cropped to what they leave), whatever they cover.
    @Test(arguments: [ViewportGeometry.Insets(top: 20, leading: 60, bottom: 30, trailing: 40),
                      ViewportGeometry.Insets(top: 52, leading: 0, bottom: 0, trailing: 120)])
    func framesTheVisibleArea(_ insets: ViewportGeometry.Insets) async throws {
        let renderer = try Self.renderer(try TestModels.cubes(3))
        let context = renderer.context
        var view = try Offscreen(context: context, width: 400, height: 300)
        view.insets = insets
        try view.render(renderer)
        let ids = try view.partIDs(renderer)
        let w = Int(400 - insets.leading - insets.trailing), h = Int(300 - insets.top - insets.bottom)
        let image = try #require(await renderer.snapshot(SnapshotOptions(size: CGSize(width: w, height: h), pixelsPerPoint: 1,
                                                                         transparent: true)))
        #expect(image.width == w && image.height == h)
        let shot = Self.pixels(image)
        var differing = 0, covered = 0
        for y in 0..<h {
            for x in 0..<w {
                let inView = ids[(y + Int(insets.top)) * 400 + x + Int(insets.leading)] != 0
                let inShot = shot[y * w + x].w > 127
                if inView { covered += 1 }
                if inView != inShot { differing += 1 }
            }
        }
        #expect(covered > w * h / 20)
        #expect(differing < covered / 50, "\(differing) of \(covered) pixels differ")
    }

    /// 1×, 2×, 4×: the area's size times the scale; the shape kept.
    @Test func scaleSetsTheSize() async throws {
        let renderer = try Self.renderer(try TestModels.cubes(2))
        for scale in [1.0, 2.0, 4.0] {
            let image = try #require(await renderer.snapshot(SnapshotOptions(size: CGSize(width: 321, height: 200), pixelsPerPoint: scale)))
            #expect(image.width == Int(321 * scale) && image.height == Int(200 * scale))
        }
        // Past Metal's limit: shrunk to fit, the shape kept.
        let big = SnapshotOptions(size: CGSize(width: 5000, height: 2500), pixelsPerPoint: 4).pixelSize
        #expect(big.width == SnapshotOptions.maxPixels && big.height == SnapshotOptions.maxPixels / 2)
    }

    /// Transparent: the corners are empty (alpha 0), the model opaque; otherwise all opaque.
    @Test func transparentBackground() async throws {
        let renderer = try Self.renderer(try TestModels.cubes(1))
        let size = CGSize(width: 200, height: 150)
        let clear = Self.pixels(try #require(await renderer.snapshot(SnapshotOptions(size: size, pixelsPerPoint: 1, transparent: true))))
        let solid = Self.pixels(try #require(await renderer.snapshot(SnapshotOptions(size: size, pixelsPerPoint: 1))))
        #expect(clear[0].w == 0 && clear[clear.count - 1].w == 0)
        #expect(clear[75 * 200 + 100].w == 255) // the cube, in the middle
        #expect(solid.allSatisfy { $0.w == 255 })
    }

    /// The axis indicator in the lower left corner only, and only when asked.
    @Test func axisIndicatorSwitch() async throws {
        let renderer = try Self.renderer(try TestModels.cubes(1))
        renderer.helpers = [.axisIndicator]
        let size = CGSize(width: 300, height: 200)
        let with = Self.pixels(try #require(await renderer.snapshot(SnapshotOptions(size: size, pixelsPerPoint: 1))))
        let without = Self.pixels(try #require(await renderer.snapshot(SnapshotOptions(size: size, pixelsPerPoint: 1, axisIndicator: false))))
        let changed = with.indices.filter { with[$0] != without[$0] }
        #expect(changed.count > 50)
        // Rows from the top: the lower left quarter.
        #expect(changed.allSatisfy { $0 % 300 < 150 && $0 / 300 >= 100 })
    }

    /// A view frame on the GPU, and the view asking for the next one meanwhile: the image gets the
    /// slot when the view's frame is done (before, the view redrawing at once always took it and a
    /// video stayed at frame 0); the view's frame comes after the image.
    @Test func imageGetsTheTurnBeforeTheViewsNextFrame() async throws {
        let renderer = try Self.renderer(try TestModels.cubes(1))
        let viewFrame = renderer.frameGate.begin() // the view's frame, on the GPU
        #expect(viewFrame)
        var done = false
        let shot = Task { @MainActor in
            let image = await renderer.snapshot(SnapshotOptions(size: CGSize(width: 64, height: 48), pixelsPerPoint: 1))
            done = true
            return image
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(!done && renderer.snapshotWaiters.count == 1)
        let again = renderer.frameGate.begin() // the view asks again: deferred
        #expect(!again)
        renderer.frameFinished() // the view's frame left the GPU
        #expect(renderer.viewFrameOwed && renderer.frameGate.inFlight == 1) // the image has the slot
        #expect(await shot.value != nil)
        #expect(done && !renderer.viewFrameOwed && renderer.frameGate.inFlight == 0)
    }

    /// The view keeps its camera, its pick image and its last frame; a camera given draws only the image.
    @Test func leavesTheViewAlone() async throws {
        let renderer = try Self.renderer(try TestModels.cubes(2))
        let view = try Offscreen(context: renderer.context, width: 320, height: 240)
        try view.render(renderer)
        let camera = renderer.camera, ids = try view.partIDs(renderer), last = renderer.lastFrameGeometry
        var turned = camera
        turned.orbit(dx: 150, dy: 40)
        let plain = Self.pixels(try #require(await renderer.snapshot(SnapshotOptions(size: CGSize(width: 160, height: 120), pixelsPerPoint: 1))))
        let other = Self.pixels(try #require(await renderer.snapshot(SnapshotOptions(size: CGSize(width: 160, height: 120), pixelsPerPoint: 1,
                                                                                    camera: turned))))
        #expect(plain != other)
        #expect(renderer.camera == camera)
        #expect(renderer.lastFrameGeometry == last)
        #expect(try view.partIDs(renderer) == ids)
        #expect(renderer.partIDs.resolved?.width == 320)
    }
}

/// Screenshots don't slow the view: its frame costs the same after images were made, and an
/// image's frame is measured.
@MainActor @Suite(.serialized, .speed)
struct SnapshotPerformanceTests {
    @Test func viewFrameUnchangedAndSnapshotTime() async throws {
        let context = try #require(RenderContext.shared)
        let model = try MeshFileReader.read(TestMeshes.torusSTL(triangles: 2_000_000))
        let renderer = MeshRenderer(context: context)
        renderer.show(try GPUMesh(model: model, context: context))
        let view = try Offscreen(context: context, width: FramePerformanceTests.width,
                                 height: FramePerformanceTests.height, readable: false)
        func viewFrames() throws -> (gpu: Double, cpu: Double) {
            var gpu: [Double] = [], cpu: [Double] = []
            for frame in 0..<30 {
                let (commands, encode) = try view.render(renderer)
                if frame >= 5 {
                    gpu.append((commands.gpuEndTime - commands.gpuStartTime) * 1000)
                    cpu.append(encode)
                }
            }
            return (FramePerformanceTests.median(gpu), FramePerformanceTests.median(cpu))
        }
        let before = try viewFrames()
        let options = SnapshotOptions(size: CGSize(width: 1920, height: 1080), pixelsPerPoint: 1)
        let target = try #require(SnapshotTarget(context: context, width: 1920, height: 1080))
        var shots: [Double] = []
        for _ in 0..<20 {
            let start = ContinuousClock.now
            _ = await renderer.snapshot(options, into: target)
            shots.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        let after = try viewFrames()
        print("Snapshot 1920 × 1080, 2 M triangles: \(FramePerformanceTests.format(FramePerformanceTests.median(shots))) ms a frame (GPU + read back); view frame before GPU \(FramePerformanceTests.format(before.gpu)) ms, CPU \(FramePerformanceTests.format(before.cpu)) ms, after GPU \(FramePerformanceTests.format(after.gpu)) ms, CPU \(FramePerformanceTests.format(after.cpu)) ms")
        #expect(after.gpu < before.gpu * 1.1 + 0.3)
        #expect(after.cpu < before.cpu * 1.1 + 0.2)
    }
}
