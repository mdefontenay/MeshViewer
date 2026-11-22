import MeshCore
import MeshShaderTypes
import Metal

/// Each pixel's part and CAD face (id + 1 each, 0 = nothing) from the last frame, for picking and outlines
/// (DESIGN.md §3). The surface pass writes it to a multisampled attachment that stays in tile
/// memory (memoryless); a tile shader copies one sample per pixel to `resolved`. A pick reads one
/// pixel of `resolved`: no extra geometry pass.
@MainActor
final class PartIDBuffer {
    private let context: RenderContext
    private(set) var multisample: (any MTLTexture)?
    private(set) var resolved: (any MTLTexture)?

    init(context: RenderContext) {
        self.context = context
    }

    /// Makes the textures match the render target's size.
    func prepare(width: Int, height: Int) {
        guard resolved?.width != width || resolved?.height != height, width > 0, height > 0 else { return }
        let ms = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderContext.partIDFormat,
                                                          width: width, height: height, mipmapped: false)
        ms.textureType = .type2DMultisample
        ms.sampleCount = RenderContext.sampleCount
        ms.usage = .renderTarget
        ms.storageMode = .memoryless
        multisample = context.device.makeTexture(descriptor: ms)
        multisample?.label = "Part ids (tile memory)"

        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: RenderContext.partIDFormat,
                                                           width: width, height: height, mipmapped: false)
        one.usage = [.shaderRead, .shaderWrite]
        one.storageMode = .private
        resolved = context.device.makeTexture(descriptor: one)
        resolved?.label = "Part ids"
    }

    /// Reads the part under a pixel (texture coordinates, y down) of the last frame. The GPU copies
    /// one pixel; `completion` runs on the main actor when it's done (never waits on the main thread).
    func pick(x: Int, y: Int, completion: @escaping @MainActor (Pick?) -> Void) {
        guard let resolved, x >= 0, y >= 0, x < resolved.width, y < resolved.height,
              let buffer = context.device.makeBuffer(length: 8, options: .storageModeShared),
              let commands = context.queue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder()
        else {
            completion(nil)
            return
        }
        blit.copy(from: resolved, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: x, y: y, z: 0), sourceSize: MTLSize(width: 1, height: 1, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: 8, destinationBytesPerImage: 8)
        blit.endEncoding()
        nonisolated(unsafe) let result = buffer // read only after the GPU is done with it
        commands.addCompletedHandler { _ in
            let part = result.contents().load(as: UInt32.self) & ~MVPartIDSelectedBit
            let face = result.contents().load(fromByteOffset: 4, as: UInt32.self)
            let pick = part == 0 ? nil : Pick(part: Int(part) - 1, face: face == 0 ? nil : Int(face) - 1)
            Task { @MainActor in completion(pick) }
        }
        commands.commit()
    }
}
