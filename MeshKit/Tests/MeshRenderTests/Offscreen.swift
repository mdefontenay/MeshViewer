import Foundation
import Metal
import simd
import MeshCore
import Testing
@testable import MeshRender

/// Renders frames off-screen through the viewport's own path (`encodeFrame`), for tests.
@MainActor
struct Offscreen {
    let context: RenderContext
    let width: Int, height: Int
    /// Pixels per point (2: a Retina display).
    let scale: Int
    let resolved: any MTLTexture
    private let color: any MTLTexture
    private let depth: any MTLTexture

    init(context: RenderContext, width: Int, height: Int, readable: Bool = true, scale: Int = 1,
         sampleCount: Int = RenderContext.sampleCount) throws {
        self.context = context
        self.width = width
        self.height = height
        self.scale = scale
        func texture(_ format: MTLPixelFormat, samples: Int, usage: MTLTextureUsage, storage: MTLStorageMode) throws -> any MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = usage
            d.storageMode = storage
            return try #require(context.device.makeTexture(descriptor: d))
        }
        let samples = sampleCount
        color = try texture(RenderContext.colorFormat, samples: samples, usage: .renderTarget, storage: .private)
        resolved = try texture(RenderContext.colorFormat, samples: 1, usage: [.renderTarget, .shaderRead],
                               storage: readable ? .shared : .private)
        depth = try texture(RenderContext.depthFormat, samples: samples, usage: .renderTarget, storage: .private)
    }

    var geometry: ViewportGeometry { ViewportGeometry(size: CGSize(width: width / scale, height: height / scale)) }

    /// Renders one frame and waits for it (a test, not the app's main thread). Returns the command
    /// buffer (for its GPU time) and the CPU time spent encoding, in milliseconds.
    @discardableResult
    func render(_ renderer: MeshRenderer) throws -> (commands: any MTLCommandBuffer, encodeMilliseconds: Double) {
        let start = ContinuousClock.now
        let pass = MTLRenderPassDescriptor()
        if color.sampleCount > 1 {
            pass.colorAttachments[0].texture = color
            pass.colorAttachments[0].resolveTexture = resolved
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = resolved
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.depthAttachment.texture = depth
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.stencilAttachment.texture = depth // the Section fill's parity
        pass.stencilAttachment.clearStencil = 0
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.storeAction = .dontCare
        let commands = try #require(context.queue.makeCommandBuffer())
        renderer.encodeFrame(commands, pass: pass, target: resolved, geometry: geometry)
        commands.commit()
        let encode = ContinuousClock.now - start
        commands.waitUntilCompleted()
        return (commands, Double(encode.components.seconds) * 1000 + Double(encode.components.attoseconds) / 1e15)
    }

    /// BGRA bytes of the resolved image.
    func pixels() -> [SIMD4<UInt8>] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        resolved.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return (0..<(width * height)).map { i in SIMD4(bytes[4 * i], bytes[4 * i + 1], bytes[4 * i + 2], bytes[4 * i + 3]) }
    }

    /// Where a model-relative point lands, in pixels (y down).
    func pixel(of point: SIMD3<Double>, renderer: MeshRenderer) -> (x: Int, y: Int) {
        let clip = renderer.camera.viewProjection(aspect: geometry.aspect, scene: renderer.sceneBounds)
            * SIMD4<Float>(SIMD3<Float>(point), 1)
        let ndc = SIMD2(Double(clip.x / clip.w), Double(clip.y / clip.w))
        return (Int((ndc.x + 1) / 2 * Double(width)), Int((1 - ndc.y) / 2 * Double(height)))
    }

    /// Each pixel's part + 1 (0: nothing) in the last frame, from the renderer's part-id image.
    func partIDs(_ renderer: MeshRenderer) throws -> [UInt32] {
        let texture = try #require(renderer.partIDs.resolved)
        let buffer = try #require(context.device.makeBuffer(length: width * height * 8, options: .storageModeShared))
        let commands = try #require(context.queue.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: width * 8, destinationBytesPerImage: width * height * 8)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let words = buffer.contents().bindMemory(to: UInt32.self, capacity: width * height * 2)
        return (0..<(width * height)).map { words[2 * $0] & 0x7FFF_FFFF } // without the "selected" bit
    }

    func pick(_ renderer: MeshRenderer, x: Int, y: Int) async -> Int? {
        await pickWithFace(renderer, x: x, y: y)?.part
    }

    func pickWithFace(_ renderer: MeshRenderer, x: Int, y: Int) async -> Pick? {
        await withCheckedContinuation { continuation in
            renderer.pick(pixelX: x, y: y) { continuation.resume(returning: $0) }
        }
    }
}

/// Small models for render tests, read through MeshCore.
enum TestModels {
    static func read(_ name: String, _ text: String) throws -> MeshModel {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID())-\(name)")
        try Data(text.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        return try MeshFileReader.read(url)
    }

    /// OBJ with one unit cube per group, side by side along X with a gap.
    /// - triangles: each side as 2 triangles instead of a quad.
    static func cubes(_ count: Int, names: [String]? = nil, triangles: Bool = false) throws -> MeshModel {
        var text = ""
        let quads = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [3, 0, 4, 7]]
        for i in 0..<count {
            text += "g \(names?[i] ?? "Cube \(i + 1)")\n"
            let x = Double(i) * 2
            for z in [0.0, 1.0] { for (dx, dy) in [(0.0, 0.0), (1, 0), (1, 1), (0, 1)] { text += "v \(x + dx) \(dy) \(z)\n" } }
            for q in quads {
                let faces = triangles ? [[q[0], q[1], q[2]], [q[0], q[2], q[3]]] : [q]
                for f in faces { text += "f " + f.map { String(i * 8 + $0 + 1) }.joined(separator: " ") + "\n" }
            }
        }
        return try read(triangles ? "cube-triangles.obj" : "cubes.obj", text)
    }
}
